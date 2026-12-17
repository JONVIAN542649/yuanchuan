package dev.localfiles.drop

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.view.WindowManager
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/// 悬浮球的截屏 / 录屏。
///
/// Android 规定：每次开始截屏或录屏都必须由用户在系统弹窗里点“立即开始”
/// （Android 14 起授权只能用一次），所以这里每次都通过一个透明 Activity
/// 申请授权，拿到后在前台服务里完成截屏 / 录屏，文件写到
/// Download/YuanChuan/截屏录屏/，再通知 Dart 层发给电脑。
object ScreenCapture {
    const val MODE_SHOT = "shot"
    const val MODE_RECORD = "record"

    @Volatile var recording = false
        private set

    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var recorder: MediaRecorder? = null
    private var reader: ImageReader? = null
    private var recordFile: File? = null
    private val main = Handler(Looper.getMainLooper())

    /// 结果回调：路径为空表示失败 / 取消。由 TransferService 设置。
    var onFinished: ((path: String?, isVideo: Boolean) -> Unit)? = null
    var onRecordingChanged: ((Boolean) -> Unit)? = null

    fun request(context: Context, mode: String) {
        if (mode == MODE_RECORD && recording) {
            stopRecording()
            return
        }
        context.startActivity(
            Intent(context, CapturePermissionActivity::class.java)
                .putExtra("mode", mode)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
        )
    }

    internal fun outputDir(): File {
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            "YuanChuan/截屏录屏",
        )
        dir.mkdirs()
        return dir
    }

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
            onFinished?.invoke(null, mode == MODE_RECORD)
            return
        }
        projection = p
        p.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                if (recording) finishRecording()
            }
        }, main)
        if (mode == MODE_SHOT) shoot(context, p) else record(context, p)
    }

    private fun shoot(context: Context, p: MediaProjection) {
        val m = metrics(context)
        val r = ImageReader.newInstance(m.widthPixels, m.heightPixels, PixelFormat.RGBA_8888, 2)
        reader = r
        display = p.createVirtualDisplay(
            "YuanChuanShot", m.widthPixels, m.heightPixels, m.densityDpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, r.surface, null, main,
        )
        var done = false
        r.setOnImageAvailableListener({ source ->
            if (done) return@setOnImageAvailableListener
            val image = source.acquireLatestImage() ?: return@setOnImageAvailableListener
            done = true
            val path = try {
                val plane = image.planes[0]
                val rowPadding = plane.rowStride - plane.pixelStride * image.width
                val wide = Bitmap.createBitmap(
                    image.width + rowPadding / plane.pixelStride, image.height,
                    Bitmap.Config.ARGB_8888,
                )
                wide.copyPixelsFromBuffer(plane.buffer)
                val bitmap = Bitmap.createBitmap(wide, 0, 0, image.width, image.height)
                val file = File(outputDir(), "截屏_${stamp()}.png")
                FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
                file.absolutePath
            } catch (_: Throwable) {
                null
            } finally {
                image.close()
            }
            release()
            onFinished?.invoke(path, false)
        }, main)
        // 兜底：3 秒没拿到画面就放弃。
        main.postDelayed({
            if (!done) {
                done = true
                release()
                onFinished?.invoke(null, false)
            }
        }, 3000)
    }

    private fun record(context: Context, p: MediaProjection) {
        val m = metrics(context)
        // 编码器要求偶数尺寸；分辨率封顶 1080p 宽，文件不至于太大。
        val scale = if (m.widthPixels > 1080) 1080f / m.widthPixels else 1f
        val width = ((m.widthPixels * scale).toInt() / 2) * 2
        val height = ((m.heightPixels * scale).toInt() / 2) * 2
        val file = File(outputDir(), "录屏_${stamp()}.mp4")
        val r = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
        try {
            r.setVideoSource(MediaRecorder.VideoSource.SURFACE)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
            r.setVideoSize(width, height)
            r.setVideoFrameRate(30)
            r.setVideoEncodingBitRate(6_000_000)
            r.setOutputFile(file.absolutePath)
            r.prepare()
            display = p.createVirtualDisplay(
                "YuanChuanRecord", width, height, m.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, r.surface, null, main,
            )
            r.start()
            recorder = r
            recordFile = file
            recording = true
            onRecordingChanged?.invoke(true)
        } catch (_: Throwable) {
            try { r.release() } catch (_: Throwable) {}
            release()
            onFinished?.invoke(null, true)
        }
    }

    fun stopRecording() {
        if (!recording) return
        finishRecording()
    }

    private fun finishRecording() {
        val r = recorder
        val file = recordFile
        recording = false
        onRecordingChanged?.invoke(false)
        var ok = true
        try { r?.stop() } catch (_: Throwable) { ok = false }
        try { r?.release() } catch (_: Throwable) {}
        recorder = null
        recordFile = null
        release()
        onFinished?.invoke(if (ok && file != null && file.length() > 0) file.absolutePath else null, true)
    }

    private fun release() {
        try { display?.release() } catch (_: Throwable) {}
        display = null
        try { reader?.close() } catch (_: Throwable) {}
        reader = null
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
        } catch (_: Throwable) {
            ScreenCapture.onFinished?.invoke(null, mode == ScreenCapture.MODE_RECORD)
            finish()
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == request && resultCode == RESULT_OK && data != null) {
            // 交给前台服务（需先切到 mediaProjection 类型）再开始。
            startService(
                Intent(this, TransferService::class.java)
                    .setAction(TransferService.actionCapture)
                    .putExtra("mode", mode)
                    .putExtra("resultCode", resultCode)
                    .putExtra("data", data),
            )
        } else {
            ScreenCapture.onFinished?.invoke(null, mode == ScreenCapture.MODE_RECORD)
        }
        finish()
        overridePendingTransition(0, 0)
    }
}
