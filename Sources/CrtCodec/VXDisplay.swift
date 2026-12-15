import CoreText
import Foundation

extension VXCamera {
  static let font: CTFont = {
    let path = "SonyCam/sonycam-original.otf"
    let files = [
      Bundle.main.resourceURL?.appendingPathComponent(path),
      URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Assets/" + path),
    ]
    for url in files.compactMap({ $0 }) {
      if let provider = CGDataProvider(url: url as CFURL), let face = CGFont(provider) {
        return CTFontCreateWithGraphicsFont(face, 22, nil, nil)
      }
    }
    return CTFontCreateWithName("Menlo-Bold" as CFString, 22, nil)
  }()

  func display(_ pixels: inout [UInt8], _ w: Int, _ h: Int, time: Double, db: Float) {
    let zebra = s.vxIndex("zebra", 2)
    if zebra != 0 {
      for y in 0..<h {
        for x in 0..<w where (x + y) % 8 < 4 {
          let i = 4 * (y * w + x)
          let l = (77 * Int(pixels[i + 2]) + 150 * Int(pixels[i + 1]) + 29 * Int(pixels[i])) >> 8
          if zebra == 1 ? (166...191).contains(l) : l >= 235 {
            for c in 0..<3 { pixels[i + c] = 25 }
          }
        }
      }
    }
    let osd = s.vxIndex("osd", 3)
    guard osd > 0 else { return }
    pixels.withUnsafeMutableBytes { ptr in
      guard
        let ctx = CGContext(
          data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue)
      else { return }
      ctx.scaleBy(x: CGFloat(w) / 720, y: CGFloat(h) / 480)
      ctx.setShouldAntialias(false)
      ctx.setShouldSmoothFonts(false)
      ctx.setStrokeColor(gray: 0, alpha: 1)
      ctx.setLineWidth(3)
      ctx.setLineJoin(.round)
      let white = CGColor(gray: 1, alpha: 1)
      let red = CGColor(red: 1, green: 0.15, blue: 0.08, alpha: 1)
      func label(_ text: String, _ x: Int, _ y: Int, _ color: CGColor? = nil) {
        let attr = NSAttributedString(
          string: text,
          attributes: [
            .init(kCTFontAttributeName as String): Self.font,
            .init(kCTForegroundColorFromContextAttributeName as String): true,
          ])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.setFillColor(color ?? white)
        for mode in [CGTextDrawingMode.stroke, .fill] {
          ctx.textPosition = CGPoint(x: x, y: 480 - y)
          ctx.setTextDrawingMode(mode)
          CTLineDraw(line, ctx)
        }
      }
      func bar(_ x: Int, _ y: Int, _ width: Int, _ height: Int) {
        ctx.setFillColor(white)
        ctx.addRect(CGRect(x: x, y: 480 - y - height, width: width, height: height))
        ctx.drawPath(using: .fillStroke)
      }
      let recording = osd == 1
      let seconds = Int(time)
      let counter = String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
      let remaining = max(0, Int(ceil(s["vx_tape"] - time / 60)))
      let charge = s["vx_battery"]
      let bx = old ? 505 : 46
      let by = old ? 414 : 37
      bar(bx, by, 48, 20)
      bar(bx + 48, by + 5, 6, 10)
      ctx.setFillColor(gray: 0, alpha: 1)
      ctx.fill(CGRect(x: bx + 4, y: 480 - by - 16, width: 40, height: 12))
      for k in 0..<Int(ceil(charge * 4)) {
        ctx.setFillColor(white)
        ctx.fill(CGRect(x: bx + 5 + 10 * k, y: 480 - by - 15, width: 8, height: 10))
      }
      let status = ["", "REC", "STBY", "PLAY"][osd]
      label(status, old ? 572 : 368, 56, recording ? red : white)
      if recording {
        ctx.setFillColor(red)
        ctx.fillEllipse(in: CGRect(x: old ? 545 : 343, y: 426, width: 15, height: 15))
      }
      if old {
        label(counter, 68, 436)
        label("\(remaining)", 580, 436)
        if osd != 3 {
          label("T", 50, 104)
          label("W", 50, 279)
          bar(52, 115, 10, 130)
          if opticalBoundary < 1 { bar(47, 240 - Int(opticalBoundary * 120), 20, 4) }
          bar(44, 235 - Int(position * 120), 26, 10)
        }
      } else {
        label("\(Int(charge*120))min", 112, 56)
        label("SP", 267, 56)
        label(counter, 500, 56)
        label("\(remaining)min", 528, 87)
        if osd != 3 {
          label("W", 50, 100)
          label("T", 238, 100)
          bar(76, 86, 154, 9)
          if opticalBoundary < 1 { bar(79 + Int(opticalBoundary * 145), 81, 5, 19) }
          bar(76 + Int(position * 145), 78, 10, 25)
        }
      }
      label(s["vx_audio"] < 0.5 ? "16BIT" : "12BIT", 548, old ? 141 : 123)
      if osd == 3 { return }
      let x = old ? 100 : 50
      label("\(shutter)", x, old ? 107 : 424)
      label(String(format: "F%.1f", aperture), old ? x : 155, old ? 137 : 424)
      label("\(Int(db.rounded()))dB", old ? x : 280, old ? 167 : 424)
      let nd = s.vxIndex("nd", 2)
      if nd > 0 { label(old ? "ND ON" : "ND \(nd)", old ? 193 : 50, old ? 56 : 215) }
      if s["vx_fade"] > 0 {
        label(
          ["FADER", "MONOTONE", "OVERLAP", "WIPE", "DOT"][s.vxIndex("transition", 4)], x,
          old ? 205 : 186)
      }
      if s["vx_effect"] > 0 {
        label(
          ["", "SEPIA", "B&W", "NEG. ART", "SOLARIZE", "SLIM", "STRETCH", "OLD MOVIE"][
            s.vxIndex("effect", 7)], x, old ? 247 : 150)
      }
    }
  }
}
