package dev.panorama_camera

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry

class PanoramaCameraPlugin :
    FlutterPlugin, ActivityAware, PanoramaCameraApi, PluginRegistry.RequestPermissionsResultListener {
    private lateinit var flutter: FlutterPlugin.FlutterPluginBinding
    private var activityBinding: ActivityPluginBinding? = null
    private var camera: PanoCamera? = null
    private var onPermission: ((Boolean) -> Unit)? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        flutter = binding
        PanoramaCameraApi.setUp(binding.binaryMessenger, this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) =
        PanoramaCameraApi.setUp(binding.binaryMessenger, null)

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        closeCamera()
        answerPermission(false)
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun open(maxLength: Long, stripScale: Long, callback: (Result<PreviewInfo>) -> Unit) {
        closeCamera()
        val activity = activityBinding?.activity
        if (activity !is LifecycleOwner) {
            callback(Result.failure(FlutterError(ERROR_CAMERA, "No activity with a lifecycle to open the camera from")))
            return
        }
        withPermission(activity) { granted ->
            if (granted) {
                camera = PanoCamera(
                    activity, activity, flutter.textureRegistry.createSurfaceProducer(), maxLength.toInt(),
                    stripScale.toInt(),
                    PanoramaCameraEvents(flutter.binaryMessenger),
                ).also { it.open(callback) }
            } else {
                callback(Result.failure(FlutterError("PERMISSION_DENIED", "Camera permission denied")))
            }
        }
    }

    override fun sweep(callback: (Result<PanoramaPhoto?>) -> Unit) {
        camera?.sweep(callback) ?: callback(Result.failure(FlutterError(ERROR_CAMERA, "The camera is closed")))
    }

    override fun stop() {
        camera?.stop()
    }

    override fun cancel() {
        camera?.cancel()
    }

    override fun close(textureId: Long, callback: (Result<Unit>) -> Unit) {
        if (camera?.textureId == textureId) closeCamera()
        callback(Result.success(Unit))
    }

    private fun closeCamera() {
        camera?.close()
        camera = null
    }

    private fun withPermission(activity: Activity, then: (Boolean) -> Unit) {
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            then(true)
            return
        }
        answerPermission(false)
        onPermission = then
        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.CAMERA), REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) return false
        answerPermission(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        return true
    }

    private fun answerPermission(granted: Boolean) {
        val answer = onPermission
        onPermission = null
        answer?.invoke(granted)
    }

    private companion object {
        const val REQUEST_CODE = 0x5041
    }
}
