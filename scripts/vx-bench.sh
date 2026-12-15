#!/bin/bash
# Time the complete native DV renderer with file I/O outside the timed region.
# Usage: scripts/vx-bench.sh clip.mov [revision]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
if [[ -n "${2:-}" ]]; then
    git -C "$root" archive "$2" Sources/CrtCodec | tar xf - -C "$tmp"
    root="$tmp"
fi
ffmpeg -v error -nostdin -i "$1" -an -vf 'fps=30,scale=720:480' -frames:v 144 -pix_fmt bgra -f rawvideo "$tmp/frames"
cat >"$tmp/main.swift" <<'SWIFT'
import Foundation

let bytes = 720 * 480 * 4
let data = try Data(contentsOf:URL(fileURLWithPath: CommandLine.arguments[1]))
let count = data.count / bytes
guard count >= 48 else { fatalError("Use at least 1.6 seconds of video") }
let inputs = (0..<count).map { Array(data[$0*bytes..<($0+1)*bytes]) }
let activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.latencyCritical],reason:"VX benchmark")
defer { ProcessInfo.processInfo.endActivity(activity) }
func measure(_ id: Int, _ depth: Bool, _ repeatFrame: Bool) {
    var settings = DigitalSettings(values:DigitalFormat.vx(id).values)
    settings.values["vx_depth"] = depth ? 1:0
    let renderer = DigitalVideoRenderer()
    var times = [Double]()
    var checksum = 0
    for n in 0..<count {
        var frame = inputs[repeatFrame ? 0:n]
        frame.withUnsafeMutableBytes { buffer in
            let start = DispatchTime.now().uptimeNanoseconds
            renderer.process(frame:n,pixels:buffer.baseAddress!,width:720,height:480,rowBytes:2880,
                captureSize:(720,480),sourceFPS:30,settings:settings,earlier:{ _,_ in fatalError("Unexpected re-decode") })
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
            if n >= 12 { times.append(elapsed) }
        }
        checksum += Int(frame[(n*31)%bytes])
    }
    times.sort()
    let mean = times.reduce(0,+)/Double(times.count)
    print("VX\(id)000", depth ? "depth":"optical", repeatFrame ? "repeat":"video",
          "samples",times.count, "mean ms",mean, "median ms",times[times.count/2],
          "p95 ms",times[times.count*95/100],"check",checksum)
}
for id in 1...2 {
    measure(id,false,false)
    if VXDepth.installed {
        measure(id,true,false)
        measure(id,true,true)
    }
}
SWIFT
swiftc -package-name VXBench -O -whole-module-optimization "$root"/Sources/CrtCodec/*.swift "$tmp/main.swift" -o "$tmp/bench"
"$tmp/bench" "$tmp/frames"
