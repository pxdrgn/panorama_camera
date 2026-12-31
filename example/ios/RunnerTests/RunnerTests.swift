import XCTest

@testable import panorama_camera

// Built as a Swift package, the C core is a module of its own.
#if canImport(pano_core)
import pano_core
#endif

final class SweepRulesTests: XCTestCase {
    private func slow(_ shift: Int, _ exposureNs: Int64, _ status: PanoStatus = PANO_OK) -> Bool {
        shouldSlowDown(shiftPx: shift, frameIntervalNs: 33_000_000, exposureNs: exposureNs, status: status)
    }

    func testSlowDown() {
        XCTAssertTrue(slow(20, 10_000_000))
        XCTAssertFalse(slow(20, 2_000_000))
        XCTAssertFalse(slow(140, -1))
        XCTAssertTrue(slow(140, -1, PANO_TOO_FAST))
        XCTAssertTrue(slow(0, 1, PANO_TOO_FAST))
    }

    func testStopOnReverse() {
        XCTAssertTrue(shouldStopOnReverse(status: PANO_REVERSED, shiftPx: -136, frameW: 1080))
        XCTAssertTrue(shouldStopOnReverse(status: PANO_REVERSED, shiftPx: 135, frameW: 1080))
        XCTAssertFalse(shouldStopOnReverse(status: PANO_REVERSED, shiftPx: 134, frameW: 1080))
        XCTAssertFalse(shouldStopOnReverse(status: PANO_OK, shiftPx: 200, frameW: 1080))
    }

    func testWarning() {
        XCTAssertEqual(warningFor(status: PANO_LOW_TEXTURE, drift: 0.9, isTooFast: true), .lowTexture)
        XCTAssertEqual(warningFor(status: PANO_REVERSED, drift: 0.9, isTooFast: true), .reversed)
        XCTAssertEqual(warningFor(status: PANO_OK, drift: 0.6, isTooFast: true), .movedDown)
        XCTAssertEqual(warningFor(status: PANO_OK, drift: -0.6, isTooFast: false), .movedUp)
        XCTAssertEqual(warningFor(status: PANO_OK, drift: 0.5, isTooFast: true), .tooFast)
        XCTAssertNil(warningFor(status: PANO_OK, drift: 0, isTooFast: false))
    }
}
