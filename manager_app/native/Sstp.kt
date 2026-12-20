package com.master.manager

import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.preference.PreferenceManager
import kittoku.osc.preference.OscPrefKey
import kittoku.osc.service.ACTION_VPN_CONNECT
import kittoku.osc.service.ACTION_VPN_DISCONNECT
import kittoku.osc.service.SstpVpnService

/**
 * اتصال SSTP بالميكروتيك — مبني على Open SSTP Client (MIT، KOBAYASHI Ittoku).
 * الإعدادات بتتحفظ بنفس مفاتيح OSC (الأرقام كنص زي ما OSC بيقراها).
 */
object Sstp {
    private fun prefs(c: Context) = PreferenceManager.getDefaultSharedPreferences(c)

    fun save(c: Context, a: Map<*, *>) {
        val all = a["allTraffic"] == true
        prefs(c).edit().apply {
            putString(OscPrefKey.HOME_HOSTNAME.name, (a["host"] as? String ?: "").trim())
            putString(OscPrefKey.HOME_USERNAME.name, (a["user"] as? String ?: "").trim())
            putString(OscPrefKey.HOME_PASSWORD.name, a["pass"] as? String ?: "")
            putString(OscPrefKey.SSL_PORT.name, ((a["port"] as? Number)?.toInt() ?: 443).toString())
            putBoolean(OscPrefKey.SSL_DO_VERIFY.name, a["verify"] == true)
            // افتراضي: شبكة الميكروتيك بس (العناوين الخاصة) والنت يفضل من خط الموبايل
            putBoolean(OscPrefKey.ROUTE_DO_ADD_DEFAULT_ROUTE.name, all)
            putBoolean(OscPrefKey.ROUTE_DO_ROUTE_PRIVATE_ADDRESSES.name, !all)
            // طريقة الدخول: تلقائي (اللي الميكروتيك يطلبه) أو PAP بس أو MSCHAPv2 بس
            putStringSet(OscPrefKey.PPP_AUTH_PROTOCOLS.name, when (a["auth"] as? String) {
                "pap" -> setOf("PAP")
                "mschap2" -> setOf("MSCHAPv2")
                else -> setOf("PAP", "MSCHAPv2")
            })
            putString(OscPrefKey.PPP_AUTH_TIMEOUT.name, "10")   // 3 ثواني كانت قليلة على خط موبايل
            putBoolean(OscPrefKey.RECONNECTION_ENABLED.name, true)
            putString(OscPrefKey.RECONNECTION_COUNT.name, "5")
            putString(OscPrefKey.RECONNECTION_INTERVAL.name, "10")
        }.apply()
    }

    fun get(c: Context): Map<String, Any?> {
        val p = prefs(c)
        return mapOf(
            "host" to p.getString(OscPrefKey.HOME_HOSTNAME.name, ""),
            "user" to p.getString(OscPrefKey.HOME_USERNAME.name, ""),
            "pass" to p.getString(OscPrefKey.HOME_PASSWORD.name, ""),
            "port" to (p.getString(OscPrefKey.SSL_PORT.name, null)?.toIntOrNull() ?: 443),
            "verify" to p.getBoolean(OscPrefKey.SSL_DO_VERIFY.name, false),
            "allTraffic" to p.getBoolean(OscPrefKey.ROUTE_DO_ADD_DEFAULT_ROUTE.name, false),
            "connected" to p.getBoolean(OscPrefKey.ROOT_STATE.name, false),
            "status" to p.getString(OscPrefKey.HOME_STATUS.name, ""),
            "error" to p.getString("_LAST_ERROR", ""),
            "pin" to p.getString("_SSTP_PIN_" + (p.getString(OscPrefKey.HOME_HOSTNAME.name, "") ?: "").lowercase() + ":" +
                (p.getString(OscPrefKey.SSL_PORT.name, null) ?: "443"), ""),
            "pinNew" to p.getString("_SSTP_PIN_NEW", ""),
        )
    }

    /** مسح كل بصمات الشهادات المحفوظة (الاتصال الجاي يحفظ الشهادة من جديد) */
    fun clearCerts(c: Context) {
        val p = prefs(c)
        val e = p.edit()
        p.all.keys.filter { it.startsWith("_SSTP_PIN_") }.forEach { e.remove(it) }
        e.putString("_LAST_ERROR", "").apply()
    }

    /** المدير وافق على شهادة السيرفر الجديدة: نمسح البصمة المحفوظة والاتصال الجاي يحفظ الجديدة */
    fun trustNewCert(c: Context) {
        val p = prefs(c)
        val host = (p.getString(OscPrefKey.HOME_HOSTNAME.name, "") ?: "").lowercase()
        val port = p.getString(OscPrefKey.SSL_PORT.name, null) ?: "443"
        p.edit().remove("_SSTP_PIN_$host:$port").remove("_SSTP_PIN_NEW").putString("_LAST_ERROR", "").apply()
    }

    fun connect(c: Context) {
        prefs(c).edit().putString("_LAST_ERROR", "").apply()
        val i = Intent(c, SstpVpnService::class.java).setAction(ACTION_VPN_CONNECT)
        if (Build.VERSION.SDK_INT >= 26) c.startForegroundService(i) else c.startService(i)
    }

    fun disconnect(c: Context) {
        try {
            c.startService(Intent(c, SstpVpnService::class.java).setAction(ACTION_VPN_DISCONNECT))
        } catch (e: Exception) { }
    }
}
