import Foundation
#if SWIFT_PACKAGE
import pano_core
#endif

private let maxBlurPx = 3.0
// Larger = more sensitive to sweeping back.
private let reverseStopDivisor = 8

/// True when "slow down" should show: the core says too fast, or the image smears more than 3 px during
/// the exposure. `frameIntervalNs` is the time over which `shiftPx` was measured. Without an exposure
/// value (<= 0) only the core decides.
func shouldSlowDown(shiftPx: Int, frameIntervalNs: Int64, exposureNs: Int64, status: PanoStatus) -> Bool {
    if status == PANO_TOO_FAST { return true }
    if exposureNs <= 0 || frameIntervalNs <= 0 { return false }
    return Double(abs(shiftPx)) * Double(exposureNs) / Double(frameIntervalNs) > maxBlurPx
}

/// True when the sweep should end because the user swept back. The core measures `shiftPx` from the last
/// accepted frame, so for PANO_REVERSED it is the distance moved back. frameW/8 (about 6 degrees)
/// keeps hand shake from ending the sweep.
func shouldStopOnReverse(status: PanoStatus, shiftPx: Int, frameW: Int) -> Bool {
    status == PANO_REVERSED && abs(shiftPx) >= frameW / reverseStopDivisor
}

/// The most important warning first. `drift` is -1...1, > 0: the phone has drifted down.
func warningFor(status: PanoStatus, drift: Double, isTooFast: Bool) -> PanoramaWarning? {
    if status == PANO_LOW_TEXTURE { return .lowTexture }
    if status == PANO_REVERSED { return .reversed }
    if drift > 0.5 { return .movedDown }
    if drift < -0.5 { return .movedUp }
    return isTooFast ? .tooFast : nil
}
