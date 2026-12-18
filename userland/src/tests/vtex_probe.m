/* Vertex-stage texture sampling, beside the same sample in the fragment stage. */
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <string.h>

static id<MTLTexture> texture_2d(id<MTLDevice> device, MTLPixelFormat format,
                                 NSUInteger width, NSUInteger height, MTLTextureUsage usage)
{
	MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
	                                                                               width:width
	                                                                              height:height
	                                                                           mipmapped:NO];
	desc.storageMode = MTLStorageModeShared;
	desc.usage = usage;
	return [device newTextureWithDescriptor:desc];
}

static id<MTLRenderPipelineState> pipeline(id<MTLDevice> device, id<MTLLibrary> library,
                                           NSString *vertex, NSString *fragment, NSError **error)
{
	MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
	desc.vertexFunction = [library newFunctionWithName:vertex];
	desc.fragmentFunction = [library newFunctionWithName:fragment];
	desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
	return [device newRenderPipelineStateWithDescriptor:desc error:error];
}

int main(int argc, char **argv)
{
	@autoreleasepool {
		if (argc != 2) {
			fprintf(stderr, "usage: vtex_probe LIBRARY.metallib\n");
			return 2;
		}
		id<MTLDevice> device = MTLCreateSystemDefaultDevice();
		if (!device) {
			printf("vtex_probe: no Metal device\n");
			return 2;
		}
		printf("vtex_probe: device %s\n", device.name.UTF8String);
		NSError *error = nil;
		id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
		if (!library) {
			printf("vtex_probe: library: %s\n", error.description.UTF8String);
			return 2;
		}
		uint8_t gradient[4][4] = {
			{ 0, 0, 255, 255 }, { 0, 255, 0, 255 },
			{ 255, 255, 0, 255 }, { 255, 0, 0, 255 },
		};
		id<MTLTexture> input = texture_2d(device, MTLPixelFormatRGBA8Unorm, 4, 1, MTLTextureUsageShaderRead);
		[input replaceRegion:MTLRegionMake2D(0, 0, 4, 1) mipmapLevel:0 withBytes:gradient bytesPerRow:sizeof(gradient)];
		MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
		sd.minFilter = MTLSamplerMinMagFilterNearest;
		sd.magFilter = MTLSamplerMinMagFilterNearest;
		sd.mipFilter = MTLSamplerMipFilterNotMipmapped;
		sd.sAddressMode = MTLSamplerAddressModeClampToEdge;
		sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
		id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:sd];
		id<MTLTexture> target = texture_2d(device, MTLPixelFormatRGBA8Unorm, 64, 64,
		                                   MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
		id<MTLRenderPipelineState> vertex_pipe = pipeline(device, library, @"vtex_sample", @"vtex_color", &error);
		if (!vertex_pipe) {
			printf("vtex_probe: vertex pipeline: %s\n", error.description.UTF8String);
			return 1;
		}
		id<MTLRenderPipelineState> fragment_pipe = pipeline(device, library, @"vtex_pass", @"ftex_reference", &error);
		if (!fragment_pipe) {
			printf("vtex_probe: fragment pipeline: %s\n", error.description.UTF8String);
			return 1;
		}
		MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
		pass.colorAttachments[0].texture = target;
		pass.colorAttachments[0].loadAction = MTLLoadActionClear;
		pass.colorAttachments[0].storeAction = MTLStoreActionStore;
		pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
		id<MTLCommandBuffer> command = [[device newCommandQueue] commandBuffer];
		id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
		[encoder setViewport:(MTLViewport){ 0, 0, 64, 32, 0, 1 }];
		[encoder setRenderPipelineState:vertex_pipe];
		[encoder setVertexTexture:input atIndex:0];
		[encoder setVertexSamplerState:sampler atIndex:0];
		[encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:12];
		[encoder setViewport:(MTLViewport){ 0, 32, 64, 32, 0, 1 }];
		[encoder setRenderPipelineState:fragment_pipe];
		[encoder setFragmentTexture:input atIndex:0];
		[encoder setFragmentSamplerState:sampler atIndex:0];
		[encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:12];
		[encoder endEncoding];
		[command commit];
		[command waitUntilCompleted];
		if (command.status != MTLCommandBufferStatusCompleted) {
			printf("vtex_probe: command status %ld: %s\n", (long)command.status,
			       command.error ? command.error.description.UTF8String : "");
			return 1;
		}
		uint8_t pixels[64][64][4];
		[target getBytes:pixels bytesPerRow:sizeof(pixels[0]) fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
		struct { const char *name; unsigned x, y, want[3]; } cases[] = {
			{ "vertex left green", 16, 16, { 0, 255, 0 } },
			{ "vertex right red", 48, 16, { 255, 0, 0 } },
			{ "fragment left green", 16, 48, { 0, 255, 0 } },
			{ "fragment right red", 48, 48, { 255, 0, 0 } },
		};
		unsigned bad = 0;
		for (unsigned i = 0; i < 4; i++) {
			uint8_t *p = pixels[cases[i].y][cases[i].x];
			unsigned close = abs((int)p[0] - (int)cases[i].want[0]) <= 2 &&
			                 abs((int)p[1] - (int)cases[i].want[1]) <= 2 &&
			                 abs((int)p[2] - (int)cases[i].want[2]) <= 2;
			printf("vtex_probe: %s = rgba(%u,%u,%u,%u), want rgb(%u,%u,%u): %s\n",
			       cases[i].name, p[0], p[1], p[2], p[3],
			       cases[i].want[0], cases[i].want[1], cases[i].want[2], close ? "PASS" : "FAIL");
			bad += !close;
		}
		printf("vtex_probe: %s\n", bad ? "FAIL" : "PASS");
		return bad != 0;
	}
}
