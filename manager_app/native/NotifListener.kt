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
        /** آخر مرة الخدمة اشتغلت فعلًا (كل 30 ثانية) — لو قدمت يبقى الخدمة واقفة حتى لو connected */
        @Volatile var lastBeat = 0L
    }

    private fun beat() {
        lastBeat = System.currentTimeMillis()
        try {
            getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE).edit()
                .putString("flutter.notif_listener_beat", lastBeat.toString()).apply()
        } catch (e: Exception) { }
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
            scanActive()   // أي إشعار فات (النظام ما ندهش علينا وقت الزحمة) بيتقري من الموجود في الشريط
            beat()
            handler.postDelayed(this, 30_000)
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        lastBeat = System.currentTimeMillis()
        handle(sbn)
        // وقت الزحمة النظام ممكن يجمّع/يأخّر النداءات: نراجع كل الإشعارات الموجودة في الشريط كمان
        handler.removeCallbacks(scanLater)
        handler.postDelayed(scanLater, 2500)
    }

    private val scanLater = Runnable { scanActive() }

    /** نقرا كل إشعارات برامج المحافظ الموجودة دلوقتي في الشريط — المكرر بيتشال بالبصمة */
    private fun scanActive() {
        try {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val sel = pkgs(prefs, "flutter.notif_pkgs_vodafone") + pkgs(prefs, "flutter.notif_pkgs_instapay")
            if (sel.isEmpty()) return
            val all = try { activeNotifications } catch (e: Exception) { null } ?: return
            for (sbn in all) if (sbn.packageName in sel) handle(sbn, quiet = true)
        } catch (e: Exception) { }
    }

    private fun handle(sbn: StatusBarNotification, quiet: Boolean = false) {
        try {
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val pkg = sbn.packageName ?: return
            if (prefs.getBoolean("flutter.review_only", false)) return   // موبايل مراجعة: «إغلاق تام»
            if (prefs.getBoolean("flutter.otp_reader", false)) otpCheck(prefs, sbn)
            val method = when {
                pkg in pkgs(prefs, "flutter.notif_pkgs_vodafone") -> "vodafone"
                pkg in pkgs(prefs, "flutter.notif_pkgs_instapay") -> "instapay"
                else -> return   // برنامج مش متختار: مالناش دعوة بيه خالص (ولا حتى بنسجله)
            }
            val n = sbn.notification ?: return
            val ex = n.extras ?: return
            val title = ex.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
            // لما الإشعارات بتكتر، البرنامج بيجمعها في إشعار واحد (سطور / رسايل محادثة) أو في «ملخص».
            // نفصلها رسالة رسالة علشان كل تحويل يتحلل لوحده، ونتجاهل اللي اتبعت قبل كده.
            val summary = n.flags and Notification.FLAG_GROUP_SUMMARY != 0
            curTicker = n.tickerText?.toString()
            curViews = null
            curNotif = n
            val parts = messagesOf(ex, !summary, sbn.postTime)
            if (parts.isEmpty()) {
                if (!quiet) Diag.log(prefs, pkg, if (summary) "summary" else "empty", title)
                return
            }
            val fresh = mutableListOf<Triple<String, String, Long>>()   // (عنوان، نص، وقت الرسالة)
            synchronized(recent) {
                val t = System.currentTimeMillis()
                recent.entries.removeAll { t - it.value > 24 * 3600 * 1000L }
                for ((ttl, txt, at) in parts) {
                    val sig = pkg + "|" + txt.replace(Regex("\\s+"), " ").trim()
                    if (recent.containsKey(sig)) continue
                    recent[sig] = t
                    fresh.add(Triple(ttl.ifBlank { title }, txt, at))
                }
                while (recent.size > 500) recent.remove(recent.keys.first())
            }
            if (fresh.isEmpty()) {
                if (!quiet) Diag.log(prefs, pkg, "dup", title)
                dismiss(prefs, sbn)   // اتقري قبل كده — امسحه عشان ما يتكررش في الفحص الدوري
                return
            }
            for ((ttl, txt, at) in fresh) forward(prefs, pkg, method, ttl, txt, at)
            dismiss(prefs, sbn)       // اتبعت للسيرفر — امسح الإشعار عشان لا يحصل تضارب في الإشعارات
        } catch (e: Exception) {
            // ما نوقعش الخدمة أبدًا
        }
    }

    /** مسح إشعار اتقري/اتبعت خلاص (عشان لا يحصل تضارب أو تكرار في الفحص الدوري).
     *  بيتحكم فيه إعداد flutter.notif_dismiss (مفعّل افتراضيًا)، وبيمسح الإشعارات اللي تنمسح بس.
     *  مهم: ما بيلمسش إشعارات الرسائل (SMS) ولا الإشعارات المجمّعة — دي مشتركة مع رسائل البنك/الشخصية
     *  في الهاتف، ومسحها بيخلي كل إشعارات الرسائل (وصوتها) تختفي فيبان كإن الهاتف كله بقى صامت.
     *  بيمسح بس إشعار تطبيق المحفظة المخصّص (فودافون كاش/إنستاباي كتطبيق لوحده). */
    private fun dismiss(prefs: SharedPreferences, sbn: StatusBarNotification) {
        try {
            if (!prefs.getBoolean("flutter.notif_dismiss", true)) return
            if (!sbn.isClearable) return
            val pkg = sbn.packageName ?: return
            if (isSmsApp(pkg)) return                                  // تطبيق رسائل = مشترك، ما نمسحوش
            val n = sbn.notification
            if (n != null && (n.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return  // ملخص مجمّع = بيشيل غيره
            cancelNotification(sbn.key)
        } catch (e: Exception) { }
    }

    /** هل الباكدج ده تطبيق رسائل SMS؟ (الافتراضي + أشهر التطبيقات) — عشان ما نمسحش رسائل البنك/الشخصي. */
    private fun isSmsApp(pkg: String): Boolean {
        try {
            if (pkg == android.provider.Telephony.Sms.getDefaultSmsPackage(this)) return true
        } catch (e: Exception) { }
        return pkg in setOf(
            "com.google.android.apps.messaging",   // Google Messages
            "com.samsung.android.messaging",       // Samsung Messages
            "com.android.mms", "com.android.messaging",
            "com.oppo.mms", "com.coloros.mms", "com.miui.mms", "com.xiaomi.mms",
            "com.huawei.message", "com.transsion.message", "com.truecaller.messenger",
        )
    }

    /** رسالة OTP من البنك لدفع WE (WE-FBB) → السيرفر، اللي بيقبلها بس لو موبايل الشحن مستنيها والمبلغ مطابق.
     *  مابنسجلش النص ولا الكود في أي مكان على التليفون. */
    private val otpSeen = HashMap<String, Long>()

    private fun otpCheck(prefs: android.content.SharedPreferences, sbn: StatusBarNotification) {
        try {
            val ex = sbn.notification?.extras ?: return
            val texts = mutableListOf<String>()
            ex.getCharSequence(Notification.EXTRA_BIG_TEXT)?.let { texts.add(it.toString()) }
            ex.getCharSequence(Notification.EXTRA_TEXT)?.let { texts.add(it.toString()) }
            try {
                ex.getParcelableArray(Notification.EXTRA_MESSAGES)?.forEach { m ->
                    (m as? android.os.Bundle)?.getCharSequence("text")?.let { texts.add(it.toString()) }
                }
            } catch (e: Exception) { }
            val re = Regex("OTP\\s*[:：]?\\s*[0-9٠-٩]{4,8}", RegexOption.IGNORE_CASE)
            for (t in texts.distinct()) {
                if (!re.containsMatchIn(t) || !t.uppercase().contains("WE-FBB")) continue
                val sig = t.hashCode().toString()
                synchronized(otpSeen) {
                    val now = System.currentTimeMillis()
                    otpSeen.entries.removeAll { now - it.value > 30 * 60_000L }
                    if (otpSeen.containsKey(sig)) return@synchronized
                    otpSeen[sig] = now
                    Thread { try { Forwarder.send(applicationContext, prefs, "/api/manager/otp", JSONObject().put("text", t)) } catch (e: Exception) { } }.start()
                }
            }
        } catch (e: Exception) { }
    }

    /** كل الرسايل اللي جوه الإشعار: محادثة (MessagingStyle) ← سطور (InboxStyle) ← النص الكبير ← النص */
    private fun messagesOf(ex: android.os.Bundle, allowPlain: Boolean, postTime: Long): List<Triple<String, String, Long>> {
        val out = mutableListOf<Triple<String, String, Long>>()
        try {
            val msgs = ex.getParcelableArray(Notification.EXTRA_MESSAGES)
            if (msgs != null) {
                for (m in msgs) {
                    val b = m as? android.os.Bundle ?: continue
                    val txt = b.getCharSequence("text")?.toString() ?: continue
                    val sender = b.getCharSequence("sender")?.toString() ?: ""
                    // وقت الرسالة نفسها (مش وقت تحديث الإشعار) علشان رسالة قديمة ما تتطابقش مع طلب جديد
                    val at = b.getLong("time", postTime).takeIf { it > 0 } ?: postTime
                    if (txt.isNotBlank()) out.add(Triple(sender, txt, at))
                }
            }
        } catch (e: Exception) { }
        if (out.isEmpty()) {
            ex.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)?.forEach {
                val l = it?.toString() ?: ""
                if (l.isNotBlank()) out.add(Triple("", l, postTime))
            }
        }
        if (out.isEmpty() && allowPlain) {
            // أطول نص كامل: النص الكبير / النص / شريط الإشعار — النص العادي بيبقى مقصوص (…) وقت الزحمة
            var txt = listOfNotNull(
                ex.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString(),
                ex.getCharSequence(Notification.EXTRA_TEXT)?.toString(),
                ex.getCharSequence(Notification.EXTRA_SUMMARY_TEXT)?.toString(),
                tickerOf(ex),
            ).map { it.trim() }.maxByOrNull { it.trimEnd('…', '.').length } ?: ""
            // بعض برامج المحافظ بتحط النص الكامل في «الشكل المفرود» بتاع الإشعار بس (Custom view)
            // والنص العادي مقصوص — نقرا النص من الشكل المفرود نفسه زي ما بيظهر لما تفرده
            if (looksCut(txt)) {
                val v = viewText()
                if (v.length > txt.trimEnd('…', '.').length) txt = v
            }
            if (txt.isNotBlank()) out.add(Triple("", txt, postTime))
        }
        return out
    }

    private var curTicker: String? = null
    private var curNotif: Notification? = null
    private var curViews: String? = null

    /** النص مقصوص أو ناقص (من غير مبلغ) */
    private fun looksCut(t: String): Boolean {
        val s = t.trim()
        return s.isEmpty() || s.endsWith("…") || s.endsWith("...") || !Regex("[0-9٠-٩]").containsMatchIn(s)
    }

    /** كل النصوص اللي في شكل الإشعار المفرود/العادي/المنبثق (RemoteViews) — زي ما المستخدم بيشوفها */
    @Suppress("DEPRECATION")
    private fun viewText(): String {
        curViews?.let { return it }
        val n = curNotif ?: return ""
        val texts = LinkedHashSet<String>()
        val views = mutableListOf<android.widget.RemoteViews?>(n.bigContentView, n.headsUpContentView, n.contentView)
        try {
            val b = Notification.Builder.recoverBuilder(this, n)
            views.add(b.createBigContentView()); views.add(b.createContentView())
        } catch (e: Exception) { }
        for (rv in views) {
            if (rv == null) continue
            try {
                val root = android.widget.FrameLayout(this)
                val v = rv.apply(this, root)
                collectTexts(v, texts)
            } catch (e: Exception) { }
        }
        val out = texts.filter { it.isNotBlank() }.joinToString(" ").replace(Regex("\\s+"), " ").trim()
        curViews = out
        return out
    }

    private fun collectTexts(v: android.view.View, out: MutableSet<String>) {
        if (v is android.widget.TextView) {
            val t = v.text?.toString()?.trim()
            if (!t.isNullOrEmpty()) out.add(t)
        }
        if (v is android.view.ViewGroup) for (i in 0 until v.childCount) collectTexts(v.getChildAt(i), out)
    }
    private fun tickerOf(ex: android.os.Bundle): String? = curTicker

    private fun forward(prefs: SharedPreferences, pkg: String, method: String, title: String, text: String, postedAt: Long) {
        try {
            val appName = try {
                packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString()
            } catch (e: Exception) { pkg }
            val json = JSONObject()
                .put("package", pkg).put("app_name", appName).put("method", method)
                .put("title", title).put("text", text).put("posted_at", postedAt)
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
        } catch (e: Exception) { }
    }

    /** لما النظام يشغّل الخدمة (بعد ريستارت أو فتح الشاشة) ابعت المتأجل */
    override fun onListenerConnected() {
        connected = true
        lastBeat = System.currentTimeMillis()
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
/**
 * حارس خدمة قراءة الإشعارات: أحيانًا (بعد تحديث البرنامج أو من توفير البطارية) الخدمة بتقف
 * من غير ما النظام يقول — فالإشعارات مابتتقريش خالص. كل دقيقة بنشيّك على «نبضة» الخدمة:
 * لو وقفت أكتر من دقيقتين ونص → إعادة تشغيل تلقائي، ولو فضلت واقفة 5 دقايق → تنبيه للمدير.
 * بيشتغل بس على الموبايل اللي قراءة الإشعارات مفعّلة عليه ومختار فيه برامج محافظ.
 */
object ListenerGuard {
    @Volatile private var downSince = 0L
    @Volatile private var lastFix = 0L

    @Synchronized
    fun check(context: Context) {
        try {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val sel = (prefs.getString("flutter.notif_pkgs_vodafone", "") ?: "") + (prefs.getString("flutter.notif_pkgs_instapay", "") ?: "")
            val access = (android.provider.Settings.Secure.getString(context.contentResolver, "enabled_notification_listeners") ?: "")
                .contains(context.packageName)
            val t = System.currentTimeMillis()
            if (!access || sel.isBlank()) { downSince = 0; Alerts.listenerDown(context, false); return }
            val alive = NotifListener.connected && t - NotifListener.lastBeat < 150_000
            if (alive) { downSince = 0; Alerts.listenerDown(context, false); return }
            if (downSince == 0L) downSince = t
            if (t - lastFix > 3 * 60_000L) {
                lastFix = t
                restart(context)
                Diag.log(prefs, "listener", "rebind", "")
            }
            if (t - downSince > 5 * 60_000L) Alerts.listenerDown(context, true)
        } catch (e: Exception) { }
    }

    fun restart(context: Context) {
        try {
            val cn = android.content.ComponentName(context, NotifListener::class.java)
            val pm = context.packageManager
            pm.setComponentEnabledSetting(cn, android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                android.content.pm.PackageManager.DONT_KILL_APP)
            pm.setComponentEnabledSetting(cn, android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                android.content.pm.PackageManager.DONT_KILL_APP)
            if (Build.VERSION.SDK_INT >= 24) NotificationListenerService.requestRebind(cn)
        } catch (e: Exception) { }
    }
}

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
