package com.master.manager

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.provider.Telephony
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * بيستقبل أي SMS جديدة حتى لو التطبيق مقفول، ولو المرسل من الجهات المسموحة
 * بيبعتها لسيرفر الشحن. لو مفيش نت بيحفظها في طابور ويتبعت لما تفتح التطبيق.
 */
class SmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val msgs = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        if (msgs.isEmpty()) return
        val sender = msgs[0].displayOriginatingAddress ?: msgs[0].originatingAddress ?: ""
        val body = msgs.joinToString("") { it.displayMessageBody ?: it.messageBody ?: "" }
        val ts = msgs[0].timestampMillis

        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val allowed = (prefs.getString("flutter.allowed_senders", "") ?: "")
            .split(",").map { it.trim().lowercase() }.filter { it.isNotEmpty() }
        if (allowed.isNotEmpty() && allowed.none { sender.lowercase().contains(it) }) return

        val pending = goAsync()
        Thread {
            try {
                if (!Forwarder.send(context, prefs, sender, body, ts)) Forwarder.enqueue(prefs, sender, body, ts)
            } catch (e: Exception) {
                Forwarder.enqueue(prefs, sender, body, ts)
            } finally {
                pending.finish()
            }
        }.start()
    }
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

    fun send(context: Context, prefs: SharedPreferences, sender: String, body: String, ts: Long): Boolean {
        val key = prefs.getString("flutter.manager_key", "") ?: ""
        val json = JSONObject().put("sender", sender).put("body", body).put("received_at", ts)
        for ((base, timeout) in candidates(context, prefs)) {
            try {
                if (post("$base/api/manager/sms", key, json, timeout)) return true
            } catch (e: Exception) {
                // جرّب العنوان اللي بعده
            }
        }
        return false
    }

    private fun post(url: String, key: String, json: JSONObject, connectTimeout: Int): Boolean {
        val conn = URL(url).openConnection() as HttpURLConnection
        return try {
            conn.requestMethod = "POST"
            conn.connectTimeout = connectTimeout
            conn.readTimeout = 15000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            conn.setRequestProperty("X-Manager-Key", key)
            conn.outputStream.use { it.write(json.toString().toByteArray(Charsets.UTF_8)) }
            conn.responseCode in 200..299
        } finally {
            conn.disconnect()
        }
    }

    @Synchronized
    fun enqueue(prefs: SharedPreferences, sender: String, body: String, ts: Long) {
        val arr = try {
            JSONArray(prefs.getString("flutter.sms_queue", "[]") ?: "[]")
        } catch (e: Exception) {
            JSONArray()
        }
        arr.put(JSONObject().put("sender", sender).put("body", body).put("received_at", ts))
        prefs.edit().putString("flutter.sms_queue", arr.toString()).commit()
    }
}
