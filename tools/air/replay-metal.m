/* Replay one captured render draw on the host's Metal device, for comparison with the device port. */
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

static NSData *file(NSString *path)
{
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) {
        fprintf(stderr, "missing %s\n", path.UTF8String);
        exit(1);
    }
    return data;
}

static NSDictionary *json(NSString *path)
{
    NSError *error = nil;
    NSDictionary *object = [NSJSONSerialization JSONObjectWithData:file(path) options:0 error:&error];
    if (!object) {
        fprintf(stderr, "%s: %s\n", path.UTF8String, error.description.UTF8String);
        exit(1);
    }
    return object;
}

static id<MTLTexture> raw_texture(id<MTLDevice> device, NSString *base, NSString *stem, MTLPixelFormat format)
{
    NSString *manifest_name = [NSString stringWithFormat:@"fulldump-%@.json", stem];
    NSDictionary *manifest = json([base stringByAppendingPathComponent:manifest_name]);
    NSArray *levels = manifest[@"levels_desc"];
    NSDictionary *first = levels[0];
    NSUInteger width = [first[@"width"] unsignedIntegerValue];
    NSUInteger height = [first[@"height"] unsignedIntegerValue];
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                                  width:width
                                                                                 height:height
                                                                              mipmapped:YES];
    desc.mipmapLevelCount = levels.count;
    desc.storageMode = MTLStorageModeShared;
    desc.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [device newTextureWithDescriptor:desc];
    if (!texture) {
        fprintf(stderr, "could not create texture %s\n", stem.UTF8String);
        exit(1);
    }
    for (NSDictionary *level in levels) {
        unsigned index = [level[@"level"] unsignedIntValue];
        NSString *name = [NSString stringWithFormat:@"fulldump-%@-L%u.bin", stem, index];
        NSData *data = file([[base stringByAppendingPathComponent:name] stringByExpandingTildeInPath]);
        NSUInteger stride = [level[@"stride"] unsignedIntegerValue];
        NSUInteger rows = [level[@"rows"] unsignedIntegerValue];
        NSUInteger bytes = [level[@"bytes"] unsignedIntegerValue];
        if (data.length < bytes) {
            fprintf(stderr, "%s is short: %lu < %lu\n", name.UTF8String,
                    (unsigned long)data.length, (unsigned long)bytes);
            exit(1);
        }
        [texture replaceRegion:MTLRegionMake2D(0, 0, [level[@"width"] unsignedIntegerValue],
                                               [level[@"height"] unsignedIntegerValue])
                   mipmapLevel:index
                     withBytes:data.bytes
                   bytesPerRow:stride];
        (void)rows;
    }
    return texture;
}

static id<MTLSamplerState> sampler(id<MTLDevice> device, MTLSamplerAddressMode mode, bool mip)
{
    MTLSamplerDescriptor *desc = [[MTLSamplerDescriptor alloc] init];
    desc.minFilter = MTLSamplerMinMagFilterLinear;
    desc.magFilter = MTLSamplerMinMagFilterLinear;
    desc.mipFilter = mip ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNotMipmapped;
    desc.sAddressMode = mode;
    desc.tAddressMode = mode;
    desc.rAddressMode = mode;
    return [device newSamplerStateWithDescriptor:desc];
}

static id<MTLTexture> target(id<MTLDevice> device, MTLPixelFormat format, NSUInteger width, NSUInteger height, MTLTextureUsage usage)
{
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                                  width:width
                                                                                 height:height
                                                                              mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    desc.usage = usage;
    return [device newTextureWithDescriptor:desc];
}

int main(int argc, const char **argv)
{
    @autoreleasepool {
        if (argc != 5) {
            fprintf(stderr, "usage: %s CAPTURE_DIR RAW_DIR VERTEX.metallib FRAGMENT.metallib\n", argv[0]);
            return 2;
        }
        NSString *capture = @(argv[1]);
        NSString *raw = @(argv[2]);
        NSError *error = nil;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            fprintf(stderr, "no Metal device\n");
            return 1;
        }
        printf("device %s\n", device.name.UTF8String);
        id<MTLLibrary> vertex_library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[3])] error:&error];
        if (!vertex_library) {
            fprintf(stderr, "vertex library: %s\n", error.description.UTF8String);
            return 1;
        }
        id<MTLLibrary> fragment_library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[4])] error:&error];
        if (!fragment_library) {
            fprintf(stderr, "fragment library: %s\n", error.description.UTF8String);
            return 1;
        }
        id<MTLFunction> vertex = [vertex_library newFunctionWithName:@"xlatMtlMain"];
        id<MTLFunction> fragment = [fragment_library newFunctionWithName:@"xlatMtlMain"];
        if (!vertex || !fragment) {
            fprintf(stderr, "missing xlatMtlMain: vertex %p fragment %p\n", vertex, fragment);
            return 1;
        }
        if (getenv("COVERAGE")) {
            NSString *source = @"#include <metal_stdlib>\nusing namespace metal;\nfragment float4 coverage() { return 1.0f; }";
            id<MTLLibrary> marker = [device newLibraryWithSource:source options:nil error:&error];
            if (!marker) {
                fprintf(stderr, "coverage library: %s\n", error.description.UTF8String);
                return 1;
            }
            fragment = [marker newFunctionWithName:@"coverage"];
        }

        const NSUInteger width = 920, height = 424;
        MTLRenderPipelineDescriptor *pipeline_desc = [[MTLRenderPipelineDescriptor alloc] init];
        pipeline_desc.vertexFunction = vertex;
        pipeline_desc.fragmentFunction = fragment;
        pipeline_desc.colorAttachments[0].pixelFormat = MTLPixelFormatRG11B10Float;
        pipeline_desc.colorAttachments[1].pixelFormat = MTLPixelFormatRG11B10Float;
        pipeline_desc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        MTLVertexDescriptor *vd = [[MTLVertexDescriptor alloc] init];
        vd.attributes[0].format = getenv("VFMT0") ? (MTLVertexFormat)atoi(getenv("VFMT0")) : MTLVertexFormatFloat3;
        vd.attributes[0].offset = getenv("VOFF0") ? (NSUInteger)atoi(getenv("VOFF0")) : 0;
        vd.attributes[0].bufferIndex = 1;
        vd.attributes[1].format = getenv("VFMT1") ? (MTLVertexFormat)atoi(getenv("VFMT1")) : MTLVertexFormatHalf2;
        vd.attributes[1].offset = getenv("VOFF1") ? (NSUInteger)atoi(getenv("VOFF1")) : 16;
        vd.attributes[1].bufferIndex = 1;
        vd.layouts[1].stride = 24;
        vd.layouts[1].stepRate = 1;
        vd.layouts[1].stepFunction = MTLVertexStepFunctionPerVertex;
        pipeline_desc.vertexDescriptor = vd;
        id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:pipeline_desc error:&error];
        if (!pipeline) {
            fprintf(stderr, "pipeline: %s\n", error.description.UTF8String);
            return 1;
        }

        id<MTLTexture> sky = raw_texture(device, raw, @"1730943c0", MTLPixelFormatRGBA8Unorm);
        id<MTLTexture> stars = raw_texture(device, raw, @"173097840", MTLPixelFormatA8Unorm);
        id<MTLTexture> noise = raw_texture(device, raw, @"131634280", MTLPixelFormatA8Unorm);
        id<MTLTexture> palette = raw_texture(device, raw, @"173d5ef80", MTLPixelFormatRGBA8Unorm);
        id<MTLSamplerState> clamp_linear = sampler(device, MTLSamplerAddressModeClampToEdge, false);
        id<MTLSamplerState> repeat_linear = sampler(device, MTLSamplerAddressModeRepeat, true);
        id<MTLSamplerState> palette_sampler = sampler(device, MTLSamplerAddressModeClampToEdge, true);

        id<MTLBuffer> vertex_uniform = [device newBufferWithBytes:file([capture stringByAppendingPathComponent:@"buffers0.bin"]).bytes
                                                           length:file([capture stringByAppendingPathComponent:@"buffers0.bin"]).length
                                                          options:MTLResourceStorageModeShared];
        NSData *vertex_data = file([capture stringByAppendingPathComponent:@"buffers1.bin"]);
        id<MTLBuffer> vertices = [device newBufferWithBytes:vertex_data.bytes length:vertex_data.length options:MTLResourceStorageModeShared];
        NSData *fragment_data = file([capture stringByAppendingPathComponent:@"fragmentBuffers0.bin"]);
        id<MTLBuffer> fragment_uniform = [device newBufferWithBytes:fragment_data.bytes length:fragment_data.length options:MTLResourceStorageModeShared];
        NSData *index_data = file([capture stringByAppendingPathComponent:@"indexBytes.bin"]);
        id<MTLBuffer> indices = [device newBufferWithBytes:index_data.bytes length:index_data.length options:MTLResourceStorageModeShared];
        if (!vertex_uniform || !vertices || !fragment_uniform || !indices) {
            fprintf(stderr, "buffer allocation failed\n");
            return 1;
        }

        id<MTLTexture> color0 = target(device, MTLPixelFormatRG11B10Float, width, height,
                                       MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        id<MTLTexture> color1 = target(device, MTLPixelFormatRG11B10Float, width, height,
                                       MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        id<MTLTexture> depth = target(device, MTLPixelFormatDepth32Float, width, height,
                                      MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        for (NSUInteger i = 0; i < 2; i++) {
            pass.colorAttachments[i].texture = i == 0 ? color0 : color1;
            pass.colorAttachments[i].loadAction = MTLLoadActionClear;
            pass.colorAttachments[i].storeAction = MTLStoreActionStore;
            pass.colorAttachments[i].clearColor = MTLClearColorMake(0, 0, 0, 0);
        }
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        pass.depthAttachment.clearDepth = 0.0;

        id<MTLCommandBuffer> command = [[device newCommandQueue] commandBuffer];
        id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
        [encoder setRenderPipelineState:pipeline];
        [encoder setVertexBuffer:vertex_uniform offset:0 atIndex:0];
        [encoder setVertexBuffer:vertices offset:0 atIndex:1];
        [encoder setVertexTexture:sky atIndex:0];
        [encoder setVertexSamplerState:clamp_linear atIndex:0];
        [encoder setFragmentBuffer:fragment_uniform offset:0 atIndex:0];
        [encoder setFragmentTexture:stars atIndex:0];
        [encoder setFragmentTexture:noise atIndex:1];
        [encoder setFragmentTexture:palette atIndex:2];
        [encoder setFragmentSamplerState:repeat_linear atIndex:0];
        [encoder setFragmentSamplerState:palette_sampler atIndex:1];
        [encoder setFragmentSamplerState:repeat_linear atIndex:2];
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                            indexCount:9480
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:indices
                     indexBufferOffset:0];
        [encoder endEncoding];
        [command commit];
        [command waitUntilCompleted];
        if (command.status != MTLCommandBufferStatusCompleted) {
            fprintf(stderr, "command status %ld: %s\n", (long)command.status,
                    command.error ? command.error.description.UTF8String : "");
            return 1;
        }
        NSUInteger bytes = width * height * 4;
        NSMutableData *out0 = [NSMutableData dataWithLength:bytes];
        NSMutableData *out1 = [NSMutableData dataWithLength:bytes];
        [color0 getBytes:out0.mutableBytes bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
        [color1 getBytes:out1.mutableBytes bytesPerRow:width * 4 fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
        NSString *prefix = [capture stringByAppendingPathComponent:@"host-replay"];
        BOOL ok0 = [out0 writeToFile:[prefix stringByAppendingString:@"-out0.rg11b10"] atomically:YES];
        BOOL ok1 = [out1 writeToFile:[prefix stringByAppendingString:@"-out1.rg11b10"] atomically:YES];
        const uint32_t *words = out0.bytes;
        NSUInteger nonzero = 0;
        for (NSUInteger i = 0; i < width * height; i++) {
            if (words[i]) nonzero++;
        }
        printf("wrote %s-host-replay-out0/1.rg11b10 nonzero %lu/%lu\n", capture.UTF8String,
               (unsigned long)nonzero, (unsigned long)(width * height));
        return ok0 && ok1 ? 0 : 1;
    }
}
