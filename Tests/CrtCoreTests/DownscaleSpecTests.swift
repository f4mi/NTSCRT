import XCTest
@testable import CrtCore

/// Look files are hand-editable, so a loaded width must land in the
/// Downscale panel's range: 0 or a negative width can't make a texture.
final class DownscaleSpecTests: XCTestCase {

    func testWidthsOutsideThePanelRangeClamp() {
        XCTAssertEqual(DownscaleSpec.clampedWidth(0), 16)
        XCTAssertEqual(DownscaleSpec.clampedWidth(-640), 16)
        XCTAssertEqual(DownscaleSpec.clampedWidth(1_000_000), 4096)
    }

    func testWidthsInsideTheRangePassThrough() {
        XCTAssertEqual(DownscaleSpec.clampedWidth(16), 16)
        XCTAssertEqual(DownscaleSpec.clampedWidth(640), 640)
        XCTAssertEqual(DownscaleSpec.clampedWidth(4096), 4096)
    }
}

import Metal

extension DownscaleSpecTests {
    func testCaptureAreaMatchesExplicitExpansion() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              let queue = device.makeCommandQueue() else { throw XCTSkip("Requires unified Metal") }
        let filter = try Downscaler(device: device)
        func texture(_ w: Int, _ h: Int, bytes: [UInt32]? = nil) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: w, height: h, mipmapped: false)
            d.storageMode = .shared
            d.usage = [.shaderRead, .shaderWrite]
            let t = try XCTUnwrap(device.makeTexture(descriptor: d))
            bytes?.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: w * 4)
            }
            return t
        }
        let capture = (0..<60).map { UInt32($0) &* 0x2179af33 }
        let source = try texture(10, 6, bytes: capture)
        for (w, h) in [(40, 27), (13, 11), (7, 4)] {
            var expanded = [UInt32]()
            for y in 0..<h {
                for x in 0..<w {
                    let sx = Int((Double(x) + 0.5) * 10 / Double(w))
                    let sy = Int((Double(y) + 0.5) * 6 / Double(h))
                    expanded.append(capture[sy * 10 + sx])
                }
            }
            let reference = try texture(10, 7)
            let actual = try texture(10, 7)
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            filter.encode(into: cb, source: try texture(w, h, bytes: expanded),
                          destination: reference, method: .area)
            filter.captureArea(into: cb, capture: source, width: w, height: h, destination: actual)
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertEqual(cb.status, .completed)
            func read(_ t: MTLTexture) -> [UInt32] {
                var pixels = [UInt32](repeating: 0, count: 70)
                t.getBytes(&pixels, bytesPerRow: 40, from: MTLRegionMake2D(0, 0, 10, 7), mipmapLevel: 0)
                return pixels
            }
            XCTAssertEqual(read(actual), read(reference))
        }
    }
}
