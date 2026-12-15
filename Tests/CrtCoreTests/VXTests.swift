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
