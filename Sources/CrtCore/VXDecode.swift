import AVFoundation
import VideoToolbox
import Metal

/// Only closed IDRs can be handed to a different decoder. Retain submission
/// order across the hardware and software sessions. Frames with reordered
/// timestamps use the ordinary sequential reader instead.
final class VXDecode: @unchecked Sendable {
    struct Frame {
        let buffer: CVPixelBuffer
        let time: CMTime
    }
    private let sessions: [VTDecompressionSession]
    private let reader: AVAssetReader
    private let track: AVAssetReaderTrackOutput
    private let lock = NSCondition()
    private var ready: [Int: Frame] = [:]
    private var consumed = 0
    private var done = false
    private var failed = false
    private var cancelled = false
    private let capacity: Int

    init?(asset: AVAsset, video: AVAssetTrack) {
        guard video.preferredTransform == .identity, !video.requiresFrameReordering,
              let description = video.formatDescriptions.first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let format = description as! CMVideoFormatDescription
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC,
              size.width >= 1280, size.height >= 720, size.width <= 4096, size.height <= 4096,
              let atoms = CMFormatDescriptionGetExtension(format,
                  extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
              let hvcc = atoms["hvcC"] as? Data, hvcc.count > 22,
              hvcc[16] & 3 == 1, hvcc[17] & 7 == 0, hvcc[18] & 7 == 0, hvcc[21] & 3 == 3
        else { return nil }
        if CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool == true {
            return nil
        }
        if let matrix = CMFormatDescriptionGetExtension(format,
            extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String,
            matrix != kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String { return nil }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let track = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        track.alwaysCopiesSampleData = false
        guard reader.canAdd(track) else { return nil }
        reader.add(track)
        guard reader.startReading() else { return nil }
        let setup = NSLock()
        var slots = [VTDecompressionSession?](repeating: nil, count: 3)
        DispatchQueue.concurrentPerform(iterations: slots.count) { i in
            var decoder: VTDecompressionSession?
            let option = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: i == 0]
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                decoderSpecification: option as CFDictionary, imageBufferAttributes: attrs as CFDictionary,
                outputCallback: nil, decompressionSessionOut: &decoder) == noErr else { return }
            setup.lock()
            slots[i] = decoder
            setup.unlock()
        }
        let decoders = slots.compactMap { $0 }
        guard decoders.count == 3 else { reader.cancelReading(); return nil }
        self.reader = reader
        self.track = track
        sessions = decoders
        capacity = min(64, max(12, (768 << 20) / (Int(size.width) * Int(size.height) * 3 / 2)))
        DispatchQueue.global(qos: .userInitiated).async { [self] in produce() }
    }

    // HEVC length-prefixed NAL units, with parameter sets or SEI before the IDR.
    private func isIDR(_ sample: CMSampleBuffer) -> Bool {
        guard let data = CMSampleBufferGetDataBuffer(sample) else { return false }
        var offset = 0
        let size = CMBlockBufferGetDataLength(data)
        while offset + 6 <= size {
            var header: UInt64 = 0
            guard CMBlockBufferCopyDataBytes(data, atOffset: offset, dataLength: 5,
                destination: &header) == noErr else { return false }
            let length = Int(UInt32(bigEndian: UInt32(truncatingIfNeeded: header)))
            let type = (header >> 33) & 63
            guard length >= 2 && offset + 4 + length <= size else { return false }
            if type < 32 { return type == 19 || type == 20 }
            offset += length + 4
        }
        return false
    }

    private func produce() {
        let lanes = sessions.indices.map {
            DispatchQueue(label: "VX.decode.\($0)", qos: .userInitiated)
        }
        var group = 0, software = 0, slot = 0, n = 0
        var previous = CMTime.invalid
        while true {
            lock.lock()
            while !cancelled && !failed && n - consumed >= capacity { lock.wait() }
            let stop = cancelled || failed
            lock.unlock()
            if stop { break }
            guard let sample = track.copyNextSampleBuffer() else { break }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            // The reader can also issue empty format/timing markers.
            if CMSampleBufferGetNumSamples(sample) == 0 { continue }
            guard CMSampleBufferGetNumSamples(sample) == 1, time.isNumeric else { fail(); break }
            if previous.isValid && time <= previous { fail(); break }
            previous = time
            if isIDR(sample) {
                // Give hardware four groups out of seven. Split the others
                // across CPU lanes to leave capacity for x264.
                slot = 0
                if (group % 7) % 2 == 1 {
                    slot = 1 + software % 2
                    software += 1
                }
                group += 1
            }
            let index = n
            let session = sessions[slot]
            lanes[slot].async { [self] in
                let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample,
                    flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) {
                        [self] status, flags, image, _, _ in
                        lock.lock()
                        defer { lock.broadcast(); lock.unlock() }
                        guard status == noErr, !flags.contains(.frameDropped), let image else {
                            failed = true
                            return
                        }
                        ready[index] = Frame(buffer: image, time: time)
                    }
                if status != noErr { fail() }
            }
            n += 1
        }
        for lane in lanes { lane.sync {} }
        for decoder in sessions {
            VTDecompressionSessionFinishDelayedFrames(decoder)
            VTDecompressionSessionWaitForAsynchronousFrames(decoder)
            VTDecompressionSessionInvalidate(decoder)
        }
        lock.lock()
        if reader.status == .failed || consumed + ready.count != n { failed = true }
        done = true
        lock.broadcast()
        lock.unlock()
    }

    private func fail() {
        lock.lock()
        failed = true
        lock.broadcast()
        lock.unlock()
    }

    func stop() {
        lock.lock()
        cancelled = true
        lock.broadcast()
        lock.unlock()
    }

    func next() throws -> Frame? {
        lock.lock()
        defer { lock.unlock() }
        while ready[consumed] == nil && !failed && !done && !cancelled { lock.wait() }
        if failed { throw VideoSource.Error.decodeFailed("HEVC parallel decode failed") }
        guard let frame = ready.removeValue(forKey: consumed) else { return nil }
        consumed += 1
        lock.broadcast()
        return frame
    }
}

/// Sample the sensor grid directly from two NV12 surfaces without copying
/// or expanding the entire decoded movie into RGB.
final class VXFields {
    let decoder: VXDecode
    private let pipeline: MTLComputePipelineState
    private let queue: MTLCommandQueue
    private let cache: CVMetalTextureCache
    private let buffers: [MTLBuffer]
    private struct Exposure {
        let time: CMTime
        let read: (() throws -> VXMovieQueue.Picture)?
    }
    private var pending: [Exposure] = []
    private var inFlight = 0
    private var ended = false
    private let settings: DigitalSettings
    private let timing: DigitalTiming
    private let crop: SourceCrop?
    private var previous: VXDecode.Frame?
    private var index = 0

    init?(source: VideoSource, digital: DigitalExport, context: MetalContext, crop: SourceCrop?) {
        let timing = DigitalTiming(sourceFPS: Double(source.frameRate), settings: digital.settings)
        guard digital.history == nil, timing.sourceFPS <= 2 * timing.captureFPS + 0.00001,
              ProcessInfo.processInfo.environment["VX_DECODE"] != "serial",
              VXPrism.accepts(digital.settings) else { return nil }
        let stream = source.vxPrefetch.map { $0.take() } ??
            VXDecode(asset: source.asset, video: source.videoTrack)
        guard let decoder = stream else { return nil }
        var cache: CVMetalTextureCache?
        let device = context.device
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == 0, let cache,
              let queue = device.makeCommandQueue(),
              let fn = try? device.makeLibrary(source: Self.shader, options: nil).makeFunction(name: "prism"),
              let pipeline = try? device.makeComputePipelineState(function: fn),
              let first = device.makeBuffer(length: 720 * 480 * 4, options: .storageModeShared),
              let second = device.makeBuffer(length: 720 * 480 * 4, options: .storageModeShared)
        else { decoder.stop(); return nil }
        self.queue = queue
        self.pipeline = pipeline
        self.cache = cache
        buffers = [first, second]
        self.timing = timing
        self.decoder = decoder
        self.settings = digital.settings
        self.crop = crop
        if ProcessInfo.processInfo.environment["CRT_PERF_LOG"] != nil { NSLog("VX HEVC parallel decode") }
    }

    func next() throws -> VXMovieQueue.Picture? {
        // The prism for the next camera image can run during the current
        // exposure meter, DV encoding and OSD. Keep source time on holds.
        while !ended && inFlight < buffers.count {
            guard let frame = try decoder.next() else { ended = true; break }
            let item = try submit(frame)
            if item.read != nil { inFlight += 1 }
            pending.append(item)
        }
        guard !pending.isEmpty else { return nil }
        let item = pending.removeFirst()
        if let read = item.read {
            inFlight -= 1
            return try read()
        }
        return .init(time: item.time, width: 0, height: 0, pixels: [])
    }

    private func submit(_ frame: VXDecode.Frame) throws -> Exposure {
        defer { previous = frame; index += 1 }
        let capture = timing.capture(ofFrame: index)
        if index > 0 && capture == timing.capture(ofFrame: index - 1) {
            return Exposure(time: frame.time, read: nil)
        }
        let w = CVPixelBufferGetWidth(frame.buffer), h = CVPixelBufferGetHeight(frame.buffer)
        let rect = crop?.rect(width: w, height: h) ?? (x: 0, y: 0, width: w, height: h)
        guard let cb = queue.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else {
            throw VideoSource.Error.decodeFailed("Prism command buffer")
        }
        e.setComputePipelineState(pipeline)
        var retained = [CVMetalTexture]()
        for buffer in [frame.buffer, previous?.buffer ?? frame.buffer] {
            for plane in 0...1 {
                var image: CVMetalTexture?
                guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil,
                    plane == 0 ? .r8Unorm : .rg8Unorm, w >> plane, h >> plane, plane, &image) == 0,
                    let image, let texture = CVMetalTextureGetTexture(image) else {
                    e.endEncoding()
                    throw VideoSource.Error.decodeFailed("Prism plane texture")
                }
                e.setTexture(texture, index: retained.count)
                retained.append(image)
            }
        }
        var region = SIMD4<Int32>(Int32(rect.x), Int32(rect.y), Int32(rect.width), Int32(rect.height))
        var boost = (Float(settings["aliasing"]) * 2 - 1) * 1.5
        let raw = buffers[capture % buffers.count]
        e.setBuffer(raw, offset: 0, index: 0)
        e.setBytes(&region, length: 16, index: 1)
        e.setBytes(&boost, length: 4, index: 2)
        e.dispatchThreads(.init(width: 720, height: 480, depth: 1),
                          threadsPerThreadgroup: .init(width: 16, height: 8, depth: 1))
        e.endEncoding()
        cb.commit()
        return Exposure(time: frame.time) { [settings, timing] in
            withExtendedLifetime(retained) { cb.waitUntilCompleted() }
            guard cb.status == .completed else { throw VideoSource.Error.decodeFailed("Prism sampling") }
            let bytes = Array(UnsafeBufferPointer(start: raw.contents().assumingMemoryBound(to: UInt8.self),
                                                  count: 720 * 480 * 4))
            guard let pixels = VXPrism.render(bytes, settings: settings, index: capture, fps: timing.captureFPS)
            else { throw VideoSource.Error.decodeFailed("DV capture") }
            return .init(time: frame.time, width: rect.width, height: rect.height, pixels: pixels)
        }
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void prism(texture2d<float> y0 [[texture(0)]], texture2d<float> uv0 [[texture(1)]],
                      texture2d<float> y1 [[texture(2)]], texture2d<float> uv1 [[texture(3)]],
                      device uchar4 *out [[buffer(0)]], constant int4 &r [[buffer(1)]],
                      constant float &boost [[buffer(2)]], uint2 pos [[thread_position_in_grid]]) {
        constexpr sampler chroma(coord::pixel, filter::linear, address::clamp_to_edge);
        uchar4 pixel = 255;
        bool odd = pos.y & 1;
        for (int c=0; c<3; ++c) {
            // Exact rational pixel centers including the +/- 1/3 prism offset.
            int2 center = int2((int(pos.x)*6+5-2*c)*r.z/4320,(int(pos.y)*2+1)*r.w/960);
            float sum=0, v=0;
            float2 coeff = c==0 ? float2(2.1124f,0) :
                           c==1 ? float2(-0.21325f,-0.53291f) : float2(0,1.79274f);
            for (int dy=-1; dy<=1; ++dy) for (int dx=-1; dx<=1; ++dx) {
                uint2 xy = uint2(r.xy+clamp(center+int2(dx,dy),int2(0),r.zw-1));
                float l = (odd ? y1.read(xy).r : y0.read(xy).r)*255;
                float2 cp = float2(xy)*0.5f+float2(.5f,.25f);
                float2 uv = (odd ? uv1.sample(chroma,cp) : uv0.sample(chroma,cp)).rg*255-128;
                float b = round(clamp(1.16438f*(l-16)+dot(coeff,uv),0.f,255.f));
                sum += b;
                if (!dx && !dy) v=b;
            }
            pixel[c] = uchar(round(clamp(v + boost*(v-sum/9),0.f,255.f)));
        }
        out[pos.y*720+pos.x]=pixel;
    }
    """
}

/// Start parsing compressed packets while the CLI initializes Metal. The
/// decoder has bounded read-ahead and belongs only to this render request.
package final class VXPrefetch: @unchecked Sendable {
    private let finished = DispatchGroup()
    private var decoder: VXDecode?

    package init?(url: URL) {
        guard VX264.available, ProcessInfo.processInfo.environment["VX_DECODE"] != "serial",
              ["mov","mp4","m4v"].contains(url.pathExtension.lowercased()) else { return nil }
        finished.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { finished.leave() }
            let asset = AVURLAsset(url: url)
            if let video = asset.tracks(withMediaType: .video).first {
                decoder = VXDecode(asset: asset, video: video)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { VXPrism.warmUp() }
    }

    func take() -> VXDecode? {
        finished.wait()
        return decoder
    }

    package func stop() {
        finished.notify(queue: .global()) { [self] in decoder?.stop() }
    }
}
