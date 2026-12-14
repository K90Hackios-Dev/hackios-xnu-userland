/* Experimental 23G90 software AVC encoder. VideoToolbox owns the session and frame tokens. */
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#include <ptrauth.h>
#include <wels/codec_api.h>

extern "C" {
CFTypeID VTVideoEncoderGetClassID(void);
OSStatus CMDerivedObjectCreate(CFAllocatorRef, const void *, CFTypeID, CFTypeRef *);
void *CMBaseObjectGetDerivedStorage(CFTypeRef);
OSStatus VTEncoderSessionSetPixelBufferAttributes(void *, CFDictionaryRef);
OSStatus VTEncoderSessionEmitEncodedFrame(void *, void *, OSStatus, VTEncodeInfoFlags, CMSampleBufferRef);
OSStatus VTRegisterVideoEncoderWithInfo(CMVideoCodecType, CFDictionaryRef,
    OSStatus (*)(CMVideoCodecType, CFAllocatorRef, CFTypeRef *));
extern const CFStringRef kVTVideoEncoder_EncoderNameKey, kVTVideoEncoder_Rating;
extern const CFStringRef kVTVideoEncoder_IsHardwareAccelerated, kVTVideoEncoder_AllowSandboxedEncode;
}

namespace {
struct Encoder {
    void *session;
    ISVCEncoder *codec;
    CMVideoDimensions size;
    CMVideoFormatDescriptionRef format;
    uint8_t *uv;
    int bitrate, fps, interval;
};

Encoder *storage(CFTypeRef object)
{
    return static_cast<Encoder *>(CMBaseObjectGetDerivedStorage(object));
}

void stop(Encoder *e)
{
    if (e->codec) {
        e->codec->Uninitialize();
        WelsDestroySVCEncoder(e->codec);
        e->codec = nullptr;
    }
    if (e->format) CFRelease(e->format);
    e->format = nullptr;
    free(e->uv);
    e->uv = nullptr;
}

OSStatus invalidate(CFTypeRef object)
{
    Encoder *e = storage(object);
    stop(e);
    e->session = nullptr;
    return noErr;
}

void finalize(CFTypeRef object)
{
    stop(storage(object));
}

OSStatus start(CFTypeRef object, void *session, CMVideoDimensions size, CFDictionaryRef)
{
    if (size.width < 16 || size.height < 16 || size.width > 1920 || size.height > 1920 ||
        (size.width | size.height) & 1) return kVTParameterErr;
    Encoder *e = storage(object);
    e->session = session;
    e->size = size;
    NSDictionary *attributes = @{
        (id)kCVPixelBufferWidthKey: @(size.width), (id)kCVPixelBufferHeightKey: @(size.height),
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{}
    };
    return VTEncoderSessionSetPixelBufferAttributes(session, (CFDictionaryRef)attributes);
}

OSStatus prepare(Encoder *e)
{
    SEncParamExt cfg = {};
    if (WelsCreateSVCEncoder(&e->codec) || !e->codec) return kVTVideoEncoderNotAvailableNowErr;
    int level = WELS_LOG_ERROR;
    e->codec->SetOption(ENCODER_OPTION_TRACE_LEVEL, &level);
    if (e->codec->GetDefaultParams(&cfg)) return kVTVideoEncoderMalfunctionErr;
    cfg.iUsageType = CAMERA_VIDEO_REAL_TIME;
    cfg.iComplexityMode = LOW_COMPLEXITY;
    cfg.iPicWidth = cfg.sSpatialLayers[0].iVideoWidth = e->size.width;
    cfg.iPicHeight = cfg.sSpatialLayers[0].iVideoHeight = e->size.height;
    cfg.iTargetBitrate = cfg.sSpatialLayers[0].iSpatialBitrate = e->bitrate;
    cfg.fMaxFrameRate = cfg.sSpatialLayers[0].fFrameRate = e->fps;
    cfg.iRCMode = RC_BITRATE_MODE;
    cfg.iTemporalLayerNum = cfg.iSpatialLayerNum = cfg.iMultipleThreadIdc = 1;
    cfg.sSpatialLayers[0].uiProfileIdc = PRO_BASELINE;
    // Keep avcC stable across IDRs within a fixed-resolution session.
    cfg.eSpsPpsIdStrategy = CONSTANT_ID;
    cfg.bEnableFrameSkip = false;
    cfg.uiIntraPeriod = e->interval;
    if (e->codec->InitializeExt(&cfg)) return kVTVideoEncoderMalfunctionErr;
    e->uv = static_cast<uint8_t *>(malloc(e->size.width * e->size.height / 2));
    return e->uv ? noErr : kVTAllocationFailedErr;
}

// OpenH264 emits Annex B. Put SPS/PPS into avcC, and length-prefix the remaining NALs.
OSStatus sample(Encoder *e, const SFrameBSInfo &bs, CMTime pts, CMTime duration, CMSampleBufferRef *out)
{
    const uint8_t *sets[2] = {};
    size_t lengths[2] = {};
    NSMutableData *payload = [NSMutableData data];
    if (bs.iLayerNum < 1 || bs.iLayerNum > MAX_LAYER_NUM_OF_FRAME || bs.iFrameSizeInBytes <= 0)
        return kVTVideoEncoderMalfunctionErr;
    int remaining = bs.iFrameSizeInBytes;
    for (int i = 0; i < bs.iLayerNum; ++i) {
        const auto &layer = bs.sLayerInfo[i];
        const uint8_t *p = layer.pBsBuf;
        for (int j = 0; j < layer.iNalCount; ++j) {
            int n = layer.pNalLengthInByte[j];
            if (n < 5 || n > remaining || memcmp(p, "\0\0\0\1", 4)) return kVTVideoEncoderMalfunctionErr;
            remaining -= n;
            int type = p[4] & 31;
            if (type == 7 || type == 8) {
                sets[type - 7] = p + 4;
                lengths[type - 7] = n - 4;
            } else {
                uint32_t length = htonl(n - 4);
                [payload appendBytes:&length length:4];
                [payload appendBytes:p + 4 length:n - 4];
            }
            p += n;
        }
    }
    if (sets[0] && sets[1]) {
        CMVideoFormatDescriptionRef format = nullptr;
        OSStatus err = CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, lengths, 4, &format);
        if (err) return err;
        if (e->format) CFRelease(e->format);
        e->format = format;
    }
    size_t size = payload.length;
    if (remaining || !e->format || !size) return kVTVideoEncoderMalfunctionErr;
    CMBlockBufferRef block = nullptr;
    OSStatus err = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, 0, &block);
    if (err) return err;
    err = CMBlockBufferReplaceDataBytes(payload.bytes, block, 0, size);
    CMSampleTimingInfo timing = {duration, pts, pts};
    if (!err) err = CMSampleBufferCreateReady(NULL, block, e->format, 1, 1, &timing, 1, &size, out);
    CFRelease(block);
    if (!err && bs.eFrameType != videoFrameTypeIDR) {
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(*out, true);
        if (!attachments || !CFArrayGetCount(attachments)) return kVTAllocationFailedErr;
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
                             kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
    }
    return err;
}

OSStatus encode(CFTypeRef object, void *token, CVPixelBufferRef image, CMTime pts, CMTime duration,
                CFDictionaryRef properties)
{
    @autoreleasepool {
        Encoder *e = storage(object);
        int w = e->size.width, h = e->size.height;
        if (!e->session || !image || CVPixelBufferGetPixelFormatType(image) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            CVPixelBufferGetWidth(image) != (size_t)w || CVPixelBufferGetHeight(image) != (size_t)h ||
            CVPixelBufferGetPlaneCount(image) != 2) return kVTParameterErr;
        if (!e->codec) {
            OSStatus err = prepare(e);
            if (err) { stop(e); return err; }
        }
        if (properties && CFDictionaryGetValue(properties, kVTEncodeFrameOptionKey_ForceKeyFrame) == kCFBooleanTrue &&
            e->codec->ForceIntraFrame(true)) return kVTVideoEncoderMalfunctionErr;
        OSStatus err = CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        if (err) return err;
        SSourcePicture src = {};
        src.iColorFormat = videoFormatI420;
        src.iPicWidth = w;
        src.iPicHeight = h;
        src.iStride[0] = (int)CVPixelBufferGetBytesPerRowOfPlane(image, 0);
        src.iStride[1] = src.iStride[2] = w / 2;
        src.pData[0] = (uint8_t *)CVPixelBufferGetBaseAddressOfPlane(image, 0);
        src.pData[1] = e->uv;
        src.pData[2] = e->uv + w * h / 4;
        const auto *uv = (const uint8_t *)CVPixelBufferGetBaseAddressOfPlane(image, 1);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(image, 1);
        if (!src.pData[0] || !uv || stride < (size_t)w || src.iStride[0] < w ||
            CVPixelBufferGetHeightOfPlane(image, 1) < (size_t)h / 2) {
            CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
            return kVTParameterErr;
        }
        for (int y = 0; y < h / 2; ++y)
            for (int x = 0; x < w / 2; ++x) {
                src.pData[1][y * (w / 2) + x] = uv[y * stride + 2 * x];
                src.pData[2][y * (w / 2) + x] = uv[y * stride + 2 * x + 1];
            }
        src.uiTimeStamp = CMTimeConvertScale(pts, 1000, kCMTimeRoundingMethod_Default).value;
        SFrameBSInfo bs = {};
        int result = e->codec->EncodeFrame(&src, &bs);
        CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        CMSampleBufferRef buffer = nullptr;
        err = result ? kVTVideoEncoderMalfunctionErr : sample(e, bs, pts, duration, &buffer);
        OSStatus sent = VTEncoderSessionEmitEncodedFrame(e->session, token, err, 0, err ? nullptr : buffer);
        if (buffer) CFRelease(buffer);
        return sent;
    }
}

OSStatus complete(CFTypeRef, CMTime) { return noErr; } // No frames are held across calls.

OSStatus supported(CFTypeRef, CFDictionaryRef *out)
{
    NSDictionary *number = @{(id)kVTPropertyTypeKey:(id)kVTPropertyType_Number,
        (id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadWrite};
    NSDictionary *boolean = @{(id)kVTPropertyTypeKey:(id)kVTPropertyType_Boolean,
        (id)kVTPropertyReadWriteStatusKey:(id)kVTPropertyReadWriteStatus_ReadWrite};
    *out = (CFDictionaryRef)[@{(id)kVTCompressionPropertyKey_AverageBitRate:number,
        (id)kVTCompressionPropertyKey_ExpectedFrameRate:number,
        (id)kVTCompressionPropertyKey_AllowFrameReordering:boolean,
        (id)kVTCompressionPropertyKey_MaxKeyFrameInterval:number} copy];
    return noErr;
}

OSStatus get(CFTypeRef object, CFStringRef key, CFAllocatorRef, CFTypeRef *out)
{
    Encoder *e = storage(object);
    if (CFEqual(key, kVTCompressionPropertyKey_AllowFrameReordering)) *out = CFRetain(kCFBooleanFalse);
    else if (CFEqual(key, kVTCompressionPropertyKey_AverageBitRate)) *out = CFRetain(@(e->bitrate));
    else if (CFEqual(key, kVTCompressionPropertyKey_ExpectedFrameRate)) *out = CFRetain(@(e->fps));
    else if (CFEqual(key, kVTCompressionPropertyKey_MaxKeyFrameInterval)) *out = CFRetain(@(e->interval));
    else return kVTPropertyNotSupportedErr;
    return noErr;
}

OSStatus set(CFTypeRef object, CFStringRef key, CFTypeRef value)
{
    Encoder *e = storage(object);
    if (CFEqual(key, kVTCompressionPropertyKey_AllowFrameReordering))
        return value == kCFBooleanFalse ? noErr : kVTPropertyNotSupportedErr;
    if (!value || CFGetTypeID(value) != CFNumberGetTypeID()) return kVTPropertyNotSupportedErr;
    int n = [(NSNumber *)value intValue];
    if (n <= 0) return kVTParameterErr;
    if (CFEqual(key, kVTCompressionPropertyKey_AverageBitRate) && n <= 50000000) e->bitrate = n;
    else if (CFEqual(key, kVTCompressionPropertyKey_ExpectedFrameRate) && n <= 60) e->fps = n;
    else if (CFEqual(key, kVTCompressionPropertyKey_MaxKeyFrameInterval) && n <= 10000) e->interval = n;
    else return kVTPropertyNotSupportedErr;
    stop(e);
    return noErr;
}

// CMBaseObject and VTVideoEncoder v3 layout used by 23G90 VCPHEVC.
struct Base {
    size_t version, bytes;
    void *initialize;
    decltype(invalidate) *__ptrauth(ptrauth_key_asia, 1, 0x3af8) close;
    decltype(finalize) *__ptrauth(ptrauth_key_asia, 1, 0x5680) destroy;
    void *description;
    decltype(get) *__ptrauth(ptrauth_key_asia, 1, 0x9725) copy;
    decltype(set) *__ptrauth(ptrauth_key_asia, 1, 0x2724) property;
    void *equal, *hash;
};
struct ClassMethods {
    size_t version;
    decltype(start) *__ptrauth(ptrauth_key_asia, 1, 0x6411) begin;
    decltype(encode) *__ptrauth(ptrauth_key_asia, 1, 0x89f7) frame;
    decltype(complete) *__ptrauth(ptrauth_key_asia, 1, 0x434e) drain;
    decltype(supported) *__ptrauth(ptrauth_key_asia, 1, 0x78fe) props;
    void *optional[17];
};
struct Table {
    uintptr_t reserved;
    const Base *__ptrauth(ptrauth_key_asda, 1, 0xb911) base;
    const ClassMethods *__ptrauth(ptrauth_key_asda, 1, 0x076b) derived;
};
const Base base = {1, sizeof(Encoder), nullptr, invalidate, finalize, nullptr, get, set, nullptr, nullptr};
const ClassMethods methods = {3, start, encode, complete, supported, {}};
const Table table = {0, &base, &methods};

OSStatus create(CMVideoCodecType type, CFAllocatorRef allocator, CFTypeRef *out)
{
    if (type != kCMVideoCodecType_H264) return kVTCouldNotFindVideoEncoderErr;
    OSStatus err = CMDerivedObjectCreate(allocator, &table, VTVideoEncoderGetClassID(), out);
    if (!err) {
        Encoder *e = storage(*out);
        e->bitrate = 4000000;
        e->interval = 60;
        e->fps = 30;
    }
    return err;
}
}

extern "C" OSStatus annibale_register_avc(bool mirroring)
{
    @autoreleasepool {
        NSDictionary *info = @{@"CMClassImplementationID":@"org.hackios.avc.openh264",
            (id)kVTVideoEncoder_EncoderNameKey:@"OpenH264", (id)kVTVideoEncoder_Rating:@90,
            (id)kVTVideoEncoder_IsHardwareAccelerated:@NO, (id)kVTVideoEncoder_AllowSandboxedEncode:@YES};
        OSStatus status = VTRegisterVideoEncoderWithInfo(kCMVideoCodecType_H264, (CFDictionaryRef)info, create);
        if (!status && mirroring) {
            // The 23G90 ftvc passthrough selects the legacy H.264 encoder for AirPlay.
            // Select AVC only in this process, without changing the persistent domain.
            NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.coremedia"];
            [defaults registerDefaults:@{@"wirelessdisplay_encoder_codec_type":@"avc1"}];
            [defaults release];
        }
        return status;
    }
}
