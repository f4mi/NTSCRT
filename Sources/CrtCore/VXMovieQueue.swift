import AVFoundation
import Foundation

/// The sequential decoder and the camera advance together on a producer
/// thread. The writer can scale and encode a capture while the camera is
/// exposing the next one. Never queue full-resolution decoder surfaces.
final class VXMovieQueue: @unchecked Sendable {
    struct Picture {
        let time: CMTime
        let width, height: Int
        let pixels: [UInt8] // empty for a repeated exposure
    }

    private let condition = NSCondition()
    private var pictures: [Picture] = []
    private var stopped = false
    private var failure: Error?

    init(reader: VideoSource.SequentialReader?, fields: VXFields?, digital: DigitalExport, source: VideoSource,
         crop: SourceCrop?, spec: DownscaleSpec) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let renderer = DigitalVideoRenderer()
            let clip = DigitalClipFrames(source: source, crop: crop)
            let fps = Double(source.frameRate)
            let timing = DigitalTiming(sourceFPS: fps, settings: digital.settings)
            var n = 0
            defer { fields?.decoder.stop(); stop() }
            while true {
                condition.lock()
                while !stopped && pictures.count >= 4 { condition.wait() }
                let done = stopped
                condition.unlock()
                if done { return }
                do {
                    let picture: Picture? = try autoreleasepool {
                        if let fields { return try fields.next() }
                        guard let reader else { throw VideoSource.Error.readerSetup("Missing reader") }
                        guard let frame = reader.nextFrame() else {
                            if let error = reader.reader.error { throw error }
                            guard reader.reader.status == .completed else {
                                throw VideoSource.Error.decodeFailed("Incomplete VX source")
                            }
                            return nil
                        }
                        let held = digital.history == nil && n > 0 &&
                            timing.capture(ofFrame: n) == timing.capture(ofFrame: n - 1)
                        guard let result = frame.withPixels({ base, w, h, stride in
                            // Rotated frames have already been cropped by the reader.
                            let rect = frame.cropped == nil ? crop?.rect(width: w, height: h) : nil
                            let width = rect?.width ?? w, height = rect?.height ?? h
                            let offset = (rect?.y ?? 0) * stride + (rect?.x ?? 0) * 4
                            renderer.processSource(frame: n, source: base.advanced(by: offset),
                                width: width, height: height, sourceStride: stride,
                                destination: nil, rowBytes: stride,
                                captureSize: (spec.width, spec.pictureHeight), sourceFPS: fps,
                                settings: digital.settings, history: digital.history,
                                earlier: clip.visitor, sequentialExport: true)
                            return Picture(time: frame.presentationTime, width: width, height: height,
                                           pixels: held ? [] : renderer.shown)
                        }) else { throw VideoSource.Error.decodeFailed("Cannot access VX source") }
                        return result
                    }
                    guard let picture else { return }
                    condition.lock()
                    pictures.append(picture)
                    condition.signal()
                    condition.unlock()
                    n += 1
                } catch {
                    condition.lock()
                    failure = error
                    condition.unlock()
                    return
                }
            }
        }
    }

    func next() throws -> Picture? {
        condition.lock()
        defer { condition.unlock() }
        while !stopped && pictures.isEmpty { condition.wait() }
        if let failure { throw failure }
        guard !pictures.isEmpty else { return nil }
        condition.signal()
        return pictures.removeFirst()
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }
}
