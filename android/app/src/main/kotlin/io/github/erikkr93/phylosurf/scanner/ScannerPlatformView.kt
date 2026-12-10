package io.github.erikkr93.phylosurf.scanner

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Size
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import androidx.annotation.OptIn
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal class ScannerPlatformView(
    private val context: Context,
    private val lifecycleOwner: LifecycleOwner,
    private val onViewDisposed: (ScannerPlatformView) -> Unit,
    private val emitFrame: (Map<String, Any?>) -> Unit,
) : PlatformView {

    private val rootView = FrameLayout(context).apply {
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
    }

    private val previewView = PreviewView(context).apply {
        layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        )
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        scaleType = PreviewView.ScaleType.FILL_CENTER
    }

    private val freezeImageView = ImageView(context).apply {
        layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        )
        scaleType = ImageView.ScaleType.FIT_XY
        visibility = View.GONE
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val analysisExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val textRecognizer: TextRecognizer =
        TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)

    @Volatile
    private var isPaused = false

    @Volatile
    private var isProcessing = false

    @Volatile
    private var isDisposed = false

    @Volatile
    private var isFrontCamera = false

    private var lastAnalyzeStartMs = 0L
    private var cameraProvider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var isCameraBound = false
    private var isBindingInProgress = false

    init {
        rootView.addView(previewView)
        rootView.addView(freezeImageView)
        ensureCameraStarted()
    }

    override fun getView(): View = rootView

    fun ensureCameraStarted() {
        if (isDisposed || isCameraBound || isBindingInProgress) return
        if (!hasCameraPermission() || !hasAnyCameraHardware()) return

        isBindingInProgress = true
        val providerFuture = ProcessCameraProvider.getInstance(context)
        providerFuture.addListener(
            {
                isBindingInProgress = false
                if (isDisposed || isCameraBound) return@addListener
                if (!hasCameraPermission()) return@addListener

                val provider = try {
                    providerFuture.get()
                } catch (_: Exception) {
                    return@addListener
                }
                cameraProvider = provider
                bindUseCases(provider)
            },
            ContextCompat.getMainExecutor(context),
        )
    }

    private fun hasCameraPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.CAMERA,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasAnyCameraHardware(): Boolean {
        return context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    }

    private fun bindUseCases(provider: ProcessCameraProvider) {
        val (selector, frontActive) = when {
            hasCameraSafe(provider, CameraSelector.DEFAULT_BACK_CAMERA) ->
                CameraSelector.DEFAULT_BACK_CAMERA to false
            hasCameraSafe(provider, CameraSelector.DEFAULT_FRONT_CAMERA) ->
                CameraSelector.DEFAULT_FRONT_CAMERA to true
            else -> return
        }
        isFrontCamera = frontActive

        val preview = Preview.Builder()
            .build()
            .also { it.surfaceProvider = previewView.surfaceProvider }

        val resolutionSelector = ResolutionSelector.Builder()
            .setResolutionStrategy(
                ResolutionStrategy(
                    Size(1280, 960),
                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                ),
            )
            .build()

        val imageAnalysis = ImageAnalysis.Builder()
            .setResolutionSelector(resolutionSelector)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
            .also { analysis ->
                analysis.setAnalyzer(analysisExecutor) { imageProxy ->
                    analyzeImage(imageProxy)
                }
            }

        try {
            provider.unbindAll()
            camera = provider.bindToLifecycle(
                lifecycleOwner,
                selector,
                preview,
                imageAnalysis,
            )
            isCameraBound = true
        } catch (_: Exception) {
            camera = null
            isCameraBound = false
        }
    }

    private fun hasCameraSafe(
        provider: ProcessCameraProvider,
        selector: CameraSelector,
    ): Boolean {
        return try {
            provider.hasCamera(selector)
        } catch (_: Exception) {
            false
        }
    }

    @OptIn(markerClass = [ExperimentalGetImage::class])
    private fun analyzeImage(imageProxy: ImageProxy) {
        if (isDisposed || isPaused || isProcessing) {
            imageProxy.close()
            return
        }

        val nowElapsedMs = SystemClock.elapsedRealtime()
        if (lastAnalyzeStartMs != 0L && nowElapsedMs - lastAnalyzeStartMs < MIN_ANALYZE_INTERVAL_MS) {
            imageProxy.close()
            return
        }

        val mediaImage = imageProxy.image
        val rotationDegrees = imageProxy.imageInfo.rotationDegrees
        val imgW = imageProxy.width
        val imgH = imageProxy.height
        if (mediaImage == null || imgW <= 0 || imgH <= 0) {
            imageProxy.close()
            return
        }

        isProcessing = true
        lastAnalyzeStartMs = nowElapsedMs
        val captureTimestampMs = System.currentTimeMillis()
        val mirrorX = isFrontCamera

        try {
            val inputImage = InputImage.fromMediaImage(mediaImage, rotationDegrees)
            textRecognizer.process(inputImage)
                .addOnCompleteListener { task ->
                    try {
                        if (task.isSuccessful && !isDisposed && !isPaused) {
                            val visionText = task.result
                            if (visionText != null) {
                                val framePayload = buildFramePayload(
                                    visionText = visionText,
                                    timestampMs = captureTimestampMs,
                                    imgW = imgW,
                                    imgH = imgH,
                                    rot = rotationDegrees,
                                    mirrorX = mirrorX,
                                )
                                if (framePayload != null) {
                                    mainHandler.post {
                                        if (!isDisposed && !isPaused) {
                                            emitFrame(framePayload)
                                        }
                                    }
                                }
                            }
                        }
                    } finally {
                        isProcessing = false
                        imageProxy.close()
                    }
                }
        } catch (_: Exception) {
            isProcessing = false
            imageProxy.close()
        }
    }

    private fun buildFramePayload(
        visionText: Text,
        timestampMs: Long,
        imgW: Int,
        imgH: Int,
        rot: Int,
        mirrorX: Boolean,
    ): Map<String, Any?>? {
        val viewW = previewView.width
        val viewH = previewView.height
        if (viewW <= 0 || viewH <= 0) return null

        val blocks = visionText.textBlocks.map { block ->
            val lines = block.lines.map { line ->
                val tokens = line.elements.map { element ->
                    mapOf(
                        "text" to element.text,
                        "box" to mapRectToNormalized(
                            rect = element.boundingBox,
                            imgW = imgW,
                            imgH = imgH,
                            rot = rot,
                            viewW = viewW,
                            viewH = viewH,
                            mirrorX = mirrorX,
                        ),
                    )
                }
                mapOf(
                    "text" to line.text,
                    "box" to mapRectToNormalized(
                        rect = line.boundingBox,
                        imgW = imgW,
                        imgH = imgH,
                        rot = rot,
                        viewW = viewW,
                        viewH = viewH,
                        mirrorX = mirrorX,
                    ),
                    "tokens" to tokens,
                )
            }
            mapOf(
                "text" to block.text,
                "box" to mapRectToNormalized(
                    rect = block.boundingBox,
                    imgW = imgW,
                    imgH = imgH,
                    rot = rot,
                    viewW = viewW,
                    viewH = viewH,
                    mirrorX = mirrorX,
                ),
                "lines" to lines,
            )
        }

        return mapOf(
            "timestampMs" to timestampMs,
            "blocks" to blocks,
        )
    }

    private fun mapRectToNormalized(
        rect: Rect?,
        imgW: Int,
        imgH: Int,
        rot: Int,
        viewW: Int,
        viewH: Int,
        mirrorX: Boolean,
    ): Map<String, Double> {
        if (rect == null || imgW <= 0 || imgH <= 0 || viewW <= 0 || viewH <= 0) {
            return zeroBox()
        }
        val uprightW = if (rot == 90 || rot == 270) imgH else imgW
        val uprightH = if (rot == 90 || rot == 270) imgW else imgH
        if (uprightW <= 0 || uprightH <= 0) {
            return zeroBox()
        }

        val scale = maxOf(
            viewW.toFloat() / uprightW.toFloat(),
            viewH.toFloat() / uprightH.toFloat(),
        )
        val offsetX = (viewW.toFloat() - uprightW.toFloat() * scale) * 0.5f
        val offsetY = (viewH.toFloat() - uprightH.toFloat() * scale) * 0.5f

        val rawLeft = ((rect.left.toFloat() * scale + offsetX) / viewW.toFloat()).coerceIn(0f, 1f)
        val rawTop = ((rect.top.toFloat() * scale + offsetY) / viewH.toFloat()).coerceIn(0f, 1f)
        val rawRight = ((rect.right.toFloat() * scale + offsetX) / viewW.toFloat()).coerceIn(0f, 1f)
        val rawBottom = ((rect.bottom.toFloat() * scale + offsetY) / viewH.toFloat()).coerceIn(0f, 1f)

        val mappedLeft = if (mirrorX) (1f - rawRight).coerceIn(0f, 1f) else rawLeft
        val mappedRight = if (mirrorX) (1f - rawLeft).coerceIn(0f, 1f) else rawRight

        val left = minOf(mappedLeft, mappedRight).toDouble()
        val right = maxOf(mappedLeft, mappedRight).toDouble()
        val top = minOf(rawTop, rawBottom).toDouble()
        val bottom = maxOf(rawTop, rawBottom).toDouble()

        return mapOf(
            "left" to left,
            "top" to top,
            "right" to right,
            "bottom" to bottom,
        )
    }

    private fun zeroBox(): Map<String, Double> = mapOf(
        "left" to 0.0,
        "top" to 0.0,
        "right" to 0.0,
        "bottom" to 0.0,
    )

    fun setTorch(enabled: Boolean, result: MethodChannel.Result) {
        val cam = camera
        if (isDisposed || cam == null || !cam.cameraInfo.hasFlashUnit()) {
            result.success(false)
            return
        }
        val future = cam.cameraControl.enableTorch(enabled)
        future.addListener(
            {
                if (isDisposed) {
                    result.success(false)
                    return@addListener
                }
                val succeeded = try {
                    future.get()
                    true
                } catch (_: Exception) {
                    false
                }
                result.success(if (succeeded) enabled else false)
            },
            ContextCompat.getMainExecutor(context),
        )
    }

    fun setPaused(paused: Boolean) {
        if (isDisposed) return
        if (paused) {
            if (isPaused) return
            isPaused = true
            val snapshot = previewView.bitmap
            if (snapshot != null) {
                freezeImageView.setImageBitmap(snapshot)
                freezeImageView.visibility = View.VISIBLE
            } else {
                freezeImageView.setImageDrawable(null)
                freezeImageView.visibility = View.GONE
            }
        } else {
            isPaused = false
            freezeImageView.setImageDrawable(null)
            freezeImageView.visibility = View.GONE
        }
    }

    fun focusAt(normalizedX: Double, normalizedY: Double) {
        val cam = camera
        if (isDisposed || cam == null) return
        if (!normalizedX.isFinite() || !normalizedY.isFinite()) return

        val viewW = previewView.width
        val viewH = previewView.height
        if (viewW <= 0 || viewH <= 0) return

        val clampedX = normalizedX.coerceIn(0.0, 1.0).toFloat()
        val clampedY = normalizedY.coerceIn(0.0, 1.0).toFloat()
        val point = previewView.meteringPointFactory.createPoint(
            clampedX * viewW.toFloat(),
            clampedY * viewH.toFloat(),
        )
        val action = FocusMeteringAction.Builder(
            point,
            FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE,
        ).setAutoCancelDuration(3, TimeUnit.SECONDS).build()
        try {
            cam.cameraControl.startFocusAndMetering(action)
        } catch (_: Exception) {
            // Ignore metering errors on unsupported camera hardware.
        }
    }

    fun setZoom(zoomRatio: Double, result: MethodChannel.Result) {
        val cam = camera
        if (isDisposed || cam == null || !zoomRatio.isFinite()) {
            result.success(null)
            return
        }
        val zoomState = cam.cameraInfo.zoomState.value
        val minZoom = zoomState?.minZoomRatio ?: 1.0f
        val maxZoom = maxOf(minZoom, zoomState?.maxZoomRatio ?: 1.0f)
        val target = zoomRatio.toFloat().coerceIn(minZoom, maxZoom)
        val future = cam.cameraControl.setZoomRatio(target)
        future.addListener(
            {
                try {
                    future.get()
                } catch (_: Exception) {
                }
                result.success(null)
            },
            ContextCompat.getMainExecutor(context),
        )
    }

    override fun dispose() {
        if (isDisposed) return
        isDisposed = true
        isPaused = true
        mainHandler.removeCallbacksAndMessages(null)
        try {
            cameraProvider?.unbindAll()
        } catch (_: Exception) {
        }
        cameraProvider = null
        camera = null
        isCameraBound = false
        freezeImageView.setImageDrawable(null)
        try {
            textRecognizer.close()
        } catch (_: Exception) {
        }
        analysisExecutor.shutdown()
        onViewDisposed(this)
    }

    companion object {
        private const val MIN_ANALYZE_INTERVAL_MS = 260L
    }
}
