package dev.panorama_camera

import android.graphics.Rect
import java.nio.ByteBuffer

/**
 * The upright image; only [rect] is valid. [y] and [uv] point straight into the core's memory, start at
 * pixel (0,0) and use [stride] bytes per row. Read-only, and must not be touched after [PanoCore.close].
 */
internal data class PanoImage(val y: ByteBuffer, val uv: ByteBuffer, val stride: Int, val height: Int, val rect: Rect)

internal data class PanoStats(
    val frames: Int,
    val accepted: Int,
    val lastShift: Int,
    val lastCross: Int,
    val bandSpread: Int,
    val length: Int,
)

/**
 * One sweep, wraps pano_core.h. The core is not thread-safe, so every function locks.
 */
internal class PanoCore(frameW: Int, frameH: Int, rotation: Int, maxLen: Int) : AutoCloseable {
    private var handle = nativeCreate(frameW, frameH, rotation, maxLen)

    init {
        require(handle != 0L) { "pano_create failed: ${frameW}x$frameH rotation=$rotation maxLen=$maxLen" }
    }

    /**
     * [y] and [uv] are the direct ByteBuffers of an ImageProxy, [uv] being an interleaved chroma plane
     * (pixelStride 2). Reads from byte 0 whatever the position. Returns a PanoStatus code.
     */
    @Synchronized
    fun addFrame(y: ByteBuffer, yStride: Int, uv: ByteBuffer, uvStride: Int): Int =
        nativeAddFrame(open(), y, yStride, uv, uvStride)

    /** For devices with pixelStride 1: the core gets the planes interleaved as (first, second). */
    @Synchronized
    fun addFramePlanar(y: ByteBuffer, yStride: Int, first: ByteBuffer, second: ByteBuffer, uvStride: Int): Int =
        nativeAddFramePlanar(open(), y, yStride, first, second, uvStride)

    @Synchronized
    fun finish() = nativeFinish(open())

    @Synchronized
    fun image(): PanoImage {
        val h = open()
        val v = nativeImageInfo(h)
        return PanoImage(
            nativeImagePlane(h, false).asReadOnlyBuffer(),
            nativeImagePlane(h, true).asReadOnlyBuffer(),
            stride = v[0],
            height = v[1],
            rect = Rect(v[2], v[3], v[4], v[5]),
        )
    }

    /** Columns [from, to) of the image shrunk [scale] times, as RGBA. Expects NV21 chroma order. */
    @Synchronized
    fun shrink(scale: Int, from: Int, to: Int): ByteArray = nativeShrink(open(), scale, from, to)

    @Synchronized
    fun stats(): PanoStats {
        val v = nativeStats(open())
        return PanoStats(v[0], v[1], v[2], v[3], v[4], v[5])
    }

    /** May be called repeatedly; afterwards every other function throws IllegalStateException. */
    @Synchronized
    override fun close() {
        if (handle != 0L) nativeDestroy(handle)
        handle = 0L
    }

    private fun open(): Long {
        check(handle != 0L) { "PanoCore is closed" }
        return handle
    }

    private external fun nativeCreate(frameW: Int, frameH: Int, rotation: Int, maxLen: Int): Long
    private external fun nativeAddFrame(handle: Long, y: ByteBuffer, yStride: Int, uv: ByteBuffer, uvStride: Int): Int
    private external fun nativeAddFramePlanar(
        handle: Long, y: ByteBuffer, yStride: Int, first: ByteBuffer, second: ByteBuffer, uvStride: Int,
    ): Int
    private external fun nativeFinish(handle: Long)
    private external fun nativeImagePlane(handle: Long, chroma: Boolean): ByteBuffer
    private external fun nativeImageInfo(handle: Long): IntArray
    private external fun nativeShrink(handle: Long, scale: Int, from: Int, to: Int): ByteArray
    private external fun nativeStats(handle: Long): IntArray
    private external fun nativeDestroy(handle: Long)

    companion object {
        init {
            System.loadLibrary("panorama_camera")
        }

        const val OK = 0
        const val IDLE = 1
        const val TOO_FAST = 2
        const val LOW_TEXTURE = 3
        const val REVERSED = 4
        const val DRIFT = 5
        const val FULL = 6
    }
}