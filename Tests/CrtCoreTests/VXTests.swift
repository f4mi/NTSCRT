import CoreText
import XCTest

@testable import CrtCodec

final class VXTests: XCTestCase {
  func body(_ model: Int, _ overrides: [String: Double] = [:], _ t: Double = 0) -> VXCamera {
    VXCamera(
      DigitalSettings(values: DigitalFormat.vx(model).values.merging(overrides) { _, b in b }),
      time: t)
  }

  func testRockerAndStops() {
    let s = ["vx_zoom": 1.0, "vx_servo": 1, "vx_start": 1]
    XCTAssertEqual(body(1, s, 1).zoom, 1)
    XCTAssertLessThan(body(1, s, 1.05).zoom - 1, body(1, s, 1.1).zoom - body(1, s, 1.05).zoom)
    XCTAssertEqual(body(1, s, 40).zoom, 10, accuracy: 0.001)
    XCTAssertEqual(body(2, s, 40).zoom, 12, accuracy: 0.001)
    XCTAssertEqual(body(2, ["vx_zoom": 1, "vx_digital": 2]).zoom, 48, accuracy: 0.001)
    XCTAssertEqual(body(1, ["vx_zoom": 1, "vx_digital": 2]).zoom, 20, accuracy: 0.001)
    XCTAssertEqual(body(1, ["vx_nd": 1]).transmission, 0.1, accuracy: 0.001)
    XCTAssertEqual(body(2, ["vx_nd": 2]).transmission, 1 / 32.0, accuracy: 0.001)
    XCTAssertEqual(body(2, ["vx_limit": 2]).dB(0), 6)
    XCTAssertEqual(body(1, ["vx_gain": 1]).dB(0), -3)
  }

  func testTemporalNoise() {
    func grain(_ model: Int, _ v: UInt8, _ amount: Double = 0.5) -> Double {
      let cam = body(model, ["vx_bloom": 0, "sensor_noise": amount])
      let raw = [UInt8](repeating: v, count: 256 * 128 * 4)
      func frame(_ k: Int) -> [UInt8] { cam.sensor(raw, w: 256, h: 128, frame: k).pixels }
      let a = frame(1)
      let b = frame(2)
      XCTAssertEqual(a, frame(1))
      var variance = 0.0
      for i in stride(from: 1, to: a.count, by: 4) {
        variance += pow(Double(a[i]) - Double(b[i]), 2)
      }
      return sqrt(variance / (2 * 256 * 128))
    }
    let day = grain(1, 128)
    let dark = grain(1, 22)
    let newer = grain(2, 22)
    print("VX temporal green RMS at 128 and 22:", day, dark, "VX2000 at 22:", newer)
    XCTAssertGreaterThan(dark, day)
    XCTAssertGreaterThan(dark, newer)
    XCTAssertEqual(grain(1, 22, 0), 0)
  }

  func testFields() {
    let white = [UInt8](repeating: 255, count: 32)
    let black = [UInt8](repeating: 0, count: 32)
    func fields(_ mode: FieldMode, _ p: [UInt8], _ b: [UInt8]?) -> [UInt8] {
      DigitalVideoRenderer.fields(p, before: b, size: (2, 4), mode: mode)
    }
    let comb = fields(.woven, white, black)
    XCTAssertEqual(comb[8], 0)
    XCTAssertEqual(comb[0], 255)
    for mode in [FieldMode.bob, .adaptive, .recordedBob, .recordedAdaptive] {
      let recorded = mode == .recordedBob || mode == .recordedAdaptive
      XCTAssertEqual(fields(mode, recorded ? comb : white, recorded ? nil : black)[8], 255)
    }
    XCTAssertEqual(fields(.adaptive, comb, comb), comb)
  }

  func testOSD() {
    XCTAssertEqual(CTFontCopyPostScriptName(VXCamera.font) as String, "SonyCamOriginal")
    let clean = [UInt8](repeating: 128, count: 720 * 480 * 4)
    var a = clean
    var b = clean
    body(1, ["vx_osd": 1]).display(&a, 720, 480, time: 26, db: 9)
    body(2, ["vx_osd": 1]).display(&b, 720, 480, time: 26, db: 9)
    XCTAssertTrue(a != b && a != clean && b != clean)
  }

  func testResearchModel() throws {
    guard ProcessInfo.processInfo.environment["VX_DEPTH_MODEL"] != nil else {
      throw XCTSkip("Opt-in model test")
    }
    let w = 512
    let h = 384
    var img = [UInt8](repeating: 70, count: 4 * w * h)
    for y in 110..<300 {
      for x in 205..<315 {
        for c in 0..<3 { img[(y * w + x) * 4 + c] = 255 }
      }
    }
    let depth = try XCTUnwrap(VXDepth.predict(img, w, h))
    XCTAssertGreaterThan(depth.max()!, depth.min()!)
    let start = Date()
    let optical = try XCTUnwrap(body(2).bloom(img, w, h, gain: 1))
    let guided = try XCTUnwrap(body(2, ["vx_depth": 1]).bloom(img, w, h, gain: 1))
    print(
      "Depth range", depth.min()!, depth.max()!, "two bloom passes seconds",
      -start.timeIntervalSinceNow)
    XCTAssertTrue(zip(optical, guided).contains { abs($0 - $1) > 0.000001 })
  }
}

extension VXTests {
  func testDefectsStayOnSensor() {
    let cam = body(1, ["vx_gain": 8, "vx_bloom": 0])
    let raw = [UInt8](repeating: 0, count: 720 * 480 * 4)
    func defects(_ k: Int) -> Set<Int> {
      let data = cam.sensor(raw, w: 720, h: 480, frame: k).pixels
      return Set(data.indices.filter { $0 % 4 != 3 && data[$0] > 72 })
    }
    let a = defects(0)
    let b = defects(1)
    XCTAssertFalse(a.isEmpty)
    XCTAssertGreaterThan(a.intersection(b).count, a.count / 2)
  }

  func testExposureAndFilters() {
    XCTAssertEqual(body(2, ["vx_nd": 1]).transmission, 0.25, accuracy: 0.0001)
    XCTAssertEqual(body(2, ["vx_zoom": 1]).aperture, 2.4, accuracy: 0.001)
    XCTAssertEqual(body(1, ["vx_zoom": 1]).aperture, 2.1, accuracy: 0.001)
    XCTAssertEqual(body(1, ["vx_shutter": 1]).transmission, 15, accuracy: 0.001)
    XCTAssertEqual(body(2, ["vx_shutter": 11]).transmission, 0.006, accuracy: 0.0001)
    XCTAssertEqual(body(1, ["vx_ae": 1]).transmission, 2, accuracy: 0.0001)
  }

  func testTimedModesSeek() {
    let helper = DigitalVideoTests()
    for values in [
      ["vx_shutter": 1.0], ["vx_memory": 4], ["vx_transition": 2, "vx_fade": 0.45],
      ["vx_servo": 1, "vx_zoom": 0.5, "vx_osd": 1],
    ] {
      let settings = body(2, values).s
      let r = DigitalVideoRenderer()
      for i in 0..<12 { _ = helper.render(r, i, settings, fps: 60000 / 1001) }
      let expected = helper.render(r, 12, settings, fps: 60000 / 1001)
      let actual = helper.render(DigitalVideoRenderer(), 13, settings, fps: 60000 / 1001)
      XCTAssertTrue(expected == actual, "Seek at repeated frame: \(values)")
    }
  }
}

extension VXTests {
  func testOneChangedPhotositeDoesNotReseedRow() {
    let w = 128
    let h = 16
    let cam = body(2, ["vx_gain": 7, "vx_bloom": 0])
    var input = [UInt8](repeating: 1, count: w * h * 4)
    let dark = cam.sensor(input, w: w, h: h, frame: 12).pixels
    input[0] = 150
    let bright = cam.sensor(input, w: w, h: h, frame: 12).pixels
    XCTAssertNotEqual(dark.first, bright.first)
    XCTAssertTrue(dark.dropFirst(4).elementsEqual(bright.dropFirst(4)))
  }

  func testProfileNoiseAfterCodec() {
    // Check the decoded signal, including quantization and color subsampling.
    // These are regression ranges for a synthetic patch, not camera ground truth.
    for (id, gain, input) in [(1, 8, 7), (2, 4, 4), (2, 7, 2)] {
      var s = body(id, ["vx_gain": Double(gain)]).s
      if gain == 4 { s.values["sharpening"] = 0 }
      let w = 720
      let h = 480
      let renderer = DigitalVideoRenderer()
      var last: [Double] = []
      for frame in 0..<3 {
        var p = [UInt8](repeating: UInt8(input), count: w * h * 4)
        for offset in stride(from: 3, to: p.count, by: 4) { p[offset] = 255 }
        p.withUnsafeMutableBytes {
          renderer.process(
            frame: frame, pixels: $0.baseAddress!, width: w, height: h, rowBytes: w * 4,
            captureSize: (w, h), sourceFPS: 30, settings: s)
        }
        var y = [Double]()
        for i in stride(from: 0, to: p.count, by: 4) {
          y.append(0.114 * Double(p[i]) + 0.587 * Double(p[i + 1]) + 0.299 * Double(p[i + 2]))
        }
        if !last.isEmpty {
          let sigma = sqrt(
            zip(y, last).reduce(0.0) { $0 + pow($1.0 - $1.1, 2) } / (2 * Double(y.count)))
          let expected = id == 1 ? 2.91 : (gain == 4 ? 0.87 : 2.98)
          XCTAssertEqual(sigma, expected, accuracy: 0.12)
          print("VX decoded temporal RMS", id, gain, input, sigma)
        }
        last = y
      }
    }
  }
}

extension VXTests {
  func testHighGainDetailCoring() {
    let w = 128
    let h = 96
    let geometry = CodecGeometry(width: w, height: h, chroma: .quarterWide, block: 8)
    var p = [UInt8](repeating: 32, count: w * h * 4)
    for y in 0..<h {
      for x in 0..<w {
        let v: UInt8 = x == 64 ? 220 : ((x + y) % 2 == 0 ? 30 : 34)
        for c in 0..<3 { p[4 * (w * y + x) + c] = v }
      }
    }
    func value(_ model: Int, _ gain: Float, _ x: Int) -> Float {
      let settings = body(
        model,
        [
          "sensor_noise": 0, "noise_reduction": 0, "ccd_response": 0,
          "white_balance": 0, "tint": 0, "smear": 0,
        ]
      ).s
      return DigitalVideoRenderer.capture(
        p, geometry: geometry, settings: settings, index: 0, vxGain: gain
      ).y.data[24 * w + x]
    }
    XCTAssertLessThan(value(2, 18, 21), value(2, 15, 21))
    XCTAssertEqual(value(2, 18, 64), value(2, 15, 64))
    XCTAssertEqual(value(1, 18, 21), value(1, 15, 21))
  }
}

extension VXTests {
  func testSlowShutterReadoutCadence() {
    let camera = body(1, ["vx_shutter": 1])
    XCTAssertEqual(camera.integration(0, fps: 30), 0...0)
    XCTAssertEqual(camera.integration(7, fps: 30), 0...0)
    XCTAssertEqual(camera.integration(8, fps: 30), 1...8)
    XCTAssertEqual(camera.integration(14, fps: 30), 1...8)
    XCTAssertEqual(camera.integration(15, fps: 30), 9...15)
    XCTAssertEqual(camera.integration(30, fps: 60000 / 1001), 16...30)
    // Check the actual decoded grain on a held 1/4-second exposure.
    let renderer = DigitalVideoRenderer()
    let w = 128
    let h = 96
    var shots = [[UInt8]]()
    for i in 0...15 {
      var p = [UInt8](repeating: 2, count: w * h * 4)
      for j in stride(from: 3, to: p.count, by: 4) { p[j] = 255 }
      p.withUnsafeMutableBytes {
        renderer.process(
          frame: i, pixels: $0.baseAddress!, width: w, height: h, rowBytes: w * 4,
          captureSize: (w, h), sourceFPS: 30, settings: camera.s)
      }
      shots.append(p)
    }
    for i in 1...15 {
      XCTAssertEqual(shots[i] != shots[i - 1], i == 8 || i == 15, "readout at frame \(i)")
    }
  }

  func testHighlightNoiseDoesNotTriggerFalseRecovery() {
    let w = 128
    let h = 96
    let camera = body(1, ["vx_gain": 2, "smear": 0, "vx_bloom": 0])
    let g = CodecGeometry(width: w, height: h, chroma: .quarterWide, block: 8)
    let raw = [UInt8](repeating: 242, count: w * h * 4)
    var s = camera.s
    s.values["sensor_noise"] = 0
    func readout(_ n: Int) -> [Float] {
      let signal = camera.sensor(raw, w: w, h: h, frame: n)
      let result = DigitalVideoRenderer.capture(
        signal.pixels, geometry: g, settings: s, index: n,
        vxGain: signal.db, scene: raw, boost: signal.boost
      )
      return withExtendedLifetime(result) {
        Array(UnsafeBufferPointer(start: result.y.data, count: w * h))
      }
    }
    let a = readout(0)
    let b = readout(1)
    let mean = a.reduce(0, +) / Float(a.count)
    let rms = sqrt(
      zip(a, b).reduce(Float.zero) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Float(2 * a.count))
    XCTAssertGreaterThan(mean, 210)
    XCTAssertGreaterThan(rms, 0.1)
    XCTAssertLessThan(rms, 2.5)
  }
}

extension VXTests {
  func testMeasuredZoomReversals() {
    let settings = ["vx_servo": 4.0, "vx_start": 2, "vx_digital": 2]
    XCTAssertEqual(body(1, settings, 0).zoom, 1.1565, accuracy: 1e-6)
    XCTAssertEqual(body(1, settings, 2 + 62.0 / 25).zoom, 1, accuracy: 1e-6)
    XCTAssertEqual(body(1, settings, 2 + 131.0 / 25).zoom, 2.9914, accuracy: 1e-6)
    XCTAssertEqual(body(2, settings, 30).zoom, 1.8318, accuracy: 1e-6)
    for (a, b) in zip(VXZoom.trace, VXZoom.trace.dropFirst()) {
      var previous = a.1
      for step in 1...20 {
        let z = VXZoom.measured((a.0 + (b.0 - a.0) * Double(step) / 20) / 25)
        XCTAssertGreaterThanOrEqual((z - previous) * (b.1 - a.1), -1e-9)
        previous = z
      }
      XCTAssertEqual(previous, b.1, accuracy: 1e-6)
    }
  }

  func testZoomBeforeAndAfterSensor() {
    for model in 1...2 {
      let full = body(model, ["vx_zoom": 1, "vx_digital": 2])
      XCTAssertEqual(full.opticalZoom, model == 1 ? 10 : 12)
      XCTAssertEqual(full.digitalZoom, model == 1 ? 2 : 4, accuracy: 1e-6)
      let boundary = body(model, ["vx_zoom": full.opticalBoundary, "vx_digital": 2])
      XCTAssertEqual(boundary.digitalZoom, 1, accuracy: 1e-6)
      XCTAssertEqual(boundary.opticalZoom, full.opticalZoom, accuracy: 1e-6)
    }
    var site = [UInt8](repeating: 0, count: 5 * 5 * 4)
    site[48] = 240
    let image = VXZoom.digital(site, width: 5, height: 5, factor: 2, separateFields: false)
    XCTAssertEqual(image[48], 240)
    XCTAssertEqual(image[44], 120)
    XCTAssertEqual(image[52], 120)
  }

  func testZoomStridedFields() {
    var raw = [UInt8](repeating: 255, count: 6 * 24)
    for y in 0..<6 {
      for x in 0..<5 {
        raw[y * 24 + x * 4] = UInt8(x * 50)
        raw[y * 24 + x * 4 + 1] = y % 2 == 0 ? 0 : 200
      }
    }
    let image = raw.withUnsafeBytes {
      VXZoom.sample(
        $0.baseAddress!, width: 5, height: 6, rowBytes: 24, to: (7, 9),
        xZoom: 1.073, yZoom: 1.85, separateFields: true)
    }
    for y in 0..<9 {
      for x in 0..<7 {
        let i = (y * 7 + x) * 4
        XCTAssertEqual(image[i + 1], y % 2 == 0 ? 0 : 200)
        XCTAssertEqual(Int(image[i]) + Int(image[(y * 7 + 6 - x) * 4]), 200)
      }
    }
    XCTAssertEqual(
      VXZoom.digital([1, 2, 3, 4], width: 1, height: 1, factor: 4, separateFields: true),
      [1, 2, 3, 4])
  }
}

extension VXTests {
  func testMetalReadoutMatchesReference() throws {
    guard let metal = VXMetal.shared else { throw XCTSkip("Requires VX Metal support") }
    let w = 321
    let h = 137
    var raw = [UInt8](repeating: 255, count: w * h * 4)
    for i in 0..<w * h {
      for c in 0..<3 { raw[i * 4 + c] = UInt8((i * (c + 1) / 11) % 256) }
    }
    for id in 1...2 {
      for mode in [0, 1, 4, 7] {
        let cam = body(
          id,
          [
            "vx_effect": Double(mode), "vx_gain": mode == 4 ? 8 : 2,
            "vx_bloom": mode == 1 ? 0 : 0.54, "vx_wb": 1,
          ])
        let expected = cam.sensor(raw, w: w, h: h, frame: 19, metal: nil).pixels
        let actual = cam.sensor(raw, w: w, h: h, frame: 19, metal: metal).pixels
        let delta = zip(expected, actual).map { abs(Int($0) - Int($1)) }
        XCTAssertLessThan(Double(delta.reduce(0, +)) / Double(w * h * 3), 0.001)
        XCTAssertLessThanOrEqual(delta.max()!, 1)
      }
    }
  }

  func testVXSequentialFieldsDoNotDecodeTwice() {
    let renderer = DigitalVideoRenderer()
    let settings = body(1).s
    var requests = [Int]()
    let earlier: DigitalFrameVisitor = { frame, _ in
      requests.append(frame)
      return false
    }
    func run(_ n: Int, _ s: DigitalSettings) {
      var frame = [UInt8](repeating: UInt8(n), count: 96 * 64 * 4)
      frame.withUnsafeMutableBytes {
        renderer.process(
          frame: n, pixels: $0.baseAddress!, width: 96, height: 64, rowBytes: 96 * 4,
          captureSize: (96, 64), sourceFPS: 60000 / 1001, settings: s, earlier: earlier)
      }
    }
    for i in 0..<8 { run(i, settings) }
    XCTAssertEqual(requests, [])
    run(8, body(1, ["vx_zoom": 0.5]).s)
    XCTAssertTrue(requests.contains(7))
  }
}

extension VXTests {
  func testSeparatePlaybackDestinationAndCachedFrames() {
    let a = DigitalVideoRenderer()
    let b = DigitalVideoRenderer()
    let settings = body(2, ["vx_zoom": 0.2]).s
    let sourceStride = 384
    let outputStride = 512
    let noRead: DigitalFrameVisitor = { _, _ in
      XCTFail("Unexpected decode")
      return false
    }
    for n in 0..<6 {
      let pixels = (0..<(sourceStride * 64)).map { UInt8(truncatingIfNeeded: $0 + n * 31) }
      var ref = pixels
      ref.withUnsafeMutableBytes {
        a.process(
          frame: n, pixels: $0.baseAddress!, width: 88, height: 64, rowBytes: sourceStride,
          captureSize: (80, 60), sourceFPS: 30, settings: settings, earlier: noRead)
      }
      var shown = [UInt8](repeating: 123, count: outputStride * 64)
      pixels.withUnsafeBytes { src in
        shown.withUnsafeMutableBytes { dst in
          b.processSource(
            frame: n, source: src.baseAddress!, width: 88, height: 64, sourceStride: sourceStride,
            destination: n == 2 ? nil : dst.baseAddress!, rowBytes: outputStride,
            captureSize: (80, 60),
            sourceFPS: 30, settings: settings, history: nil, earlier: noRead)
        }
      }
      if n == 2 {
        XCTAssertTrue(shown.allSatisfy { $0 == 123 })
        continue
      }
      for row in 0..<64 {
        let i = row * sourceStride
        let j = row * outputStride
        XCTAssertEqual(Array(ref[i..<(i + 352)]), Array(shown[j..<(j + 352)]))
        XCTAssertEqual(shown[j + 352], 123)
      }
    }
  }
}

extension VXTests {
  func testMetalDVMatchesFullReference() throws {
    guard let metal = VXMetal.shared else { throw XCTSkip("Requires VX Metal support") }
    let w = 720
    let h = 480
    let geometry = CodecGeometry(width: w, height: h, chroma: .quarterWide)
    var raw = [UInt8](repeating: 255, count: w * h * 4)
    for y in 0..<h {
      for x in 0..<w {
        let i = 4 * (y * w + x)
        for c in 0..<3 {
          raw[i + c] = UInt8(truncatingIfNeeded: x / 3 + y * (c + 1) / 8 + (x / 37 % 2) * 31)
        }
      }
    }
    for id in 1...2 {
      for gain in [2.0, 8.0] {
        let camera = body(id, ["vx_gain": gain, "vx_effect": gain == 8 ? 2 : 0])
        let s = camera.s
        XCTAssertTrue(VXMetal.supportsDV(s))
        let output = camera.sensor(raw, w: w, h: h, frame: 5, metal: metal, encodeDV: true)
        XCTAssertTrue(output.coded)
        let sensor = camera.sensor(raw, w: w, h: h, frame: 5, metal: metal)
        var electronics = s
        electronics.values["sensor_noise"] = 0
        let picture = DigitalVideoRenderer.capture(
          sensor.pixels, geometry: geometry, settings: electronics, index: 5,
          vxGain: sensor.db, scene: raw, boost: sensor.boost)
        let frame = DigitalCodec.FrameSettings(
          quality: s["quality"], fixedBitrate: s["fixed_bitrate"], dataLoss: 0)
        let result = DigitalCodec.step(
          CodecState(geometry: geometry), source: picture, kind: .intraOnly, index: 5,
          settings: frame)
        let expected = DigitalVideoRenderer.present(
          result.picture, geometry: geometry, settings: s, step: result.step)
        var sum = 0
        for i in expected.indices { sum += abs(Int(output.pixels[i]) - Int(expected[i])) }
        XCTAssertLessThan(Double(sum) / Double(w * h * 3), 0.05)
      }
    }
  }

  func testMetalDVEligibility() {
    for (key, value) in [
      "data_loss": 0.2, "keyframe_interval": 1, "generations": 1, "bitrate_limit": 1,
      "chroma": 1, "chroma_upsampling": 0, "block_size": 2, "deblocking": 0.25,
    ] {
      XCTAssertFalse(VXMetal.supportsDV(body(1, [key: value]).s), key)
    }
  }
}

extension VXTests {
  func testPrismSamplingMatchesGeneralSensor() {
    for (w, h) in [(43, 31), (7, 5), (1, 1)] {
      let stride = w * 4 + 12
      var bytes = (0..<(h * stride)).map { i in
        i % 4 == 3 ? UInt8(255) : UInt8(truncatingIfNeeded: i * 137)
      }
      func read(_ settings: DigitalSettings) -> [UInt8] {
        bytes.withUnsafeMutableBytes {
          DigitalVideoRenderer.sense($0.baseAddress!, width: w, height: h, rowBytes: stride,
                                     to: (16, 12), optics: settings)
        }
      }
      for mix in [0.5, 0.52, 1.0] {
        let s = body(1, ["aliasing": mix]).s
        var reference = s
        reference.values["vx_body"] = 0
        let result = read(s)
        let expected = read(reference)
        let error = zip(result, expected).map { abs(Int($0) - Int($1)) }.max()!
        XCTAssertLessThanOrEqual(error, 1)
      }
    }
  }

  func testLossFreeTimelineMatchesUnkeyedCapture() throws {
    guard VXMetal.shared != nil else { throw XCTSkip("Requires VX Metal support") }
    let s = body(1).s
    func capture(_ history: DigitalHistory?) -> [UInt8] {
      var pixels = [UInt8](repeating: 87, count: 720 * 480 * 4)
      pixels.withUnsafeMutableBytes {
        DigitalVideoRenderer().process(frame: 0, pixels: $0.baseAddress!, width: 720,
          height: 480, rowBytes: 720 * 4, captureSize: (720, 480), sourceFPS: 30,
          settings: s, history: history, earlier: nil)
      }
      return pixels
    }
    let keyed = DigitalHistory(id: 42, lossFree: true) { _ in s }
    XCTAssertTrue(capture(keyed) == capture(nil))
    XCTAssertFalse(DigitalHistory(id: 43) { _ in s }.lossFree)
  }
}

extension VXTests {
  func testSequentialExportFieldsMatchFullCapture() {
    let reference = DigitalVideoRenderer()
    let sequential = DigitalVideoRenderer()
    let settings = body(1).s
    let noSeek: DigitalFrameVisitor = { _, _ in
      XCTFail("Unexpected field seek")
      return false
    }
    for n in 0..<10 {
      let bytes = (0..<(144 * 96 * 4)).map { UInt8(truncatingIfNeeded: $0 + n * 37) }
      bytes.withUnsafeBytes { raw in
        for r in [reference, sequential] {
          r.processSource(frame: n, source: raw.baseAddress!, width: 144, height: 96,
            sourceStride: 144 * 4, destination: nil, rowBytes: 144 * 4,
            captureSize: (96, 64), sourceFPS: Double(Float(60000.0 / 1001.0)),
            settings: settings, history: nil, earlier: noSeek, sequentialExport: r === sequential)
        }
      }
      XCTAssertTrue(reference.shown == sequential.shown, "Field mismatch on frame \(n)")
    }
  }
}
