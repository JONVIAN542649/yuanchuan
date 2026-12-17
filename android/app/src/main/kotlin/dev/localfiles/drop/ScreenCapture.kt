package dev.localfiles.drop

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.DisplayMetrics
import android.util.Log
import android.view.WindowManager
import androidx.core.content.ContextCompat
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/// 悬浮球的截屏 / 录屏。
///
/// 夸克式“一次授权、多次截屏、空闲零回调省电”会话复用：
/// 首次点击截屏弹系统授权框，拿到 MediaProjection 后创建单个 VirtualDisplay +
/// ImageReader 并保持空闲（不挂载帧回调）；后续点击悬浮球直接清空旧缓冲、
/// 挂载单次回调抓当前帧，写到 Download/YuanChuan/截屏录屏/ 后通知 Dart 发给电脑。
/// 悬浮球关闭或系统回收会话时释放资源。
object ScreenCapture {
    const val MODE_SHOT = "shot"
    const val MODE_RECORD = "record"

    @Volatile var recording = false
        private set

    // 截屏长生命周期会话（一次授权、按需取帧）
    private var shotProjection: MediaProjection? = null
    private var shotDisplay: VirtualDisplay? = null
    private var shotReader: ImageReader? = null
    private var shotWidth = 0
    private var shotHeight = 0
    private var shotDensityDpi = 0

    // 录屏会话
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var recorder: MediaRecorder? = null
    private var recordFile: File? = null
    private var recordPfd: ParcelFileDescriptor? = null
    private var recordStartedAtMs = 0L
    private val main = Handler(Looper.getMainLooper())

    /// 结果回调：路径为空表示失败 / 取消；error 非空表示失败原因。由 TransferService 设置。
    var onFinished: ((path: String?, isVideo: Boolean, error: String?) -> Unit)? = null
    var onRecordingChanged: ((Boolean) -> Unit)? = null

    fun hasShotSession(): Boolean =
        shotProjection != null && shotDisplay != null && shotReader != null

    fun releaseShotSession() {
        val r = shotReader
        shotReader = null
        try { r?.setOnImageAvailableListener(null, null) } catch (_: Throwable) {}
        try { r?.close() } catch (_: Throwable) {}
        try { shotDisplay?.release() } catch (_: Throwable) {}
        shotDisplay = null
        val p = shotProjection
        shotProjection = null
        shotWidth = 0
        shotHeight = 0
        shotDensityDpi = 0
        try { p?.stop() } catch (_: Throwable) {}
    }

    fun request(context: Context, mode: String) {
        if (mode == MODE_RECORD) {
            if (recording) {
                stopRecording()
                return
            }
            // Android 14+ 同一个 MediaProjection 不允许创建第二个 VirtualDisplay；
            // 开始录屏前先释放截屏会话避免冲突。
            releaseShotSession()
        }
        context.startActivity(
            Intent(context, CapturePermissionActivity::class.java)
                .putExtra("mode", mode)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
        )
    }

    internal fun outputDir(context: Context? = null): File {
        val publicDir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            "YuanChuan/截屏录屏",
        )
        val canWritePublic = if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager() && (publicDir.exists() || publicDir.mkdirs())
        } else {
            (publicDir.exists() || publicDir.mkdirs()) && publicDir.canWrite()
        }
        if (canWritePublic) return publicDir
        if (context != null) {
            val fallbackBase = context.getExternalFilesDir(Environment.DIRECTORY_MOVIES) ?: context.cacheDir
            return File(fallbackBase, "captures").apply { mkdirs() }
        }
        publicDir.mkdirs()
        return publicDir
    }

    internal fun resolveOutputDir(context: Context): File = outputDir(context)

    internal fun stamp(): String =
        SimpleDateFormat("yyyyMMdd_HHmmss", Locale.CHINA).format(Date())

    private fun metrics(context: Context): DisplayMetrics {
        val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val m = DisplayMetrics()
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealMetrics(m)
        return m
    }

    /// 授权拿到后由服务调用（服务此时已是 mediaProjection 前台类型）。
    fun start(context: Context, resultCode: Int, data: Intent, mode: String) {
        val manager =
            context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val p = try {
            manager.getMediaProjection(resultCode, data)
        } catch (_: Throwable) {
            null
        }
        if (p == null) {
            onFinished?.invoke(null, mode == MODE_RECORD, "系统未授予屏幕录制权限")
            return
        }
        if (mode == MODE_SHOT) {
            releaseShotSession()
            val m = metrics(context)
            val r = ImageReader.newInstance(m.widthPixels, m.heightPixels, PixelFormat.RGBA_8888, 2)
            val vd = try {
                p.createVirtualDisplay(
                    "YuanChuanShot", m.widthPixels, m.heightPixels, m.densityDpi,
                    DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, r.surface, null, main,
                )
            } catch (e: Throwable) {
                try { r.close() } catch (_: Throwable) {}
                try { p.stop() } catch (_: Throwable) {}
                onFinished?.invoke(null, false, e.localizedMessage ?: "无法建立截屏通道")
                return
            }
            shotProjection = p
            shotDisplay = vd
            shotReader = r
            shotWidth = m.widthPixels
            shotHeight = m.heightPixels
            shotDensityDpi = m.densityDpi
            p.registerCallback(object : MediaProjection.Callback() {
                override fun onStop() {
                    main.post { releaseShotSession() }
                }
            }, main)
            captureFromSession(context)
            return
        }
        projection = p
        p.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                if (recording) finishRecording()
            }
        }, main)
        record(context, p)
    }

    /// 复用已有截屏会话抓取一帧；完成后立即撤掉回调，保持空闲零功耗。
    fun captureFromSession(context: Context) {
        val p = shotProjection
        val vd = shotDisplay
        var r = shotReader
        if (p == null || vd == null || r == null) {
            onFinished?.invoke(null, false, "截屏会话已失效，请重新点击授权")
            return
        }
        val m = metrics(context)
        if (m.widthPixels != shotWidth || m.heightPixels != shotHeight || m.densityDpi != shotDensityDpi) {
            try { r.setOnImageAvailableListener(null, null) } catch (_: Throwable) {}
            val nextReader = ImageReader.newInstance(m.widthPixels, m.heightPixels, PixelFormat.RGBA_8888, 2)
            try {
                vd.resize(m.widthPixels, m.heightPixels, m.densityDpi)
                vd.setSurface(nextReader.surface)
                try { r.close() } catch (_: Throwable) {}
                r = nextReader
                shotReader = nextReader
                shotWidth = m.widthPixels
                shotHeight = m.heightPixels
                shotDensityDpi = m.densityDpi
            } catch (_: Throwable) {
                try { nextReader.close() } catch (_: Throwable) {}
            }
        }
        val activeReader = r
        // 先排空上次残留旧帧，避免取到隐藏悬浮球前的旧画面。
        while (true) {
            val stale = try { activeReader.acquireLatestImage() } catch (_: Throwable) { null } ?: break
            stale.close()
        }
        var done = false
        val listener = ImageReader.OnImageAvailableListener { source ->
            if (done) return@OnImageAvailableListener
            val image = try { source.acquireLatestImage() } catch (_: Throwable) { null }
                ?: return@OnImageAvailableListener
            done = true
            try { source.setOnImageAvailableListener(null, null) } catch (_: Throwable) {}
            val path = saveImage(context, image)
            onFinished?.invoke(path, false, if (path == null) "截屏保存失败" else null)
        }
        activeReader.setOnImageAvailableListener(listener, main)
        // 兜底：若屏幕完全静止或超时未产出新帧，尝试兜底取一次最新缓冲，否则超时收尾。
        main.postDelayed({
            if (!done) {
                val fallback = try { activeReader.acquireLatestImage() } catch (_: Throwable) { null }
                done = true
                try { activeReader.setOnImageAvailableListener(null, null) } catch (_: Throwable) {}
                if (fallback != null) {
                    val path = saveImage(context, fallback)
                    onFinished?.invoke(path, false, if (path == null) "截屏保存失败" else null)
                } else {
                    onFinished?.invoke(null, false, "截屏超时")
                }
            }
        }, 1800)
    }

    private fun saveImage(context: Context, image: android.media.Image): String? {
        return try {
            val plane = image.planes[0]
            val rowPadding = plane.rowStride - plane.pixelStride * image.width
            val wide = Bitmap.createBitmap(
                image.width + rowPadding / plane.pixelStride, image.height,
                Bitmap.Config.ARGB_8888,
            )
            wide.copyPixelsFromBuffer(plane.buffer)
            val bitmap = Bitmap.createBitmap(wide, 0, 0, image.width, image.height)
            val file = File(outputDir(context), "截屏_${stamp()}.png")
            FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            file.absolutePath
        } catch (_: Throwable) {
            null
        } finally {
            image.close()
        }
    }

    private fun pickSupportedVideoSize(rawWidth: Int, rawHeight: Int): Triple<Int, Int, Int> {
        val caps: MediaCodecInfo.VideoCapabilities? = try {
            MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
                .firstOrNull { it.isEncoder && it.supportedTypes.any { t -> t.equals("video/avc", ignoreCase = true) } }
                ?.getCapabilitiesForType("video/avc")
                ?.videoCapabilities
        } catch (_: Throwable) {
            null
        }
        val aspect = if (rawWidth > 0) rawHeight.toFloat() / rawWidth.toFloat() else (16f / 9f)
        for (targetW in listOf(1080, 720, 540)) {
            val scaledW = minOf(rawWidth.coerceAtLeast(320), targetW)
            val w = ((scaledW / 16) * 16).coerceAtLeast(320)
            val h = (((w * aspect).toInt() / 16) * 16).coerceAtLeast(320)
            val supported = caps == null || caps.isSizeSupported(w, h) || caps.isSizeSupported(h, w)
            if (supported) {
                val bitrate = when {
                    w >= 1080 -> 6_000_000
                    w >= 720 -> 4_000_000
                    else -> 2_500_000
                }
                return Triple(w, h, bitrate)
            }
        }
        val fallbackW = 720
        val fallbackH = (((fallbackW * aspect).toInt() / 16) * 16).coerceIn(320, 1920)
        return Triple(fallbackW, fallbackH, 4_000_000)
    }

    private fun record(context: Context, p: MediaProjection) {
        val m = metrics(context)
        val (width, height, bitrate) = pickSupportedVideoSize(m.widthPixels, m.heightPixels)
        val file = File(resolveOutputDir(context), "录屏_${stamp()}.mp4")
        val r = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
        var pfd: ParcelFileDescriptor? = null
        try {
            pfd = ParcelFileDescriptor.open(
                file,
                ParcelFileDescriptor.MODE_CREATE or
                    ParcelFileDescriptor.MODE_READ_WRITE or
                    ParcelFileDescriptor.MODE_TRUNCATE,
            )
            r.setVideoSource(MediaRecorder.VideoSource.SURFACE)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
            r.setVideoSize(width, height)
            r.setVideoFrameRate(30)
            r.setVideoEncodingBitRate(bitrate)
            r.setOutputFile(pfd.fileDescriptor)
            r.setOnErrorListener { _, what, extra ->
                Log.e("YuanChuanCapture", "MediaRecorder error $what/$extra")
                main.post {
                    if (recording) finishRecording("编码器错误($what)")
                }
            }
            r.prepare()
            display = p.createVirtualDisplay(
                "YuanChuanRecord", width, height, m.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, r.surface, null, main,
            )
            r.start()
            recorder = r
            recordFile = file
            recordPfd = pfd
            recordStartedAtMs = SystemClock.elapsedRealtime()
            recording = true
            onRecordingChanged?.invoke(true)
        } catch (e: Throwable) {
            Log.e("YuanChuanCapture", "record start failed", e)
            try { r.release() } catch (_: Throwable) {}
            try { pfd?.close() } catch (_: Throwable) {}
            try { if (file.exists() && file.length() == 0L) file.delete() } catch (_: Throwable) {}
            release()
            onFinished?.invoke(null, true, e.localizedMessage ?: e.javaClass.simpleName)
        }
    }

    fun stopRecording() {
        if (!recording) return
        finishRecording()
    }

    private fun finishRecording(externalError: String? = null) {
        if (!recording && recorder == null) return
        val r = recorder
        val file = recordFile
        val pfd = recordPfd
        recording = false
        recorder = null
        recordFile = null
        recordPfd = null
        onRecordingChanged?.invoke(false)
        // 先释放 VirtualDisplay 停止向 Surface 供帧，再 stop() 让 muxer 安全封装尾部。
        try { display?.release() } catch (_: Throwable) {}
        display = null
        var ok = true
        var stopErr: String? = null
        try {
            r?.stop()
        } catch (e: Throwable) {
            ok = false
            stopErr = e.localizedMessage ?: e.javaClass.simpleName
            Log.e("YuanChuanCapture", "stop failed", e)
        }
        try { r?.release() } catch (_: Throwable) {}
        try { pfd?.close() } catch (_: Throwable) {}
        release()
        if (!ok || file == null || !file.exists() || file.length() == 0L) {
            try { if (file != null && file.exists()) file.delete() } catch (_: Throwable) {}
            onFinished?.invoke(null, true, externalError ?: stopErr ?: "录屏时间过短或未采集到画面")
        } else {
            onFinished?.invoke(file.absolutePath, true, null)
        }
    }

    private fun release() {
        try { display?.release() } catch (_: Throwable) {}
        display = null
        val p = projection
        projection = null
        try { p?.stop() } catch (_: Throwable) {}
    }
}

/// 透明 Activity：只用来弹系统的“开始截屏 / 录屏”授权框。
class CapturePermissionActivity : Activity() {
    private val request = 7301
    private var mode = ScreenCapture.MODE_SHOT

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        mode = intent.getStringExtra("mode") ?: ScreenCapture.MODE_SHOT
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        try {
            val captureIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            } else {
                manager.createScreenCaptureIntent()
            }
            startActivityForResult(captureIntent, request)
        } catch (e: Throwable) {
            Log.e("YuanChuanCapture", "createScreenCaptureIntent failed", e)
            ScreenCapture.onFinished?.invoke(
                null,
                mode == ScreenCapture.MODE_RECORD,
                e.localizedMessage ?: "无法发起录屏授权",
            )
            finish()
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == request && resultCode == RESULT_OK && data != null) {
            // 交给前台服务（需先切到 mediaProjection 类型）再开始。
            ContextCompat.startForegroundService(
                this,
                Intent(this, TransferService::class.java)
                    .setAction(TransferService.actionCapture)
                    .putExtra("mode", mode)
                    .putExtra("resultCode", resultCode)
                    .putExtra("data", data),
            )
        } else {
            ScreenCapture.onFinished?.invoke(null, mode == ScreenCapture.MODE_RECORD, null)
        }
        finish()
        overridePendingTransition(0, 0)
    }
}
