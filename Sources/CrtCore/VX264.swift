import AVFoundation
import Metal

/// Optional x264 backend. The local bridge links to the version of x264
/// installed when wrapping the app. An unavailable bridge leaves AVFoundation
/// in charge of compression as well as muxing.
final class VX264 {
    typealias Handle = UnsafeMutableRawPointer
    private struct API {
        let open: @convention(c) (Int32, Int32, Int32, Double) -> Handle?
        let close: @convention(c) (Handle) -> Void
        let format: @convention(c) (Handle) -> Unmanaged<CMFormatDescription>
        let push: @convention(c) (Handle, Handle?, Int64, Int32, Int32, UnsafeMutablePointer<Unmanaged<CMSampleBuffer>?>) -> Int32
        init?() {
            guard let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("VX264.dylib"),
                  let module = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) else { return nil }
            guard let a = dlsym(module, "vx264_open"), let b = dlsym(module, "vx264_close"),
                  let c = dlsym(module, "vx264_format"), let d = dlsym(module, "vx264_push")
            else { dlclose(module); return nil }
            open = unsafeBitCast(a, to: ( @convention(c) (Int32, Int32, Int32, Double) -> Handle?).self)
            close = unsafeBitCast(b, to: (@convention(c) (Handle) -> Void).self)
            format = unsafeBitCast(c, to: (@convention(c) (Handle) -> Unmanaged<CMFormatDescription>).self)
            push = unsafeBitCast(d, to: (@convention(c) (Handle, Handle?, Int64, Int32, Int32, UnsafeMutablePointer<Unmanaged<CMSampleBuffer>?>) -> Int32).self)
        }
    }
    private static let bridge = API()
    static var available: Bool {
        ProcessInfo.processInfo.environment["VX_ENCODER"] != "apple" && bridge != nil
    }
    private let api: API
    private let handle: Handle
    let input: AVAssetWriterInput
    private let convert: MTLComputePipelineState
    private let surfaces: [MTLBuffer]
    let target: MTLTexture
    init?(device: MTLDevice, width: Int, height: Int, fps: Double, bitrate: Int) {
        guard ProcessInfo.processInfo.environment["VX_ENCODER"] != "apple",
              let api = Self.bridge,
              let target = makeRenderTarget(device: device, width: width, height: height),
              let fn = try? device.makeLibrary(source: Self.shader, options: nil).makeFunction(name: "nv12"),
              let convert = try? device.makeComputePipelineState(function: fn) else { return nil }
        let surfaces = (0..<2).compactMap { _ in
            device.makeBuffer(length: width * height * 3 / 2, options: .storageModeShared)
        }
        guard surfaces.count == 2,
              let handle = api.open(Int32(width), Int32(height), Int32(clamping: bitrate), fps) else { return nil }
        self.api = api
        self.handle = handle
        self.surfaces = surfaces
        self.target = target
        self.convert = convert
        input = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                   sourceFormatHint: api.format(handle).takeUnretainedValue())
        if ProcessInfo.processInfo.environment["CRT_PERF_LOG"] != nil { NSLog("VX H.264 encoder: x264") }
    }

    deinit { api.close(handle) }

    func pack(_ command: MTLCommandBuffer, slot: Int, raster: MTLTexture, bypass: ShaderBypass) throws -> MTLBuffer {
        var source = raster
        if raster.width > target.width || raster.height > target.height {
            try bypass.encode(into: command, inputTexture: raster, outputTexture: target, downscale: nil)
            source = target
        }
        guard let e = command.makeComputeCommandEncoder() else {
            throw Mp4Exporter.Error.encodeFailed("NV12 conversion")
        }
        e.setComputePipelineState(convert)
        e.setTexture(source, index: 0)
        var dims = SIMD2<UInt32>(UInt32(target.width), UInt32(target.height))
        e.setBytes(&dims, length: 8, index: 1)
        e.setBuffer(surfaces[slot], offset: 0, index: 0)
        e.dispatchThreads(MTLSize(width: target.width / 2, height: target.height / 2, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        e.endEncoding()
        return surfaces[slot]
    }

    func submit(_ buffer: MTLBuffer?, at time: CMTime, held: Bool, writer: AVAssetWriter) throws {
        repeat {
            var sample: Unmanaged<CMSampleBuffer>?
            let status = api.push(handle, buffer?.contents(), time.value, time.timescale, held ? 1 : 0, &sample)
            if status == 2 { return }
            if status < 0 { throw Mp4Exporter.Error.encodeFailed("x264 compression") }
            if let result = sample?.takeRetainedValue() {
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else {
                        throw Mp4Exporter.Error.encodeFailed(writer.error?.localizedDescription ?? "MP4 writer stopped")
                    }
                    Thread.sleep(forTimeInterval: 0.0002)
                }
                guard input.append(result) else {
                    throw Mp4Exporter.Error.encodeFailed(writer.error?.localizedDescription ?? "MP4 append")
                }
            }
        } while buffer == nil
    }

    // Video-range Rec.709 with a 2x2 chroma box, one thread per UV pair.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void nv12(texture2d<float> src [[texture(0)]], constant uint2 &size [[buffer(1)]],
                     device uchar *dst [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        uint w = size.x, h = size.y;
        constexpr sampler linear(coord::pixel, filter::linear, address::clamp_to_edge);
        float2 step = float2(src.get_width(), src.get_height()) / float2(size);
        uint2 pos = p*2;
        uint i = pos.y*w + pos.x;
        float3 avg = 0;
        constexpr float3 Y = float3(.2126f,.7152f,.0722f);
        for (uint y=0; y<2; ++y) for (uint x=0; x<2; ++x) {
            // At magnification a pixel footprint overlaps at most two
            // source pixels per axis. The bilinear weights are the exact
            // fractional box coverage after nearest-neighbor expansion.
            float2 center = (float2(pos+uint2(x,y))+.5f)*step;
            float2 nearest = floor(center)+.5f;
            float2 delta = center-nearest;
            float2 spill = max(abs(delta)-.5f*(1.f-step),0.f);
            float2 coord = nearest+sign(delta)*spill/step;
            float3 rgb = src.sample(linear,coord).rgb;
            dst[i+y*w+x] = uchar(16.5f+219*dot(rgb,Y));
            avg += 0.25f*rgb;
        }
        float luma = dot(avg,Y);
        uint uv = w*h + p.y*w + pos.x;
        dst[uv] = uchar(128.5f + (avg.b-luma)*(112.f/.9278f));
        dst[uv+1] = uchar(128.5f + (avg.r-luma)*(112.f/.7874f));
    }
    """
}
