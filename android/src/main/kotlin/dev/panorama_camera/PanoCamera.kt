package dev.panorama_camera

import android.app.Activity
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.WindowManager
import androidx.annotation.OptIn
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.CameraState
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceRequest
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import io.flutter.view.TextureRegistry
import java.io.File
import java.util.concurrent.Executors

internal const val ERROR_CAMERA = "CAMERA_ERROR"

/**
 * The open camera: shows its picture in [texture] and runs one sweep at a time.
 *
 * Everything here belongs to the main thread, except that frames arrive and a [Sweep] lives on
 * [analyzerExecutor].
 */
internal class PanoCamera(
    private val activity: Activity,
    private val lifecycleOwner: LifecycleOwner,
    private val texture: TextureRegistry.SurfaceProducer,
    private val maxLength: Int,
    private val stripScale: Int,
    private val events: PanoramaCameraEvents,
) : DefaultLifecycleObserver {
    private enum class State { OPENING, READY, SWEEPING, SAVING, CLOSED }

    val textureId = texture.id()

    // Written on the main thread, read by the analyzer.
    @Volatile private var state = State.OPENING
    @Volatile private var sweep: Sweep? = null
    // Written by Camera2, read by the analyzer. -1 = not reported by the device.
    @Volatile private var exposureNs = -1L

    private val mainExecutor = ContextCompat.getMainExecutor(activity)
    private val analyzerExecutor = Executors.newSingleThreadExecutor()
    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var onOpen: ((Result<PreviewInfo>) -> Unit)? = null
    private var onSweep: ((Result<PanoramaPhoto?>) -> Unit)? = null
    private var hasImage = false
    private var previewSize = Size(0, 0)
    private var shownRotation = 0
    private var addedKeepScreenOn = false

    private val displayManager = activity.getSystemService(DisplayManager::class.java)
    // Also reports half turns, which do not change the configuration.
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit

        override fun onDisplayRemoved(displayId: Int) = Unit

        override fun onDisplayChanged(displayId: Int) {
            if (onOpen == null && displayRotation() != shownRotation) events.onPreview(previewInfo()) {}
        }
    }

    fun open(callback: (Result<PreviewInfo>) -> Unit) {
        onOpen = callback
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            if (state == State.CLOSED) return@addListener
            try {
                bind(future.get())
            } catch (e: Exception) {
                fail("Cannot open camera: $e")
            }
        }, mainExecutor)
    }

    @OptIn(ExperimentalCamera2Interop::class)
    private fun bind(cameraProvider: ProcessCameraProvider) {
        provider = cameraProvider
        // Otherwise CameraX prefers 4:3 over the size asked for below.
        val wide = AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY
        val newPreview = Preview.Builder()
            .setResolutionSelector(ResolutionSelector.Builder().setAspectRatioStrategy(wide).build())
            .build()
        newPreview.setSurfaceProvider(mainExecutor, ::provideSurface)

        val builder = ImageAnalysis.Builder()
            .setResolutionSelector(
                ResolutionSelector.Builder()
                    .setAspectRatioStrategy(wide)
                    .setResolutionStrategy(
                        ResolutionStrategy(Size(1920, 1080), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER)
                    )
                    .build()
            )
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
        Camera2Interop.Extender(builder).setSessionCaptureCallback(object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(
                session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult,
            ) {
                exposureNs = result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: -1L
            }
        })
        val newAnalysis = builder.build()
        newAnalysis.setAnalyzer(analyzerExecutor, ::analyze)
        preview = newPreview
        analysis = newAnalysis

        val bound = cameraProvider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, newPreview, newAnalysis)
        camera = bound
        // Fatal errors (camera disabled or broken) are only reported here; the picture would stay black.
        bound.cameraInfo.cameraState.observe(lifecycleOwner) { cameraState ->
            val error = cameraState.error
            if (error?.type == CameraState.ErrorType.CRITICAL) fail("Camera state error ${error.code}: ${error.cause}")
        }
        lifecycleOwner.lifecycle.addObserver(this)
        displayManager.registerDisplayListener(displayListener, Handler(Looper.getMainLooper()))

        val window = activity.window
        if (window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON == 0) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            addedKeepScreenOn = true
        }
    }

    /** CameraX asks again whenever it needs a new surface, for example after the app was in the background. */
    private fun provideSurface(request: SurfaceRequest) {
        if (state == State.CLOSED) {
            request.willNotProvideSurface()
            return
        }
        texture.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() = Unit

            override fun onSurfaceCleanup() {
                request.invalidate()
            }
        })
        previewSize = request.resolution
        texture.setSize(previewSize.width, previewSize.height)
        val surface = texture.forcedNewSurface
        request.provideSurface(surface, mainExecutor) { surface.release() }

        val callback = onOpen ?: return
        onOpen = null
        state = State.READY
        callback(Result.success(previewInfo()))
    }

    /** Surface.ROTATION_*, which counts quarter turns. */
    private fun displayRotation() = ContextCompat.getDisplayOrDefault(activity).rotation

    /** How to draw the texture upright on the display as it is held now. Turns the next sweep the same way. */
    private fun previewInfo(): PreviewInfo {
        val display = displayRotation()
        shownRotation = display
        analysis?.targetRotation = display
        val rotation = checkNotNull(camera).cameraInfo.getSensorRotationDegrees(display)
        val isSideways = rotation % 180 != 0
        return PreviewInfo(
            textureId = textureId,
            width = (if (isSideways) previewSize.height else previewSize.width).toLong(),
            height = (if (isSideways) previewSize.width else previewSize.height).toLong(),
            // With a SurfaceTexture behind it (older devices) the texture is already upright for the device.
            quarterTurns = if (texture.handlesCropAndRotation()) (4L - display) % 4 else rotation / 90L,
        )
    }

    fun sweep(callback: (Result<PanoramaPhoto?>) -> Unit) {
        if (state != State.READY) {
            callback(Result.failure(FlutterError(ERROR_CAMERA, "Cannot start a sweep while $state")))
            return
        }
        onSweep = callback
        hasImage = false
        lockExposureAndWhiteBalance(true)
        sweep = Sweep(maxLength, stripScale, File(activity.cacheDir, "pano_${System.currentTimeMillis()}.jpg"))
        state = State.SWEEPING
    }

    /** Ends the sweep and writes the photo. Does nothing while nothing is stitched yet. */
    fun stop() {
        val ending = sweep ?: return
        if (state != State.SWEEPING || !hasImage) return
        state = State.SAVING
        events.onSaving {}
        analyzerExecutor.execute {
            val result = runCatching { ending.save() }
            mainExecutor.execute {
                if (sweep === ending) {
                    endSweep(result.recoverCatching { throw FlutterError(ERROR_CAMERA, "Cannot save panorama: $it") })
                } else {
                    // Cancelled while saving: nobody will pick this file up.
                    result.onSuccess { File(it.path).delete() }
                }
            }
        }
    }

    fun cancel() = endSweep(Result.success(null))

    private fun endSweep(result: Result<PanoramaPhoto?>) {
        val callback = onSweep ?: return
        onSweep = null
        val ended = sweep
        sweep = null
        state = State.READY
        analyzerExecutor.execute { ended?.close() }
        lockExposureAndWhiteBalance(false)
        callback(result)
    }

    // Interrupted (call, background): never return half an image.
    override fun onPause(owner: LifecycleOwner) {
        if (state == State.SWEEPING) cancel()
    }

    fun close() {
        if (state == State.CLOSED) return
        cancel()
        state = State.CLOSED
        onOpen?.invoke(Result.failure(FlutterError(ERROR_CAMERA, "Closed while opening")))
        onOpen = null
        lifecycleOwner.lifecycle.removeObserver(this)
        displayManager.unregisterDisplayListener(displayListener)
        camera?.cameraInfo?.cameraState?.removeObservers(lifecycleOwner)
        analysis?.clearAnalyzer()
        // Only our own use cases: the provider is shared with other camera plugins.
        provider?.unbind(*listOfNotNull(preview, analysis).toTypedArray())
        analyzerExecutor.shutdown()
        texture.release()
        if (addedKeepScreenOn) activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    private fun fail(message: String) {
        val error = FlutterError(ERROR_CAMERA, message)
        val opening = onOpen
        when {
            opening != null -> {
                onOpen = null
                close()
                opening(Result.failure(error))
            }
            onSweep != null -> endSweep(Result.failure(error))
            state != State.CLOSED -> events.onError(ERROR_CAMERA, message) {}
        }
    }

    @OptIn(ExperimentalCamera2Interop::class)
    private fun lockExposureAndWhiteBalance(locked: Boolean) {
        val control = camera?.cameraControl ?: return
        Camera2CameraControl.from(control).setCaptureRequestOptions(
            CaptureRequestOptions.Builder()
                .setCaptureRequestOption(CaptureRequest.CONTROL_AE_LOCK, locked)
                .setCaptureRequestOption(CaptureRequest.CONTROL_AWB_LOCK, locked)
                .build()
        )
    }

    /** On [analyzerExecutor]. */
    private fun analyze(image: ImageProxy) {
        image.use {
            val current = sweep
            if (current == null || state != State.SWEEPING) return
            try {
                val frame = current.addFrame(it, exposureNs)
                mainExecutor.execute {
                    if (sweep === current && state == State.SWEEPING) {
                        if (frame.update.columns != null) hasImage = true
                        events.onUpdate(frame.update) {}
                        if (frame.isFinished) stop()
                    }
                }
            } catch (e: Throwable) {
                // Includes LinkageError: report a missing native library instead of crashing.
                mainExecutor.execute { if (sweep === current) fail("Cannot process frame: $e") }
            }
        }
    }
}
