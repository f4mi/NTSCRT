// Optional local bridge to the installed x264 library. The MP4 muxer and
// AAC track stay in AVFoundation. x264 returns length-prefixed access units.
#import <AVFoundation/AVFoundation.h>
#include <x264.h>

typedef struct {
    x264_t *encoder;
    CMVideoFormatDescriptionRef format;
    int w, h;
    uint8_t *constant;
    CMTime previous, interval;
} VX264;

void vx264_close(VX264 *s) {
    if (!s) return;
    if (s->encoder) x264_encoder_close(s->encoder);
    if (s->format) CFRelease(s->format);
    free(s->constant);
    free(s);
}

VX264 *vx264_open(int w, int h, int bitrate, double fps) {
    if (w < 64 || h < 64 || w % 2 || h % 2 || fps < 1 || fps > 240) return NULL;
    x264_param_t p;
    if (x264_param_default_preset(&p, "ultrafast", NULL)) return NULL;
    // Avoid a second lookahead queue and leave CPU time for decode.
    p.i_threads = MIN(18, (int)NSProcessInfo.processInfo.activeProcessorCount);
    p.i_sync_lookahead = 0;
    // A target bitrate is a budget. Limit waste on flat scenes, with
    // progressively finer quantization at higher quality settings.
    double bpp = (double)bitrate / ((double)w * h * fps);
    p.rc.i_qp_min = bpp < .18 ? 18 : bpp < .35 ? 15 : bpp < .7 ? 10 : 6;
    p.i_width = w;
    p.i_height = h;
    p.i_csp = X264_CSP_NV12;
    p.i_fps_num = (int)round(fps * 1001);
    p.i_fps_den = 1001;
    p.b_vfr_input = 0;
    p.i_timebase_num = p.i_fps_den;
    p.i_timebase_den = p.i_fps_num;
    p.b_annexb = 0;
    p.b_repeat_headers = 0;
    p.i_keyint_max = MAX(1, (int)round(fps * 2));
    p.rc.i_rc_method = X264_RC_ABR;
    p.rc.i_bitrate = MAX(1, bitrate / 1000);
    p.analyse.b_mb_info = 1;
    p.i_log_level = X264_LOG_ERROR;
    p.vui.i_colorprim = 1;
    p.vui.i_transfer = 1;
    p.vui.i_colmatrix = 1;
    VX264 *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->w = w;
    s->h = h;
    s->interval = CMTimeMake(p.i_fps_den, p.i_fps_num);
    s->previous = kCMTimeInvalid;
    int blocks = ((w+15)/16) * ((h+15)/16);
    s->constant = malloc(blocks);
    if (!s->constant) goto fail;
    memset(s->constant, X264_MBINFO_CONSTANT, blocks);
    s->encoder = x264_encoder_open(&p);
    if (!s->encoder) goto fail;
    x264_nal_t *nals;
    int count;
    if (x264_encoder_headers(s->encoder, &nals, &count) < 0) goto fail;
    const uint8_t *sets[2] = {0};
    size_t sizes[2];
    for (int i=0; i<count; ++i) {
        int j = nals[i].i_type == NAL_SPS ? 0 : nals[i].i_type == NAL_PPS ? 1 : -1;
        if (j < 0 || nals[i].i_payload <= 4) continue;
        sets[j] = nals[i].p_payload + 4;
        sizes[j] = nals[i].i_payload - 4;
    }
    if (!sets[0] || !sets[1] || CMVideoFormatDescriptionCreateFromH264ParameterSets(
        NULL, 2, sets, sizes, 4, &s->format)) goto fail;
    return s;
fail:
    vx264_close(s);
    return NULL;
}

CMVideoFormatDescriptionRef vx264_format(VX264 *s) { return s->format; }

// The output sample is owned by the caller. No B-frames, so DTS == PTS.
// 0 means buffering, 1 a sample and 2 the end of a flush.
int vx264_push(VX264 *s, uint8_t *base, int64_t pts, int32_t scale, int held, CMSampleBufferRef *sample) {
    if (!base && !x264_encoder_delayed_frames(s->encoder)) return 2;
    x264_picture_t pic, out;
    x264_picture_init(&pic);
    // Carry the exact source timestamp through
    // its delayed output without rounding to microseconds.
    pic.i_pts = pts;
    pic.opaque = (void *)(intptr_t)scale;
    pic.img.i_csp = X264_CSP_NV12;
    pic.img.i_plane = 2;
    pic.img.i_stride[0] = pic.img.i_stride[1] = s->w;
    pic.img.plane[0] = base;
    pic.img.plane[1] = base ? base + s->w*s->h : NULL;
    if (held) pic.prop.mb_info = s->constant;
    x264_nal_t *nal;
    int count;
    int bytes = x264_encoder_encode(s->encoder, &nal, &count, base ? &pic : NULL, &out);
    if (bytes <= 0) return bytes;
    CMBlockBufferRef block;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, bytes, NULL, NULL, 0, bytes, 0, &block)) return -1;
    OSStatus status = CMBlockBufferReplaceDataBytes(nal[0].p_payload, block, 0, bytes);
    CMTime time = CMTimeMake(out.i_pts, (int32_t)(intptr_t)out.opaque);
    if (CMTIME_IS_VALID(s->previous)) s->interval = CMTimeSubtract(time, s->previous);
    s->previous = time;
    CMSampleTimingInfo timing = {s->interval, time, time};
    size_t size = bytes;
    if (!status) status = CMSampleBufferCreateReady(NULL, block, s->format,
        1, 1, &timing, 1, &size, sample);
    CFRelease(block);
    if (status) return -1;
    if (!out.b_keyframe) {
        CFArrayRef entries = CMSampleBufferGetSampleAttachmentsArray(*sample, true);
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(entries, 0),
                             kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
    }
    return 1;
}
