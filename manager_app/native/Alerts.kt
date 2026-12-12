package com.master.manager

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.SharedPreferences
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat
import org.json.JSONObject

/**
 * تنبيه المدير بالطلبات اللي مستنية موافقة: إشعار + صفارة ثانيتين + الرقم على أيقونة البرنامج.
 */
object Alerts {
    private const val CHANNEL = "reviews"
    private const val NOTIF_ID = 4401
    private const val TICKET_ID = 4402

    fun check(context: Context) {
        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val body = Forwarder.get(context, prefs, "/api/manager/pending-count") ?: return
        val j = try { JSONObject(body) } catch (e: Exception) { return }
        checkTickets(context, j)
        val count = j.optInt("count", 0)
        val lastId = j.optLong("last_id", 0)
        val state = context.getSharedPreferences("manager_alerts", Context.MODE_PRIVATE)
        val seen = state.getLong("last_id", 0)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (count <= 0) {
            nm.cancel(NOTIF_ID)
            state.edit().putLong("last_id", lastId).apply()
            return
        }
        val isNew = lastId > seen
        show(context, nm, count, j.optString("last", ""), isNew)
        if (isNew) {
            beep()
            state.edit().putLong("last_id", lastId).apply()
        }
    }

    private fun show(context: Context, nm: NotificationManager, count: Int, last: String, alert: Boolean) {
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            val ch = NotificationChannel(CHANNEL, "طلبات مستنية موافقة", NotificationManager.IMPORTANCE_HIGH)
            ch.setShowBadge(true)
            nm.createNotificationChannel(ch)
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val pi = PendingIntent.getActivity(context, 0, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
        val n = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle("$count طلب شحن مستني موافقتك")
            .setContentText(if (last.isNotEmpty()) "آخر طلب: $last" else "افتح «الطلبات» وراجعها")
            .setNumber(count)
            .setBadgeIconType(NotificationCompat.BADGE_ICON_SMALL)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setOnlyAlertOnce(!alert)
            .setAutoCancel(false)
            .setContentIntent(pi)
            .build()
        try { nm.notify(NOTIF_ID, n) } catch (e: SecurityException) { }
    }

    /** تذاكر الدعم المفتوحة: إشعار منفصل + صفارة لما تيجي تذكرة جديدة */
    private fun checkTickets(context: Context, j: JSONObject) {
        if (!j.has("tickets")) return
        val count = j.optInt("tickets", 0)
        val lastId = j.optLong("ticket_last_id", 0)
        val state = context.getSharedPreferences("manager_alerts", Context.MODE_PRIVATE)
        val seen = state.getLong("ticket_last_id", -1)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (seen < 0) {   // أول مرة: مانطلعش إشعار بالتذاكر القديمة
            state.edit().putLong("ticket_last_id", lastId).apply()
            return
        }
        if (count <= 0) {
            nm.cancel(TICKET_ID)
            return
        }
        if (lastId <= seen) return
        state.edit().putLong("ticket_last_id", lastId).apply()
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            val ch = NotificationChannel(CHANNEL, "طلبات مستنية موافقة", NotificationManager.IMPORTANCE_HIGH)
            ch.setShowBadge(true)
            nm.createNotificationChannel(ch)
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val pi = PendingIntent.getActivity(context, 1, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
        val n = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle("تذكرة دعم جديدة")
            .setContentText(j.optString("ticket_last", "افتح «تذاكر الدعم»"))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pi)
            .build()
        try { nm.notify(TICKET_ID, n) } catch (e: SecurityException) { }
        beep()
    }

    /** صفارة لمدة ثانيتين */
    private fun beep() {
        try {
            val tg = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 100)
            tg.startTone(ToneGenerator.TONE_CDMA_ALERT_CALL_GUARD, 2000)
            Handler(Looper.getMainLooper()).postDelayed({ tg.release() }, 2300)
        } catch (e: Exception) { }
    }
}
