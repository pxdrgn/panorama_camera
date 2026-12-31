package dev.panorama_camera

import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import androidx.camera.core.ImageProxy
import java.io.File
import java.io.IOException

private const val JPEG_QUALITY = 90

/** [isFinished]: maximum length reached or swept back too far. */
internal class SweepFrame(val update: SweepUpdate, val isFinished: Boolean)

/**
 * One sweep: the stitching core and everything measured around it. Not thread-safe.
 * The preview strip is the image shrunk [stripScale] times.
 */
internal class Sweep(private val maxLength: Int, private val stripScale: Int, private val file: File) {
    private var core: PanoCore? = null
    // Of the upright frame.
    private var frameW = 0
    private var frameH = 0
    private var acceptedTimestamp = 0L
    private var drift = 0
    private var sampledFrom = 0
    private var sampledTo = 0

    fun addFrame(image: ImageProxy, exposureNs: Long): SweepFrame {
        val pano = core ?: createCore(image).also { core = it }
        val (y, u, v) = image.planes
        // V before U is the NV21 order YuvImage needs.
        val status = if (v.pixelStride == 2) {
            pano.addFrame(y.buffer, y.rowStride, v.buffer, v.rowStride)
        } else {
            pano.addFramePlanar(y.buffer, y.rowStride, v.buffer, u.buffer, v.rowStride)
        }
        val timestamp = image.imageInfo.timestamp
        val stats = pano.stats()
        // The core measures the shift from the last accepted frame, so the time counts from there too.
        // LOW_TEXTURE does not measure: lastShift is still the previous frame's.
        val isTooFast = acceptedTimestamp > 0 && status != PanoCore.LOW_TEXTURE &&
            shouldSlowDown(stats.lastShift, timestamp - acceptedTimestamp, exposureNs, status)
        val maxDrift = frameH / 8
        if (status == PanoCore.OK || status == PanoCore.TOO_FAST || status == PanoCore.DRIFT) {
            acceptedTimestamp = timestamp
            // Clamped like the core (1/8 of the upright height) so the value does not drift past the image.
            drift = (drift + stats.lastCross).coerceIn(-maxDrift, maxDrift)
        }
        val driftFraction = drift.toDouble() / maxDrift
        val picture = pano.image()
        val update = SweepUpdate(
            left = picture.rect.left.toLong(),
            top = picture.rect.top.toLong(),
            right = picture.rect.right.toLong(),
            bottom = picture.rect.bottom.toLong(),
            drift = driftFraction,
            warning = warningFor(status, driftFraction, isTooFast),
            columns = newColumns(pano, picture.rect),
        )
        return SweepFrame(
            update,
            isFinished = status == PanoCore.FULL || shouldStopOnReverse(status, stats.lastShift, frameW),
        )
    }

    private fun createCore(image: ImageProxy): PanoCore {
        val rotation = image.imageInfo.rotationDegrees
        val isSideways = rotation % 180 != 0
        frameW = if (isSideways) image.height else image.width
        frameH = if (isSideways) image.width else image.height
        return PanoCore(image.width, image.height, rotation, maxLength)
    }

    /** The strip columns completed since the previous frame; null when there are none. */
    private fun newColumns(pano: PanoCore, rect: Rect): StripColumns? {
        val from = (rect.left + stripScale - 1) / stripScale
        val to = rect.right / stripScale
        // A right-to-left lock moves the valid area to the far end: nothing overlaps, sample it all again.
        val jumped = from >= sampledTo || to <= sampledFrom
        val start = if (!jumped && to > sampledTo) sampledTo else from
        val end = if (!jumped && from < sampledFrom) sampledFrom else to
        val isNew = jumped || to > sampledTo || from < sampledFrom
        sampledFrom = from
        sampledTo = to
        if (!isNew || end <= start) return null
        return StripColumns(start.toLong(), (end - start).toLong(), pano.shrink(stripScale, start, end))
    }

    fun save(): PanoramaPhoto {
        val pano = checkNotNull(core)
        pano.finish()
        val picture = pano.image()
        val rect = picture.rect
        val ySize = picture.stride * picture.height
        val nv21 = ByteArray(ySize * 3 / 2)
        picture.y.get(nv21, 0, ySize)
        picture.uv.get(nv21, ySize, ySize / 2)
        try {
            val written = file.outputStream().buffered().use {
                YuvImage(nv21, ImageFormat.NV21, picture.stride, picture.height, null).compressToJpeg(rect, JPEG_QUALITY, it)
            }
            if (!written) throw IOException("compressToJpeg failed for $rect")
        } catch (e: Throwable) {
            file.delete()
            throw e
        }
        return PanoramaPhoto(file.absolutePath, rect.width().toLong(), rect.height().toLong())
    }

    fun close() {
        core?.close()
        core = null
    }
}
