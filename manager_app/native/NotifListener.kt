package com.master.manager

import android.app.Notification
import android.content.Context
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * بيقرا إشعارات برنامج المحفظة وبرنامج إنستاباي اللي المدير اختارهم من الإعدادات
 * ويبعتها لسيرفر الشحن يحللها ويأكد التحويل. لو مفيش نت بتتحفظ في طابور.
 */
class NotifListener : NotificationListenerService() {
    companion object {
        @Volatile var connected = false
    }
    private val recent = LinkedHashMap<String, Long>()
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val poll = object : Runnable {
        override fun run() {
            Thread {
                try {
                    // لو النت رجع: ابعت الإشعارات المتأجلة فورًا، وبعدين شيّك على الطلبات المعلّقة
                    Forwarder.flush(this@NotifListener,
                        getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE))
                    Alerts.check(this@NotifListener)
                } catch (e: Exception) { }
            }.start()
            handler.postDelayed(this, 60_000)
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        try {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val pkg = sbn.packageName ?: return
            val method = when {
                pkg in pkgs(prefs, "flutter.notif_pkgs_vodafone") -> "vodafone"
                pkg in pkgs(prefs, "flutter.notif_pkgs_instapay") -> "instapay"
                else -> return   // برنامج مش متختار: مالناش دعوة بيه خالص (ولا حتى بنسجله)
            }
            val n = sbn.notification ?: return
            if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) { Diag.log(prefs, pkg, "summary", ""); return }
            val ex = n.extras ?: return
            val title = ex.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
            val big = ex.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
            val lines = ex.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)?.joinToString("\n") { it.toString() }
            val text = big ?: lines ?: ex.getCharSequence(Notification.EXTRA_TEXT)?.toString() ?: ""
            if (title.isBlank() && text.isBlank()) { Diag.log(prefs, pkg, "empty", ""); return }

            // نفس الإشعار ممكن يتحدث كذا مرة — نبعته مرة واحدة
            val sig = "$pkg|$title|$text"
            synchronized(recent) {
                val t = System.currentTimeMillis()
                recent.entries.removeAll { t - it.value > 10 * 60 * 1000 }
                if (recent.containsKey(sig)) { Diag.log(prefs, pkg, "dup", title); return }
                recent[sig] = t
            }
            val appName = try {
                packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
            } catch (e: Exception) { pkg }
            val json = JSONObject()
                .put("package", pkg).put("app_name", appName).put("method", method)
                .put("title", title).put("text", text).put("posted_at", sbn.postTime)
            // الموبايل ممكن يكون نايم (الشاشة مقفولة): نصحّي المعالج لحد ما الإشعار يتبعت
            val wl = try {
                (getSystemService(Context.POWER_SERVICE) as android.os.PowerManager)
                    .newWakeLock(android.os.PowerManager.PARTIAL_WAKE_LOCK, "manager:notif").apply { acquire(60_000) }
            } catch (e: Exception) { null }
            Thread {
                try {
                    if (Forwarder.send(this, prefs, "/api/manager/notification", json)) {
                        Diag.log(prefs, pkg, "sent", title)
                        Forwarder.flush(this, prefs)   // النت رجع — ابعت أي إشعارات متأجلة
                        Alerts.check(this)             // لو الإشعار راح «مراجعة» نبّه المدير فورًا
                    } else {
                        Diag.log(prefs, pkg, "queued:" + Forwarder.lastError, title)
                        Forwarder.enqueue(prefs, json)
                    }
                } catch (e: Exception) {
                    Diag.log(prefs, pkg, "queued:" + e.javaClass.simpleName, title)
                    Forwarder.enqueue(prefs, json)
                } finally {
                    try { if (wl?.isHeld == true) wl.release() } catch (e: Exception) { }
                }
            }.start()
        } catch (e: Exception) {
            // ما نوقعش الخدمة أبدًا
        }
    }

    /** لما النظام يشغّل الخدمة (بعد ريستارت أو فتح الشاشة) ابعت المتأجل */
    override fun onListenerConnected() {
        connected = true
        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        prefs.edit().putString("flutter.notif_listener_at", System.currentTimeMillis().toString()).apply()
        Thread { try { Forwarder.flush(this, prefs) } catch (e: Exception) { } }.start()
        handler.removeCallbacks(poll)
        handler.post(poll)   // كل دقيقة: فيه طلبات مستنية موافقة؟
        // أول ما النت يرجع: ابعت المتأجل على طول
        try {
            if (netCb == null && Build.VERSION.SDK_INT >= 24) {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
                netCb = object : android.net.ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: android.net.Network) {
                        Thread {
                            try {
                                Thread.sleep(3000)
                                Forwarder.flush(this@NotifListener, prefs)
                                Alerts.check(this@NotifListener)
                            } catch (e: Exception) { }
                        }.start()
                    }
                }
                cm.registerDefaultNetworkCallback(netCb!!)
            }
        } catch (e: Exception) { }
    }

    private var netCb: android.net.ConnectivityManager.NetworkCallback? = null

    override fun onListenerDisconnected() {
        connected = false
        try {
            getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).edit()
                .putString("flutter.notif_listener_off", System.currentTimeMillis().toString()).apply()
        } catch (e: Exception) { }
        handler.removeCallbacks(poll)
        try {
            netCb?.let { (getSystemService(Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager).unregisterNetworkCallback(it) }
        } catch (e: Exception) { }
        netCb = null
    }

    private fun pkgs(prefs: SharedPreferences, key: String): Set<String> =
        (prefs.getString(key, "") ?: "").split(",").map { it.trim() }.filter { it.isNotEmpty() }.toSet()
}

object Forwarder {
    private fun clean(u: String?): String {
        var b = (u ?: "").trim()
        if (b.isEmpty()) return b
        if (!b.startsWith("http://") && !b.startsWith("https://")) b = "http://$b"
        return b.trimEnd('/')
    }

    /** واي فاي ← الداخلي (5 ث) ثم الخارجي (12 ث). داتا ← الخارجي على طول. */
    private fun candidates(context: Context, prefs: SharedPreferences): List<Pair<String, Int>> {
        val local = clean(prefs.getString("flutter.server_local", ""))
        var external = clean(prefs.getString("flutter.server_external", ""))
        if (external.isEmpty()) external = clean(prefs.getString("flutter.server_url", ""))
        val onWifi = isWifi(context)
        val list = mutableListOf<Pair<String, Int>>()
        if (onWifi && local.isNotEmpty()) list.add(local to 5000)
        if (external.isNotEmpty()) list.add(external to 12000)
        if (!onWifi && external.isEmpty() && local.isNotEmpty()) list.add(local to 5000)
        return list
    }

    private fun isWifi(context: Context): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        return if (Build.VERSION.SDK_INT >= 23) {
            val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        } else {
            @Suppress("DEPRECATION")
            cm.activeNetworkInfo?.type == ConnectivityManager.TYPE_WIFI
        }
    }

    @Volatile var lastError = ""

    fun send(context: Context, prefs: SharedPreferences, path: String, json: JSONObject): Boolean {
        val key = prefs.getString("flutter.manager_key", "") ?: ""
        val list = candidates(context, prefs)
        if (list.isEmpty()) { lastError = "no-server"; return false }
        for ((base, timeout) in list) {
            try {
                val code = post("$base$path", key, json, timeout)
                if (code in 200..299) return true
                lastError = "http$code"
            } catch (e: Exception) {
                lastError = e.javaClass.simpleName
            }
        }
        return false
    }

    /** GET بنفس ترتيب العناوين (داخلي/خارجي) — يرجّع النص أو null */
    fun get(context: Context, prefs: SharedPreferences, path: String): String? {
        val key = prefs.getString("flutter.manager_key", "") ?: ""
        for ((base, timeout) in candidates(context, prefs)) {
            try {
                val conn = URL("$base$path").openConnection() as HttpURLConnection
                try {
                    conn.connectTimeout = timeout
                    conn.readTimeout = 15000
                    conn.setRequestProperty("X-Manager-Key", key)
                    if (conn.responseCode in 200..299) return conn.inputStream.bufferedReader(Charsets.UTF_8).readText()
                } finally {
                    conn.disconnect()
                }
            } catch (e: Exception) {
                // جرّب العنوان اللي بعده
            }
        }
        return null
    }

    private fun post(url: String, key: String, json: JSONObject, connectTimeout: Int): Int {
        val conn = URL(url).openConnection() as HttpURLConnection
        return try {
            conn.requestMethod = "POST"
            conn.connectTimeout = connectTimeout
            conn.readTimeout = 15000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            conn.setRequestProperty("X-Manager-Key", key)
            conn.outputStream.use { it.write(json.toString().toByteArray(Charsets.UTF_8)) }
            conn.responseCode
        } finally {
            conn.disconnect()
        }
    }

    /** يبعت الإشعارات المتأجلة (وقت ما كان مفيش نت) */
    @Synchronized
    fun flush(context: Context, prefs: SharedPreferences) {
        val arr = try { JSONArray(prefs.getString("flutter.notif_queue", "[]") ?: "[]") } catch (e: Exception) { JSONArray() }
        if (arr.length() == 0) return
        val left = JSONArray()
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            if (!send(context, prefs, "/api/manager/notification", item)) left.put(item)
        }
        prefs.edit().putString("flutter.notif_queue", left.toString()).commit()
    }

    @Synchronized
    fun enqueue(prefs: SharedPreferences, json: JSONObject) {
        val arr = try {
            JSONArray(prefs.getString("flutter.notif_queue", "[]") ?: "[]")
        } catch (e: Exception) {
            JSONArray()
        }
        arr.put(json)
        // آخر 200 بس
        val out = JSONArray()
        val start = maxOf(0, arr.length() - 200)
        for (i in start until arr.length()) out.put(arr.get(i))
        prefs.edit().putString("flutter.notif_queue", out.toString()).commit()
    }
}


/** سجل تشخيص: كل إشعار وصل للخدمة واتعمل فيه إيه (آخر 40) — بيظهر في الإعدادات */
object Diag {
    @Synchronized
    fun log(prefs: SharedPreferences, pkg: String, result: String, title: String) {
        try {
            val arr = try { JSONArray(prefs.getString("flutter.notif_debug", "[]") ?: "[]") } catch (e: Exception) { JSONArray() }
            arr.put(JSONObject().put("t", System.currentTimeMillis()).put("pkg", pkg).put("r", result).put("title", title.take(60)))
            val out = JSONArray()
            for (i in maxOf(0, arr.length() - 40) until arr.length()) out.put(arr.get(i))
            prefs.edit().putString("flutter.notif_debug", out.toString()).apply()
        } catch (e: Exception) { }
    }
}
