package __PACKAGE__

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/**
 * بيشيّك كل 15 دقيقة (حتى والبرنامج مقفول) على تنبيهات الإدارة للعميل،
 * ويظهر إشعار على الشاشة + عدد التنبيهات على أيقونة البرنامج.
 */
class AlertsWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {
    override fun doWork(): Result {
        try { check(applicationContext) } catch (e: Exception) { }
        return Result.success()
    }

    companion object {
        private const val CHANNEL = "alerts"
        private const val NOTIF_ID = 5501

        fun schedule(context: Context) {
            val c = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
            val req = PeriodicWorkRequestBuilder<AlertsWorker>(15, TimeUnit.MINUTES).setConstraints(c).build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork("alerts", ExistingPeriodicWorkPolicy.KEEP, req)
        }

        fun runNow(context: Context) {
            WorkManager.getInstance(context).enqueue(OneTimeWorkRequestBuilder<AlertsWorker>().build())
        }

        fun clear(context: Context) {
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTIF_ID)
        }

        fun check(context: Context) {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val token = prefs.getString("flutter.token", "") ?: ""
            if (token.isEmpty()) return
            val servers = (prefs.getString("flutter.topup_servers", "") ?: "")
                .split(",").map { it.trim().trimEnd('/') }.filter { it.isNotEmpty() }
            var body: String? = null
            for ((i, base) in servers.withIndex()) {
                try {
                    val conn = URL("$base/api/messages").openConnection() as HttpURLConnection
                    try {
                        conn.connectTimeout = if (i == 0 && servers.size > 1) 5000 else 12000
                        conn.readTimeout = 15000
                        conn.setRequestProperty("Authorization", "Bearer $token")
                        if (conn.responseCode in 200..299) {
                            body = conn.inputStream.bufferedReader(Charsets.UTF_8).readText()
                            break
                        }
                    } finally {
                        conn.disconnect()
                    }
                } catch (e: Exception) { }
            }
            val arr = try { JSONObject(body ?: return).optJSONArray("data") } catch (e: Exception) { null } ?: return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (arr.length() == 0) { nm.cancel(NOTIF_ID); return }
            var maxId = 0L
            for (k in 0 until arr.length()) maxId = maxOf(maxId, arr.getJSONObject(k).optLong("id"))
            val state = context.getSharedPreferences("client_alerts", Context.MODE_PRIVATE)
            val isNew = maxId > state.getLong("max_id", 0)
            state.edit().putLong("max_id", maxId).apply()
            val first = arr.getJSONObject(arr.length() - 1)
            if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
                val ch = NotificationChannel(CHANNEL, "تنبيهات الإدارة", NotificationManager.IMPORTANCE_HIGH)
                ch.setShowBadge(true)
                nm.createNotificationChannel(ch)
            }
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val pi = PendingIntent.getActivity(context, 0, launch,
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
            val title = first.optString("title").ifEmpty { "تنبيه من الإدارة" }
            val n = NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(context.applicationInfo.icon)
                .setContentTitle(if (arr.length() > 1) "عندك ${arr.length()} تنبيهات" else title)
                .setContentText(first.optString("body"))
                .setStyle(NotificationCompat.BigTextStyle().bigText(first.optString("body")))
                .setNumber(arr.length())
                .setBadgeIconType(NotificationCompat.BADGE_ICON_SMALL)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setOnlyAlertOnce(!isNew)
                .setAutoCancel(true)
                .setContentIntent(pi)
                .build()
            try { nm.notify(NOTIF_ID, n) } catch (e: SecurityException) { }
        }
    }
}
