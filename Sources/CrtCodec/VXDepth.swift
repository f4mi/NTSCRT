import CoreML
import Foundation

/// Single-image export deliberately avoids state across seeks, clips or parallel exports.
public enum VXDepth {
  public static let url: URL = {
    if let path = ProcessInfo.processInfo.environment["VX_DEPTH_MODEL"] {
      return URL(fileURLWithPath: path)
    }
    return Bundle.main.bundleURL.deletingLastPathComponent()
      .appendingPathComponent("Research/depthpro2-s_384x512_w1.mlmodelc")
  }()
  public static var installed: Bool {
    if #available(macOS 15, *) { return FileManager.default.fileExists(atPath: url.path) }
    return false
  }
  // Scrubbing and changing post-sensor controls repeatedly ask for the
  // same single-frame prediction. Check every pixel before reusing a map.
  private final class Key: NSObject {
    let pixels: [UInt8]
    let w, h: Int
    init(_ p: [UInt8], _ width: Int, _ height: Int) {
      pixels = p
      w = width
      h = height
    }
    override var hash: Int {
      var hash = Hasher()
      hash.combine(w)
      hash.combine(h)
      for i in stride(from: 0, to: pixels.count, by: 4099) { hash.combine(pixels[i]) }
      return hash.finalize()
    }
    override func isEqual(_ object: Any?) -> Bool {
      guard let other = object as? Key else { return false }
      return w == other.w && h == other.h && pixels == other.pixels
    }
  }
  private final class Prediction {
    let values: [Float]
    init(_ map: [Float]) { values = map }
  }
  private static let maps: NSCache<Key, Prediction> = {
    let cache = NSCache<Key, Prediction>()
    cache.totalCostLimit = 256 << 20
    cache.countLimit = 96
    return cache
  }()
  private static let lock = NSLock()
  private static let model: MLModel? = {
    guard installed else { return nil }
    let config = MLModelConfiguration()
    config.computeUnits = .cpuAndGPU
    do { return try MLModel(contentsOf: url, configuration: config) } catch {
      NSLog("VX depth model load failed: %@", error.localizedDescription)
      return nil
    }
  }()

  static func predict(_ pixels: [UInt8], _ w: Int, _ h: Int) -> [Float]? {
    #if arch(arm64)
      guard let model else { return nil }
      lock.lock()
      defer { lock.unlock() }
      let key = Key(pixels, w, h)
      if let cached = maps.object(forKey: key) { return cached.values }
      do {
        let input = try MLMultiArray(shape: [1, 3, 384, 512], dataType: .float16)
        let a = input.dataPointer.assumingMemoryBound(to: Float16.self)
        let lut = (0...255).map { Float16($0) / 255 }
        pixels.withUnsafeBufferPointer { buffer in
          let src = buffer.baseAddress!
          DispatchQueue.concurrentPerform(iterations: 384) { y in
            let base = src + 4 * (y * h / 384) * w
            let dst = a + y * 512
            for x in 0..<512 {
              let i = 4 * (x * w / 512)
              dst[x] = lut[Int(base[i + 2])]
              dst[x + 384 * 512] = lut[Int(base[i + 1])]
              dst[x + 768 * 512] = lut[Int(base[i])]
            }
          }
        }
        let data = try MLDictionaryFeatureProvider(dictionary: ["frame": input])
        let result = try model.prediction(from: data)
        guard let depth = result.featureValue(for: "inverse_depth")?.multiArrayValue,
          depth.shape.map({ $0.intValue }) == [1, 384, 512]
        else { return nil }
        let row = depth.strides[1].intValue
        let step = depth.strides[2].intValue
        var map = [Float](repeating: 0, count: w * h)
        let half = depth.dataPointer.assumingMemoryBound(to: Float16.self)
        let single = depth.dataPointer.assumingMemoryBound(to: Float.self)
        let isHalf = depth.dataType == .float16
        let cols = (0..<w).map { $0 * 512 / w * step }
        map.withUnsafeMutableBufferPointer { buffer in
          let dst = buffer.baseAddress!
          DispatchQueue.concurrentPerform(iterations: h) { y in
            let start = y * 384 / h * row
            for x in 0..<w {
              let j = start + cols[x]
              let d = isHalf ? Float(half[j]) : single[j]
              dst[y * w + x] = d.isFinite ? max(0, d) : 0
            }
          }
        }
        maps.setObject(Prediction(map), forKey: key, cost: pixels.count + map.count * 4)
        return map
      } catch { NSLog("VX prediction failed: %@", error.localizedDescription) }
    #endif
    return nil
  }
}

extension VXCamera {
  /// Scatter a bright pass at two scales. The ratio of blurred depth-weighted
  /// energy to energy estimates the source depth of the halo at each pixel.
  func bloom(_ pixels: [UInt8], _ w: Int, _ h: Int, gain: Float) -> [Float]? {
    let strength = Float(s["vx_bloom"])
    guard strength > 0 else { return nil }
    let depth = s["vx_depth"] >= 0.5 ? VXDepth.predict(pixels, w, h) : nil
    var light = [Float](repeating: 0, count: w * h)
    for i in light.indices {
      let v = max(pixels[4 * i], pixels[4 * i + 1], pixels[4 * i + 2])
      light[i] = max(0, min(2, DigitalVideoRenderer.srgbToLinear[Int(v)] * gain) - 0.68)
    }
    func blur(_ p: [Float], _ r: Int) -> [Float] {
      DigitalVideoRenderer.boxBlur(p, width: w, height: h, radius: r, mix: 1)
    }
    let r = max(1, w / 220)
    let core = blur(blur(light, r), r)
    let wide = blur(blur(light, r * 3), r * 3)
    let moment = depth.map { z in blur(blur(light.indices.map { light[$0] * z[$0] }, r * 3), r * 3)
    }
    for i in light.indices {
      var spill: Float = 1
      if let depth, let moment, wide[i] > 0.00001 {
        let source = moment[i] / wide[i]
        let separation = abs(source - depth[i]) / max(0.01, source + depth[i])
        spill = 1 / (1 + 12 * separation)
      }
      light[i] = strength * (core[i] * (0.3 + 0.3 * spill) + wide[i] * spill * 0.65)
    }
    return light
  }
}
