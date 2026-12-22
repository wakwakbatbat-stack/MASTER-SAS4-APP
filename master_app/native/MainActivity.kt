package __PACKAGE__

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // أندرويد 13+: صلاحية الإشعارات (تنبيهات الإدارة + الرقم على الأيقونة)
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission("android.permission.POST_NOTIFICATIONS") != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"), 9)
        }
        try { AlertsWorker.schedule(applicationContext) } catch (e: Exception) { }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "master/native").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    // الأجهزة المتصلة بالراوتر (فحص الشبكة المحلية)
                    "lanInfo" -> result.success(LanScanner.netInfo(applicationContext).toString())
                    "lanStart" -> result.success(LanScanner.start(applicationContext))
                    "lanStatus" -> result.success(LanScanner.status().toString())
                    "checkAlerts" -> {
                        AlertsWorker.runNow(applicationContext)
                        result.success(null)
                    }
                    "clearAlerts" -> {
                        AlertsWorker.clear(applicationContext)
                        result.success(null)
                    }
                    "appInfo" -> {
                        val pi = packageManager.getPackageInfo(packageName, 0)
                        val code: Long = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else {
                            @Suppress("DEPRECATION")
                            pi.versionCode.toLong()
                        }
                        result.success(mapOf("package" to packageName, "versionCode" to code, "versionName" to (pi.versionName ?: "")))
                    }
                    "updatesDir" -> {
                        val d = File(cacheDir, "updates")
                        d.mkdirs()
                        result.success(d.absolutePath)
                    }
                    "canInstall" -> result.success(Build.VERSION.SDK_INT < 26 || packageManager.canRequestPackageInstalls())
                    "openInstallSettings" -> {
                        if (Build.VERSION.SDK_INT >= 26) {
                            startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        }
                        result.success(null)
                    }
                    "installApk" -> {
                        val f = File(call.argument<String>("path")!!)
                        val uri = FileProvider.getUriForFile(this, "$packageName.updates", f)
                        val i = Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("native", e.message, null)
            }
        }
    }
}
