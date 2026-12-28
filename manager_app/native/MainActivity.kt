package com.master.manager

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val VPN_REQ = 7071
    private var pendingVpn: MethodChannel.Result? = null
    private val PICK_REQ = 7072
    private var pendingPick: MethodChannel.Result? = null

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_REQ) {
            val r = pendingPick
            pendingPick = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) { r?.success(null); return }
            Thread {
                try {
                    var name = "backup"
                    contentResolver.query(uri, null, null, null, null)?.use { c ->
                        val i = c.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                        if (i >= 0 && c.moveToFirst()) name = c.getString(i) ?: name
                    }
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    runOnUiThread { r?.success(if (bytes == null) null else mapOf("name" to name, "bytes" to bytes)) }
                } catch (e: Exception) {
                    runOnUiThread { r?.error("pick", e.message, null) }
                }
            }.start()
            return
        }
        if (requestCode == VPN_REQ) {
            val ok = resultCode == RESULT_OK
            if (ok) Sstp.connect(applicationContext)
            pendingVpn?.success(ok)
            pendingVpn = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // أندرويد 13+: صلاحية الإشعارات (تنبيه الطلبات + الرقم على الأيقونة)
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission("android.permission.POST_NOTIFICATIONS") != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), 9)
        }
        // المراقبة في الخلفية (منبّه + خدمة مستمرة)
        try { Watcher.schedule(applicationContext); KeepAlive.start(applicationContext); ChargeService.ensure(applicationContext) } catch (e: Exception) { }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "manager/native").setMethodCallHandler { call, result ->
            when (call.method) {
                "sstpSave" -> {
                    Sstp.save(applicationContext, call.arguments as Map<*, *>)
                    result.success(null)
                }
                "sstpGet" -> result.success(Sstp.get(applicationContext))
                "sstpTrustCert" -> { Sstp.trustNewCert(applicationContext); result.success(null) }
                "sstpClearCerts" -> { Sstp.clearCerts(applicationContext); result.success(null) }
                "pickFile" -> {
                    // اختيار ملف (باك أب نازل من تيليجرام مثلاً) من غير أي مكتبة
                    pendingPick?.success(null)
                    pendingPick = result
                    val i = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                    try { startActivityForResult(i, PICK_REQ) } catch (e: Exception) {
                        pendingPick = null
                        result.error("pick", e.message, null)
                    }
                }
                "sstpConnect" -> {
                    val prep = android.net.VpnService.prepare(this)
                    if (prep == null) {
                        Sstp.connect(applicationContext)
                        result.success(true)
                    } else {
                        // أول مرة: أندرويد بيسأل عن إذن الـ VPN
                        pendingVpn = result
                        startActivityForResult(prep, VPN_REQ)
                    }
                }
                "sstpDisconnect" -> {
                    Sstp.disconnect(applicationContext)
                    result.success(null)
                }
                "setKeepAlive" -> {
                    val on = call.argument<Boolean>("on") ?: true
                    getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE).edit().putBoolean("flutter.keep_alive", on).apply()
                    if (on) KeepAlive.start(applicationContext) else KeepAlive.stop(applicationContext)
                    result.success(null)
                }
                "checkAlerts" -> {
                    Thread { try { Alerts.check(applicationContext) } catch (e: Exception) { } }.start()
                    result.success(null)
                }
                "hasNotifAccess" -> {
                    val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: ""
                    result.success(enabled.contains(packageName))
                }
                "rebindListener" -> {
                    // إعادة ربط خدمة قراءة الإشعارات (شاومي أحيانًا بيفصلها بعد التحديث)
                    ListenerGuard.restart(this)
                    result.success(null)
                }
                "openNotifAccess" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    } catch (e: Exception) {
                        startActivity(Intent(Settings.ACTION_SETTINGS))
                    }
                    result.success(null)
                }
                "listApps" -> {
                    val pm = packageManager
                    val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                    val apps = pm.queryIntentActivities(intent, 0)
                        .map { mapOf("package" to it.activityInfo.packageName, "name" to it.loadLabel(pm).toString()) }
                        .distinctBy { it["package"] }
                        .filter { it["package"] != packageName }
                        .sortedBy { it["name"]?.lowercase() }
                    result.success(apps)
                }
                "isBatteryOptimized" -> {
                    if (Build.VERSION.SDK_INT >= 23) {
                        val pm = getSystemService(POWER_SERVICE) as PowerManager
                        result.success(!pm.isIgnoringBatteryOptimizations(packageName))
                    } else result.success(false)
                }
                "openBatterySettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= 23) {
                            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
                        }
                    } catch (e: Exception) {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    }
                    result.success(null)
                }
                "openUrl" -> {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url"))))
                    result.success(null)
                }
                "openAppSettings" -> {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                    result.success(null)
                }
                // ---------------- موبايل الشحن
                // ---------------- تحديث برنامج المدير من السيرفر
                "appInfo" -> {
                    val pi = packageManager.getPackageInfo(packageName, 0)
                    val code: Long = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else {
                        @Suppress("DEPRECATION")
                        pi.versionCode.toLong()
                    }
                    result.success(mapOf("package" to packageName, "versionCode" to code, "versionName" to (pi.versionName ?: "")))
                }
                "updatesDir" -> {
                    val d = java.io.File(cacheDir, "updates")
                    d.mkdirs()
                    result.success(d.absolutePath)
                }
                "canInstall" -> result.success(Build.VERSION.SDK_INT < 26 || packageManager.canRequestPackageInstalls())
                "hasSms" -> result.success(Build.VERSION.SDK_INT < 23 ||
                    checkSelfPermission(android.Manifest.permission.RECEIVE_SMS) == android.content.pm.PackageManager.PERMISSION_GRANTED)
                "requestSms" -> {
                    if (Build.VERSION.SDK_INT >= 23) requestPermissions(arrayOf(android.Manifest.permission.RECEIVE_SMS), 77)
                    result.success(null)
                }
                "openInstallSettings" -> {
                    if (Build.VERSION.SDK_INT >= 26) startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                    result.success(null)
                }
                "installApk" -> {
                    val f = java.io.File(call.argument<String>("path")!!)
                    val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.updates", f)
                    startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
                    result.success(true)
                }
                // ---------------- «إغلاق تام» (موبايل مراجعة)
                "quietOn" -> result.success(Quiet.on(applicationContext))
                "quietShutdown" -> {
                    Quiet.shutdown(applicationContext)
                    result.success(null)
                    window.decorView.postDelayed({
                        finishAndRemoveTask()
                        android.os.Process.killProcess(android.os.Process.myPid())
                    }, 400)
                }
                "quietResume" -> {
                    Quiet.resume(applicationContext)
                    result.success(null)
                }
                "chargeGet" -> {
                    val pm = getSystemService(POWER_SERVICE) as PowerManager
                    result.success(mapOf(
                        "enabled" to ChargeStore.enabled(applicationContext),
                        "paired" to ChargeStore.agentKey(applicationContext).isNotEmpty(),
                        "has_password" to ChargeStore.wePassword(applicationContext).isNotEmpty(),
                        "cards" to ChargeStore.publicCards(applicationContext).toString(),
                        "overlay" to ChargeService.canOpenScreen(applicationContext),
                        "battery_ok" to (Build.VERSION.SDK_INT < 23 || pm.isIgnoringBatteryOptimizations(packageName)),
                        "secure_lock" to ((getSystemService(KEYGUARD_SERVICE) as android.app.KeyguardManager).isDeviceSecure)))
                }
                "chargeEnable" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    call.argument<String>("key")?.let { if (it.isNotEmpty()) ChargeStore.setAgentKey(applicationContext, it) }
                    ChargeStore.setEnabled(applicationContext, on)
                    if (on) ChargeService.ensure(applicationContext) else ChargeService.stop(applicationContext)
                    ChargeStore.log(applicationContext, if (on) "موبايل الشحن اتفعّل" else "موبايل الشحن اتقفل")
                    result.success(null)
                }
                "chargeSetPassword" -> {
                    ChargeStore.setWePassword(applicationContext, call.argument<String>("password") ?: "")
                    result.success(null)
                }
                "chargeSetCards" -> {
                    @Suppress("UNCHECKED_CAST")
                    ChargeStore.setCards(applicationContext, (call.argument<List<Any?>>("cards") ?: emptyList()).filterIsInstance<Map<*, *>>())
                    Thread { try { ChargeApi.call(applicationContext, "POST", "/api/agent/hello", org.json.JSONObject()
                        .put("version", "android").put("machine", (Build.MANUFACTURER + " " + Build.MODEL).take(40))
                        .put("cards", ChargeStore.publicCards(applicationContext))) } catch (e: Exception) { } }.start()
                    result.success(null)
                }
                "chargeFetchCards" -> {
                    Thread {
                        try {
                            val r = ChargeApi.call(applicationContext, "GET", "/api/agent/cards", null, 60000)
                            runOnUiThread { result.success(r.optJSONArray("cards")?.toString() ?: "[]") }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("cards", e.message, null) }
                        }
                    }.start()
                }
                "chargeLog" -> result.success(ChargeStore.logTail(applicationContext))
                "openOverlaySettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
                    } catch (e: Exception) { startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))) }
                    result.success(null)
                }
                // يفتح شاشة «التشغيل التلقائي» في شاومي/أوبو/فيفو وغيرهم — ده أهم إعداد بيمنع النظام من قفل البرنامج
                "openAutostart" -> {
                    val tries = listOf(
                        Intent().setComponent(android.content.ComponentName("com.miui.securitycenter","com.miui.permcenter.autostart.AutoStartManagementActivity")),
                        Intent("miui.intent.action.OP_AUTO_START").addCategory(Intent.CATEGORY_DEFAULT),
                        Intent().setComponent(android.content.ComponentName("com.coloros.safecenter","com.coloros.safecenter.permission.startup.StartupAppListActivity")),
                        Intent().setComponent(android.content.ComponentName("com.coloros.safecenter","com.coloros.safecenter.startupapp.StartupAppListActivity")),
                        Intent().setComponent(android.content.ComponentName("com.oppo.safe","com.oppo.safe.permission.startup.StartupAppListActivity")),
                        Intent().setComponent(android.content.ComponentName("com.iqoo.secure","com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity")),
                        Intent().setComponent(android.content.ComponentName("com.vivo.permissionmanager","com.vivo.permissionmanager.activity.BgStartUpManagerActivity")),
                        Intent().setComponent(android.content.ComponentName("com.huawei.systemmanager","com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity")),
                        Intent().setComponent(android.content.ComponentName("com.samsung.android.lool","com.samsung.android.sm.ui.battery.BatteryActivity"))
                    )
                    var opened = false
                    for (it in tries) {
                        try { it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); startActivity(it); opened = true; break } catch (e: Exception) { }
                    }
                    if (!opened) {
                        try { startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } catch (e: Exception) { }
                    }
                    result.success(opened)
                }
                else -> result.notImplemented()
            }
        }
    }
}
