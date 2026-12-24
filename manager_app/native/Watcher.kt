package com.master.manager

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

/** فحص واحد: ابعت الإشعارات المتأجلة + شيّك على طلبات الشحن وتذاكر الدعم */
object Checker {
    @Volatile private var running = false
    fun run(context: Context) {
        if (running) return
        running = true
        try {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            try { Forwarder.flush(context, prefs) } catch (e: Exception) { }
            try { Alerts.check(context) } catch (e: Exception) { }
            try { ListenerGuard.check(context) } catch (e: Exception) { }
            try { ChargeService.ensure(context) } catch (e: Exception) { }   // موبايل الشحن يفضل شغال
        } finally {
            running = false
        }
    }
}

/**
 * منبّه النظام: كل دقيقتين تقريبًا (وفي وضع الخمول النظام بيسمح بيه كل ~10 دقايق)
 * — شغال حتى والبرنامج مقفول وبعد ريستارت الموبايل.
 */
class Watcher : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        if (Quiet.on(app)) return
        if (intent.action == ACTION_DISMISS) {   // إشعار WE اتمسح — مايرجعش غير مع بيانات جديدة
            Alerts.onDismissed(app, intent.getStringExtra("key") ?: return)
            return
        }
        if (intent.action == ACTION_REPOST) KeepAlive.start(app)   // إشعار اتمسح من الشريط — يرجع
        schedule(app)
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            KeepAlive.start(app)
        }
        val pending = goAsync()
        Thread {
            try { Checker.run(app) } catch (e: Exception) { } finally { pending.finish() }
        }.start()
    }

    companion object {
        private const val EVERY_MS = 2 * 60 * 1000L
        const val ACTION_REPOST = "com.master.manager.REPOST"
        const val ACTION_DISMISS = "com.master.manager.DISMISS"

        fun schedule(context: Context) {
            if (Quiet.on(context)) return
            try {
                val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
                val pi = PendingIntent.getBroadcast(context, 91, Intent(context, Watcher::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
                val at = SystemClock.elapsedRealtime() + EVERY_MS
                val exactOk = Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms()
                if (Build.VERSION.SDK_INT >= 23 && exactOk) {
                    am.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pi)
                } else if (Build.VERSION.SDK_INT >= 23) {
                    am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pi)
                } else {
                    am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pi)
                }
            } catch (e: Exception) { }
        }
    }
}

/**
 * خدمة مراقبة مستمرة (إشعار صغير ثابت): بتشيّك كل دقيقة على الطلبات والتذاكر.
 * بتتقفل من الإعدادات («مراقبة مستمرة في الخلفية»).
 */
class KeepAlive : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var wake: android.os.PowerManager.WakeLock? = null
    private val loop = object : Runnable {
        override fun run() {
            Thread { try { Checker.run(applicationContext) } catch (e: Exception) { } }.start()
            // خدمة قراءة الإشعارات وقفت (حتى لو النظام مش قايل)؟ الحارس بيرجّعها وينبّه — جوه Checker.run
            handler.postDelayed(this, 60_000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
                val ch = NotificationChannel(CHANNEL, "مراقبة الطلبات في الخلفية", NotificationManager.IMPORTANCE_MIN)
                ch.setShowBadge(false)
                nm.createNotificationChannel(ch)
            }
            val launch = packageManager.getLaunchIntentForPackage(packageName)
            val pi = PendingIntent.getActivity(this, 3, launch,
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
            val n: Notification = NotificationCompat.Builder(this, CHANNEL)
                .setSmallIcon(applicationInfo.icon)
                .setContentTitle("المدير شغال")
                .setContentText("بيراقب طلبات الشحن وتذاكر الدعم")
                .setPriority(NotificationCompat.PRIORITY_MIN)
                .setOngoing(true)
                .setShowWhen(false)
                .setDeleteIntent(Alerts.repostIntent(this, NOTIF_ID))
                .setContentIntent(pi)
                .build()
            val type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
            ServiceCompat.startForeground(this, NOTIF_ID, n, type)
        } catch (e: Exception) {
            // النظام رفض تشغيل الخدمة في المقدمة — المنبّه هيكمل الفحص
            stopSelf()
            return START_NOT_STICKY
        }
        // المعالج يفضل صاحي والشاشة مقفولة علشان الفحص كل دقيقة يحصل في وقته
        // (مع استثناء البرنامج من توفير البطارية، الأندرويد بيسيبه يوصل للنت في وضع الخمول)
        try {
            if (wake == null) {
                wake = (getSystemService(Context.POWER_SERVICE) as android.os.PowerManager)
                    .newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "manager:keepalive")
                    .apply { setReferenceCounted(false); acquire() }
            }
        } catch (e: Exception) { }
        handler.removeCallbacks(loop)
        handler.post(loop)
        return START_STICKY
    }

    override fun onDestroy() {
        handler.removeCallbacks(loop)
        try { if (wake?.isHeld == true) wake?.release() } catch (e: Exception) { }
        wake = null
        super.onDestroy()
        // لو اتقفلت وهي مفعّلة: المنبّه يرجّعها
        if (enabled(applicationContext)) Watcher.schedule(applicationContext)
    }

    /** المدير شال البرنامج من قايمة البرامج المفتوحة: الخدمة تكمل */
    override fun onTaskRemoved(rootIntent: Intent?) {
        if (enabled(applicationContext)) {
            Watcher.schedule(applicationContext)
            start(applicationContext)
        }
        super.onTaskRemoved(rootIntent)
    }

    companion object {
        private const val CHANNEL = "keepalive"
        private const val NOTIF_ID = 4403

        fun enabled(context: Context): Boolean =
            context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getBoolean("flutter.keep_alive", true)

        fun start(context: Context) {
            if (!enabled(context) || Quiet.on(context)) return
            try {
                val i = Intent(context, KeepAlive::class.java)
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i) else context.startService(i)
            } catch (e: Exception) { }
        }

        fun stop(context: Context) {
            try { context.stopService(Intent(context, KeepAlive::class.java)) } catch (e: Exception) { }
        }
    }
}


/**
 * «إغلاق تام» للموبايل ده (موبايل مراجعة بس — موبايل تاني هو اللي بيستقبل الإشعارات):
 * بيوقف قراية الإشعارات، المنبّه، خدمة المراقبة، موبايل الشحن، قراية OTP، وبيمسح الإشعارات — ومايرجعش لوحده
 * (ولا بعد ريستارت) غير لما المدير يدوس «رجّع التشغيل».
 */
object Quiet {
    private fun prefs(c: Context) = c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
    fun on(c: Context) = prefs(c).getBoolean("flutter.review_only", false)

    private fun components(c: Context) = listOf(
        android.content.ComponentName(c, NotifListener::class.java),
        android.content.ComponentName(c, Watcher::class.java),
        android.content.ComponentName(c, SmsOtp::class.java))

    fun shutdown(c: Context) {
        val app = c.applicationContext
        prefs(app).edit().putBoolean("flutter.review_only", true).putBoolean("flutter.otp_reader", false).commit()
        try {
            val am = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            am.cancel(PendingIntent.getBroadcast(app, 91, Intent(app, Watcher::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)))
        } catch (e: Exception) { }
        try { KeepAlive.stop(app) } catch (e: Exception) { }
        try { ChargeStore.setEnabled(app, false); ChargeService.stop(app) } catch (e: Exception) { }
        val pm = app.packageManager
        for (cn in components(app)) try {
            pm.setComponentEnabledSetting(cn, android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                android.content.pm.PackageManager.DONT_KILL_APP)
        } catch (e: Exception) { }
        try { (app.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager).cancelAll() } catch (e: Exception) { }
    }

    fun resume(c: Context) {
        val app = c.applicationContext
        prefs(app).edit().putBoolean("flutter.review_only", false).commit()
        val pm = app.packageManager
        for (cn in components(app)) try {
            pm.setComponentEnabledSetting(cn, android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
                android.content.pm.PackageManager.DONT_KILL_APP)
        } catch (e: Exception) { }
        Watcher.schedule(app)
        KeepAlive.start(app)
        try { if (Build.VERSION.SDK_INT >= 24) android.service.notification.NotificationListenerService.requestRebind(
            android.content.ComponentName(app, NotifListener::class.java)) } catch (e: Exception) { }
    }
}
