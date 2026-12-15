import Foundation

enum VXZoom {
  /// Relative picture scale from a tracked VX1000E shot at 25 fps. The
  /// smallest field of magnification in the recording is the 1× anchor.
  /// First and last holds allow the move to be placed anywhere on a clip.
  static let trace: [(Double, Double)] = [
    (0, 1.1565), (20, 1.1146), (40, 1.0608), (55, 1.0212), (60, 1.0055), (61, 1.0015),
    (62, 1), (63, 1.0057), (65, 1.0225), (75, 1.1633), (90, 1.4385), (105, 1.8335),
    (115, 2.2099), (120, 2.4487), (125, 2.7268), (127, 2.8546), (128, 2.9169),
    (129, 2.9614), (130, 2.9864), (131, 2.9914), (132, 2.9773), (137, 2.9069),
    (155, 2.6786), (180, 2.3703), (200, 2.1367), (220, 1.9566), (238, 1.8318),
  ]

  /// Monotone cubic Hermite interpolation in log focal length. A reversal
  /// brings the motor to rest and cannot overshoot the measured endpoint.
  static func measured(_ seconds: Double) -> Double {
    let f = max(0, seconds * 25)
    guard let i = trace.firstIndex(where: { $0.0 > f }) else { return trace.last!.1 }
    func rate(_ k: Int) -> Double {
      log(trace[k + 1].1 / trace[k].1) / (trace[k + 1].0 - trace[k].0)
    }
    func tangent(_ k: Int) -> Double {
      guard k > 0 && k + 1 < trace.count else { return 0 }
      let a = rate(k - 1)
      let b = rate(k)
      return a * b > 0 ? 2 * a * b / (a + b) : 0
    }
    let dt = trace[i].0 - trace[i - 1].0
    let t = (f - trace[i - 1].0) / dt
    let delta = rate(i - 1) * t * t * (3 - 2 * t)
    let slope = t * (1 - t) * ((1 - t) * tangent(i - 1) - t * tangent(i))
    return trace[i - 1].1 * exp((delta + slope) * dt)
  }

  private struct Tap {
    let a, b: Int
    let fraction: Float

    init(_ i: Int, _ input: Int, _ output: Int, _ zoom: Double, fields: Bool = false) {
      let pos =
        (Double(i) + 0.5 - Double(output) * 0.5) * Double(input) / Double(output) / zoom
        + Double(input - 1) * 0.5
      let step = fields && input > 1 ? 2 : 1
      let start = i % step
      let last = (input - 1 - start) / step
      let u = min(Double(last), max(0, (pos - Double(start)) / Double(step)))
      let left = Int(u)
      a = start + left * step
      b = start + min(last, left + 1) * step
      fraction = Float(u - Double(left))
    }
  }

  /// Keep the optical axis at the center of the source pixel grid even when
  /// the crop is less than one pixel wider than at the previous field.
  static func sample(
    _ input: UnsafeRawPointer, width: Int, height: Int, rowBytes: Int,
    to size: (width: Int, height: Int), xZoom: Double, yZoom: Double,
    separateFields: Bool = false
  ) -> [UInt8] {
    let w = size.width
    let h = size.height
    let horizontal = (0..<w).map { Tap($0, width, w, xZoom) }
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    pixels.withUnsafeMutableBytes { buffer in
      let dest = buffer.baseAddress!
      DispatchQueue.concurrentPerform(iterations: h) { y in
        let v = Tap(y, height, h, yZoom, fields: separateFields)
        let a = input + v.a * rowBytes
        let b = input + v.b * rowBytes
        @inline(__always) func column(_ x: Int) -> SIMD4<Float> {
          let top = SIMD4<Float>(a.loadUnaligned(fromByteOffset: 4 * x, as: SIMD4<UInt8>.self))
          let bottom = SIMD4<Float>(b.loadUnaligned(fromByteOffset: 4 * x, as: SIMD4<UInt8>.self))
          return top + (bottom - top) * v.fraction
        }
        for x in 0..<w {
          let u = horizontal[x]
          let left = column(u.a)
          let value = left + (column(u.b) - left) * u.fraction
          dest.storeBytes(
            of: SIMD4<UInt8>(truncatingIfNeeded: SIMD4<Int32>(value.rounded(.toNearestOrAwayFromZero))),
            toByteOffset: (y * w + x) * 4,
            as: SIMD4<UInt8>.self)
        }
      }
    }
    return pixels
  }

  /// Electronic magnification is downstream of the CCD. It magnifies
  /// noise and dead sites along with the recorded detail.
  static func digital(
    _ pixels: [UInt8], width: Int, height: Int, factor: Double,
    separateFields: Bool
  ) -> [UInt8] {
    guard factor > 1 else { return pixels }
    return pixels.withUnsafeBytes {
      sample(
        $0.baseAddress!, width: width, height: height, rowBytes: width * 4,
        to: (width, height), xZoom: factor, yZoom: factor, separateFields: separateFields)
    }
  }
}
