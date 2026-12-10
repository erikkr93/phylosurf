package io.github.erikkr93.phylosurf.scanner

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class ScannerPlugin(
    private val activity: FlutterActivity,
    flutterEngine: FlutterEngine,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val controlChannel = MethodChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        CONTROL_CHANNEL_NAME,
    )

    private val framesChannel = EventChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        FRAMES_CHANNEL_NAME,
    )

    private val prefs = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private var eventSink: EventChannel.EventSink? = null
    private var activeView: ScannerPlatformView? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var isDetached = false

    init {
        controlChannel.setMethodCallHandler(this)
        framesChannel.setStreamHandler(this)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            VIEW_TYPE,
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(
                    context: Context,
                    viewId: Int,
                    args: Any?,
                ): PlatformView {
                    val view = ScannerPlatformView(
                        context = context,
                        lifecycleOwner = activity,
                        onViewDisposed = { disposedView ->
                            if (activeView === disposedView) {
                                activeView = null
                            }
                        },
                        emitFrame = { frame ->
                            emitFrame(frame)
                        },
                    )
                    activeView = view
                    return view
                }
            },
        )
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (isDetached) {
            result.error("DETACHED", "ScannerPlugin is detached.", null)
            return
        }
        when (call.method) {
            "checkCameraPermission" -> {
                val state = resolvePermissionState()
                if (state == PERMISSION_GRANTED) {
                    activeView?.ensureCameraStarted()
                }
                result.success(state)
            }

            "requestCameraPermission" -> handleRequestCameraPermission(result)

            "openAppSettings" -> handleOpenAppSettings(result)

            "setTorch" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                val view = activeView
                if (view == null) {
                    result.success(false)
                } else {
                    view.setTorch(enabled, result)
                }
            }

            "setPaused" -> {
                val paused = call.argument<Boolean>("paused") ?: false
                activeView?.setPaused(paused)
                result.success(null)
            }

            "focusAt" -> {
                val x = call.argument<Number>("x")?.toDouble()
                val y = call.argument<Number>("y")?.toDouble()
                if (x != null && y != null) {
                    activeView?.focusAt(x, y)
                }
                result.success(null)
            }

            "setZoom" -> {
                val zoomRatio = call.argument<Number>("zoomRatio")?.toDouble()
                val view = activeView
                if (zoomRatio == null || view == null) {
                    result.success(null)
                } else {
                    view.setZoom(zoomRatio, result)
                }
            }

            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        @Suppress("UNUSED_PARAMETER") permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE_CAMERA_PERMISSION) {
            return false
        }
        val callback = pendingPermissionResult
        pendingPermissionResult = null
        if (callback == null) {
            return true
        }

        val granted = (grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED) ||
            hasCameraPermission()

        val state = when {
            granted -> {
                activeView?.ensureCameraStarted()
                PERMISSION_GRANTED
            }
            grantResults.isEmpty() -> PERMISSION_DENIED
            else -> resolvePermissionState()
        }
        callback.success(state)
        return true
    }

    fun detach() {
        if (isDetached) return
        isDetached = true
        controlChannel.setMethodCallHandler(null)
        framesChannel.setStreamHandler(null)
        eventSink = null

        val pending = pendingPermissionResult
        pendingPermissionResult = null
        if (pending != null) {
            try {
                pending.error("DETACHED", "Activity destroyed before permission result.", null)
            } catch (_: Exception) {
            }
        }

        activeView?.dispose()
        activeView = null
    }

    private fun handleRequestCameraPermission(result: MethodChannel.Result) {
        if (!hasAnyCameraFeature()) {
            result.success(PERMISSION_UNAVAILABLE)
            return
        }
        if (hasCameraPermission()) {
            activeView?.ensureCameraStarted()
            result.success(PERMISSION_GRANTED)
            return
        }
        if (pendingPermissionResult != null) {
            result.error(
                "PERMISSION_REQUEST_IN_PROGRESS",
                "A camera permission request is already in progress.",
                null,
            )
            return
        }

        prefs.edit().putBoolean(KEY_CAMERA_PERMISSION_REQUESTED, true).apply()
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.CAMERA),
            REQUEST_CODE_CAMERA_PERMISSION,
        )
    }

    private fun handleOpenAppSettings(result: MethodChannel.Result) {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.fromParts("package", activity.packageName, null)
        }
        try {
            activity.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun emitFrame(frame: Map<String, Any?>) {
        if (isDetached) return
        eventSink?.success(frame)
    }

    private fun hasAnyCameraFeature(): Boolean {
        return activity.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    }

    private fun hasCameraPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.CAMERA,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun resolvePermissionState(): String {
        if (!hasAnyCameraFeature()) {
            return PERMISSION_UNAVAILABLE
        }
        if (hasCameraPermission()) {
            return PERMISSION_GRANTED
        }
        val wasRequested = prefs.getBoolean(KEY_CAMERA_PERMISSION_REQUESTED, false)
        val shouldShowRationale = ActivityCompat.shouldShowRequestPermissionRationale(
            activity,
            Manifest.permission.CAMERA,
        )
        return if (wasRequested && !shouldShowRationale) {
            PERMISSION_PERMANENTLY_DENIED
        } else {
            PERMISSION_DENIED
        }
    }

    companion object {
        const val VIEW_TYPE = "phylosurf/scanner_preview"
        const val CONTROL_CHANNEL_NAME = "phylosurf/scanner_control"
        const val FRAMES_CHANNEL_NAME = "phylosurf/scanner_frames"

        private const val REQUEST_CODE_CAMERA_PERMISSION = 7101
        private const val PREFS_NAME = "phylosurf_scanner_prefs"
        private const val KEY_CAMERA_PERMISSION_REQUESTED = "camera_permission_requested"

        private const val PERMISSION_GRANTED = "granted"
        private const val PERMISSION_DENIED = "denied"
        private const val PERMISSION_PERMANENTLY_DENIED = "permanentlyDenied"
        private const val PERMISSION_UNAVAILABLE = "unavailable"
    }
}
