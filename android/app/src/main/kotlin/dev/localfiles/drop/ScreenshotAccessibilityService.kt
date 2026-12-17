package dev.localfiles.drop

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import androidx.annotation.RequiresApi
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

/// 无障碍快捷截屏：仅在点击悬浮球截屏时调用系统官方 takeScreenshot()，
/// 不订阅任何无障碍事件，不读取窗口内容，不点击时完全休眠。
class ScreenshotAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: ScreenshotAccessibilityService? = null

        fun isAvailable(): Boolean =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && instance != null
    }

    private val main = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun onServiceConnected() {
        instance = this
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        instance = null
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    @RequiresApi(Build.VERSION_CODES.R)
    fun captureToFile(outputDir: File, fileName: String, onResult: (String?, Int?) -> Unit) {
        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                ioExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(screenshotResult: ScreenshotResult) {
                        val buffer = screenshotResult.hardwareBuffer
                        var hwBitmap: Bitmap? = null
                        var softBitmap: Bitmap? = null
                        val path = try {
                            hwBitmap = Bitmap.wrapHardwareBuffer(buffer, screenshotResult.colorSpace)
                                ?: return main.post { onResult(null, null) }.let { null }
                            softBitmap = hwBitmap.copy(Bitmap.Config.ARGB_8888, false)
                            outputDir.mkdirs()
                            val file = File(outputDir, fileName)
                            FileOutputStream(file).use { out ->
                                softBitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                            }
                            file.absolutePath
                        } catch (e: Throwable) {
                            Log.e("YuanChuanShot", "takeScreenshot save failed", e)
                            null
                        } finally {
                            softBitmap?.recycle()
                            hwBitmap?.recycle()
                            try {
                                buffer.close()
                            } catch (_: Throwable) {}
                        }
                        main.post { onResult(path, null) }
                    }

                    override fun onFailure(errorCode: Int) {
                        Log.e("YuanChuanShot", "takeScreenshot failed: $errorCode")
                        main.post { onResult(null, errorCode) }
                    }
                },
            )
        } catch (e: Throwable) {
            Log.e("YuanChuanShot", "takeScreenshot threw", e)
            main.post { onResult(null, null) }
        }
    }
}
