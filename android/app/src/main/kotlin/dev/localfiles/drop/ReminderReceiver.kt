package dev.localfiles.drop

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.UUID

class ReminderReceiver : BroadcastReceiver() {
    companion object {
        private const val CHANNEL = "ai_reminders_v1"
        private const val FIRE = "dev.localfiles.drop.REMIND"

        private fun store(c: Context) = c.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE)

        private fun enabled(c: Context): Boolean {
            val manager = c.getSystemService(NotificationManager::class.java)!!
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "待办提醒", NotificationManager.IMPORTANCE_HIGH)
            )
            return manager.areNotificationsEnabled() &&
                manager.getNotificationChannel(CHANNEL).importance != NotificationManager.IMPORTANCE_NONE
        }

        private fun schedule(c: Context, id: String, at: Long) {
            val intent = Intent(c, ReminderReceiver::class.java)
                .setAction(FIRE).setData(Uri.fromParts("reminder", id, null))
            val alarm = PendingIntent.getBroadcast(c, 0, intent, PendingIntent.FLAG_IMMUTABLE)
            val manager = c.getSystemService(AlarmManager::class.java)!!
            if (Build.VERSION.SDK_INT < 31 || manager.canScheduleExactAlarms()) {
                manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
            } else {
                manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
            }
        }

        private fun restore(c: Context) {
            for ((id, raw) in store(c).all) {
                runCatching { schedule(c, id, JSONObject(raw as String).getLong("at")) }
            }
        }

        fun bind(c: Context, messenger: BinaryMessenger) {
            restore(c)
            MethodChannel(messenger, "local_file_drop/reminders").setMethodCallHandler { call, result ->
                try {
                    val prefs = store(c)
                    when (call.method) {
                        "pending" -> result.success(prefs.all.values.map {
                            val row = JSONObject(it as String)
                            mapOf("title" to row.getString("title"), "at" to row.getLong("at"))
                        })
                        "create" -> {
                            val title = call.argument<String>("title")!!
                            val at = call.argument<Number>("at")!!.toLong()
                            require(title.isNotBlank() && title.length <= 120 && at > System.currentTimeMillis())
                            if (!enabled(c)) {
                                result.error("disabled", "请先开启原传的待办通知", null)
                                return@setMethodCallHandler
                            }
                            val id = UUID.randomUUID().toString()
                            val row = JSONObject().put("title", title).put("at", at)
                            try {
                                check(prefs.edit().putString(id, row.toString()).commit())
                                schedule(c, id, at)
                            } catch (e: Exception) {
                                prefs.edit().remove(id).commit()
                                throw e
                            }
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("reminder", "读写或调度失败", null)
                }
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED ||
            intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            restore(context)
            return
        }
        if (intent.action != FIRE) return
        val id = intent.data?.schemeSpecificPart ?: return
        val prefs = store(context)
        val raw = prefs.getString(id, null) ?: return
        runCatching {
            if (!enabled(context)) return
            val notification = Notification.Builder(context, CHANNEL)
                .setSmallIcon(context.applicationInfo.icon)
                .setContentTitle("原传 · 待办提醒")
                .setContentText(JSONObject(raw).getString("title"))
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .build()
            context.getSystemService(NotificationManager::class.java)!!.notify(id, 1, notification)
            prefs.edit().remove(id).commit()
        }
    }
}
