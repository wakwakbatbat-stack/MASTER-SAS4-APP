package com.master.manager

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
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
    private const val SUSPECT_ID = 4404
    private const val WE_ID = 4406
    private const val SIG_ID = 4407
    private const val LISTENER_ID = 4408
    private const val AG_ID = 4409
    private const val CHANNEL_SILENT = "reviews_silent"

    /** صوت التنبيهات مفعّل؟ (توجل من برنامج المدير، محفوظ في SharedPreferences المشترك مع Flutter) */
    private fun soundOn(context: Context): Boolean =
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getBoolean("flutter.alerts_sound", true)

    /** يرجّع قناة الإشعار المناسبة (بصوت أو صامتة) وبيتأكد إن الاتنين موجودين */
    private fun chan(context: Context, nm: NotificationManager): String {
        if (Build.VERSION.SDK_INT >= 26) {
            if (nm.getNotificationChannel(CHANNEL) == null)
                nm.createNotificationChannel(NotificationChannel(CHANNEL, "طلبات مستنية موافقة",
                    NotificationManager.IMPORTANCE_HIGH).apply { setShowBadge(true) })
            if (nm.getNotificationChannel(CHANNEL_SILENT) == null)
                nm.createNotificationChannel(NotificationChannel(CHANNEL_SILENT, "تنبيهات صامتة",
                    NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(true); setSound(null, null) })
        }
        return if (soundOn(context)) CHANNEL else CHANNEL_SILENT
    }

    @Synchronized
    fun check(context: Context) {
        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val body = Forwarder.get(context, prefs, "/api/manager/pending-count") ?: return
        val j = try { JSONObject(body) } catch (e: Exception) { return }
        checkTickets(context, j)
        checkSuspect(context, j)
        checkWe(context, j)
        checkSig(context, j)
        checkAg(context, j)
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
            if (soundOn(context)) beep()
            state.edit().putLong("last_id", lastId).apply()
        }
    }

    private fun show(context: Context, nm: NotificationManager, count: Int, last: String, alert: Boolean) {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val pi = PendingIntent.getActivity(context, 0, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
        val n = NotificationCompat.Builder(context, chan(context, nm))
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle("$count طلب شحن مستني موافقتك")
            .setContentText(if (last.isNotEmpty()) "آخر طلب: $last" else "افتح «الطلبات» وراجعها")
            .setNumber(count)
            .setBadgeIconType(NotificationCompat.BADGE_ICON_SMALL)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setOnlyAlertOnce(!alert)
            .setAutoCancel(false)
            .setOngoing(true)
            .setDeleteIntent(repostIntent(context, NOTIF_ID))
            .setContentIntent(pi)
            .build()
        try { nm.notify(NOTIF_ID, n) } catch (e: SecurityException) { }
    }

    /** تذاكر الدعم: تذكرة جديدة أو رد جديد من المشترك (حتى على تذكرة قديمة) — إشعار + صفارة */
    private fun checkTickets(context: Context, j: JSONObject) {
        if (!j.has("tickets")) return
        side(context, j.optInt("tickets", 0), j.optString("ticket_sig", ""), "ticket_sig", TICKET_ID,
            { n -> if (n == 1) "رسالة دعم جديدة" else "$n تذاكر دعم فيها رسايل جديدة" },
            j.optString("ticket_last", "افتح «تذاكر الدعم»"))
    }

    /** إشعار تحويل البرنامج شاكك فيه أو مفيش طلب مطابق له */
    private fun checkSuspect(context: Context, j: JSONObject) {
        if (!j.has("suspect")) return
        side(context, j.optInt("suspect", 0), j.optLong("suspect_last_id", 0).toString(), "suspect_last", SUSPECT_ID,
            { n -> if (n == 1) "تحويل محتاج مراجعتك" else "$n تحويلات محتاجة مراجعتك" },
            "آخر واحد: " + j.optString("suspect_last", "") + " — افتح «الإشعارات»")
    }

    /** خطوط WE: قرب الخلوص / الرصيد مش كفاية (الشديد بيتكرر بصوت لحد ما يتحل) */
    private fun checkWe(context: Context, j: JSONObject) {
        if (!j.has("we")) return
        val title = j.optString("we_title", "تنبيه خطوط WE")
        // إشعار WE ينفع يتمسح — ومايرجعش غير لما بيانات الخط تتحدّث بأرقام جديدة (we_data)
        side(context, j.optInt("we", 0), j.optString("we_sig", ""), "we_sig", WE_ID,
            { _ -> (if (j.optString("we_level") == "critical") "🚨 " else "⚠️ ") + title },
            j.optString("we_text", "") + "\nافتح «خطوط WE» في برنامج المدير",
            dismissData = j.optString("we_data", "-"))
    }

    private fun checkSig(context: Context, j: JSONObject) {
        if (!j.has("sig")) return
        val title = j.optString("sig_title", "تنبيه إشارة الوصلات")
        side(context, j.optInt("sig", 0), j.optString("sig_sig", ""), "sig_sig", SIG_ID,
            { _ -> (if (j.optString("sig_level") == "critical") "🚨 " else "⚠️ ") + title },
            j.optString("sig_text", "") + "\nافتح «إشارة الوصلات» في برنامج المدير")
    }

    private fun checkAg(context: Context, j: JSONObject) {
        if (!j.has("ag")) return
        val title = j.optString("ag_title", "تنبيه الشحن الآلي")
        side(context, j.optInt("ag", 0), j.optString("ag_sig", ""), "ag_sig", AG_ID,
            { _ -> (if (j.optString("ag_level") == "critical") "🚨 " else "⚠️ ") + title },
            j.optString("ag_text", "") + "\nافتح «الشحن الآلي» في برنامج المدير")
    }

    /** تنبيه: قراءة الإشعارات واقفة على الموبايل ده (التحويلات مش هتتأكد لوحدها) */
    fun listenerDown(context: Context, down: Boolean) {
        side(context, if (down) 1 else 0, if (down) "down" else "", "listener_sig", LISTENER_ID,
            { _ -> "🚨 قراءة الإشعارات واقفة" },
            "التحويلات مش بتتقري دلوقتي. البرنامج بيحاول يشغّلها لوحده — لو التنبيه فضل: " +
                "افتح المدير ← الإعدادات ← «إعادة تشغيل خدمة القراءة»، أو اقفل قراءة الإشعارات للمدير وافتحها تاني.")
    }

    private fun side(context: Context, count: Int, key: String, stateKey: String, id: Int,
                     title: (Int) -> String, text: String, dismissData: String? = null) {
        val state = context.getSharedPreferences("manager_alerts", Context.MODE_PRIVATE)
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (count <= 0 || key.isEmpty() || key == "0") {
            nm.cancel(id)
            state.edit().putString(stateKey, "").putString("dismissed_$stateKey", "").apply()
            return
        }
        // إشعار ينفع يتمسح: لو المدير مسحه على نفس البيانات → مايظهرش لحد ما البيانات تتغيّر
        if (dismissData != null) {
            state.edit().putString("data_$stateKey", dismissData).apply()
            if (state.getString("dismissed_$stateKey", "") == dismissData) return
        }
        val changed = key != state.getString(stateKey, "")   // جديد = صفارة، غير كده الإشعار يفضل ظاهر بس
        if (changed) state.edit().putString(stateKey, key).apply()
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val pi = PendingIntent.getActivity(context, id, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
        val n = NotificationCompat.Builder(context, chan(context, nm))
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle(title(count))
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setNumber(count)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setOnlyAlertOnce(!changed)
            .setAutoCancel(false)
            .setOngoing(dismissData == null)
            .setDeleteIntent(if (dismissData == null) repostIntent(context, id) else dismissIntent(context, id, stateKey))
            .setContentIntent(pi)
            .build()
        try { nm.notify(id, n) } catch (e: SecurityException) { }
        if (changed && soundOn(context)) beep()
    }

    /** المدير مسح إشعار من النوع اللي ينفع يتمسح: نحفظ البيانات اللي اتمسح عليها */
    fun dismissIntent(context: Context, code: Int, stateKey: String): PendingIntent =
        PendingIntent.getBroadcast(context, 1900 + code,
            Intent(context, Watcher::class.java).setAction(Watcher.ACTION_DISMISS).putExtra("key", stateKey),
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))

    fun onDismissed(context: Context, stateKey: String) {
        val state = context.getSharedPreferences("manager_alerts", Context.MODE_PRIVATE)
        state.edit().putString("dismissed_$stateKey", state.getString("data_$stateKey", "") ?: "").apply()
    }

    /** لو المدير مسح الإشعار من الشريط: يرجع تاني على طول (بيتشال من جوه البرنامج بس) */
    fun repostIntent(context: Context, code: Int): PendingIntent =
        PendingIntent.getBroadcast(context, 900 + code,
            Intent(context, Watcher::class.java).setAction(Watcher.ACTION_REPOST),
            PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))

    /** صفارة لمدة ثانيتين */
    private fun beep() {
        try {
            val tg = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 100)
            tg.startTone(ToneGenerator.TONE_CDMA_ALERT_CALL_GUARD, 2000)
            Handler(Looper.getMainLooper()).postDelayed({ tg.release() }, 2300)
        } catch (e: Exception) { }
    }
}
