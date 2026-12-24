package com.master.manager

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import org.json.JSONObject

/**
 * رسالة OTP من البنك (SMS) على التليفون اللي فيه الشريحة → السيرفر.
 * بنقرا الـ SMS نفسها (مش الإشعار) لأن أندرويد 15 بيخبّي محتوى إشعارات OTP عن برامج قراية الإشعارات.
 * بس رسايل دفع WE (WE-FBB) اللي فيها كود OTP — والسيرفر بيقبلها بس لو موبايل الشحن مستني والمبلغ/الكارت مطابقين.
 * مابنسجلش النص ولا الكود في أي مكان على التليفون.
 */
class SmsOtp : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("flutter.otp_reader", false) || prefs.getBoolean("flutter.review_only", false)) return
        val msgs = try { Telephony.Sms.Intents.getMessagesFromIntent(intent) } catch (e: Exception) { null } ?: return
        val body = msgs.joinToString("") { it.messageBody ?: "" }
        val re = Regex("OTP\\s*[:：]?\\s*[0-9٠-٩]{4,8}", RegexOption.IGNORE_CASE)
        if (!re.containsMatchIn(body) || !body.uppercase().contains("WE-FBB")) return
        val pending = goAsync()
        Thread {
            try {
                for (i in 0 until 3) {
                    try { Forwarder.send(context.applicationContext, prefs, "/api/manager/otp", JSONObject().put("text", body)); break }
                    catch (e: Exception) { Thread.sleep(3000) }
                }
            } finally { pending.finish() }
        }.start()
    }
}
