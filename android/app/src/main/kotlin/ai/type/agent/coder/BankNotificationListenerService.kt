package ai.type.agent.coder

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Dịch vụ lắng nghe trực tiếp thông báo (Notification) từ ứng dụng VCB Digibank / Vietcombank
 * ngay bên trong Agent Coder Android (KHÔNG sử dụng quyền đọc SMS của thiết bị),
 * chuyển thẳng về webhook https://apiv3.type.vn/v1/payment/bank-sms để lưu vào database trên server API.
 */
class BankNotificationListenerService : NotificationListenerService() {

    private data class CandidateNotification(
        val dedupKeys: List<String>,
        val pkg: String,
        val sender: String,
        val message: String,
        val timestampMs: Long,
        val source: String,
    )

    companion object {
        private const val TAG = "BankNotifListener"
        const val PREFS_NAME = "aitype_bank_listener_prefs"
        const val KEY_ENABLED = "enabled"
        const val KEY_WEBHOOK_URL = "webhook_url"
        const val KEY_WEBHOOK_SECRET = "webhook_secret"
        const val KEY_ALLOWED_SENDERS = "allowed_senders"
        const val KEY_LISTEN_SMS_APPS = "listen_sms_apps"
        const val KEY_LOGS = "forward_logs"
        const val KEY_SYNCED_HASHES = "synced_msg_hashes"
        const val KEY_PENDING_QUEUE = "pending_retry_queue"
        const val DEFAULT_WEBHOOK_URL = "https://apiv3.type.vn/v1/payment/bank-sms"
        const val DEFAULT_ALLOWED_SENDERS = "Vietcombank,VCB,VCB Digibank"

        private val VCB_PACKAGES = setOf(
            "com.vcb",
            "com.vcb.digibank",
            "com.vietcombank.digibank",
            "com.vietcombank.digibiz",
            "com.vcb.mobile",
        )

        private val VCB_WORD_REGEX = Regex("\\bvcb\\b", RegexOption.IGNORE_CASE)
        private val WHITESPACE_REGEX = Regex("\\s+")
        private val executor = Executors.newSingleThreadExecutor()
        private val retryScheduler = Executors.newSingleThreadScheduledExecutor()
        private val recentHashes = ConcurrentHashMap<String, Long>()
        private val prefsLock = Any()
        private const val DEDUP_WINDOW_MS = 120_000L
        private const val MAX_LOCAL_LOGS = 100
        private const val MAX_SYNCED_HASHES = 600
        private const val MAX_PENDING_QUEUE = 100
        private const val MAX_RETRY_ATTEMPTS = 24
        private const val INITIAL_RETRY_DELAY_MS = 15_000L
        private const val MAX_RETRY_DELAY_MS = 300_000L

        @Volatile
        private var scheduledRetryTask: ScheduledFuture<*>? = null

        @Volatile
        private var activeInstance: BankNotificationListenerService? = null

        fun isEnabled(context: Context): Boolean {
            return context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getBoolean(KEY_ENABLED, false)
        }

        fun isIgnoringBatteryOptimizations(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
            return try {
                val pm = context.applicationContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false
            } catch (_: Exception) {
                false
            }
        }

        fun getPendingRetryCount(context: Context): Int {
            synchronized(prefsLock) {
                val raw = context.applicationContext
                    .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .getString(KEY_PENDING_QUEUE, "[]") ?: "[]"
                return try {
                    JSONArray(raw).length()
                } catch (_: Exception) {
                    0
                }
            }
        }

        private fun isRetryableFailure(httpCode: Int): Boolean {
            return httpCode == 0 || httpCode == 408 || httpCode == 429 || httpCode >= 500
        }

        private fun computeRetryBackoffMs(attempts: Int): Long {
            val shift = (attempts - 1).coerceIn(0, 5)
            return minOf(MAX_RETRY_DELAY_MS, INITIAL_RETRY_DELAY_MS * (1L shl shift))
        }

        private fun enqueuePendingRetry(
            context: Context,
            dedupKey: String,
            pkg: String,
            sender: String,
            message: String,
            timestampMs: Long,
            source: String,
            lastError: String,
        ) {
            val appCtx = context.applicationContext
            var delayMs = INITIAL_RETRY_DELAY_MS
            synchronized(prefsLock) {
                try {
                    val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    val arr = JSONArray(prefs.getString(KEY_PENDING_QUEUE, "[]") ?: "[]")
                    var foundIndex = -1
                    for (i in 0 until arr.length()) {
                        val obj = arr.optJSONObject(i) ?: continue
                        if (obj.optString("key", "") == dedupKey) {
                            foundIndex = i
                            break
                        }
                    }

                    val now = System.currentTimeMillis()
                    if (foundIndex >= 0) {
                        val existing = arr.getJSONObject(foundIndex)
                        val attempts = existing.optInt("attempts", 1) + 1
                        delayMs = computeRetryBackoffMs(attempts)
                        existing.put("attempts", attempts)
                        existing.put("nextAttemptAt", now + delayMs)
                        existing.put("lastError", lastError.take(200))
                    } else {
                        val entry = JSONObject().apply {
                            put("key", dedupKey)
                            put("pkg", pkg)
                            put("sender", sender)
                            put("message", message)
                            put("timestampMs", timestampMs)
                            put("source", source)
                            put("attempts", 1)
                            put("nextAttemptAt", now + delayMs)
                            put("lastError", lastError.take(200))
                        }
                        if (arr.length() >= MAX_PENDING_QUEUE) {
                            val trimmed = JSONArray()
                            val startIdx = (arr.length() - MAX_PENDING_QUEUE + 1).coerceAtLeast(0)
                            for (i in startIdx until arr.length()) {
                                trimmed.put(arr.get(i))
                            }
                            trimmed.put(entry)
                            prefs.edit().putString(KEY_PENDING_QUEUE, trimmed.toString()).apply()
                        } else {
                            arr.put(entry)
                            prefs.edit().putString(KEY_PENDING_QUEUE, arr.toString()).apply()
                        }
                    }
                    if (foundIndex >= 0) {
                        prefs.edit().putString(KEY_PENDING_QUEUE, arr.toString()).apply()
                    }
                } catch (e: Exception) {
                    Log.e(TAG, "enqueuePendingRetry error: ${e.message}")
                }
            }
            BankListenerKeepAliveService.updateNotificationIfRunning(appCtx)
            scheduleQueueFlush(appCtx, delayMs)
        }

        private fun scheduleQueueFlush(context: Context, delayMs: Long) {
            val appCtx = context.applicationContext
            val safeDelay = delayMs.coerceIn(3_000L, MAX_RETRY_DELAY_MS)
            try {
                scheduledRetryTask?.cancel(false)
                scheduledRetryTask = retryScheduler.schedule(
                    { flushPendingQueueAsync(appCtx) },
                    safeDelay,
                    TimeUnit.MILLISECONDS,
                )
            } catch (e: Exception) {
                Log.w(TAG, "scheduleQueueFlush failed: ${e.message}")
            }
        }

        fun flushPendingQueueAsync(
            context: Context,
            forceImmediate: Boolean = false,
            onDone: ((Map<String, Any>) -> Unit)? = null,
        ) {
            val appCtx = context.applicationContext
            executor.execute {
                val snapshot = mutableListOf<JSONObject>()
                synchronized(prefsLock) {
                    val raw = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        .getString(KEY_PENDING_QUEUE, "[]") ?: "[]"
                    try {
                        val arr = JSONArray(raw)
                        for (i in 0 until arr.length()) {
                            arr.optJSONObject(i)?.let { snapshot.add(it) }
                        }
                    } catch (_: Exception) {}
                }

                if (snapshot.isEmpty()) {
                    BankListenerKeepAliveService.updateNotificationIfRunning(appCtx)
                    onDone?.invoke(
                        mapOf(
                            "ok" to true,
                            "flushed" to 0,
                            "remaining" to 0,
                            "status" to getStatusMap(appCtx),
                        )
                    )
                    return@execute
                }

                val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val secret = (prefs.getString(KEY_WEBHOOK_SECRET, "") ?: "").trim()
                if (secret.isEmpty()) {
                    onDone?.invoke(
                        mapOf(
                            "ok" to false,
                            "flushed" to 0,
                            "remaining" to snapshot.size,
                            "error" to "Chưa có khóa X-Bank-Webhook-Secret.",
                            "status" to getStatusMap(appCtx),
                        )
                    )
                    return@execute
                }

                val now = System.currentTimeMillis()
                val remaining = mutableListOf<JSONObject>()
                var flushed = 0
                var stopBatch = false
                var earliestNextDelay = MAX_RETRY_DELAY_MS

                for (item in snapshot) {
                    val nextAt = item.optLong("nextAttemptAt", 0L)
                    if (stopBatch || (!forceImmediate && nextAt > now)) {
                        remaining.add(item)
                        val waitMs = (nextAt - now).coerceAtLeast(INITIAL_RETRY_DELAY_MS)
                        if (waitMs < earliestNextDelay) earliestNextDelay = waitMs
                        continue
                    }

                    val key = item.optString("key", "")
                    val pkg = item.optString("pkg", "com.VCB")
                    val sender = item.optString("sender", "VCB Digibank")
                    val msg = item.optString("message", "")
                    val ts = item.optLong("timestampMs", now)
                    val src = item.optString("source", "android_vcb_notification")

                    val res = forwardToServerSync(
                        context = appCtx,
                        pkg = pkg,
                        sender = sender,
                        message = msg,
                        timestampMs = ts,
                        source = if (src.endsWith("_retry")) src else "${src}_retry",
                    )
                    val httpCode = (res["httpCode"] as? Int) ?: 0
                    if (res["ok"] == true) {
                        flushed++
                        if (key.isNotEmpty()) {
                            markHashesSynced(appCtx, listOf(key))
                        }
                    } else if (!isRetryableFailure(httpCode)) {
                        if (httpCode == 401 || httpCode == 403) {
                            // Giữ lại hàng đợi khi khóa bí mật chưa đồng bộ đúng
                            item.put("nextAttemptAt", System.currentTimeMillis() + 60_000L)
                            remaining.add(item)
                            stopBatch = true
                        }
                    } else {
                        val attempts = item.optInt("attempts", 1) + 1
                        if (attempts < MAX_RETRY_ATTEMPTS) {
                            val delayMs = if (httpCode == 429) 60_000L else computeRetryBackoffMs(attempts)
                            item.put("attempts", attempts)
                            item.put("nextAttemptAt", System.currentTimeMillis() + delayMs)
                            item.put("lastError", (res["response"] as? String).orEmpty().take(200))
                            remaining.add(item)
                            if (delayMs < earliestNextDelay) earliestNextDelay = delayMs
                        }
                        if (httpCode == 0 || httpCode == 429) {
                            stopBatch = true
                        }
                    }
                }

                synchronized(prefsLock) {
                    val nextArr = JSONArray()
                    for (obj in remaining) nextArr.put(obj)
                    prefs.edit().putString(KEY_PENDING_QUEUE, nextArr.toString()).apply()
                }

                BankListenerKeepAliveService.updateNotificationIfRunning(appCtx)
                if (remaining.isNotEmpty()) {
                    scheduleQueueFlush(appCtx, earliestNextDelay)
                }

                onDone?.invoke(
                    mapOf(
                        "ok" to true,
                        "flushed" to flushed,
                        "remaining" to remaining.size,
                        "status" to getStatusMap(appCtx),
                    )
                )
            }
        }

        fun isPermissionGranted(context: Context): Boolean {
            val enabledListeners = Settings.Secure.getString(
                context.contentResolver,
                "enabled_notification_listeners"
            ) ?: return false
            val expectedComponent = ComponentName(
                context,
                BankNotificationListenerService::class.java
            ).flattenToString()
            return enabledListeners.split(":").any { item ->
                val trimmed = item.trim()
                trimmed.equals(expectedComponent, ignoreCase = true) ||
                    (trimmed.contains(context.packageName, ignoreCase = true) &&
                        trimmed.contains("BankNotificationListenerService", ignoreCase = true))
            }
        }

        fun isServiceConnected(): Boolean = activeInstance != null

        fun requestServiceRebind(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && isPermissionGranted(context)) {
                try {
                    val cn = ComponentName(context, BankNotificationListenerService::class.java)
                    requestRebind(cn)
                } catch (e: Exception) {
                    Log.w(TAG, "requestRebind failed: ${e.message}")
                }
            }
        }

        fun isVcbPackage(pkg: String): Boolean {
            val lower = pkg.lowercase(Locale.ROOT)
            return VCB_PACKAGES.contains(lower) ||
                lower == "com.vcb" ||
                lower.startsWith("com.vcb.") ||
                lower.contains("vietcombank")
        }

        fun isVietcombankTitle(title: String, allowedCsv: String): Boolean {
            val titleLower = title.trim().lowercase(Locale.ROOT)
            if (titleLower.isEmpty()) return false
            if (titleLower.contains("vietcombank") ||
                titleLower.contains("vcb digibank") ||
                titleLower == "vcb" ||
                VCB_WORD_REGEX.containsMatchIn(titleLower)
            ) {
                return true
            }
            val keywords = allowedCsv.split(",")
                .map { it.trim().lowercase(Locale.ROOT) }
                .filter { it.isNotEmpty() }
            for (kw in keywords) {
                if (kw.length <= 3) {
                    val regex = Regex("\\b${Regex.escape(kw)}\\b", RegexOption.IGNORE_CASE)
                    if (titleLower == kw || regex.containsMatchIn(titleLower)) return true
                } else {
                    if (titleLower.contains(kw)) return true
                }
            }
            return false
        }

        private fun normalizeTextForHash(raw: String): String {
            return raw.trim().lowercase(Locale.ROOT).replace(WHITESPACE_REGEX, " ")
        }

        private fun sha256(input: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8))
            return digest.joinToString("") { "%02x".format(it) }
        }

        private fun formatIsoUtc(timestampMs: Long): String {
            val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }
            return fmt.format(Date(timestampMs))
        }

        private fun loadSyncedHashSet(context: Context): LinkedHashSet<String> {
            synchronized(prefsLock) {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val raw = prefs.getString(KEY_SYNCED_HASHES, "[]") ?: "[]"
                val set = LinkedHashSet<String>()
                try {
                    val arr = JSONArray(raw)
                    for (i in 0 until arr.length()) {
                        val v = arr.optString(i, "")
                        if (v.isNotEmpty()) set.add(v)
                    }
                } catch (_: Exception) {}
                return set
            }
        }

        private fun markHashesSynced(context: Context, keys: List<String>) {
            if (keys.isEmpty()) return
            synchronized(prefsLock) {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val existing = loadSyncedHashSet(context)
                val next = JSONArray()
                for (k in keys) {
                    if (k.isNotEmpty()) next.put(k)
                }
                for (k in existing) {
                    if (next.length() >= MAX_SYNCED_HASHES) break
                    if (!keys.contains(k)) next.put(k)
                }
                prefs.edit().putString(KEY_SYNCED_HASHES, next.toString()).apply()
            }
        }

        private fun buildLiveContentKey(message: String, timestampMs: Long): String {
            val bucket = timestampMs / DEDUP_WINDOW_MS
            return sha256("live|$bucket|${normalizeTextForHash(message)}")
        }

        fun getStatusMap(context: Context): Map<String, Any> {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val logsJson = prefs.getString(KEY_LOGS, "[]") ?: "[]"
            val logsList = mutableListOf<Map<String, Any>>()
            try {
                val arr = JSONArray(logsJson)
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    logsList.add(
                        mapOf(
                            "time" to obj.optString("time", ""),
                            "pkg" to obj.optString("pkg", ""),
                            "sender" to obj.optString("sender", ""),
                            "message" to obj.optString("message", ""),
                            "httpCode" to obj.optInt("httpCode", 0),
                            "ok" to obj.optBoolean("ok", false),
                            "response" to obj.optString("response", ""),
                        )
                    )
                }
            } catch (_: Exception) {}

            val secret = prefs.getString(KEY_WEBHOOK_SECRET, "") ?: ""
            val syncedCount = loadSyncedHashSet(context).size
            val pendingRetryCount = getPendingRetryCount(context)
            return mapOf(
                "isAndroid" to true,
                "permissionGranted" to isPermissionGranted(context),
                "serviceConnected" to isServiceConnected(),
                "keepAliveRunning" to BankListenerKeepAliveService.isRunning,
                "batteryOptimizationIgnored" to isIgnoringBatteryOptimizations(context),
                "pendingRetryCount" to pendingRetryCount,
                "enabled" to prefs.getBoolean(KEY_ENABLED, false),
                "webhookUrl" to (prefs.getString(KEY_WEBHOOK_URL, DEFAULT_WEBHOOK_URL) ?: DEFAULT_WEBHOOK_URL),
                "hasSecret" to secret.isNotBlank(),
                "allowedSenders" to (prefs.getString(KEY_ALLOWED_SENDERS, DEFAULT_ALLOWED_SENDERS) ?: DEFAULT_ALLOWED_SENDERS),
                "listenSmsApps" to false,
                "sdkInt" to Build.VERSION.SDK_INT,
                "syncedCount" to syncedCount,
                "logs" to logsList,
            )
        }

        fun saveConfig(
            context: Context,
            enabled: Boolean,
            webhookUrl: String,
            webhookSecret: String?,
            allowedSenders: String,
        ) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val editor = prefs.edit()
                .putBoolean(KEY_ENABLED, enabled)
                .putString(KEY_WEBHOOK_URL, webhookUrl.trim().ifEmpty { DEFAULT_WEBHOOK_URL })
                .putString(KEY_ALLOWED_SENDERS, allowedSenders.trim().ifEmpty { DEFAULT_ALLOWED_SENDERS })
                .putBoolean(KEY_LISTEN_SMS_APPS, false)

            if (webhookSecret != null && webhookSecret.trim().isNotEmpty()) {
                editor.putString(KEY_WEBHOOK_SECRET, webhookSecret.trim())
            }
            editor.apply()

            if (enabled) {
                requestServiceRebind(context)
                BankListenerKeepAliveService.syncState(context)
                flushPendingQueueAsync(context)
            } else {
                BankListenerKeepAliveService.stop(context)
            }
        }

        fun clearLogs(context: Context) {
            synchronized(prefsLock) {
                context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_LOGS, "[]")
                    .apply()
            }
        }

        private fun appendLog(
            context: Context,
            pkg: String,
            sender: String,
            message: String,
            httpCode: Int,
            ok: Boolean,
            response: String,
            timestampMs: Long = System.currentTimeMillis(),
        ) {
            synchronized(prefsLock) {
                try {
                    val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    val existing = JSONArray(prefs.getString(KEY_LOGS, "[]") ?: "[]")
                    val next = JSONArray()
                    val timeStr = SimpleDateFormat("dd/MM HH:mm:ss", Locale.getDefault()).format(Date(timestampMs))

                    val entry = JSONObject().apply {
                        put("time", timeStr)
                        put("pkg", pkg)
                        put("sender", sender.take(80))
                        put("message", message.take(500))
                        put("httpCode", httpCode)
                        put("ok", ok)
                        put("response", response.take(260))
                    }
                    next.put(entry)

                    val maxKeep = MAX_LOCAL_LOGS - 1
                    for (i in 0 until minOf(existing.length(), maxKeep)) {
                        next.put(existing.get(i))
                    }
                    prefs.edit().putString(KEY_LOGS, next.toString()).apply()
                } catch (e: Exception) {
                    Log.e(TAG, "appendLog error: ${e.message}")
                }
            }
        }

        fun forwardToServerSync(
            context: Context,
            pkg: String,
            sender: String,
            message: String,
            timestampMs: Long = System.currentTimeMillis(),
            source: String = "android_vcb_notification",
        ): Map<String, Any> {
            val appCtx = context.applicationContext
            val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val webhookUrl = (prefs.getString(KEY_WEBHOOK_URL, DEFAULT_WEBHOOK_URL) ?: DEFAULT_WEBHOOK_URL).trim()
            val secret = (prefs.getString(KEY_WEBHOOK_SECRET, "") ?: "").trim()

            if (secret.isEmpty()) {
                val err = "Chưa có khóa X-Bank-Webhook-Secret trong bộ nhớ ứng dụng."
                appendLog(appCtx, pkg, sender, message, 0, false, err, timestampMs)
                return mapOf("ok" to false, "httpCode" to 0, "response" to err)
            }

            var httpCode = 0
            var responseBody = ""
            var ok = false
            var wakeLock: PowerManager.WakeLock? = null
            try {
                try {
                    val pm = appCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                    wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "aitype:BankWebhookSend")?.apply {
                        setReferenceCounted(false)
                        acquire(20_000L)
                    }
                } catch (_: Exception) {}

                val conn = (URL(webhookUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 15_000
                    readTimeout = 15_000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                    setRequestProperty("Accept", "application/json")
                    setRequestProperty("X-Bank-Webhook-Secret", secret)
                }

                val body = JSONObject().apply {
                    put("sender", sender)
                    put("message", message)
                    put("receivedAt", formatIsoUtc(timestampMs))
                    put("source", source)
                }.toString()

                OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { writer ->
                    writer.write(body)
                    writer.flush()
                }

                httpCode = conn.responseCode
                val stream = if (httpCode in 200..299) conn.inputStream else conn.errorStream
                if (stream != null) {
                    BufferedReader(InputStreamReader(stream, Charsets.UTF_8)).use { br ->
                        responseBody = br.readText()
                    }
                }
                conn.disconnect()
                ok = httpCode in 200..299
            } catch (e: Exception) {
                responseBody = e.message ?: e.toString()
                Log.e(TAG, "Forward error: $responseBody")
            } finally {
                try {
                    if (wakeLock?.isHeld == true) {
                        wakeLock.release()
                    }
                } catch (_: Exception) {}
            }

            appendLog(appCtx, pkg, sender, message, httpCode, ok, responseBody, timestampMs)
            return mapOf(
                "ok" to ok,
                "httpCode" to httpCode,
                "response" to responseBody,
            )
        }

        fun forwardToServerAsync(
            context: Context,
            pkg: String,
            sender: String,
            message: String,
            timestampMs: Long = System.currentTimeMillis(),
            source: String = "android_vcb_notification",
            onDone: ((Map<String, Any>) -> Unit)? = null,
        ) {
            val appCtx = context.applicationContext
            executor.execute {
                val res = forwardToServerSync(
                    context = appCtx,
                    pkg = pkg,
                    sender = sender,
                    message = message,
                    timestampMs = timestampMs,
                    source = source,
                )
                onDone?.invoke(res)
            }
        }

        private fun handleIncomingNotification(
            context: Context,
            pkg: String,
            sender: String,
            message: String,
            timestampMs: Long,
            source: String,
        ) {
            val cleanMsg = message.trim()
            if (cleanMsg.length < 3) return

            val ramHash = sha256(normalizeTextForHash(cleanMsg))
            val now = System.currentTimeMillis()
            recentHashes.entries.removeIf { now - it.value > DEDUP_WINDOW_MS }
            val prevTs = recentHashes.putIfAbsent(ramHash, now)
            if (prevTs != null && (now - prevTs) <= DEDUP_WINDOW_MS) {
                return
            }

            val liveKey = buildLiveContentKey(cleanMsg, timestampMs)
            val appCtx = context.applicationContext
            Log.i(TAG, "Forwarding Vietcombank notification from $pkg ($sender)")
            executor.execute {
                val res = forwardToServerSync(
                    context = appCtx,
                    pkg = pkg,
                    sender = sender,
                    message = cleanMsg,
                    timestampMs = timestampMs,
                    source = source,
                )
                val httpCode = (res["httpCode"] as? Int) ?: 0
                if (res["ok"] == true) {
                    markHashesSynced(appCtx, listOf(liveKey))
                } else if (isRetryableFailure(httpCode)) {
                    enqueuePendingRetry(
                        context = appCtx,
                        dedupKey = liveKey,
                        pkg = pkg,
                        sender = sender,
                        message = cleanMsg,
                        timestampMs = timestampMs,
                        source = source,
                        lastError = (res["response"] as? String).orEmpty(),
                    )
                }
                BankListenerKeepAliveService.updateNotificationIfRunning(appCtx)
            }
        }

        private fun extractNotificationPair(sbn: StatusBarNotification): Pair<String, String>? {
            val notification = sbn.notification ?: return null
            if ((notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return null
            val extras = notification.extras ?: return null

            val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
            val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
            val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
            val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim().orEmpty()
            val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
                ?.mapNotNull { it?.toString()?.trim() }
                ?.filter { it.isNotEmpty() }
                ?.joinToString(" ")
                .orEmpty()

            val bodyText = when {
                bigText.isNotEmpty() -> bigText
                lines.isNotEmpty() -> lines
                text.isNotEmpty() -> text
                else -> subText
            }
            val fullMessage = when {
                title.isNotEmpty() && bodyText.isNotEmpty() && !bodyText.contains(title, ignoreCase = true) ->
                    "$title: $bodyText"
                bodyText.isNotEmpty() -> bodyText
                else -> title
            }.trim()

            if (fullMessage.length < 3) return null
            return Pair(title, fullMessage)
        }

        /**
         * Quét toàn bộ thông báo (Notification) Vietcombank / VCB Digibank đang có trên thanh trạng thái
         * của thiết bị Android và đẩy lên server API https://apiv3.type.vn/v1/payment/bank-sms.
         * Không đọc SMS của thiết bị.
         */
        fun scanAndSyncActiveNotifications(
            context: Context,
            forceRescan: Boolean = false,
            maxToSend: Int = 60,
            onDone: (Map<String, Any>) -> Unit,
        ) {
            val appCtx = context.applicationContext
            executor.execute {
                val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val secret = (prefs.getString(KEY_WEBHOOK_SECRET, "") ?: "").trim()
                val allowedCsv = prefs.getString(KEY_ALLOWED_SENDERS, DEFAULT_ALLOWED_SENDERS)
                    ?: DEFAULT_ALLOWED_SENDERS
                val notifGranted = isPermissionGranted(appCtx)

                if (secret.isEmpty()) {
                    onDone(
                        mapOf(
                            "ok" to false,
                            "error" to "Chưa đồng bộ khóa X-Bank-Webhook-Secret từ máy chủ. Hãy làm mới cấu hình trước.",
                            "notificationPermissionGranted" to notifGranted,
                            "serviceConnected" to isServiceConnected(),
                            "status" to getStatusMap(appCtx),
                        )
                    )
                    return@execute
                }

                if (!notifGranted) {
                    onDone(
                        mapOf(
                            "ok" to false,
                            "error" to "Chưa cấp quyền Đọc thông báo cho AI Type Agent.",
                            "notificationPermissionGranted" to false,
                            "serviceConnected" to false,
                            "status" to getStatusMap(appCtx),
                        )
                    )
                    return@execute
                }

                val service = activeInstance
                if (service == null) {
                    requestServiceRebind(appCtx)
                    onDone(
                        mapOf(
                            "ok" to false,
                            "error" to "Dịch vụ đọc thông báo chưa được Android gắn kết. Hãy vào Cài đặt quyền thông báo, tắt rồi bật lại cho AI Type Agent.",
                            "notificationPermissionGranted" to true,
                            "serviceConnected" to false,
                            "status" to getStatusMap(appCtx),
                        )
                    )
                    return@execute
                }

                val syncedSet = if (forceRescan) LinkedHashSet() else loadSyncedHashSet(appCtx)
                val toSend = mutableListOf<CandidateNotification>()
                val batchSeenKeys = HashSet<String>()
                var totalScanned = 0
                var matchedVcb = 0
                var skippedAlreadySynced = 0

                try {
                    val activeList = service.activeNotifications ?: emptyArray()
                    for (sbn in activeList) {
                        val pkg = sbn.packageName ?: continue
                        if (pkg == appCtx.packageName) continue
                        totalScanned++

                        val pair = extractNotificationPair(sbn) ?: continue
                        val (title, fullMessage) = pair
                        val isVcb = isVcbPackage(pkg)
                        val matched = isVcb || isVietcombankTitle(title, allowedCsv)
                        if (!matched) continue
                        matchedVcb++

                        val postTime = if (sbn.postTime > 0) sbn.postTime else System.currentTimeMillis()
                        val liveKey = buildLiveContentKey(fullMessage, postTime)
                        val notifKey = sha256("notif|${sbn.key}|$postTime|${normalizeTextForHash(fullMessage)}")
                        if (!forceRescan && (syncedSet.contains(liveKey) || syncedSet.contains(notifKey))) {
                            skippedAlreadySynced++
                            continue
                        }
                        if (!batchSeenKeys.add(liveKey)) continue

                        if (toSend.size < maxToSend.coerceIn(1, 100)) {
                            toSend.add(
                                CandidateNotification(
                                    dedupKeys = listOf(notifKey, liveKey),
                                    pkg = pkg,
                                    sender = if (isVcb) "VCB Digibank" else title.ifBlank { "Vietcombank" },
                                    message = fullMessage,
                                    timestampMs = postTime,
                                    source = "android_active_notification",
                                )
                            )
                        }
                    }
                } catch (e: Exception) {
                    onDone(
                        mapOf(
                            "ok" to false,
                            "error" to "Lỗi đọc thông báo đang hiển thị: ${e.message}",
                            "notificationPermissionGranted" to true,
                            "serviceConnected" to isServiceConnected(),
                            "status" to getStatusMap(appCtx),
                        )
                    )
                    return@execute
                }

                val ordered = toSend.sortedBy { it.timestampMs }
                var syncedNow = 0
                var failedCount = 0
                var rateLimited = false
                var lastServerError = ""

                for ((index, item) in ordered.withIndex()) {
                    val res = forwardToServerSync(
                        context = appCtx,
                        pkg = item.pkg,
                        sender = item.sender,
                        message = item.message,
                        timestampMs = item.timestampMs,
                        source = item.source,
                    )
                    val httpCode = (res["httpCode"] as? Int) ?: 0
                    if (res["ok"] == true) {
                        syncedNow++
                        markHashesSynced(appCtx, item.dedupKeys)
                    } else {
                        failedCount++
                        lastServerError = (res["response"] as? String).orEmpty()
                        if (isRetryableFailure(httpCode)) {
                            enqueuePendingRetry(
                                context = appCtx,
                                dedupKey = item.dedupKeys.firstOrNull() ?: buildLiveContentKey(item.message, item.timestampMs),
                                pkg = item.pkg,
                                sender = item.sender,
                                message = item.message,
                                timestampMs = item.timestampMs,
                                source = item.source,
                                lastError = lastServerError,
                            )
                        }
                        if (httpCode == 429) {
                            rateLimited = true
                            break
                        }
                        if (httpCode == 401 || httpCode == 403) {
                            break
                        }
                    }
                    if (index < ordered.lastIndex) {
                        try {
                            Thread.sleep(100)
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                }

                val remainingPending = (matchedVcb - skippedAlreadySynced - syncedNow - failedCount).coerceAtLeast(0)
                val finalError = when {
                    rateLimited -> "Máy chủ giới hạn tần suất tạm thời (HTTP 429). Đã lưu $syncedNow thông báo, hãy thử lại sau vài phút."
                    failedCount > 0 && syncedNow == 0 -> lastServerError.ifBlank { "Gửi thông báo lên máy chủ thất bại." }
                    else -> ""
                }

                onDone(
                    mapOf(
                        "ok" to (finalError.isEmpty() || syncedNow > 0),
                        "totalScanned" to totalScanned,
                        "matchedVcb" to matchedVcb,
                        "syncedCount" to syncedNow,
                        "skippedAlreadySynced" to skippedAlreadySynced,
                        "failedCount" to failedCount,
                        "remainingPending" to remainingPending,
                        "rateLimited" to rateLimited,
                        "notificationPermissionGranted" to true,
                        "serviceConnected" to isServiceConnected(),
                        "error" to finalError,
                        "status" to getStatusMap(appCtx),
                    )
                )
            }
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        activeInstance = this
        Log.i(TAG, "BankNotificationListenerService connected")
        BankListenerKeepAliveService.syncState(applicationContext)
        BankListenerKeepAliveService.updateNotificationIfRunning(applicationContext)
        flushPendingQueueAsync(applicationContext)
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        if (activeInstance === this) {
            activeInstance = null
        }
        Log.i(TAG, "BankNotificationListenerService disconnected")
        BankListenerKeepAliveService.updateNotificationIfRunning(applicationContext)
        if (isEnabled(applicationContext)) {
            requestServiceRebind(applicationContext)
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        val pkg = sbn.packageName ?: return
        if (pkg == packageName) return

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_ENABLED, false)) return
        val secret = (prefs.getString(KEY_WEBHOOK_SECRET, "") ?: "").trim()
        if (secret.isEmpty()) return

        val pair = extractNotificationPair(sbn) ?: return
        val (title, fullMessage) = pair

        val isVcbApp = isVcbPackage(pkg)
        val allowedCsv = prefs.getString(KEY_ALLOWED_SENDERS, DEFAULT_ALLOWED_SENDERS) ?: DEFAULT_ALLOWED_SENDERS
        val sender: String = when {
            isVcbApp -> "VCB Digibank"
            isVietcombankTitle(title, allowedCsv) -> title.ifBlank { "Vietcombank" }
            else -> return
        }

        val postTime = if (sbn.postTime > 0) sbn.postTime else System.currentTimeMillis()
        handleIncomingNotification(
            context = this,
            pkg = pkg,
            sender = sender,
            message = fullMessage,
            timestampMs = postTime,
            source = "android_vcb_notification",
        )
    }
}
