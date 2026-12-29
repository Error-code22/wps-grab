package com.errorcode22.wps_grab

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

/**
 * Native glue for the Flutter app:
 *  - receives WPS/KDocs links (VIEW intents + "Share to WPS Grab" text)
 *  - "Open with..." chooser via FileProvider
 *  - "Save to Downloads" (MediaStore on Android 10+, legacy path with permission before)
 *  - share sheet
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingSaveBytes: ByteArray? = null
    private var pendingSaveName: String? = null
    private var pendingSaveResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialIntent" -> result.success(intentText(intent))
                "openWith" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    if (bytes == null || name == null) {
                        result.error("bad_args", "Missing file data", null)
                    } else {
                        try {
                            result.success(openWith(bytes, name, call.argument<String>("mime")))
                        } catch (e: Exception) {
                            result.error("open_failed", e.message, null)
                        }
                    }
                }
                "shareFile" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    if (bytes == null || name == null) {
                        result.error("bad_args", "Missing file data", null)
                    } else {
                        try {
                            result.success(shareFile(bytes, name, call.argument<String>("mime")))
                        } catch (e: Exception) {
                            result.error("share_failed", e.message, null)
                        }
                    }
                }
                "saveToDownloads" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                    val mime = call.argument<String>("mime") ?: "application/octet-stream"
                    if (bytes == null || name == null) {
                        result.error("bad_args", "Missing file data", null)
                        return@setMethodCallHandler
                    }
                    handleSave(bytes, safeName(name), mime, result)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val text = intentText(intent) ?: return
        channel?.invokeMethod("onIntent", text)
    }

    private fun intentText(i: Intent?): String? {
        if (i == null) return null
        return when (i.action) {
            Intent.ACTION_VIEW -> i.dataString
            Intent.ACTION_SEND -> i.getStringExtra(Intent.EXTRA_TEXT)
            else -> null
        }
    }

    private fun safeName(name: String): String {
        val clean = name
            .replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001F]"), "_")
            .trim()
            .trim('.')
            .take(150)
        return clean.ifEmpty { "document.bin" }
    }

    private fun uriFor(bytes: ByteArray, name: String): Uri {
        val dir = File(cacheDir, "grabbed")
        if (!dir.exists()) dir.mkdirs()
        val file = File(dir, safeName(name))
        file.writeBytes(bytes)
        return FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
    }

    private fun openWith(bytes: ByteArray, name: String, mimeArg: String?): Boolean {
        val mime = mimeArg ?: "application/octet-stream"
        val uri = uriFor(bytes, name)
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            clipData = ClipData.newRawUri(name, uri)
        }
        return try {
            startActivity(Intent.createChooser(view, "Open with"))
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    private fun shareFile(bytes: ByteArray, name: String, mimeArg: String?): Boolean {
        val mime = mimeArg ?: "application/octet-stream"
        val uri = uriFor(bytes, name)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, name)
            clipData = ClipData.newRawUri(name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return try {
            startActivity(Intent.createChooser(send, "Share $name"))
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    private fun handleSave(bytes: ByteArray, name: String, mime: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                result.success(saveModern(bytes, name, mime))
            } catch (e: Exception) {
                result.error("save_failed", e.message, null)
            }
            return
        }
        if (checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED) {
            try {
                result.success(saveLegacy(bytes, name))
            } catch (e: Exception) {
                result.error("save_failed", e.message, null)
            }
            return
        }
        pendingSaveBytes = bytes
        pendingSaveName = name
        pendingSaveResult = result
        requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), REQ_WRITE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_WRITE) return
        val bytes = pendingSaveBytes
        val name = pendingSaveName
        val result = pendingSaveResult
        pendingSaveBytes = null
        pendingSaveName = null
        pendingSaveResult = null
        if (bytes == null || name == null || result == null) return
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            try {
                result.success(saveLegacy(bytes, name))
            } catch (e: Exception) {
                result.error("save_failed", e.message, null)
            }
        } else {
            result.error(
                "permission_denied",
                "Storage permission is needed to save into Downloads on this Android version",
                null,
            )
        }
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun saveModern(bytes: ByteArray, name: String, mime: String): String {
        val resolver = contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/WPS Grab")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IOException("Could not create a Downloads entry")
        try {
            val out = resolver.openOutputStream(uri) ?: throw IOException("Could not open the output file")
            out.use { it.write(bytes) }
            val done = ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }
            resolver.update(uri, done, null, null)
        } catch (e: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
            throw e
        }
        // MediaStore may de-duplicate the name (name (1).docx) - report what was really saved.
        var saved = name
        resolver.query(uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0)?.let { saved = it }
        }
        return "${Environment.DIRECTORY_DOWNLOADS}/WPS Grab/$saved"
    }

    @Suppress("DEPRECATION")
    private fun saveLegacy(bytes: ByteArray, name: String): String {
        val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "WPS Grab")
        if (!dir.exists()) dir.mkdirs()
        var out = File(dir, name)
        if (out.exists()) {
            val dot = name.lastIndexOf('.')
            val stem = if (dot > 0) name.substring(0, dot) else name
            val ext = if (dot > 0) name.substring(dot) else ""
            var n = 1
            while (out.exists()) {
                out = File(dir, "$stem ($n)$ext")
                n++
            }
        }
        out.writeBytes(bytes)
        return "${Environment.DIRECTORY_DOWNLOADS}/WPS Grab/${out.name}"
    }

    companion object {
        private const val CHANNEL = "wps_grab/native"
        private const val REQ_WRITE = 4201
    }
}
