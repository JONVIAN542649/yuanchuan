package dev.localfiles.drop

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.UUID

class ReminderReceiver : BroadcastReceiver() {
    companion object {
        private const val CHANNEL = "ai_reminders_v1"
        private const val TODO_PREFS = "yuanchuan_todo_prefs"
        private const val KEY_SOUND = "todo_sound"
        private const val FIRE = "dev.localfiles.drop.REMIND"
        private val VALID_SOUNDS = setOf("dew", "velvet", "kalimba", "chime", "bubble", "felt", "mute")

        private fun store(c: Context) = c.getSharedPreferences(CHANNEL, Context.MODE_PRIVATE)

        private fun todoPrefs(c: Context) = c.getSharedPreferences(TODO_PREFS, Context.MODE_PRIVATE)

        private fun normalizeSound(raw: String?): String =
            if (raw != null && raw in VALID_SOUNDS) raw else "dew"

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

        private fun currentSound(c: Context): String =
            normalizeSound(todoPrefs(c).getString(KEY_SOUND, "dew"))

        private fun ensureChannel(c: Context, sound: String): String {
            val normalized = normalizeSound(sound)
            val id = "todo_v3_$normalized"
            val manager = c.getSystemService(NotificationManager::class.java)!!
            val channel = NotificationChannel(
                id,
                "待办（${soundLabel(normalized)}）",
                NotificationManager.IMPORTANCE_HIGH,
            )
            channel.enableVibration(true)
            if (normalized == "mute") {
                channel.setSound(null, null)
            } else {
                val uri = Uri.parse("android.resource://${c.packageName}/raw/$normalized")
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                channel.setSound(uri, attrs)
            }
            manager.createNotificationChannel(channel)
            manager.notificationChannels
                .filter { it.id.startsWith("todo_v2_") }
                .forEach { manager.deleteNotificationChannel(it.id) }
            return id
        }

        private fun enabled(c: Context): Boolean {
            val manager = c.getSystemService(NotificationManager::class.java)!!
            val chId = ensureChannel(c, currentSound(c))
            return manager.areNotificationsEnabled() &&
                manager.getNotificationChannel(chId).importance != NotificationManager.IMPORTANCE_NONE
        }

        private fun alarmIntent(c: Context, id: String) =
            Intent(c, ReminderReceiver::class.java)
                .setAction(FIRE).setData(Uri.fromParts("reminder", id, null))

        private fun cancelAlarm(c: Context, id: String) {
            val pending = PendingIntent.getBroadcast(
                c,
                0,
                alarmIntent(c, id),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE,
            )
            if (pending != null) {
                c.getSystemService(AlarmManager::class.java)?.cancel(pending)
                pending.cancel()
            }
        }

        private fun schedule(c: Context, id: String, at: Long) {
            val alarm = PendingIntent.getBroadcast(
                c,
                0,
                alarmIntent(c, id),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val manager = c.getSystemService(AlarmManager::class.java)!!
            if (Build.VERSION.SDK_INT < 31 || manager.canScheduleExactAlarms()) {
                manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
            } else {
                manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarm)
            }
        }

        private fun restore(c: Context) {
            for ((id, raw) in store(c).all) {
                runCatching {
                    val row = JSONObject(raw as String)
                    if (!row.optBoolean("done", false)) {
                        schedule(c, id, row.getLong("at"))
                    }
                }
            }
        }

        fun bind(c: Context, messenger: BinaryMessenger) {
            ensureChannel(c, currentSound(c))
            restore(c)
            MethodChannel(messenger, "local_file_drop/reminders").setMethodCallHandler { call, result ->
                try {
                    val prefs = store(c)
                    when (call.method) {
                        "pending" -> result.success(prefs.all.entries.map { (id, raw) ->
                            val row = JSONObject(raw as String)
                            mapOf(
                                "id" to id,
                                "title" to row.getString("title"),
                                "at" to row.getLong("at"),
                                "done" to row.optBoolean("done", false),
                            )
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
                            val row = JSONObject().put("title", title).put("at", at).put("done", false)
                            try {
                                check(prefs.edit().putString(id, row.toString()).commit())
                                schedule(c, id, at)
                            } catch (e: Exception) {
                                prefs.edit().remove(id).commit()
                                throw e
                            }
                            result.success(true)
                        }
                        "delete" -> {
                            val id = call.argument<String>("id") ?: throw IllegalArgumentException("id")
                            cancelAlarm(c, id)
                            check(prefs.edit().remove(id).commit())
                            result.success(true)
                        }
                        "update" -> {
                            val id = call.argument<String>("id") ?: throw IllegalArgumentException("id")
                            val title = call.argument<String>("title")!!
                            val at = call.argument<Number>("at")!!.toLong()
                            val done = call.argument<Boolean>("done") ?: false
                            require(title.isNotBlank() && title.length <= 120)
                            val row = JSONObject().put("title", title).put("at", at).put("done", done)
                            cancelAlarm(c, id)
                            check(prefs.edit().putString(id, row.toString()).commit())
                            if (!done && at > System.currentTimeMillis()) {
                                if (!enabled(c)) {
                                    result.error("disabled", "请先开启原传的待办通知", null)
                                    return@setMethodCallHandler
                                }
                                schedule(c, id, at)
                            }
                            result.success(true)
                        }
                        "setDone" -> {
                            val id = call.argument<String>("id") ?: throw IllegalArgumentException("id")
                            val done = call.argument<Boolean>("done") ?: false
                            val raw = prefs.getString(id, null) ?: throw IllegalArgumentException("missing")
                            val row = JSONObject(raw).put("done", done)
                            check(prefs.edit().putString(id, row.toString()).commit())
                            if (done) {
                                cancelAlarm(c, id)
                            } else {
                                val at = row.getLong("at")
                                if (at > System.currentTimeMillis()) schedule(c, id, at)
                            }
                            result.success(true)
                        }
                        "setSound" -> {
                            val sound = normalizeSound(call.argument<String>("sound"))
                            todoPrefs(c).edit().putString(KEY_SOUND, sound).apply()
                            ensureChannel(c, sound)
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
            val row = JSONObject(raw)
            if (row.optBoolean("done", false)) return
            if (!enabled(context)) return
            val chId = ensureChannel(context, currentSound(context))
            val notification = Notification.Builder(context, chId)
                .setSmallIcon(R.drawable.ic_stat_yuanchuan)
                .setContentTitle("原传 · 待办")
                .setContentText(row.getString("title"))
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .build()
            context.getSystemService(NotificationManager::class.java)!!.notify(id, 1, notification)
            prefs.edit().remove(id).commit()
        }
    }
}
