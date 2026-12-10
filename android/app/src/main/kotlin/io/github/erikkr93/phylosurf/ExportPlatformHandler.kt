package io.github.erikkr93.phylosurf

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class ExportPlatformHandler(private val activity: FlutterActivity) {
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor()

    @Volatile
    private var isDetached = false

    private var pendingCreateDocResult: MethodChannel.Result? = null

    fun pickSaveDocumentUri(
        suggestedName: String,
        mimeType: String,
        result: MethodChannel.Result,
    ) {
        if (isDetached) {
            result.success(null)
            return
        }
        if (pendingCreateDocResult != null) {
            result.error(
                "PICKER_IN_PROGRESS",
                "A document save picker is already active.",
                null,
            )
            return
        }

        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_TITLE, suggestedName)
        }
        pendingCreateDocResult = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_CODE_CREATE_DOCUMENT)
        } catch (e: ActivityNotFoundException) {
            pendingCreateDocResult = null
            result.error(
                "NO_DOCUMENT_PICKER",
                e.message ?: "No document save picker available.",
                null,
            )
        } catch (_: Exception) {
            pendingCreateDocResult = null
            result.success(null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_CREATE_DOCUMENT) {
            return false
        }
        val result = pendingCreateDocResult
        pendingCreateDocResult = null
        if (result != null && !isDetached) {
            val uriString = if (resultCode == Activity.RESULT_OK) {
                data?.data?.toString()
            } else {
                null
            }
            result.success(uriString)
        }
        return true
    }

    fun copyFileToContentUri(
        sourcePath: String,
        targetUri: String,
        result: MethodChannel.Result,
    ) {
        if (isDetached || sourcePath.isBlank() || targetUri.isBlank()) {
            result.success(false)
            return
        }

        try {
            ioExecutor.execute {
                val sourceFile = File(sourcePath)
                var copied = false
                try {
                    if (!sourceFile.exists()) {
                        throw IOException("Source export file does not exist.")
                    }
                    val uri = Uri.parse(targetUri)
                    val buffer = ByteArray(64 * 1024)
                    FileInputStream(sourceFile).use { input ->
                        val output = activity.contentResolver.openOutputStream(uri, "wt")
                            ?: throw IOException("Unable to open destination output stream.")
                        output.use { out ->
                            while (true) {
                                val bytesRead = input.read(buffer)
                                if (bytesRead < 0) break
                                if (bytesRead > 0) {
                                    out.write(buffer, 0, bytesRead)
                                }
                            }
                            out.flush()
                        }
                    }
                    copied = true
                } catch (_: Exception) {
                    copied = false
                } finally {
                    runCatching { sourceFile.delete() }
                }

                if (!isDetached) {
                    activity.runOnUiThread {
                        if (!isDetached) {
                            result.success(copied)
                        }
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            result.success(false)
        }
    }

    fun openContentUri(
        uriString: String,
        mimeType: String,
        result: MethodChannel.Result,
    ) {
        if (isDetached || uriString.isBlank() || mimeType.isBlank()) {
            result.success(false)
            return
        }

        try {
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(Uri.parse(uriString), mimeType)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    fun shareExportedFile(
        sourcePath: String,
        fileName: String,
        mimeType: String,
        subject: String?,
        result: MethodChannel.Result,
    ) {
        if (isDetached || sourcePath.isBlank() || mimeType.isBlank()) {
            result.success(false)
            return
        }

        try {
            ioExecutor.execute {
                val sourceFile = File(sourcePath)
                val safeFileName = fileName
                    .trim()
                    .replace(Regex("[^A-Za-z0-9._-]"), "_")
                    .let { if (it.isBlank() || it == "." || it == "..") "cladogram.pdf" else it }

                var stagedFile: File? = null
                try {
                    if (!sourceFile.exists()) {
                        throw IOException("Source export file does not exist.")
                    }
                    val exportDir = File(activity.cacheDir, EXPORT_CACHE_SUBDIR)
                    if (!exportDir.exists()) {
                        exportDir.mkdirs()
                    }
                    val cutoff = System.currentTimeMillis() - STALE_EXPORT_MAX_AGE_MS
                    exportDir.listFiles()?.forEach { child ->
                        if (child.isFile && child.lastModified() < cutoff) {
                            runCatching { child.delete() }
                        }
                    }
                    val destFile = File(exportDir, safeFileName)
                    sourceFile.copyTo(destFile, overwrite = true)
                    stagedFile = destFile
                } catch (_: Exception) {
                    stagedFile = null
                } finally {
                    runCatching { sourceFile.delete() }
                }

                if (isDetached) {
                    return@execute
                }

                activity.runOnUiThread {
                    if (isDetached) {
                        return@runOnUiThread
                    }
                    val destFile = stagedFile
                    if (destFile == null) {
                        result.success(false)
                        return@runOnUiThread
                    }
                    try {
                        val contentUri = FileProvider.getUriForFile(
                            activity,
                            "${activity.packageName}.fileprovider",
                            destFile,
                        )
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = mimeType
                            putExtra(Intent.EXTRA_STREAM, contentUri)
                            if (!subject.isNullOrBlank()) {
                                putExtra(Intent.EXTRA_SUBJECT, subject)
                            }
                            clipData = ClipData.newUri(
                                activity.contentResolver,
                                safeFileName,
                                contentUri,
                            )
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        val chooserTitle = subject?.takeIf { it.isNotBlank() } ?: "Share cladogram"
                        activity.startActivity(Intent.createChooser(sendIntent, chooserTitle))
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            result.success(false)
        }
    }

    fun detach() {
        isDetached = true
        pendingCreateDocResult?.success(null)
        pendingCreateDocResult = null
        ioExecutor.shutdownNow()
    }

    companion object {
        private const val REQUEST_CODE_CREATE_DOCUMENT = 7201
        private const val EXPORT_CACHE_SUBDIR = "exports"
        private const val STALE_EXPORT_MAX_AGE_MS = 24L * 60L * 60L * 1000L
    }
}
