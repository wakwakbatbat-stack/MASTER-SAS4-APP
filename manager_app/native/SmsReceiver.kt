package com.master.manager

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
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
                if (!Forwarder.send(prefs, sender, body, ts)) Forwarder.enqueue(prefs, sender, body, ts)
            } catch (e: Exception) {
                Forwarder.enqueue(prefs, sender, body, ts)
            } finally {
                pending.finish()
            }
        }.start()
    }
}

object Forwarder {
    fun send(prefs: SharedPreferences, sender: String, body: String, ts: Long): Boolean {
        val url = (prefs.getString("flutter.server_url", "") ?: "").trim().trimEnd('/')
        val key = prefs.getString("flutter.manager_key", "") ?: ""
        if (url.isEmpty()) return false
        val conn = URL("$url/api/manager/sms").openConnection() as HttpURLConnection
        return try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 8000
            conn.readTimeout = 8000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            conn.setRequestProperty("X-Manager-Key", key)
            val json = JSONObject().put("sender", sender).put("body", body).put("received_at", ts)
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
