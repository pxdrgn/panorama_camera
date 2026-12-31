package dev.panorama_camera

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class SweepRulesTest {
    private fun slow(shiftPx: Int, exposureNs: Long, status: Int = PanoCore.OK) =
        shouldSlowDown(shiftPx, frameIntervalNs = 33_000_000, exposureNs = exposureNs, status = status)

    @Test
    fun slowDown_blurOver3px() {
        assertTrue(slow(20, 10_000_000))
        assertFalse(slow(20, 2_000_000))
    }

    @Test
    fun slowDown_unknownExposure() {
        assertFalse(slow(140, -1))
        assertTrue(slow(140, -1, PanoCore.TOO_FAST))
    }

    @Test
    fun slowDown_statusTooFast() = assertTrue(slow(0, 1, PanoCore.TOO_FAST))

    @Test
    fun stopOnReverse() {
        assertTrue(shouldStopOnReverse(PanoCore.REVERSED, -136, 1080))
        assertTrue(shouldStopOnReverse(PanoCore.REVERSED, 135, 1080))
        assertFalse(shouldStopOnReverse(PanoCore.REVERSED, 134, 1080))
        assertFalse(shouldStopOnReverse(PanoCore.OK, 200, 1080))
    }

    @Test
    fun warning() {
        assertEquals(PanoramaWarning.LOW_TEXTURE, warningFor(PanoCore.LOW_TEXTURE, 0.9, true))
        assertEquals(PanoramaWarning.REVERSED, warningFor(PanoCore.REVERSED, 0.9, true))
        assertEquals(PanoramaWarning.MOVED_DOWN, warningFor(PanoCore.OK, 0.6, true))
        assertEquals(PanoramaWarning.MOVED_UP, warningFor(PanoCore.OK, -0.6, false))
        assertEquals(PanoramaWarning.TOO_FAST, warningFor(PanoCore.OK, 0.5, true))
        assertEquals(null, warningFor(PanoCore.OK, 0.0, false))
    }
}
