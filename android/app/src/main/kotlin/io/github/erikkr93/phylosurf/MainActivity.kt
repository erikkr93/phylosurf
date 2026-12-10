package io.github.erikkr93.phylosurf

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.github.erikkr93.phylosurf.scanner.ScannerPlugin

class MainActivity : FlutterActivity() {
    private var scannerPlugin: ScannerPlugin? = null
    private var exportHandler: ExportPlatformHandler? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        scannerPlugin?.detach()
        scannerPlugin = ScannerPlugin(this, flutterEngine)
        exportHandler?.detach()
        exportHandler = ExportPlatformHandler(this)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(null)
                    }
                }

                "shareText" -> {
                    val text = call.argument<String>("text")
                    val subject = call.argument<String>("subject")
                    if (text.isNullOrBlank()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val sendIntent = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, text)
                        if (!subject.isNullOrBlank()) {
                            putExtra(Intent.EXTRA_SUBJECT, subject)
                        }
                    }
                    val chooserTitle = subject?.takeIf { it.isNotBlank() } ?: "Share taxon"
                    val chooser = Intent.createChooser(sendIntent, chooserTitle)
                    try {
                        startActivity(chooser)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }

                "pickSaveDocumentUri" -> {
                    val suggestedName = call.argument<String>("suggestedName") ?: ""
                    val mimeType = call.argument<String>("mimeType") ?: ""
                    if (suggestedName.isBlank() || mimeType.isBlank()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    exportHandler?.pickSaveDocumentUri(suggestedName, mimeType, result)
                        ?: result.success(null)
                }

                "copyFileToContentUri" -> {
                    val sourcePath = call.argument<String>("sourcePath") ?: ""
                    val targetUri = call.argument<String>("targetUri") ?: ""
                    exportHandler?.copyFileToContentUri(sourcePath, targetUri, result)
                        ?: result.success(false)
                }

                "openContentUri" -> {
                    val uri = call.argument<String>("uri") ?: ""
                    val mimeType = call.argument<String>("mimeType") ?: ""
                    exportHandler?.openContentUri(uri, mimeType, result)
                        ?: result.success(false)
                }

                "shareExportedFile" -> {
                    val sourcePath = call.argument<String>("sourcePath") ?: ""
                    val fileName = call.argument<String>("fileName") ?: ""
                    val mimeType = call.argument<String>("mimeType") ?: ""
                    val subject = call.argument<String>("subject")
                    exportHandler?.shareExportedFile(
                        sourcePath,
                        fileName,
                        mimeType,
                        subject,
                        result,
                    ) ?: result.success(false)
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (scannerPlugin?.onRequestPermissionsResult(
                requestCode,
                permissions,
                grantResults,
            ) == true
        ) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (exportHandler?.onActivityResult(requestCode, resultCode, data) == true) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        scannerPlugin?.detach()
        scannerPlugin = null
        exportHandler?.detach()
        exportHandler = null
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_NAME = "phylosurf/android_platform"
    }
}
