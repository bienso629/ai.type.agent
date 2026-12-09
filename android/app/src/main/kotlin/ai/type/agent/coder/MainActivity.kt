package ai.type.agent.coder

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val BANK_LISTENER_CHANNEL = "ai_type_agent/bank_listener"
        private const val MEDIA_SAVER_CHANNEL = "ai_type_agent/media_saver"
        private const val APP_UPDATER_CHANNEL = "ai_type_agent/app_updater"
    }

    override fun onResume() {
        super.onResume()
        BankNotificationListenerService.requestServiceRebind(this)
        BankListenerKeepAliveService.syncState(this)
        BankNotificationListenerService.flushPendingQueueAsync(this)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MEDIA_SAVER_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveFileToPublicStorage" -> {
                    val sourcePath = call.argument<String>("sourcePath") ?: ""
                    val fileName = call.argument<String>("fileName") ?: "download.bin"
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                    val kind = call.argument<String>("kind") ?: "file"
                    val mainHandler = Handler(Looper.getMainLooper())
                    Thread {
                        try {
                            val srcFile = File(sourcePath)
                            if (!srcFile.exists()) {
                                mainHandler.post {
                                    result.success(mapOf("ok" to false, "error" to "Tệp nguồn không tồn tại."))
                                }
                                return@Thread
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                val collectionUri: Uri
                                val relativeDir: String
                                when (kind) {
                                    "image" -> {
                                        collectionUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                                        relativeDir = "${Environment.DIRECTORY_PICTURES}/AI Type Agent"
                                    }
                                    "video" -> {
                                        collectionUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                                        relativeDir = "${Environment.DIRECTORY_MOVIES}/AI Type Agent"
                                    }
                                    "audio" -> {
                                        collectionUri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                                        relativeDir = "${Environment.DIRECTORY_MUSIC}/AI Type Agent"
                                    }
                                    else -> {
                                        collectionUri = MediaStore.Downloads.EXTERNAL_CONTENT_URI
                                        relativeDir = "${Environment.DIRECTORY_DOWNLOADS}/AI Type Agent"
                                    }
                                }
                                val values = ContentValues().apply {
                                    put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                                    put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                                    put(MediaStore.MediaColumns.RELATIVE_PATH, relativeDir)
                                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                                }
                                val resolver = applicationContext.contentResolver
                                val insertedUri = resolver.insert(collectionUri, values)
                                if (insertedUri == null) {
                                    mainHandler.post {
                                        result.success(mapOf("ok" to false, "error" to "Không tạo được bản ghi MediaStore."))
                                    }
                                    return@Thread
                                }
                                try {
                                    FileInputStream(srcFile).use { input ->
                                        resolver.openOutputStream(insertedUri)?.use { output ->
                                            input.copyTo(output, 64 * 1024)
                                            output.flush()
                                        } ?: throw IllegalStateException("Không mở được luồng ghi MediaStore.")
                                    }
                                    val doneValues = ContentValues().apply {
                                        put(MediaStore.MediaColumns.IS_PENDING, 0)
                                    }
                                    resolver.update(insertedUri, doneValues, null, null)
                                    mainHandler.post {
                                        result.success(
                                            mapOf(
                                                "ok" to true,
                                                "uri" to insertedUri.toString(),
                                                "displayPath" to "$relativeDir/$fileName",
                                            )
                                        )
                                    }
                                } catch (e: Exception) {
                                    try {
                                        resolver.delete(insertedUri, null, null)
                                    } catch (_: Exception) {}
                                    mainHandler.post {
                                        result.success(mapOf("ok" to false, "error" to (e.message ?: "Lỗi ghi tệp.")))
                                    }
                                }
                            } else {
                                @Suppress("DEPRECATION")
                                val pubDir = File(
                                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                                    "AI Type Agent"
                                )
                                if (!pubDir.exists()) pubDir.mkdirs()
                                val destFile = File(pubDir, fileName)
                                FileInputStream(srcFile).use { input ->
                                    FileOutputStream(destFile).use { output ->
                                        input.copyTo(output, 64 * 1024)
                                        output.flush()
                                    }
                                }
                                MediaScannerConnection.scanFile(
                                    applicationContext,
                                    arrayOf(destFile.absolutePath),
                                    arrayOf(mimeType),
                                    null
                                )
                                mainHandler.post {
                                    result.success(
                                        mapOf(
                                            "ok" to true,
                                            "uri" to destFile.absolutePath,
                                            "displayPath" to destFile.absolutePath,
                                        )
                                    )
                                }
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.success(mapOf("ok" to false, "error" to (e.message ?: "Lỗi lưu tệp.")))
                            }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            BANK_LISTENER_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getStatus" -> {
                    result.success(BankNotificationListenerService.getStatusMap(this))
                }

                "openNotificationSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("OPEN_SETTINGS_ERR", e.message, null)
                    }
                }

                "openAppDetailsSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("OPEN_APP_DETAILS_ERR", e.message, null)
                    }
                }

                "requestIgnoreBatteryOptimizations" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                        result.success(true)
                    } else {
                        try {
                            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            try {
                                val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(fallback)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("BATTERY_OPT_ERR", e.message, null)
                            }
                        }
                    }
                }

                "requestPostNotificationsPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val granted = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                            PackageManager.PERMISSION_GRANTED
                        if (!granted) {
                            try {
                                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 42021)
                            } catch (_: Exception) {}
                        }
                        result.success(granted)
                    } else {
                        result.success(true)
                    }
                }

                "flushPendingQueue" -> {
                    val mainHandler = Handler(Looper.getMainLooper())
                    BankNotificationListenerService.flushPendingQueueAsync(
                        context = this,
                        forceImmediate = true,
                    ) { resMap ->
                        mainHandler.post {
                            result.success(resMap)
                        }
                    }
                }

                "saveConfig" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val webhookUrl = call.argument<String>("webhookUrl")
                        ?: BankNotificationListenerService.DEFAULT_WEBHOOK_URL
                    val webhookSecret = call.argument<String>("webhookSecret")
                    val allowedSenders = call.argument<String>("allowedSenders")
                        ?: BankNotificationListenerService.DEFAULT_ALLOWED_SENDERS

                    BankNotificationListenerService.saveConfig(
                        context = this,
                        enabled = enabled,
                        webhookUrl = webhookUrl,
                        webhookSecret = webhookSecret,
                        allowedSenders = allowedSenders,
                    )
                    result.success(BankNotificationListenerService.getStatusMap(this))
                }

                "clearLogs" -> {
                    BankNotificationListenerService.clearLogs(this)
                    result.success(true)
                }

                "scanAndSyncVietcombank" -> {
                    val forceRescan = call.argument<Boolean>("forceRescan") ?: false
                    val maxToSend = call.argument<Int>("limit") ?: 60
                    val mainHandler = Handler(Looper.getMainLooper())
                    BankNotificationListenerService.scanAndSyncActiveNotifications(
                        context = this,
                        forceRescan = forceRescan,
                        maxToSend = maxToSend,
                    ) { resMap ->
                        mainHandler.post {
                            result.success(resMap)
                        }
                    }
                }

                "sendTestForward" -> {
                    val sender = call.argument<String>("sender") ?: "VCB Digibank"
                    val message = call.argument<String>("message") ?: ""
                    if (message.isBlank()) {
                        result.error("EMPTY_MSG", "Nội dung kiểm thử không được để trống.", null)
                        return@setMethodCallHandler
                    }
                    val mainHandler = Handler(Looper.getMainLooper())
                    BankNotificationListenerService.forwardToServerAsync(
                        context = this,
                        pkg = "com.VCB",
                        sender = sender,
                        message = message,
                    ) { resMap ->
                        mainHandler.post {
                            result.success(resMap)
                        }
                    }
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            APP_UPDATER_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getInstalledVersion" -> {
                    try {
                        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(
                                packageName,
                                PackageManager.PackageInfoFlags.of(0)
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            pkgInfo.versionCode.toLong()
                        }
                        val canInstall = Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                            packageManager.canRequestPackageInstalls()
                        val primaryAbi = if (Build.SUPPORTED_ABIS.isNotEmpty()) {
                            Build.SUPPORTED_ABIS[0]
                        } else {
                            "unknown"
                        }
                        result.success(
                            mapOf(
                                "versionName" to (pkgInfo.versionName ?: "1.0.0"),
                                "versionCode" to versionCode,
                                "packageName" to packageName,
                                "lastUpdateTimeMs" to pkgInfo.lastUpdateTime,
                                "abi" to primaryAbi,
                                "canRequestPackageInstalls" to canInstall,
                            )
                        )
                    } catch (e: Exception) {
                        result.error("VERSION_ERR", e.message, null)
                    }
                }

                "canRequestPackageInstalls" -> {
                    val canInstall = Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                        packageManager.canRequestPackageInstalls()
                    result.success(canInstall)
                }

                "openUnknownSourcesSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                        } else {
                            val intent = Intent(Settings.ACTION_SECURITY_SETTINGS).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        try {
                            val fallback = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.fromParts("package", packageName, null)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(fallback)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("OPEN_INSTALL_SETTINGS_ERR", e.message, null)
                        }
                    }
                }

                "installApk" -> {
                    val rawPath = call.argument<String>("filePath")?.trim() ?: ""
                    if (rawPath.isEmpty()) {
                        result.success(mapOf("ok" to false, "error" to "Đường dẫn tệp APK trống."))
                        return@setMethodCallHandler
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "needsPermission" to true,
                                "error" to "Cần cấp quyền Cài đặt ứng dụng không xác định cho AI Type Agent.",
                            )
                        )
                        return@setMethodCallHandler
                    }
                    val mainHandler = Handler(Looper.getMainLooper())
                    Thread {
                        try {
                            val srcFile = File(rawPath)
                            if (!srcFile.exists() || !srcFile.isFile || srcFile.length() <= 0L) {
                                mainHandler.post {
                                    result.success(
                                        mapOf(
                                            "ok" to false,
                                            "error" to "Không tìm thấy tệp APK hợp lệ để cài đặt.",
                                        )
                                    )
                                }
                                return@Thread
                            }
                            val updatesDir = File(cacheDir, "app_updates")
                            if (!updatesDir.exists()) updatesDir.mkdirs()

                            val canonicalSrc = srcFile.canonicalPath
                            val canonicalUpdatesDir = updatesDir.canonicalPath
                            val extUpdatesDir = externalCacheDir?.let { File(it, "app_updates") }
                            val canonicalExtUpdatesDir = extUpdatesDir?.canonicalPath
                            val filesUpdatesDir = File(filesDir, "app_updates")
                            val canonicalFilesUpdatesDir = filesUpdatesDir.canonicalPath

                            val targetFile = if (
                                canonicalSrc.startsWith("$canonicalUpdatesDir/") ||
                                (canonicalExtUpdatesDir != null && canonicalSrc.startsWith("$canonicalExtUpdatesDir/")) ||
                                canonicalSrc.startsWith("$canonicalFilesUpdatesDir/")
                            ) {
                                srcFile
                            } else {
                                val copied = File(updatesDir, srcFile.name.ifBlank { "update.apk" })
                                FileInputStream(srcFile).use { input ->
                                    FileOutputStream(copied).use { output ->
                                        input.copyTo(output, 64 * 1024)
                                        output.flush()
                                    }
                                }
                                copied
                            }

                            val apkUri = FileProvider.getUriForFile(
                                applicationContext,
                                "$packageName.fileprovider",
                                targetFile
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(apkUri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)
                                putExtra(Intent.EXTRA_RETURN_RESULT, false)
                            }
                            mainHandler.post {
                                try {
                                    startActivity(installIntent)
                                    result.success(
                                        mapOf(
                                            "ok" to true,
                                            "uri" to apkUri.toString(),
                                            "filePath" to targetFile.absolutePath,
                                        )
                                    )
                                } catch (e: Exception) {
                                    result.success(
                                        mapOf(
                                            "ok" to false,
                                            "error" to (e.message ?: "Không mở được trình cài đặt APK."),
                                        )
                                    )
                                }
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.success(
                                    mapOf(
                                        "ok" to false,
                                        "error" to (e.message ?: "Lỗi chuẩn bị cài đặt APK."),
                                    )
                                )
                            }
                        }
                    }.start()
                }

                "cleanupCachedApks" -> {
                    val keepFilePath = call.argument<String>("keepFilePath")?.trim() ?: ""
                    val mainHandler = Handler(Looper.getMainLooper())
                    Thread {
                        var deleted = 0
                        try {
                            val keepCanonical = if (keepFilePath.isNotEmpty()) {
                                try { File(keepFilePath).canonicalPath } catch (_: Exception) { keepFilePath }
                            } else {
                                ""
                            }
                            val dirs = listOfNotNull(
                                File(cacheDir, "app_updates"),
                                externalCacheDir?.let { File(it, "app_updates") },
                                File(filesDir, "app_updates"),
                            )
                            for (dir in dirs) {
                                if (!dir.exists() || !dir.isDirectory) continue
                                dir.listFiles()?.forEach { f ->
                                    if (f.isFile) {
                                        val cPath = try { f.canonicalPath } catch (_: Exception) { f.absolutePath }
                                        if (keepCanonical.isEmpty() || cPath != keepCanonical) {
                                            if (f.delete()) deleted++
                                        }
                                    }
                                }
                            }
                        } catch (_: Exception) {}
                        mainHandler.post {
                            result.success(mapOf("ok" to true, "deleted" to deleted))
                        }
                    }.start()
                }

                else -> result.notImplemented()
            }
        }
    }
}
