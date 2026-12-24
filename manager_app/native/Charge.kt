package com.master.manager

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.KeyStore
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * موبايل الشحن: البيانات السرية (مفتاح الربط، باسورد WE، الـ CVV) متشفرة بمفتاح جوه Android Keystore
 * — بتفضل على الموبايل ده بس، ومش بتتبعت للسيرفر ولا بتتكتب في اللوج.
 */
object ChargeStore {
    private const val ALIAS = "master_charge"
    private const val PREFS = "charge"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        g.init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build())
        return g.generateKey()
    }

    private fun enc(plain: String): String {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val out = c.iv + c.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    private fun dec(s: String?): String {
        if (s.isNullOrEmpty()) return ""
        return try {
            val raw = Base64.decode(s, Base64.NO_WRAP)
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw.copyOfRange(0, 12)))
            String(c.doFinal(raw.copyOfRange(12, raw.size)), Charsets.UTF_8)
        } catch (e: Exception) { "" }
    }

    private fun p(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun enabled(ctx: Context) = p(ctx).getBoolean("enabled", false)
    fun setEnabled(ctx: Context, on: Boolean) = p(ctx).edit().putBoolean("enabled", on).apply()
    fun agentKey(ctx: Context) = dec(p(ctx).getString("agent_key", null))
    fun setAgentKey(ctx: Context, k: String) = p(ctx).edit().putString("agent_key", enc(k)).apply()
    fun wePassword(ctx: Context) = dec(p(ctx).getString("we_password", null))
    fun setWePassword(ctx: Context, v: String) = p(ctx).edit().putString("we_password", if (v.isEmpty()) "" else enc(v)).apply()

    /** [{slot, label, last4, cvv(مشفر)}] */
    private fun rawCards(ctx: Context): JSONArray = try { JSONArray(p(ctx).getString("cards", "[]")) } catch (e: Exception) { JSONArray() }

    fun publicCards(ctx: Context): JSONArray {
        val out = JSONArray()
        val a = rawCards(ctx)
        for (i in 0 until a.length()) {
            val c = a.getJSONObject(i)
            out.put(JSONObject().put("slot", c.optString("slot")).put("label", c.optString("label"))
                .put("last4", c.optString("last4")).put("has_cvv", c.optString("cvv").isNotEmpty()))
        }
        return out
    }

    fun cvv(ctx: Context, slot: String): String {
        val a = rawCards(ctx)
        for (i in 0 until a.length()) {
            val c = a.getJSONObject(i)
            if (c.optString("slot") == slot) return dec(c.optString("cvv"))
        }
        return ""
    }

    fun card(ctx: Context, slot: String): JSONObject? {
        val a = rawCards(ctx)
        for (i in 0 until a.length()) if (a.getJSONObject(i).optString("slot") == slot) return a.getJSONObject(i)
        return null
    }

    /** كروت جديدة من الشاشة: cvv فاضي = نسيب القديم لنفس آخر 4 أرقام */
    fun setCards(ctx: Context, list: List<Map<*, *>>) {
        val old = rawCards(ctx)
        val oldCvv = HashMap<String, String>()
        for (i in 0 until old.length()) old.getJSONObject(i).let { oldCvv[it.optString("last4")] = it.optString("cvv") }
        val out = JSONArray()
        list.forEachIndexed { i, m ->
            val last4 = (m["last4"] as? String ?: "").filter { it.isDigit() }.takeLast(4)
            val cvvIn = (m["cvv"] as? String ?: "").filter { it.isDigit() }
            val cvv = if (cvvIn.isNotEmpty()) enc(cvvIn) else (oldCvv[last4] ?: "")
            out.put(JSONObject().put("slot", "card${i + 1}").put("label", (m["label"] as? String ?: "").take(30))
                .put("last4", last4).put("cvv", cvv))
        }
        p(ctx).edit().putString("cards", out.toString()).apply()
    }

    // ---------------------------------------------------------------- اللوج (من غير أي بيانات سرية)
    private val fmt = SimpleDateFormat("MM-dd HH:mm:ss", Locale.US)
    @Volatile var onLog: ((String) -> Unit)? = null

    @Synchronized
    fun log(ctx: Context, msg: String) {
        val line = fmt.format(Date()) + " " + msg
        try {
            val f = File(ctx.filesDir, "charge.log")
            if (f.exists() && f.length() > 512 * 1024) f.renameTo(File(ctx.filesDir, "charge.log.1"))
            f.appendText(line + "\n")
        } catch (e: Exception) { }
        try { onLog?.invoke(line) } catch (e: Exception) { }
    }

    fun logTail(ctx: Context, lines: Int = 200): String = try {
        File(ctx.filesDir, "charge.log").readLines().takeLast(lines).joinToString("\n")
    } catch (e: Exception) { "" }
}

class ChargeHttpError(msg: String) : Exception(msg)

/** طلبات السيرفر بمفتاح الربط (X-Agent-Key) — نفس ترتيب العناوين بتاع برنامج المدير (داخلي/خارجي) */
object ChargeApi {
    private fun clean(u: String?): String {
        var b = (u ?: "").trim()
        if (b.isEmpty()) return b
        if (!b.startsWith("http://") && !b.startsWith("https://")) b = "http://$b"
        return b.trimEnd('/')
    }

    private fun bases(ctx: Context): List<String> {
        val prefs = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val local = clean(prefs.getString("flutter.server_local", ""))
        var external = clean(prefs.getString("flutter.server_external", ""))
        if (external.isEmpty()) external = clean(prefs.getString("flutter.server_url", ""))
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val wifi = try {
            val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
            caps != null && (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        } catch (e: Exception) { false }
        val list = mutableListOf<String>()
        if (wifi && local.isNotEmpty()) list.add(local)
        if (external.isNotEmpty()) list.add(external)
        if (list.isEmpty() && local.isNotEmpty()) list.add(local)
        return list
    }

    fun call(ctx: Context, method: String, path: String, body: JSONObject? = null, readTimeout: Int = 30000): JSONObject {
        val key = ChargeStore.agentKey(ctx)
        if (key.isEmpty()) throw ChargeHttpError("الموبايل ده مش مربوط — فعّل «موبايل الشحن» من برنامج المدير")
        var last: Exception = ChargeHttpError("عنوان السيرفر مش متسجل في برنامج المدير")
        for (base in bases(ctx)) {
            try {
                val conn = URL(base + path).openConnection() as HttpURLConnection
                try {
                    conn.requestMethod = method
                    conn.connectTimeout = 8000
                    conn.readTimeout = readTimeout
                    conn.setRequestProperty("X-Agent-Key", key)
                    if (body != null) {
                        conn.doOutput = true
                        conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                        conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
                    }
                    val code = conn.responseCode
                    val text = try {
                        (if (code in 200..299) conn.inputStream else conn.errorStream)?.bufferedReader(Charsets.UTF_8)?.readText() ?: ""
                    } catch (e: Exception) { "" }
                    if (code == 401) throw ChargeHttpError("مفتاح الربط غلط — اقفل «موبايل الشحن» وافتحه تاني من برنامج المدير")
                    if (code !in 200..299) {
                        val detail = try { JSONObject(text).optString("detail") } catch (e: Exception) { "" }
                        throw ChargeHttpError(if (detail.isNotEmpty()) detail else "السيرفر رد بخطأ $code")
                    }
                    return if (text.isBlank()) JSONObject() else JSONObject(text)
                } finally {
                    conn.disconnect()
                }
            } catch (e: ChargeHttpError) {
                throw e
            } catch (e: Exception) {
                last = ChargeHttpError("مقدرتش أوصل للسيرفر (${e.javaClass.simpleName})")
            }
        }
        throw last
    }
}

/**
 * خدمة موبايل الشحن (إشعار ثابت): بتستنى أمر من السيرفر (long-poll). لما ييجي أمر بتصحّي الشاشة
 * وتفتح شاشة الشحن (فوق شاشة القفل — من غير فتح الموبايل)، وتستنى النتيجة وتبلّغ السيرفر.
 */
class ChargeService : Service() {
    @Volatile private var thread: Thread? = null
    private var wake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!ChargeStore.enabled(this)) { stopSelf(); return START_NOT_STICKY }
        try {
            ServiceCompat.startForeground(this, NOTIF_ID, notif("موبايل الشحن جاهز", "مستني أمر الشحن من السيرفر"),
                if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0)
        } catch (e: Exception) {
            stopSelf(); return START_NOT_STICKY
        }
        try {
            if (wake == null) wake = (getSystemService(POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "manager:charge").apply { setReferenceCounted(false); acquire() }
        } catch (e: Exception) { }
        if (thread?.isAlive != true) {
            thread = Thread({ loop() }, "charge-poll").also { it.start() }
        }
        return START_STICKY
    }

    private fun notif(title: String, text: String): Notification {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "موبايل الشحن", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val pi = PendingIntent.getActivity(this, 11, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, CHANNEL).setSmallIcon(applicationInfo.icon)
            .setContentTitle(title).setContentText(text).setOngoing(true).setShowWhen(false)
            .setPriority(NotificationCompat.PRIORITY_LOW).setContentIntent(pi).build()
    }

    private fun loop() {
        var helloAt = 0L
        var lastErr = ""
        while (ChargeStore.enabled(this)) {
            try {
                if (System.currentTimeMillis() - helloAt > 3_600_000) {
                    val ver = try { packageManager.getPackageInfo(packageName, 0).versionName } catch (e: Exception) { "" }
                    ChargeApi.call(this, "POST", "/api/agent/hello", JSONObject()
                        .put("version", "android-$ver").put("machine", (Build.MANUFACTURER + " " + Build.MODEL).take(40))
                        .put("cards", ChargeStore.publicCards(this)))
                    helloAt = System.currentTimeMillis()
                    ChargeStore.log(this, "متصل بالسيرفر ✓")
                }
                val r = ChargeApi.call(this, "GET", "/api/agent/poll?wait=25", null, 45000)
                lastErr = ""
                val job = r.optJSONObject("job") ?: continue
                runJob(job)
            } catch (e: Exception) {
                val m = e.message ?: e.javaClass.simpleName
                if (m != lastErr) ChargeStore.log(this, "مشكلة في الاتصال بالسيرفر: $m")
                lastErr = m
                try { Thread.sleep(20_000) } catch (x: InterruptedException) { return }
            }
        }
        stopSelf()
    }

    private fun runJob(job: JSONObject) {
        ChargeStore.log(this, "أمر شحن جديد" + if (job.optBoolean("test")) " (تجربة)" else "")
        ChargeJob.begin(job)
        // نبض للسيرفر كل 45 ثانية + أمر الإيقاف من المدير
        val beat = Thread {
            while (!ChargeJob.finished()) {
                try {
                    val r = ChargeApi.call(this, "POST", "/api/agent/ping", JSONObject().put("job_id", job.optString("id")), 20000)
                    if (r.optBoolean("stop")) ChargeJob.stop("المدير وقف الشحن")
                } catch (e: Exception) { }
                if (ChargeJob.await(45)) break
            }
        }.also { it.start() }
        openScreen()
        // الشاشة لازم تفتح خلال 3 دقايق — غير كده (أندرويد منع الفتح من الخلفية) نبلّغ بالسبب
        if (!ChargeJob.started.await(180, TimeUnit.SECONDS) && !ChargeJob.finished()) {
            ChargeJob.finish(JSONObject().put("ok", false).put("steps", JSONArray()).put("error",
                "مقدرتش أفتح شاشة الشحن على الموبايل — فعّل «الظهور فوق التطبيقات» لبرنامج المدير"))
        }
        ChargeJob.await(25 * 60L)
        if (!ChargeJob.finished()) {
            ChargeJob.stop("الشحن أخد أكتر من 25 دقيقة")
            ChargeJob.await(60)
            if (!ChargeJob.finished()) ChargeJob.finish(JSONObject().put("ok", false).put("steps", JSONArray())
                .put("error", "الشحن على الموبايل علّق أكتر من 25 دقيقة"))
        }
        beat.interrupt()
        val rep = ChargeJob.report ?: JSONObject().put("ok", false).put("error", "مفيش نتيجة")
        rep.put("job_id", job.optString("id")).put("test", job.optBoolean("test"))
        // آخر الخطوات بتتبعت مع النتيجة (تيليجرام وقت الفشل/التجربة) — عشان التشخيص من غير ما تفتح الموبايل
        rep.put("log", ChargeStore.logTail(this, 40).lines().filter { it.isNotBlank() }.takeLast(30).joinToString("\n"))
        for (i in 0 until 5) {
            try {
                ChargeApi.call(this, "POST", "/api/agent/report", rep, 60000)
                break
            } catch (e: Exception) {
                ChargeStore.log(this, "مقدرتش أبلّغ السيرفر بالنتيجة: ${e.message}")
                try { Thread.sleep(20_000) } catch (x: InterruptedException) { break }
            }
        }
        ChargeStore.log(this, "خلص: " + if (rep.optBoolean("ok")) "نجح ✓" else "فشل ✗")
        ChargeJob.clear()
    }

    /** تصحية الشاشة وفتح شاشة الشحن (فوق القفل). لو أندرويد منع الفتح المباشر: إشعار بفتح كامل للشاشة */
    private fun openScreen() {
        try {
            @Suppress("DEPRECATION")
            val wl = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(
                PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP, "manager:charge-screen")
            wl.acquire(10_000)
        } catch (e: Exception) { }
        val i = Intent(this, ChargeActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        try { startActivity(i) } catch (e: Exception) { ChargeStore.log(this, "فتح الشاشة مباشرة اترفض: ${e.javaClass.simpleName}") }
        val pi = PendingIntent.getActivity(this, 12, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CH_RUN) == null) {
            nm.createNotificationChannel(NotificationChannel(CH_RUN, "شحن WE شغال", NotificationManager.IMPORTANCE_HIGH))
        }
        val n = NotificationCompat.Builder(this, CH_RUN).setSmallIcon(applicationInfo.icon)
            .setContentTitle("شحن باقة WE شغال").setContentText("دوس هنا لو الشاشة مافتحتش لوحدها")
            .setPriority(NotificationCompat.PRIORITY_HIGH).setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(pi, true).setContentIntent(pi).setOngoing(true).build()
        try { nm.notify(RUN_ID, n) } catch (e: Exception) { }
    }

    override fun onDestroy() {
        thread?.interrupt()
        try { if (wake?.isHeld == true) wake?.release() } catch (e: Exception) { }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "charge"
        const val CH_RUN = "charge_run"
        private const val NOTIF_ID = 4410
        const val RUN_ID = 4411

        fun ensure(ctx: Context) {
            if (!ChargeStore.enabled(ctx) || Quiet.on(ctx)) return
            try {
                val i = Intent(ctx, ChargeService::class.java)
                if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i) else ctx.startService(i)
            } catch (e: Exception) { }
        }

        fun stop(ctx: Context) {
            try { ctx.stopService(Intent(ctx, ChargeService::class.java)) } catch (e: Exception) { }
        }

        fun canOpenScreen(ctx: Context) = Build.VERSION.SDK_INT < 29 || Settings.canDrawOverlays(ctx)
    }
}

/** الأمر الحالي — بين الخدمة وشاشة الشحن */
object ChargeJob {
    @Volatile var job: JSONObject? = null
    @Volatile var report: JSONObject? = null
    @Volatile var stopReason: String? = null
    @Volatile var started = CountDownLatch(1)
    @Volatile private var done = CountDownLatch(1)

    fun begin(j: JSONObject) {
        job = j; report = null; stopReason = null
        started = CountDownLatch(1); done = CountDownLatch(1)
    }
    fun stop(reason: String) { if (stopReason == null) stopReason = reason }
    fun finish(rep: JSONObject) { if (report == null) report = rep; done.countDown() }
    fun finished() = done.count == 0L
    fun await(seconds: Long): Boolean = try { done.await(seconds, TimeUnit.SECONDS) } catch (e: InterruptedException) { true }
    fun clear() { job = null }
}
