package dev.localfiles.drop

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {

        companion object {
            // 供 TransferService（同进程）向 Dart 推送下载目录事件的通道。
            @Volatile
            var sharedChannel: MethodChannel? = null

            /// 悬浮球截屏 / 录屏完成：交给 Dart 发给电脑。
            @Volatile var captureTarget: String = ""
            fun notifyCaptured(path: String, video: Boolean, target: String) {
                val channel = sharedChannel ?: return
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    channel.invokeMethod(
                        "onCaptured",
                        mapOf("path" to path, "video" to video, "target" to target),
                    )
                }
            }

            fun notifyDownloaded(path: String, size: Long) {
                val channel = sharedChannel ?: return
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    channel.invokeMethod(
                        "onDownloaded",
                        mapOf("path" to path, "size" to size),
                    )
                }
            }
        }

    private val channelName = "local_file_drop/system"
    private val keyHideRecents = "hide_from_recents"

    /// 像 Clash Meta 一样从“最近任务”里隐藏：后台服务照常运行，
    /// 只是多任务界面里看不到原传的卡片。
    private fun applyHideFromRecents() {
        val hide = TransferService.preferences(this).getBoolean(keyHideRecents, false)
        try {
            val manager = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
            for (task in manager.appTasks) task.setExcludeFromRecents(hide)
        } catch (_: Throwable) {
            // 个别系统不支持时忽略。
        }
    }

    override fun onResume() {
        super.onResume()
        applyHideFromRecents()
    }
    private var calendarRequest: MethodChannel.Result? = null

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != 9261) return
        val result = calendarRequest ?: return
        calendarRequest = null
        if (grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED) readWeek(result)
        else result.error("denied", "未获日历读取权限，课表未变动", null)
    }

    private fun readWeek(result: MethodChannel.Result) {
        Thread {
            try {
                val week = java.util.Calendar.getInstance().apply {
                    add(java.util.Calendar.DATE, -((get(java.util.Calendar.DAY_OF_WEEK) + 5) % 7))
                    set(java.util.Calendar.HOUR_OF_DAY, 0)
                    set(java.util.Calendar.MINUTE, 0)
                    set(java.util.Calendar.SECOND, 0)
                    set(java.util.Calendar.MILLISECOND, 0)
                }
                val start = week.timeInMillis
                week.add(java.util.Calendar.DATE, 7)
                val events = mutableListOf<String>()
                val fmt = java.text.SimpleDateFormat("MM/dd HH:mm", java.util.Locale.CHINA)
                android.provider.CalendarContract.Instances.query(contentResolver, arrayOf("begin","title","allDay"),start,week.timeInMillis-1).use { cursor ->
                    while(cursor != null && cursor.moveToNext()) {
                        val time = fmt.format(java.util.Date(cursor.getLong(0)))
                        val label = if (cursor.getInt(2)==1) time.take(5) + " 全天" else time
                        events.add(label + "  " + (cursor.getString(1) ?: "日程"))
                    }
                }
                runOnUiThread { result.success(events) }
            } catch (e: Exception) { runOnUiThread { result.error("calendar","无法读取日历",null) } }
        }.start()
    }

    private val pickFilesRequest = 9201
    private val pickFolderRequest = 9202
    private val pickImagesRequest = 9205
    private val eduWebViewRequest = 9301
    private var pendingResult: MethodChannel.Result? = null
    private var pendingEduResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val cryptoExecutor = java.util.concurrent.Executors.newFixedThreadPool(4)
    private var previewPlayer: android.media.MediaPlayer? = null

    override fun onDestroy() {
        previewPlayer?.release()
        previewPlayer = null
        cryptoExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ReminderReceiver.bind(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yuanchuan/edu_webview")
            .setMethodCallHandler { call, result ->
                if (call.method != "openAndExtract") {
                    result.notImplemented()
                } else if (pendingEduResult != null) {
                    result.error("BUSY", "已有一个教务窗口正在打开", null)
                } else {
                    pendingEduResult = result
                    try {
                        val intent = Intent(this, EduWebViewActivity::class.java)
                            .putExtra("url", call.argument<String>("url") ?: "http://jwglxt.haut.edu.cn")
                            .putExtra("script", call.argument<String>("script") ?: "")
                        startActivityForResult(intent, eduWebViewRequest)
                    } catch (error: Throwable) {
                        pendingEduResult = null
                        result.error("OPEN_FAILED", error.message ?: "无法打开教务窗口", null)
                    }
                }
            }
        sharedChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        sharedChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "captureTarget" -> {
                    captureTarget = call.arguments as? String ?: ""
                    result.success(null)
                }
                "forgetStream" -> {
                    getSharedPreferences("yuan_stream", MODE_PRIVATE).edit()
                        .remove(call.argument<String>("device")!!).apply()
                    result.success(null)
                }
                "startStream" -> {
                    val args = call.arguments as Map<*, *>
                    Thread {
                        val stream = runCatching {
                            check(android.os.Build.SUPPORTED_64_BIT_ABIS.contains("arm64-v8a") &&
                                android.os.Process.is64Bit()) { "当前仅支持 ARM64 手机串流" }
                            com.limelight.YuanStream.connect(applicationContext,
                                args["device"] as String, args["host"] as String,
                                args["otp"] as String, args["passphrase"] as String,
                                (args["width"] as? Number)?.toInt() ?: 0,
                                (args["height"] as? Number)?.toInt() ?: 0,
                                (args["fps"] as? Number)?.toInt() ?: 0)
                        }
                        runOnUiThread {
                            try {
                                check(!isDestroyed && !isFinishing && hasWindowFocus()) { "请保持原传在前台" }
                                startActivity(stream.getOrThrow())
                                result.success(null)
                            } catch (e: Throwable) {
                                result.error("stream", e.localizedMessage ?: "串流失败", null)
                            }
                        }
                    }.start()
                }
                "aesGcmEncrypt" -> {
                    val plain = call.argument<ByteArray>("plain")
                    val key = call.argument<ByteArray>("key")
                    val nonce = call.argument<ByteArray>("nonce")
                    if (plain == null || key == null || nonce == null || nonce.size != 12) {
                        result.error("BAD_ARGS", "加密参数无效", null)
                    } else {
                        cryptoExecutor.execute {
                            try {
                                val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
                                cipher.init(
                                    javax.crypto.Cipher.ENCRYPT_MODE,
                                    javax.crypto.spec.SecretKeySpec(key, "AES"),
                                    javax.crypto.spec.GCMParameterSpec(128, nonce),
                                )
                                val encrypted = cipher.doFinal(plain)
                                val out = ByteArray(12 + encrypted.size)
                                System.arraycopy(nonce, 0, out, 0, 12)
                                System.arraycopy(encrypted, 0, out, 12, encrypted.size)
                                respond { result.success(out) }
                            } catch (e: Throwable) {
                                respond { result.error("AES_ENCRYPT", e.message, null) }
                            }
                        }
                    }
                }
                "aesGcmDecrypt" -> {
                    val frame = call.argument<ByteArray>("frame")
                    val key = call.argument<ByteArray>("key")
                    if (frame == null || key == null || frame.size < 28) {
                        result.error("BAD_ARGS", "解密参数无效", null)
                    } else {
                        cryptoExecutor.execute {
                            try {
                                val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
                                cipher.init(
                                    javax.crypto.Cipher.DECRYPT_MODE,
                                    javax.crypto.spec.SecretKeySpec(key, "AES"),
                                    javax.crypto.spec.GCMParameterSpec(128, frame, 0, 12),
                                )
                                val plain = cipher.doFinal(frame, 12, frame.size - 12)
                                respond { result.success(plain) }
                            } catch (e: Throwable) {
                                respond { result.error("AES_DECRYPT", e.message, null) }
                            }
                        }
                    }
                }
                "recentDownloads" -> thread {
                    try {
                        val files = recentDownloads()
                        mainHandler.post { result.success(files) }
                    } catch (e: Exception) {
                        mainHandler.post { result.error("downloads", "无法读取最近下载", null) }
                    }
                }
                "pickFiles" -> pickFiles(result)
                "pickImages" -> pickImages(result)
                "pickFolder" -> pickFolder(result)
                "readChunk" -> readChunk(call, result)
                "decodeGb18030" -> {
                    val data = call.argument<ByteArray>("bytes")
                    if (data == null) {
                        result.success(null)
                    } else {
                        try {
                            result.success(String(data, java.nio.charset.Charset.forName("GB18030")))
                        } catch (_: Throwable) {
                            result.success(null)
                        }
                    }
                }
                "hasStorageAccess" -> result.success(hasStorageAccess())
                "requestStorageAccess" -> {
                    requestStorageAccess()
                    result.success(false)
                }
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT >= 33) {
                        ActivityCompat.requestPermissions(this, arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 9203)
                    }
                    result.success(null)
                }
                "startBackgroundService" -> {
                    val intent = Intent(this, TransferService::class.java).setAction(TransferService.actionStart)
                    ContextCompat.startForegroundService(this, intent)
                    result.success(null)
                }
                "stopBackgroundService" -> {
                    stopService(Intent(this, TransferService::class.java))
                    result.success(null)
                }
                "calendarWeek" -> {
                    if (calendarRequest != null) result.error("busy","正在读取日历",null)
                    else if (androidx.core.content.ContextCompat.checkSelfPermission(this, android.Manifest.permission.READ_CALENDAR) == android.content.pm.PackageManager.PERMISSION_GRANTED) readWeek(result)
                    else {
                        calendarRequest = result
                        ActivityCompat.requestPermissions(this, arrayOf(android.Manifest.permission.READ_CALENDAR), 9261)
                    }
                }
                "avoidOverlay" -> {
                    TransferService.avoidOverlay(call.arguments == true)
                    result.success(null)
                }
                "hasOverlayPermission" -> result.success(canDrawOverlay())
                "requestOverlayPermission" -> {
                    requestOverlayPermission()
                    result.success(null)
                }
                "isFloatingWindowEnabled" -> result.success(
                    TransferService.preferences(this).getBoolean(TransferService.keyOverlay, false) && canDrawOverlay()
                )
                "setFloatingWindow" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    if (enabled && !canDrawOverlay()) {
                        result.error("NO_OVERLAY_PERMISSION", "请先允许原传显示在其他应用上层", null)
                    } else {
                        TransferService.preferences(this).edit()
                            .putBoolean(TransferService.keyOverlay, enabled).apply()
                        val action = if (enabled) TransferService.actionOverlayShow else TransferService.actionOverlayHide
                        ContextCompat.startForegroundService(
                            this,
                            Intent(this, TransferService::class.java).setAction(action),
                        )
                        result.success(null)
                    }
                }
                "isBootAutostartEnabled" -> result.success(
                    TransferService.preferences(this).getBoolean(TransferService.keyBootAutostart, false)
                )
                "isHideFromRecents" -> result.success(
                    TransferService.preferences(this).getBoolean(keyHideRecents, false)
                )
                "setHideFromRecents" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    TransferService.preferences(this).edit()
                        .putBoolean(keyHideRecents, enabled).apply()
                    applyHideFromRecents()
                    result.success(null)
                }
                "setBootAutostart" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    TransferService.preferences(this).edit()
                        .putBoolean(TransferService.keyBootAutostart, enabled).apply()
                    result.success(null)
                }
                "updateBackgroundService" -> {
                    val intent = Intent(this, TransferService::class.java)
                        .setAction(TransferService.actionUpdate)
                        .putExtra("text", call.argument<String>("text") ?: "等待传输")
                    startService(intent)
                    result.success(null)
                }
                "installApk" -> installApk(call, result)
                "openPath" -> openPath(call, result)
                "openUri" -> openUri(call, result)
                "thumbnail" -> thumbnail(call, result)
                "showMessageNotification" -> {
                    TransferService.showMessageNotification(
                        this,
                        call.argument<String>("title") ?: "原传",
                        call.argument<String>("body") ?: "",
                        call.argument<String>("imagePath"),
                        call.argument<String>("sound"),
                    )
                    result.success(null)
                }
                "previewSound" -> {
                    val sound = call.argument<String>("sound") ?: "dew"
                    val valid = setOf("dew", "velvet", "kalimba", "chime", "bubble", "felt")
                    if (sound in valid) {
                        try {
                            previewPlayer?.release()
                            previewPlayer = null
                            val resId = resources.getIdentifier(sound, "raw", packageName)
                            if (resId != 0) {
                                previewPlayer = android.media.MediaPlayer.create(this, resId)?.apply {
                                    setOnCompletionListener { player ->
                                        player.release()
                                        if (previewPlayer === player) previewPlayer = null
                                    }
                                    start()
                                }
                            }
                        } catch (_: Throwable) {}
                    }
                    result.success(null)
                }
                "deviceName" -> {
                    val name = try {
                        Settings.Global.getString(contentResolver, "device_name")
                    } catch (_: Throwable) {
                        null
                    }
                    result.success(
                        if (name.isNullOrBlank()) "${Build.MANUFACTURER} ${Build.MODEL}" else name,
                    )
                }
                "scanMedia" -> {
                    val path = call.argument<String>("path")
                    if (path != null) {
                        android.media.MediaScannerConnection.scanFile(
                            this, arrayOf(path), null, null,
                        )
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "local_file_drop/vault_keystore")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "protect" -> {
                        val plain = call.argument<ByteArray>("plaintext")
                        if (plain == null) {
                            result.error("BAD_ARGS", "plaintext required", null)
                        } else {
                            cryptoExecutor.execute {
                                try {
                                    val sealed = VaultKeystore.protect(plain)
                                    respond { result.success(sealed) }
                                } catch (e: Throwable) {
                                    respond { result.error("KEYSTORE_PROTECT", e.message, null) }
                                }
                            }
                        }
                    }
                    "unprotect" -> {
                        val sealed = call.argument<ByteArray>("sealed")
                        if (sealed == null) {
                            result.error("BAD_ARGS", "sealed required", null)
                        } else {
                            cryptoExecutor.execute {
                                try {
                                    val plain = VaultKeystore.unprotect(sealed)
                                    respond { result.success(plain) }
                                } catch (e: Throwable) {
                                    respond { result.error("KEYSTORE_UNPROTECT", e.message, null) }
                                }
                            }
                        }
                    }
                    "deleteKey" -> {
                        cryptoExecutor.execute {
                            try {
                                VaultKeystore.deleteKey()
                                respond { result.success(null) }
                            } catch (e: Throwable) {
                                respond { result.error("KEYSTORE_DELETE", e.message, null) }
                            }
                        }
                    }
                    "isStrongBoxBacked" -> {
                        cryptoExecutor.execute {
                            try {
                                val strongBox = VaultKeystore.isStrongBoxBacked()
                                respond { result.success(strongBox) }
                            } catch (e: Throwable) {
                                respond { result.error("KEYSTORE_INFO", e.message, null) }
                            }
                        }
                    }
                    "setCaptureProtected" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
                                result.success("secure")
                            } else {
                                window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
                                result.success("none")
                            }
                        }
                    }
                    "copyVaultSecret" -> {
                        val text = call.argument<String>("text")
                        if (text == null) {
                            result.error("BAD_ARGS", "text required", null)
                        } else {
                            try {
                                val cm = getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager
                                val clip = android.content.ClipData.newPlainText("vault", text)
                                val extras = android.os.PersistableBundle().apply {
                                    putBoolean("android.content.extra.IS_SENSITIVE", true)
                                }
                                clip.description.extras = extras
                                cm.setPrimaryClip(clip)
                                result.success(true)
                            } catch (e: Throwable) {
                                result.error("CLIPBOARD_SET", e.message, null)
                            }
                        }
                    }
                    "clearVaultClipboard" -> {
                        try {
                            val cm = getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager
                            val sensitive = cm.primaryClipDescription?.extras?.getBoolean(
                                "android.content.extra.IS_SENSITIVE",
                                false,
                            ) == true
                            if (sensitive) {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                    cm.clearPrimaryClip()
                                } else {
                                    cm.setPrimaryClip(android.content.ClipData.newPlainText("", ""))
                                }
                            }
                            result.success(null)
                        } catch (_: Throwable) {
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // 开机自启时打开引擎后立刻退到后台，保留局域网接收能力而不挡住桌面。
        if (intent?.getBooleanExtra("boot_start", false) == true) {
            intent.removeExtra("boot_start")
            mainHandler.postDelayed({ moveTaskToBack(true) }, 1500)
        }
    }

    // MediaStore records when an item was added, even if it retained an old modification time.
    private fun recentDownloads(): List<Map<String, Any>> {
        val now = System.currentTimeMillis()
        val since = now - 3600000L
        val root = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val files = linkedMapOf<String, Map<String, Any>>()
        fun add(file: java.io.File, time: Long) {
            if (time !in since..now) return
            val canonical = try {
                file.canonicalFile
            } catch (_: java.io.IOException) {
                return
            }
            if (!canonical.isFile || !canonical.canRead() || canonical.isHidden) return
            val path = canonical.path
            if (path in files || canonical.extension.lowercase() in setOf("part", "crdownload", "download", "tmp")) return
            files[path] = mapOf("path" to path, "size" to canonical.length(), "time" to time)
        }
        try {
            val table = android.provider.MediaStore.Files.getContentUri("external")
            val filter = if (Build.VERSION.SDK_INT >= 29)
                "date_added >= ? AND is_pending = 0 AND (is_download = 1 OR media_type IN (1,3) OR _data LIKE ?)"
                else "date_added >= ? AND (media_type IN (1,3) OR _data LIKE ?)"
            contentResolver.query(table, arrayOf("_data", "date_added"), filter,
                arrayOf((since / 1000).toString(), root.absolutePath + "/%"), null)?.use { rows ->
                while (rows.moveToNext()) {
                    val path = rows.getString(0) ?: continue
                    add(java.io.File(path), rows.getLong(1) * 1000L)
                }
            }
        } catch (_: RuntimeException) {
            // Some Android providers do not expose the download flag.
        }
        // Include documents and unindexed files. Do not follow symlinked directories.
        root.walkTopDown().onEnter { !it.isHidden && it.canonicalPath == it.absolutePath }
            .onFail { _, _ -> }.forEach { add(it, it.lastModified()) }
        return files.values.toList()
    }

    private fun pickFiles(result: MethodChannel.Result) {
        if (!setPending(result)) return
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        startActivityForResult(intent, pickFilesRequest)
    }

    private fun pickImages(result: MethodChannel.Result) {
        if (!setPending(result)) return
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        startActivityForResult(intent, pickImagesRequest)
    }

    private fun pickFolder(result: MethodChannel.Result) {
        if (!setPending(result)) return
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        startActivityForResult(intent, pickFolderRequest)
    }

    private fun setPending(result: MethodChannel.Result): Boolean {
        if (pendingResult != null) {
            result.error("BUSY", "另一个文件选择窗口尚未结束", null)
            return false
        }
        pendingResult = result
        return true
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == eduWebViewRequest) {
            val pending = pendingEduResult
            pendingEduResult = null
            if (resultCode == Activity.RESULT_OK) {
                pending?.success(data?.getStringExtra("json"))
            } else {
                pending?.success(null)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != pickFilesRequest && requestCode != pickFolderRequest &&
            requestCode != pickImagesRequest) return
        val pending = pendingResult ?: return
        pendingResult = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending.success(emptyList<Map<String, Any>>())
            return
        }
        thread(name = "LocalFileDropPicker") {
            try {
                val items = if (requestCode == pickFilesRequest ||
                    requestCode == pickImagesRequest) {
                    val uris = mutableListOf<Uri>()
                    data.clipData?.let { clip ->
                        for (index in 0 until clip.itemCount) uris.add(clip.getItemAt(index).uri)
                    }
                    data.data?.let { uris.add(it) }
                    uris.distinct().map { uri ->
                        persist(uri)
                        documentItem(uri, null)
                    }
                } else {
                    val tree = data.data ?: throw IllegalArgumentException("未选择文件夹")
                    persist(tree)
                    folderItems(tree)
                }
                respond { pending.success(items) }
            } catch (error: Throwable) {
                respond { pending.error("PICK_FAILED", error.message, null) }
            }
        }
    }

    private fun persist(uri: Uri) {
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: SecurityException) {
            // 某些提供方不支持持久授权；当前选择仍可读取。
        }
    }

    private fun documentItem(uri: Uri, relativePath: String?): Map<String, Any> {
        var name = "未命名文件"
        var size = -1L
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (nameIndex >= 0 && !cursor.isNull(nameIndex)) name = cursor.getString(nameIndex)
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) size = cursor.getLong(sizeIndex)
            }
        }
        if (size < 0) {
            contentResolver.openAssetFileDescriptor(uri, "r")?.use { size = it.length }
        }
        if (size < 0) throw IllegalArgumentException("无法获取文件大小：$name")
        return mapOf(
            "uri" to uri.toString(),
            "name" to name,
            "relativePath" to (relativePath ?: name),
            "size" to size,
        )
    }

    private data class FolderNode(val tree: Uri, val documentId: String, val relativePath: String)

    private fun folderItems(tree: Uri): List<Map<String, Any>> {
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
        val rootName = documentItemName(rootUri)
        val output = mutableListOf<Map<String, Any>>()
        val stack = ArrayDeque<FolderNode>()
        stack.add(FolderNode(tree, rootId, rootName))
        while (stack.isNotEmpty()) {
            val node = stack.removeLast()
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(node.tree, node.documentId)
            val cursor = contentResolver.query(
                childrenUri,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_SIZE,
                ),
                null,
                null,
                null,
            ) ?: throw IllegalArgumentException("无法读取所选文件夹")
            cursor.use {
                while (cursor.moveToNext()) {
                    val id = cursor.getString(0)
                    val name = cursor.getString(1) ?: "未命名"
                    val mime = cursor.getString(2)
                    val relative = "${node.relativePath}/$name"
                    val documentUri = DocumentsContract.buildDocumentUriUsingTree(node.tree, id)
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        stack.add(FolderNode(node.tree, id, relative))
                    } else {
                        var size = if (cursor.isNull(3)) -1L else cursor.getLong(3)
                        if (size < 0) contentResolver.openAssetFileDescriptor(documentUri, "r")?.use { size = it.length }
                        if (size < 0) throw IllegalArgumentException("无法获取文件大小：$name")
                        output.add(mapOf(
                            "uri" to documentUri.toString(),
                            "name" to name,
                            "relativePath" to relative,
                            "size" to size,
                        ))
                    }
                }
            }
        }
        return output
    }

    private fun documentItemName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst() && !cursor.isNull(0)) return cursor.getString(0)
        }
        return "所选文件夹"
    }

    private fun readChunk(call: MethodCall, result: MethodChannel.Result) {
        val uriText = call.argument<String>("uri")
        val offset = call.argument<Number>("offset")?.toLong()
        val length = call.argument<Number>("length")?.toInt()
        if (uriText == null || offset == null || length == null || offset < 0 || length <= 0) {
            result.error("BAD_ARGS", "读取参数无效", null)
            return
        }
        thread(name = "LocalFileDropReader") {
            try {
                val uri = Uri.parse(uriText)
                val descriptor = contentResolver.openFileDescriptor(uri, "r")
                    ?: throw IllegalArgumentException("无法打开源文件")
                val bytes = descriptor.use { pfd ->
                    FileInputStream(pfd.fileDescriptor).use { input ->
                        input.channel.position(offset)
                        val buffer = ByteArray(length)
                        var total = 0
                        while (total < length) {
                            val count = input.read(buffer, total, length - total)
                            if (count < 0) break
                            total += count
                        }
                        if (total == length) buffer else buffer.copyOf(total)
                    }
                }
                respond { result.success(bytes) }
            } catch (error: Throwable) {
                respond { result.error("READ_FAILED", error.message, null) }
            }
        }
    }

    private fun installApk(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrEmpty()) {
            result.error("BAD_PATH", "更新包路径无效", null)
            return
        }
        try {
            val file = java.io.File(path)
            if (!file.exists()) throw IllegalArgumentException("更新包不存在")
            // Share the verified private-cache APK read-only with the system installer.
            val apkUri = androidx.core.content.FileProvider.getUriForFile(
                this, "$packageName.fileprovider", file
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(apkUri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            result.success(null)
        } catch (error: Throwable) {
            result.error("INSTALL_FAILED", error.message, null)
        }
    }

    /// 打开本地文件：优先用系统查看器（FileProvider content uri），
    /// 没有可用查看器时回落到系统“下载内容”列表。
    /// 打开手机自己发出的文件（只有 content:// 地址，没有本地路径）。
    private fun openUri(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("uri")
        if (text.isNullOrEmpty()) {
            result.success(false)
            return
        }
        try {
            val uri = Uri.parse(text)
            val mime = contentResolver.getType(uri) ?: run {
                val name = call.argument<String>("name") ?: ""
                android.webkit.MimeTypeMap.getSingleton()
                    .getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            } ?: "*/*"
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(Intent.createChooser(intent, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    /// content:// 图片缩略图（JPEG 字节），聊天里显示手机自己发出的图片。
    private fun thumbnail(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("uri")
        val size = call.argument<Number>("size")?.toInt() ?: 720
        if (text.isNullOrEmpty()) {
            result.success(null)
            return
        }
        thread(name = "LocalFileDropThumb") {
            val bytes = try {
                val uri = Uri.parse(text)
                val bitmap = if (Build.VERSION.SDK_INT >= 29) {
                    contentResolver.loadThumbnail(uri, android.util.Size(size, size), null)
                } else {
                    contentResolver.openInputStream(uri)?.use {
                        val options = android.graphics.BitmapFactory.Options().apply { inSampleSize = 4 }
                        android.graphics.BitmapFactory.decodeStream(it, null, options)
                    }
                }
                bitmap?.let {
                    val out = java.io.ByteArrayOutputStream()
                    it.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, out)
                    out.toByteArray()
                }
            } catch (_: Throwable) {
                null
            }
            respond { result.success(bytes) }
        }
    }

    private fun openPath(call: MethodCall, result: MethodChannel.Result) {
        // 新版传 {"path": ...}；旧调用直接传字符串，两种都认。
        val path = (call.arguments as? String) ?: call.argument<String>("path")
        if (path.isNullOrEmpty()) {
            result.success(false)
            return
        }
        try {
            val file = java.io.File(path)
            if (!file.exists()) {
                result.success(false)
                return
            }
            val uri = androidx.core.content.FileProvider.getUriForFile(
                this, "$packageName.fileprovider", file)
            val mime = android.webkit.MimeTypeMap.getSingleton()
                .getMimeTypeFromExtension(file.extension.lowercase()) ?: "*/*"
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            // Android 11+ 的包可见性限制下 resolveActivity 经常误报 null，
            // 直接用选择器拉起，没有可用应用时系统自己会提示。
            startActivity(Intent.createChooser(intent, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            result.success(true)
        } catch (error: Exception) {
            try {
                openDownloads()
                result.success(true)
            } catch (fatal: Exception) {
                result.success(false)
            }
        }
    }

    private fun openDownloads() {
        startActivity(Intent(android.app.DownloadManager.ACTION_VIEW_DOWNLOADS)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    private fun canDrawOverlay(): Boolean =
        Build.VERSION.SDK_INT < 23 || Settings.canDrawOverlays(this)

    private fun requestOverlayPermission() {
        if (Build.VERSION.SDK_INT >= 23) {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName"),
                )
            )
        }
    }

    private fun hasStorageAccess(): Boolean {        return when {
            Build.VERSION.SDK_INT >= 30 -> Environment.isExternalStorageManager()
            else -> ContextCompat.checkSelfPermission(this, android.Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun requestStorageAccess() {
        if (Build.VERSION.SDK_INT >= 30) {
            val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName"))
            startActivity(intent)
        } else {
            ActivityCompat.requestPermissions(this, arrayOf(android.Manifest.permission.WRITE_EXTERNAL_STORAGE), 9204)
        }
    }

    private fun respond(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) action() else mainHandler.post(action)
    }
}
