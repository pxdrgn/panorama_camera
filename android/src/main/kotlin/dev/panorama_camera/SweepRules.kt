package dev.panorama_camera

import kotlin.math.abs

private const val MAX_BLUR_PX = 3.0

// Larger = more sensitive to sweeping back.
private const val REVERSE_STOP_DIVISOR = 8

/**
 * True when "slow down" should show: the core says too fast, or the image smears more than 3 px during the
 * exposure. [frameIntervalNs] is the time over which [shiftPx] was measured. Without an exposure value
 * (<= 0, not reported by the device) only the core decides.
 */
internal fun shouldSlowDown(shiftPx: Int, frameIntervalNs: Long, exposureNs: Long, status: Int): Boolean {
    if (status == PanoCore.TOO_FAST) return true
    if (exposureNs <= 0 || frameIntervalNs <= 0) return false
    return abs(shiftPx).toDouble() * exposureNs / frameIntervalNs > MAX_BLUR_PX
}

/**
 * True when the sweep should end because the user swept back. The core measures [shiftPx] from the last
 * accepted frame, so for REVERSED it is the distance moved back. frameW/8 (about 6 degrees) keeps
 * hand shake from ending the sweep.
 */
internal fun shouldStopOnReverse(status: Int, shiftPx: Int, frameW: Int): Boolean =
    status == PanoCore.REVERSED && abs(shiftPx) >= frameW / REVERSE_STOP_DIVISOR

/** The most important warning first. [drift] is -1..1, > 0: the phone has drifted down. */
internal fun warningFor(status: Int, drift: Double, isTooFast: Boolean): PanoramaWarning? = when {
    status == PanoCore.LOW_TEXTURE -> PanoramaWarning.LOW_TEXTURE
    status == PanoCore.REVERSED -> PanoramaWarning.REVERSED
    drift > 0.5 -> PanoramaWarning.MOVED_DOWN
    drift < -0.5 -> PanoramaWarning.MOVED_UP
    isTooFast -> PanoramaWarning.TOO_FAST
    else -> null
}
