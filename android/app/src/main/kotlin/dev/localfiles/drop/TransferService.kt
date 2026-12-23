package dev.localfiles.drop

import com.limelight.YuanStream
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.os.FileObserver
import java.io.File
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.media.AudioAttributes
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import kotlin.math.abs

class TransferService : Service() {
    companion object {
        private var running: TransferService? = null
        private var avoiding = false
        fun avoidOverlay(value: Boolean) {
            avoiding = value
            running?.updateFloatingVisibility()
        }
        const val actionStart = "local_file_drop.START"
        const val actionUpdate = "local_file_drop.UPDATE"
        const val actionOverlayShow = "local_file_drop.OVERLAY_SHOW"
        const val actionOverlayHide = "local_file_drop.OVERLAY_HIDE"
        const val actionOverlayBadge = "local_file_drop.OVERLAY_BADGE"
        const val actionCapture = "local_file_drop.CAPTURE"

        const val prefsName = "local_file_drop_native"
        const val keyOverlay = "floating_window"
        const val keyBootAutostart = "boot_autostart"

        private const val channelId = "file_transfer"
        private const val notificationId = 761
        private var messageNotificationId = 1000
        private val validSounds = setOf("dew", "velvet", "kalimba", "chime", "bubble", "felt", "mute")

        private fun normalizeSound(raw: String?): String =
            if (raw != null && raw in validSounds) raw else "dew"

        private fun soundLabel(sound: String): String = when (sound) {
            "dew" -> "晨露水滴"
            "velvet" -> "绒布双音"
            "kalimba" -> "暖木卡林巴"
            "chime" -> "云端风铃"
            "bubble" -> "眠兔气泡"
            "felt" -> "晚风轻拨"
            "mute" -> "静音"
            else -> "晨露水滴"
        }

        /// 微信式横幅通知：收到文字/图片/文件时弹出（Android 8+ 按音效分渠道以即时生效）。
        fun showMessageNotification(
            context: Context,
            title: String,
            body: String,
            imagePath: String?,
            sound: String? = null,
        ) {
            val normalized = normalizeSound(sound)
            val msgChannelId = "msg_v3_$normalized"
            val soundUri = if (normalized == "mute") {
                null
            } else {
                Uri.parse("android.resource://${context.packageName}/raw/$normalized")
            }
            val manager = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 26) {
                val channel = NotificationChannel(
                    msgChannelId,
                    "收到的消息（${soundLabel(normalized)}）",
                    NotificationManager.IMPORTANCE_HIGH,
                )
                channel.description = "收到电脑发来的文字、图片和文件时弹出横幅提醒"
                channel.enableVibration(true)
                if (soundUri == null) {
                    channel.setSound(null, null)
                } else {
                    val attrs = AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                    channel.setSound(soundUri, attrs)
                }
                manager.createNotificationChannel(channel)
                manager.notificationChannels
                    .filter { it.id.startsWith("msg_v2_") }
                    .forEach { manager.deleteNotificationChannel(it.id) }
            }
            val open = PendingIntent.getActivity(
                context,
                1,
                Intent(context, MainActivity::class.java).addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP,
                ),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = NotificationCompat.Builder(context, msgChannelId)
                .setSmallIcon(R.drawable.ic_stat_yuanchuan)
                .setContentTitle(title)
                .setContentText(body)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                .setDefaults(
                    NotificationCompat.DEFAULT_VIBRATE or NotificationCompat.DEFAULT_LIGHTS,
                )
                .setSound(soundUri)
                .setAutoCancel(true)
                .setContentIntent(open)
            val picture = imagePath?.let { decodePreview(it) }
            if (picture != null) {
                builder.setLargeIcon(picture)
                builder.setStyle(
                    NotificationCompat.BigPictureStyle().bigPicture(picture),
                )
            } else {
                builder.setStyle(NotificationCompat.BigTextStyle().bigText(body))
            }
            try {
                manager.notify(messageNotificationId++, builder.build())
            } catch (_: SecurityException) {
                // 未授予通知权限：静默跳过。
            }
        }

        /// 按 ~512px 采样解码，避免大图撑爆通知内存。
        private fun decodePreview(path: String): android.graphics.Bitmap? = try {
            val bounds = android.graphics.BitmapFactory.Options().apply {
                inJustDecodeBounds = true
            }
            android.graphics.BitmapFactory.decodeFile(path, bounds)
            var sample = 1
            while (bounds.outWidth / sample > 1024 || bounds.outHeight / sample > 1024) {
                sample *= 2
            }
            android.graphics.BitmapFactory.decodeFile(
                path,
                android.graphics.BitmapFactory.Options().apply { inSampleSize = sample },
            )
        } catch (_: Throwable) {
            null
        }

        fun preferences(context: Context) =
            context.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private val downloadObservers = mutableMapOf<String, FileObserver>()
    private var windowManager: WindowManager? = null
    private var floatingView: View? = null
    private var hidingForScreenshot = false
    @Volatile private var captureActive = false

    private fun foregroundServiceTypes(): Int {
        if (Build.VERSION.SDK_INT < 29) return 0
        return if (captureActive || ScreenCapture.recording || ScreenCapture.hasShotSession()) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC or
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        } else {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        }
    }

    private fun updateFloatingVisibility() {
        floatingView?.visibility = if (avoiding || hidingForScreenshot || YuanStream.isVisible()) {
            View.INVISIBLE
        } else {
            View.VISIBLE
        }
    }
    private var statusDot: TextView? = null
    private var bubbleView: View? = null
    private var pulse: android.animation.ValueAnimator? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = this
        YuanStream.setVisibilityListener { updateFloatingVisibility() }
        createChannel()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        createChannel()
        val action = intent?.action
        if (action == actionCapture) {
            startCapture(intent)
            return START_STICKY
        }
        if (action == actionOverlayHide) {
            preferences(this).edit().putBoolean(keyOverlay, false).apply()
            if (!ScreenCapture.recording) captureActive = false
            hidingForScreenshot = false
            ScreenCapture.releaseShotSession()
            removeFloating()
        } else if (action == actionOverlayShow) {
            preferences(this).edit().putBoolean(keyOverlay, true).apply()
        }

        val baseText = intent?.getStringExtra("text") ?: "等待传输"
        val text = if (ScreenCapture.recording) "正在录屏，点悬浮球结束" else baseText
        val notification = buildNotification(text)
        ServiceCompat.startForeground(
            this,
            notificationId,
            notification,
            foregroundServiceTypes(),
        )
        acquireMulticastLock()
        acquireWifiLock()
        startDownloadObserver()
        updateWakeLock(text)

        if (action == actionOverlayBadge) {
            setBadge(intent?.getIntExtra("count", 0) ?: 0)
        } else if (action == actionOverlayShow ||
            preferences(this).getBoolean(keyOverlay, false)
        ) {
            showFloating()
        }
        return START_STICKY
    }

    private fun buildNotification(text: String) = NotificationCompat.Builder(this, channelId)
        .setContentTitle("原传")
        .setContentText(text)
        .setSmallIcon(R.drawable.ic_stat_yuanchuan)
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setCategory(NotificationCompat.CATEGORY_SERVICE)
        .setContentIntent(PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        ))
        .build()

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            val channel = NotificationChannel(channelId, "文件传输", NotificationManager.IMPORTANCE_LOW)
            channel.description = "保持局域网文件在后台原样传输"
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    private fun updateWakeLock(text: String) {
        if (text == "等待传输") {
            wakeLock?.let { if (it.isHeld) it.release() }
            return
        }
        if (wakeLock?.isHeld != true) {
            val manager = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = manager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "LocalFileDrop:Transfer").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld != true) {
            val manager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicastLock = manager.createMulticastLock("LocalFileDropDiscovery").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    /// 高性能 Wi-Fi 锁：锁屏后 Wi-Fi 休眠/降速是手机传输不稳、变慢的主因之一。
    @Suppress("DEPRECATION")
    private fun acquireWifiLock() {
        if (wifiLock?.isHeld != true) {
            val manager = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            wifiLock = manager.createWifiLock(
                WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                "LocalFileDrop:Transfer",
            ).apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    /// 监听系统下载目录及其子目录（微信、QQ、浏览器等各自建的文件夹）：
    /// 新文件写完或移入后推给 Dart 自动同步；过滤（安装包、临时文件）与去重在 Dart 侧。
    /// 跳过原传自己的接收目录 YuanChuan 和隐藏目录，避免把电脑发来的文件又传回去。
    private fun startDownloadObserver() {
        if (downloadObservers.isNotEmpty()) return
        val root = android.os.Environment.getExternalStoragePublicDirectory(
            android.os.Environment.DIRECTORY_DOWNLOADS,
        )
        // 系统截屏（电源键+音量下 / 三指截屏）存在这些目录里，也要监听才能自动传电脑。
        val shotDirs = listOf(
            java.io.File(root, "Screenshots"),
            java.io.File(
                android.os.Environment.getExternalStoragePublicDirectory(
                    android.os.Environment.DIRECTORY_PICTURES,
                ),
                "Screenshots",
            ),
            java.io.File(
                android.os.Environment.getExternalStoragePublicDirectory(
                    android.os.Environment.DIRECTORY_DCIM,
                ),
                "Screenshots",
            ),
        )
        // 遍历子目录放到后台线程：在主线程扫大量文件夹会卡住界面（ANR）。
        kotlin.concurrent.thread(name = "YuanChuanDownloadScan") {
            try {
                if (root.exists()) watchTree(root, 0)
                for (dir in shotDirs) {
                    if (dir.exists() && dir.isDirectory) watchDir(dir, 0)
                }
            } catch (_: Throwable) {
                // 无权限或目录异常：放弃监听，不影响传输。
            }
        }
    }

    private fun shouldSkipDir(dir: File): Boolean =
        dir.name.startsWith(".") || dir.name.equals("YuanChuan", ignoreCase = true)

    private fun watchTree(dir: File, depth: Int) {
        if (depth > 4 || synchronized(downloadObservers) { downloadObservers.size } >= 200) return
        if (depth > 0 && shouldSkipDir(dir)) return
        watchDir(dir, depth)
        dir.listFiles()?.forEach { child ->
            if (child.isDirectory) watchTree(child, depth + 1)
        }
    }

    private fun watchDir(dir: File, depth: Int) = synchronized(downloadObservers) {
        val key = dir.absolutePath
        if (downloadObservers.containsKey(key)) return
        val mask = FileObserver.CLOSE_WRITE or FileObserver.MOVED_TO or FileObserver.CREATE
        val observer = object : FileObserver(dir, mask) {
            override fun onEvent(event: Int, path: String?) {
                if (path == null) return
                val full = File(dir, path)
                if (full.isDirectory) {
                    // 新建的子文件夹（如首次用某 App 下载）也纳入监听。
                    if ((event and (FileObserver.CREATE or FileObserver.MOVED_TO)) != 0) {
                        kotlin.concurrent.thread {
                            try {
                                watchTree(full, depth + 1)
                            } catch (_: Throwable) {}
                        }
                    }
                    return
                }
                if ((event and (FileObserver.CLOSE_WRITE or FileObserver.MOVED_TO)) == 0) return
                if (!full.isFile || full.length() == 0L) return
                MainActivity.notifyDownloaded(full.absolutePath, full.length())
            }
        }
        observer.startWatching()
        downloadObservers[key] = observer
    }

    private fun stopDownloadObserver() = synchronized(downloadObservers) {
        downloadObservers.values.forEach { it.stopWatching() }
        downloadObservers.clear()
    }

    private fun canDrawOverlay(): Boolean =
        Build.VERSION.SDK_INT < 23 || Settings.canDrawOverlays(this)

    private fun dp(value: Int): Int =
        (value * resources.displayMetrics.density).toInt()

    private fun showFloating() {
        if (!canDrawOverlay() || floatingView != null) return
        val manager = windowManager ?: return
        if (Build.VERSION.SDK_INT >= 26 &&
            !Settings.canDrawOverlays(this)
        ) return

        val size = dp(56)
        val frame = FrameLayout(this)
        // 无限符号用 Path 绘制并按几何中心居中（字符 "∞" 受字体基线影响会偏下）。
        val dark = (resources.configuration.uiMode and
            android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
            android.content.res.Configuration.UI_MODE_NIGHT_YES
        val bubble = object : View(this) {
            private val stroke = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                style = android.graphics.Paint.Style.STROKE
                strokeCap = android.graphics.Paint.Cap.ROUND
                strokeJoin = android.graphics.Paint.Join.ROUND
                color = if (dark) Color.parseColor("#0F1419") else Color.WHITE
            }
            private val path = android.graphics.Path()

            override fun onDraw(canvas: android.graphics.Canvas) {
                super.onDraw(canvas)
                val cx = width / 2f
                val cy = height / 2f
                val a = width * 0.25f
                stroke.strokeWidth = width * 0.075f
                path.reset()
                // 伯努利双纽线：x = a·cos t / (1+sin²t)，y = a·sin t·cos t / (1+sin²t)
                val steps = 96
                for (i in 0..steps) {
                    val t = (Math.PI * 2 * i / steps)
                    val s1 = Math.sin(t)
                    val d = 1 + s1 * s1
                    val x = (cx + a * Math.cos(t) / d).toFloat()
                    val y = (cy + a * s1 * Math.cos(t) / d * 1.15).toFloat()
                    if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                path.close()
                canvas.drawPath(path, stroke)
            }
        }.apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(if (dark) Color.parseColor("#F2FFFFFF") else Color.parseColor("#E60F1419"))
                setStroke(dp(1), if (dark) Color.parseColor("#33000000") else Color.parseColor("#33FFFFFF"))
            }
            elevation = dp(6).toFloat()
        }
        frame.addView(bubble, FrameLayout.LayoutParams(size, size))
        bubbleView = bubble

        val dotSize = dp(13)
        val dot = TextView(this).apply {
            text = ""
            visibility = View.GONE
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#E53935"))
                setStroke(dp(2), Color.WHITE)
            }
        }
        frame.addView(
            dot,
            FrameLayout.LayoutParams(
                dotSize,
                dotSize,
                Gravity.TOP or Gravity.END,
            ),
        )
        statusDot = dot

        val type = if (Build.VERSION.SDK_INT >= 26) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
        val params = WindowManager.LayoutParams(
            size,
            size,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = resources.displayMetrics.widthPixels - size - dp(12)
            y = resources.displayMetrics.heightPixels / 3
        }

        var downRawX = 0f
        var downRawY = 0f
        var startX = 0
        var startY = 0
        var moved = false
        var longPressed = false
        var lastTapAt = 0L
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        // 单击要等一下，确认不是双击的第一下。
        val singleTap = Runnable { takeQuickScreenshot() }
        val longPress = Runnable {
            if (!moved && !captureActive) {
                longPressed = true
                if (!bindCaptureRecipient()) return@Runnable
                ensureCaptureCallbacks()
                bubble.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
                ScreenCapture.request(this, ScreenCapture.MODE_RECORD)
            }
        }
        frame.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = event.rawX
                    downRawY = event.rawY
                    frame.alpha = 1f
                    startX = params.x
                    startY = params.y
                    moved = false
                    longPressed = false
                    bubble.animate().scaleX(0.88f).scaleY(0.88f).setDuration(90).start()
                    // 录屏中不需要长按：点一下就结束。
                    if (!ScreenCapture.recording) handler.postDelayed(longPress, 550)
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - downRawX
                    val dy = event.rawY - downRawY
                    if (abs(dx) > dp(4) || abs(dy) > dp(4)) {
                        if (!moved) handler.removeCallbacks(longPress)
                        moved = true
                    }
                    if (moved) {
                        params.x = startX + dx.toInt()
                        params.y = startY + dy.toInt()
                        try {
                            manager.updateViewLayout(frame, params)
                        } catch (_: Throwable) {
                            // 窗口被系统回收时忽略拖动更新。
                        }
                    }
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    handler.removeCallbacks(longPress)
                    frame.alpha = 0.64f
                    val screen = resources.displayMetrics
                    params.x = if (params.x < screen.widthPixels / 2) 0 else screen.widthPixels - size
                    params.y = params.y.coerceIn(dp(88), maxOf(dp(88),screen.heightPixels-size-dp(96)))
                    runCatching { manager.updateViewLayout(frame, params) }
                    bubble.animate().scaleX(1f).scaleY(1f).setDuration(220)
                        .setInterpolator(android.view.animation.OvershootInterpolator(3f)).start()
                    if (event.actionMasked == MotionEvent.ACTION_UP && !moved && !longPressed) {
                        val now = android.os.SystemClock.uptimeMillis()
                        if (ScreenCapture.recording) {
                            // 录屏中：点一下就结束。
                            ScreenCapture.stopRecording()
                        } else if (now - lastTapAt < 250) {
                            // 双击：打开原传。
                            handler.removeCallbacks(singleTap)
                            lastTapAt = 0L
                            openApp()
                        } else {
                            // 单击：截屏发给电脑（等 250ms 排除双击）。
                            lastTapAt = now
                            handler.postDelayed(singleTap, 250)
                        }
                    }
                    true
                }
                else -> false
            }
        }

        try {
            frame.alpha = 0.64f
            manager.addView(frame, params)
            floatingView = frame
            updateFloatingVisibility()
        } catch (error: Throwable) {
            removeFloating()
        }
    }

    private var captureRecipient = ""
    private fun bindCaptureRecipient(): Boolean {
        captureRecipient = MainActivity.captureTarget
        if (captureRecipient.isNotBlank()) return true
        android.widget.Toast.makeText(this, "请先在原传设置中指定同步目标", android.widget.Toast.LENGTH_LONG).show()
        return false
    }

    private fun ensureCaptureCallbacks() {
        ScreenCapture.onRecordingChanged = { on -> setRecordingLook(on) }
        ScreenCapture.onFinished = { path, video, error ->
            captureActive = false
            hidingForScreenshot = false
            updateFloatingVisibility()
            try {
                ServiceCompat.startForeground(
                    this, notificationId, buildNotification("等待传输"),
                    foregroundServiceTypes(),
                )
            } catch (_: Throwable) {}
            if (path != null) {
                MainActivity.notifyCaptured(path, video, captureRecipient)
                android.widget.Toast.makeText(
                    this, if (video) "录屏已保存" else "截屏已保存",
                    android.widget.Toast.LENGTH_SHORT,
                ).show()
            } else if (error != null) {
                android.widget.Toast.makeText(
                    this, if (video) "录屏失败：$error" else "截屏失败：$error",
                    android.widget.Toast.LENGTH_SHORT,
                ).show()
            }
        }
    }

    private fun takeQuickScreenshot() {
        if (captureActive || ScreenCapture.recording || floatingView == null) return
        if (!bindCaptureRecipient()) return
        ensureCaptureCallbacks()
        if (!ScreenCapture.hasShotSession()) {
            ScreenCapture.request(this, ScreenCapture.MODE_SHOT)
            return
        }
        captureActive = true
        hidingForScreenshot = true
        updateFloatingVisibility()
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            if (captureActive && hidingForScreenshot) ScreenCapture.captureFromSession(this)
        }, 150)
    }

    private fun startCapture(intent: Intent) {
        val mode = intent.getStringExtra("mode") ?: ScreenCapture.MODE_SHOT
        val code = intent.getIntExtra("resultCode", 0)
        @Suppress("DEPRECATION")
        val data = if (Build.VERSION.SDK_INT >= 33)
            intent.getParcelableExtra("data", Intent::class.java)
        else intent.getParcelableExtra<Intent>("data")
        if (data == null) return
        captureActive = true
        ensureCaptureCallbacks()
        // Android 14 要求：开始截屏前，前台服务必须带 mediaProjection 类型。
        try {
            ServiceCompat.startForeground(
                this,
                notificationId,
                buildNotification(if (mode == ScreenCapture.MODE_RECORD) "正在录屏，点悬浮球结束" else "正在截屏"),
                foregroundServiceTypes(),
            )
        } catch (e: Throwable) {
            Log.e("YuanChuanCapture", "startForeground failed", e)
            ScreenCapture.onFinished?.invoke(
                null,
                mode == ScreenCapture.MODE_RECORD,
                e.localizedMessage ?: "前台服务权限不足",
            )
            return
        }
        // 截屏：先把悬浮球藏一下，别把自己截进去。
        val view = floatingView
        if (mode == ScreenCapture.MODE_SHOT && view != null) {
            hidingForScreenshot = true
            updateFloatingVisibility()
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                if (captureActive && hidingForScreenshot) ScreenCapture.start(this, code, data, mode)
            }, 180)
        } else {
            ScreenCapture.start(this, code, data, mode)
        }
    }

    /// 录屏中：悬浮球变红并呼吸，提示“点我结束”。
    private fun setRecordingLook(on: Boolean) {
        val view = bubbleView ?: return
        val bg = view.background as? GradientDrawable ?: return
        pulse?.cancel()
        pulse = null
        if (on) {
            bg.setColor(Color.parseColor("#E5484D"))
            pulse = android.animation.ValueAnimator.ofFloat(1f, 0.82f).apply {
                duration = 700
                repeatMode = android.animation.ValueAnimator.REVERSE
                repeatCount = android.animation.ValueAnimator.INFINITE
                addUpdateListener { view.alpha = it.animatedValue as Float }
                start()
            }
        } else {
            val dark = (resources.configuration.uiMode and
                android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
                android.content.res.Configuration.UI_MODE_NIGHT_YES
            bg.setColor(if (dark) Color.parseColor("#F2FFFFFF") else Color.parseColor("#E60F1419"))
            view.alpha = 1f
        }
    }

    private fun setBadge(count: Int) {
        val dot = statusDot ?: return
        dot.text = if (count > 0) "" else ""
        dot.visibility = if (count > 0) View.VISIBLE else View.GONE
    }

    private fun openApp() {
        try {
            startActivity(
                Intent(this, MainActivity::class.java).apply {
                    addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP
                    )
                }
            )
        } catch (_: Throwable) {
            // 系统限制后台启动时，用户仍可从通知进入。
        }
    }

    private fun removeFloating() {
        val view = floatingView
        val manager = windowManager
        if (view != null && manager != null) {
            try {
                manager.removeView(view)
            } catch (_: Throwable) {
                // 已被系统移除。
            }
        }
        floatingView = null
        statusDot = null
        bubbleView = null
        pulse?.cancel()
        pulse = null
    }

    override fun onDestroy() {
        captureActive = false
        hidingForScreenshot = false
        ScreenCapture.onFinished = null
        ScreenCapture.onRecordingChanged = null
        YuanStream.setVisibilityListener(null)
        ScreenCapture.releaseShotSession()
        removeFloating()
        wakeLock?.let { if (it.isHeld) it.release() }
        multicastLock?.let { if (it.isHeld) it.release() }
        wifiLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        multicastLock = null
        wifiLock = null
        stopDownloadObserver()
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        running = null
        super.onDestroy()
    }
}
