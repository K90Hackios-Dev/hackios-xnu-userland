#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <stdio.h>
#import <unistd.h>

static SEL gOptionsSel;
static IMP gOrigOptions;

static NSUInteger blockBytesFor(MTLPixelFormat f) {
    switch ((NSUInteger)f) {
        case 186: case 187: case 188: case 189: case 190: case 191: case 192: case 193:
        case 194: case 195: case 196: case 197: case 198: case 199: case 200:
        case 204: case 205: case 206: case 207: case 208: case 209: case 210: case 211:
        case 212: case 213: case 214: case 215: case 216: case 217: case 218: return 16; // ASTC sRGB/LDR
        case 130: case 131: case 132: case 133: case 134: case 136: case 137: return 8;   // BC1/BC4
        case 135: case 138: case 139: case 140: case 141: return 16;                       // BC2/3/5
        case 160: case 161: case 164: case 165: return 8;                                   // ETC2 R/RG
        case 162: case 163: case 166: case 167: case 168: case 170: case 172: case 174: case 176: return 16; // ETC2/EAC 8bpp
        default: return 0;
    }
}
static void fixedCopyOptions(id self, SEL _cmd, id<MTLBuffer> s, NSUInteger o, NSUInteger row, NSUInteger image,
                             MTLSize z, id<MTLTexture> d, NSUInteger slice, NSUInteger level, MTLOrigin dO, MTLBlitOption options) {
    NSUInteger bb = blockBytesFor([d pixelFormat]);
    if (bb && s && (o % bb) != 0 && d.device && z.width && z.height) {
        unsigned bw=1, bh=1;
        NSUInteger f=(NSUInteger)[d pixelFormat];
        if (f==186||f==187||f==204||f==205) {bw=4;bh=4;}
        else if (f==188||f==189||f==206||f==207) {bw=5;bh=5;}
        else if (f==190||f==191||f==208||f==209) {bw=6;bh=6;}
        else if (f==192||f==193||f==210||f==211) {bw=8;bh=8;}
        else if (f==194||f==195||f==212||f==213) {bw=10;bh=10;}
        else if (f==196||f==197||f==214||f==215) {bw=12;bh=12;}
        else if (f==130||f==131||f==132||f==133) {bw=4;bh=4;}
        else if (f==134||f==135||f==136||f==137) {bw=4;bh=4;}
        else if (f>=160 && f<=176) {bw=4;bh=4;}
        NSUInteger rows = (z.height + bh - 1)/bh;
        NSUInteger cols = (z.width + bw - 1)/bw;
        NSUInteger needRow = cols * bb;
        NSUInteger r = row ? row : needRow;
        if (r < needRow) r = needRow;
        NSUInteger total = (image && rows > 1) ? image : r * rows;
        if (total > 0 && total < 64u*1024u*1024u) {
            id<MTLBuffer> tmp = [d.device newBufferWithLength:total options:MTLResourceStorageModeShared];
            if (tmp) {
                [self copyFromBuffer:s sourceOffset:o toBuffer:tmp destinationOffset:0 size:total];
                ((void(*)(id,SEL,id<MTLBuffer>,NSUInteger,NSUInteger,NSUInteger,MTLSize,id<MTLTexture>,NSUInteger,NSUInteger,MTLOrigin,MTLBlitOption))gOrigOptions)(
                    self, _cmd, tmp, 0, row, image, z, d, slice, level, dO, options);
                return;
            }
        }
    }
    ((void(*)(id,SEL,id<MTLBuffer>,NSUInteger,NSUInteger,NSUInteger,MTLSize,id<MTLTexture>,NSUInteger,NSUInteger,MTLOrigin,MTLBlitOption))gOrigOptions)(
        self, _cmd, s, o, row, image, z, d, slice, level, dO, options);
}
__attribute__((constructor)) static void install(void) {
    gOptionsSel = sel_registerName("copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:options:");
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        for (int i = 0; i < 30000; i++) {
            Class c = objc_getClass("NBBlitEncoder");
            if (c) {
                Method m = class_getInstanceMethod(c, gOptionsSel);
                if (m) { gOrigOptions = method_setImplementation(m, (IMP)fixedCopyOptions); return; }
            }
            usleep(1000);
        }
    });
}
