import Foundation

extension DigitalParam {
  static let vxControls: [DigitalParam] = {
    func choice(_ id: String, _ label: String, _ names: [String], _ help: String) -> DigitalParam {
      DigitalParam(
        id: "vx_" + id, label: label, group: .vx, kind: .choice(names), defaultValue: 0, help: help)
    }
    func slider(
      _ id: String, _ label: String, _ low: Double, _ high: Double, _ value: Double,
      _ unit: String, _ help: String
    ) -> DigitalParam {
      DigitalParam(
        id: "vx_" + id, label: label, group: .vx,
        kind: .slider(min: low, max: high, percent: unit.isEmpty, unit: unit),
        defaultValue: value, help: help)
    }
    return [
      choice(
        "body", "Camera", ["Off", "VX1000", "VX2000"],
        "Use the toolbar presets for matching codec and picture controls."),
      choice(
        "osd", "Viewfinder", ["Clean", "REC", "STBY", "Playback"],
        "Burn the selected display into the output. Clean leaves the tape image alone."),
      choice(
        "zebra", "Zebra", ["Off", "70 IRE", "100 IRE"],
        "Striped exposure guide, burned into the image even with Clean selected."),
      choice(
        "depth", "Bloom source", ["Optical", "Depth Pro 2"],
        "Research only. Core ML inverse depth separates highlight spill at object edges."),
      slider(
        "bloom", "Highlight bloom", 0, 1, 0.34, "",
        "Light scattered from bright sources before the signal clips."),
      choice(
        "servo", "Power zoom", ["Fixed", "Push in", "Pull out", "In and back"],
        "A pressure-sensitive rocker with a motor ramp at both ends."),
      slider(
        "zoom", "Zoom position", 0, 1, 0, "",
        "Fixed position or furthest telephoto point of the move. Set above zero to zoom."),
      slider("start", "Start", 0, 120, 0, "s", "Time the zoom starts."),
      slider("pressure", "Rocker pressure", 0, 1, 0.55, "", "More pressure moves the zoom faster."),
      choice(
        "digital", "Digital extension", ["Off", "2×", "4×"],
        "10× optical and 20× total on VX1000. 12× optical and 24× or 48× total on VX2000."),
      choice(
        "gain", "Gain",
        ["Auto", "−3 dB", "0 dB", "+3 dB", "+6 dB", "+9 dB", "+12 dB", "+15 dB", "+18 dB"],
        "Negative gain shift applies to VX1000 only."),
      choice("limit", "AGC ceiling", ["18 dB", "12 dB", "6 dB"], "Limits auto gain on VX2000."),
      choice(
        "nd", "ND filter", ["Off", "ND 1", "ND 2"],
        "VX1000 has one 1/10 filter. VX2000 transmits 1/4 or 1/32."),
      choice(
        "iris", "Iris", ["Open", "F2", "F2.8", "F4", "F5.6", "F8", "F11"],
        "Telephoto limits the maximum aperture."),
      choice(
        "shutter", "Shutter",
        [
          "1/60", "1/4", "1/8", "1/15", "1/30", "1/100", "1/250", "1/500", "1/1000", "1/4000",
          "1/6000", "1/10000",
        ], "Exposure time. Slow speeds integrate earlier frames and hold the exposure."),
      slider("ae", "AE shift", -2, 2, 0, "EV", "Exposure compensation in stops."),
      choice(
        "wb", "Illuminant", ["As shot", "Indoor", "Outdoor"],
        "Tungsten correction or daylight warmth, before white balance trim."),
      choice(
        "light", "Lighting", ["Normal", "Back light", "Spotlight"],
        "Lift a backlit subject or protect a stage performer."),
      choice(
        "effect", "Picture effect",
        ["Off", "Sepia", "B&W", "Negative", "Solarize", "Slim", "Stretch", "Old movie"],
        "In-camera digital effects inspired by the VX2000."),
      slider("fade", "Fade to black", 0, 1, 0, "", "Keyframe this control to fade in or out."),
      choice(
        "transition", "Transition", ["Black", "Monotone", "Overlap", "Wipe", "Dot"],
        "Fade sets the amount of black, desaturation or the first frame remaining."),
      choice(
        "memory", "Digital effect", ["Off", "Still", "Flash", "Lumi. key", "Trail"],
        "Mix the first frame, hold periodic images, key bright areas or retain a motion trail."),
      slider(
        "mix", "Effect level", 0, 1, 0.5, "",
        "Still opacity, flash interval, key threshold or trail length."),
      choice("audio", "Audio display", ["16BIT", "12BIT"], "Viewfinder indicator only."),
      slider(
        "tape", "Tape left", 0, 60, 60, "min", "Minutes remaining at the beginning of the clip."),
      slider("battery", "Battery", 0, 1, 1, "", "Charge shown in the viewfinder."),
    ]
  }()
}

extension DigitalFormat {
  static func vx(_ model: Int) -> DigitalFormat {
    let old = model == 1
    return DigitalFormat(
      id: old ? "vx1000" : "vx2000", name: old ? "DCR-VX1000" : "DCR-VX2000", width: 720,
      values: [
        "vx_body": Double(model), "frame_rate": 30, "fields": 2, "aliasing": old ? 0.52 : 0.34,
        "sensor_noise": 0.5, "low_light_noise": 1, "noise_reduction": old ? 0.08 : 0.16,
        "smear": old ? 0.42 : 0.26, "ccd_response": old ? 0.86 : 0.72,
        "white_balance": old ? 0.29 : 0.08, "tint": old ? 0.12 : 0.04,
        "saturation": old ? 1.13 : 1.04, "sharpening": old ? 0.58 : 0.42,
        "chroma": 3, "chroma_upsampling": 1, "quality": 0.894, "keyframe_interval": 0,
        "fixed_bitrate": 0.3, "deblocking": 0, "data_loss": 0, "datamosh": 0,
      ],
      blurb: old
        ? "Warm 3CCD, 10× lens, woven NTSC fields and quarter-width color."
        : "More sensitive 3CCD, 12× lens, dual ND and quieter shadows.")
  }
}

/// Evaluated in clip time so a seek, a preview and an export have identical motor positions.
struct VXCamera {
  let s: DigitalSettings
  let old: Bool
  let position, zoom, aperture, transmission: Double
  let shutter: Int
  init(_ settings: DigitalSettings, time: Double) {
    s = settings
    old = settings["vx_body"] < 1.5
    let optical = old ? 10.0 : 12.0
    let digital = min(old ? 2.0 : 4.0, pow(2, settings["vx_digital"].rounded()))
    let target = settings["vx_zoom"]
    let speed = 0.035 + 0.54 * pow(settings["vx_pressure"], 1.65)
    let duration = target / speed + 0.24
    let u = max(0, time - settings["vx_start"]) / duration
    let ramp = min(0.5, 0.24 / duration)
    func travel(_ t: Double) -> Double {
      let x = min(1, max(0, t))
      if x < ramp { return x * x / (2 * ramp * (1 - ramp)) }
      if x > 1 - ramp { return 1 - (1 - x) * (1 - x) / (2 * ramp * (1 - ramp)) }
      return (x - ramp / 2) / (1 - ramp)
    }
    switch Int(settings["vx_servo"].rounded()) {
    case 1: position = target * travel(u)
    case 2: position = target * (1 - travel(u))
    case 3: position = target * travel(min(u, 2 - u))
    default: position = target
    }
    zoom = pow(optical * digital, position)
    let tele = min(1, (zoom - 1) / (optical - 1))
    aperture = max(
      1.6 + (old ? 0.5 : 0.8) * tele * tele,
      [0, 2, 2.8, 4, 5.6, 8, 11][settings.vxIndex("iris", 6)])
    shutter =
      [60, 4, 8, 15, 30, 100, 250, 500, 1000, 4000, 6000, 10000][settings.vxIndex("shutter", 11)]
    let nd = settings.vxIndex("nd", 2)
    let filter = nd == 0 ? 1.0 : (old ? 0.1 : (nd == 1 ? 0.25 : 0.03125))
    let shift = settings["vx_ae"] + [0.0, 1.0, -1.0][settings.vxIndex("light", 2)]
    transmission = pow(1.6 / aperture, 2) * filter * 60 / Double(shutter) * exp2(shift)
  }

  func dB(_ median: Float) -> Float {
    let manual = s.vxIndex("gain", 8)
    if manual > 0 { return max(old ? -3 : 0, Float(manual * 3 - 6)) }
    let limit: Float = old ? 18 : [18, 12, 6][s.vxIndex("limit", 2)]
    let ratio = (old ? Float(0.078) : 0.039) / max(0.0001, median * Float(transmission))
    return min(limit, max(0, 20 * log10(ratio)))
  }
}

extension DigitalSettings {
  var vx: Bool { self["vx_body"] >= 0.5 }
  func vxIndex(_ id: String, _ last: Int) -> Int {
    Int(max(0, min(Double(last), self["vx_" + id].rounded())))
  }
}

extension VXCamera {
  /// Effective full well and read floor are tuning estimates, not factory measurements.
  /// Model shot variance in electrons, before gamma. Pixel response, column offsets
  /// and sparse defects stay put while read noise and line pedestal vary over time.
  func sensor(_ raw: [UInt8], w: Int, h: Int, frame: Int) -> (pixels: [UInt8], db: Float) {
    let median = DigitalVideoRenderer.medianLuma(raw, width: w, height: h)
    let db = dB(median)
    let gain = pow(Float(10), db / 20)
    // Give the newer body a one-stop sensitivity advantage near the
    // floor, tapering out for already-exposed daylight material.
    let sensitivity: Float = old ? 1 : 1 + max(0, 1 - median / 0.078)
    let boost = Float(transmission) * gain * sensitivity
    let halo = bloom(raw, w, h, gain: boost)
    let full: Float = old ? 17500 : 29000
    let read: Float = old ? 8.5 : 6.4
    let amount = Float(s["sensor_noise"]) * 2
    let amp = amount * (1 + (gain - 1) * Float(s["low_light_noise"]))
    let wb = [Float(0), 0.24, -0.1][s.vxIndex("wb", 2)]
    let fade = s.vxIndex("transition", 4) == 0 ? Float(1 - s["vx_fade"]) : 1
    let mono: Float = s.vxIndex("transition", 4) == 1 ? Float(s["vx_fade"]) : 0
    let effect = s.vxIndex("effect", 7)
    let exposure = Float(transmission) * sensitivity
    let decode = DigitalVideoRenderer.srgbToLinear
    var out = raw
    raw.withUnsafeBufferPointer { source in
      out.withUnsafeMutableBufferPointer { dest in
        let src = source.baseAddress!
        let dst = dest.baseAddress!
        DispatchQueue.concurrentPerform(iterations: h) { y in
          var fixed = SplitMix(seed: UInt64(y) &* 0xDAC4_EB31 ^ UInt64(full))
          var temporal = SplitMix(seed: UInt64(y) &* 0xAB81_3965 ^ UInt64(frame) &* 0x39AC_D9A5)
          let line = Float(temporal.unit() - 0.5) * read * 0.45
          for x in 0..<w {
            let i = y * w + x
            var column = SplitMix(seed: UInt64(x) &* 0xEF13_A521)
            var rgb = SIMD3<Float>()
            for c in 0..<3 {
              let sensitivity: Float = c == 0 ? 0.68 : (c == 1 ? 1 : 0.84)
              let white: Float = c == 0 ? 1 + wb : (c == 1 ? 1 : 1 - wb)
              let well = full * sensitivity
              let input = decode[Int(src[4 * i + c])]
              var signal = input * boost + (halo?[i] ?? 0)
              if amount > 0 {
                let prnu = Float(fixed.unit() - 0.5) * 0.018
                let bias = Float(fixed.unit() - 0.5) * read * 0.6
                let hot: Float = fixed.unit() < 0.000018 ? 260 : 0
                let stripe = Float(column.unit() - 0.5) * read * 0.38
                let electrons = max(0, input * exposure * well)
                let z = Float(temporal.unit() + temporal.unit() + temporal.unit() - 1.5) * 2
                var noise = sqrt(electrons + read * read) * z
                if electrons < 12 {
                  // Exact Poisson counts near black. At larger counts
                  // use the variance-matched approximation above.
                  let limit = exp(-Double(electrons))
                  var p = temporal.unit()
                  var count: Float = 0
                  while p > limit {
                    count += 1
                    p *= temporal.unit()
                  }
                  noise = count - electrons + read * z
                }
                let delta = noise + bias + hot + line + stripe + electrons * prnu
                signal += delta * amp / well
              }
              rgb[c] = DigitalVideoRenderer.linearToSRGB(max(0, signal * white))
            }
            let l = 0.114 * rgb.x + 0.587 * rgb.y + 0.299 * rgb.z
            switch effect {
            case 1, 7: rgb = SIMD3(l * 0.73, l * 0.96, l * 1.12)
            case 2: rgb = SIMD3(repeating: l)
            case 3: rgb = SIMD3(repeating: 255) - rgb
            case 4:
              for c in 0..<3 where rgb[c] > 128 { rgb[c] = 255 - rgb[c] }
            default: break
            }
            if effect == 7 && (y < h / 5 || y >= h - h / 5) { rgb = .zero }
            if mono > 0 { rgb = rgb * (1 - mono) + SIMD3(repeating: l * mono) }
            for c in 0..<3 { dst[4 * i + c] = UInt8(min(255, max(0, rgb[c] * fade + 0.5))) }
          }
        }
      }
    }
    return (out, db)
  }
}
