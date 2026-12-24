"""بعد flutter create: يحط ملفات Kotlin (مستقبل الرسائل) ويظبط الصلاحيات في المانيفست."""
import re
import shutil
import sys
from pathlib import Path

APP_NAME = sys.argv[1] if len(sys.argv) > 1 else "المدير"

# 1) ملفات Kotlin
mains = list(Path("android/app/src/main").rglob("MainActivity.kt")) + list(Path("android/app/src/main").rglob("MainActivity.java"))
target = Path("android/app/src/main/kotlin/com/master/manager")
target.mkdir(parents=True, exist_ok=True)
for m in mains:
    m.unlink()
shutil.copy("native/MainActivity.kt", target / "MainActivity.kt")
shutil.copy("native/NotifListener.kt", target / "NotifListener.kt")
shutil.copy("native/Alerts.kt", target / "Alerts.kt")
shutil.copy("native/Watcher.kt", target / "Watcher.kt")
shutil.copy("native/Sstp.kt", target / "Sstp.kt")
shutil.copy("native/Charge.kt", target / "Charge.kt")
shutil.copy("native/SmsOtp.kt", target / "SmsOtp.kt")
shutil.copy("native/ChargeActivity.kt", target / "ChargeActivity.kt")
shutil.copy("native/WeDirect.kt", target / "WeDirect.kt")
# محرك SSTP (Open SSTP Client، رخصة MIT) — بنفس الباكدج بتاعه
osc = Path("android/app/src/main/kotlin/kittoku/osc")
if osc.exists():
    shutil.rmtree(osc)
shutil.copytree("native/osc", osc)

# 2) المانيفست
mf = Path("android/app/src/main/AndroidManifest.xml")
s = mf.read_text(encoding="utf-8")
perms = ["INTERNET", "ACCESS_NETWORK_STATE", "REQUEST_IGNORE_BATTERY_OPTIMIZATIONS", "POST_NOTIFICATIONS",
         "RECEIVE_BOOT_COMPLETED", "WAKE_LOCK", "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_SPECIAL_USE",
         "SCHEDULE_EXACT_ALARM", "SYSTEM_ALERT_WINDOW", "USE_FULL_SCREEN_INTENT", "REQUEST_INSTALL_PACKAGES", "RECEIVE_SMS"]
lines = "".join(f'    <uses-permission android:name="android.permission.{p}"/>\n' for p in perms if p not in s)
s = s.replace("<application", lines + "    <application", 1)
s = re.sub(r'android:label="[^"]*"', f'android:label="{APP_NAME}"', s, count=1)
if "usesCleartextTraffic" not in s:
    s = s.replace("<application", '<application\n        android:usesCleartextTraffic="true"', 1)
service = """
        <service android:name=".NotifListener" android:exported="true"
            android:label="المدير — تأكيد التحويلات"
            android:permission="android.permission.BIND_NOTIFICATION_LISTENER_SERVICE">
            <intent-filter>
                <action android:name="android.service.notification.NotificationListenerService"/>
            </intent-filter>
        </service>
    </application>"""
if "NotifListener" not in s:
    s = s.replace("</application>", service, 1)
# المراقبة في الخلفية: منبّه كل دقيقتين + بعد الريستارت/التحديث، وخدمة مستمرة بإشعار صغير
watcher = """
        <receiver android:name=".Watcher" android:exported="false">
            <intent-filter>
                <action android:name="com.master.manager.REPOST"/>
            </intent-filter>
            <intent-filter>
                <action android:name="android.intent.action.BOOT_COMPLETED"/>
                <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>
            </intent-filter>
        </receiver>
        <service android:name=".KeepAlive" android:exported="false" android:foregroundServiceType="specialUse">
            <property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="Polling the shop server for pending top-up requests and support tickets"/>
        </service>
    </application>"""
if ".Watcher" not in s:
    s = s.replace("</application>", watcher, 1)
# اتصال SSTP بالميكروتيك
vpn = """
        <service android:name="kittoku.osc.service.SstpVpnService" android:exported="true"
            android:foregroundServiceType="specialUse"
            android:permission="android.permission.BIND_VPN_SERVICE">
            <intent-filter>
                <action android:name="android.net.VpnService"/>
            </intent-filter>
            <property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="SSTP VPN to the operator's own MikroTik network"/>
        </service>
    </application>"""
if "SstpVpnService" not in s:
    s = s.replace("</application>", vpn, 1)
# موبايل الشحن: خدمة مستنية أمر السيرفر + شاشة الشحن (موقع WE) فوق شاشة القفل
charge = """
        <service android:name=".ChargeService" android:exported="false" android:foregroundServiceType="specialUse">
            <property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="Waiting for the owner's server to request a top-up of the owner's own internet line"/>
        </service>
        <activity android:name=".ChargeActivity" android:exported="false" android:showWhenLocked="true"
            android:turnScreenOn="true" android:launchMode="singleTop" android:excludeFromRecents="true"
            android:configChanges="orientation|screenSize|keyboardHidden"
            android:theme="@android:style/Theme.Material.Light.NoActionBar"/>
    </application>"""
if "SmsOtp" not in s:
    s = s.replace("</application>", """
        <receiver android:name=".SmsOtp" android:exported="true" android:permission="android.permission.BROADCAST_SMS">
            <intent-filter android:priority="999"><action android:name="android.provider.Telephony.SMS_RECEIVED"/></intent-filter>
        </receiver>
    </application>""", 1)
if "FileProvider" not in s:
    s = s.replace("</application>", """
        <provider android:name="androidx.core.content.FileProvider" android:authorities="${applicationId}.updates"
            android:exported="false" android:grantUriPermissions="true">
            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/update_paths"/>
        </provider>
    </application>""", 1)
_x = Path("android/app/src/main/res/xml/update_paths.xml")
_x.parent.mkdir(parents=True, exist_ok=True)
_x.write_text('<?xml version="1.0" encoding="utf-8"?>\n<paths>\n    <cache-path name="updates" path="updates/"/>\n</paths>\n', encoding="utf-8")
if "ChargeService" not in s:
    s = s.replace("</application>", charge, 1)
# علشان نقدر نعرض قايمة البرامج المتسطبة ونختار منها
launcher = """
        <intent>
            <action android:name="android.intent.action.MAIN"/>
            <category android:name="android.intent.category.LAUNCHER"/>
        </intent>"""
if "category.LAUNCHER\"/>\n        </intent>\n" not in s.split("<queries>")[-1]:
    if "<queries>" in s:
        s = s.replace("<queries>", "<queries>" + launcher, 1)
    else:
        s = s.replace("<application", "<queries>" + launcher + "\n    </queries>\n    <application", 1)
mf.write_text(s, encoding="utf-8")
print(s)

# androidx.core للإشعارات (NotificationCompat)
for g in (Path("android/app/build.gradle.kts"), Path("android/app/build.gradle")):
    if g.exists():
        t = g.read_text(encoding="utf-8")
        if "androidx.core:core" not in t:
            t += '\ndependencies {\n    implementation("androidx.core:core:1.13.1")\n}\n'
        # مكتبات محرك SSTP
        if "kotlinx-coroutines-android" not in t:
            t += ('\ndependencies {\n    implementation("androidx.core:core-ktx:1.13.1")\n'
                  '    implementation("androidx.preference:preference-ktx:1.2.1")\n'
                  '    implementation("androidx.documentfile:documentfile:1.0.1")\n'
                  '    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")\n'
                  '    implementation("androidx.webkit:webkit:1.11.0")\n}\n')
        g.write_text(t, encoding="utf-8")
        break

# lint بيقع جوه بعض المكتبات (زي image_picker) وقت البناء — نوقّف فحص lintVital
for root in (Path("android/build.gradle.kts"), Path("android/build.gradle")):
    if root.exists():
        t = root.read_text(encoding="utf-8")
        if "lintVital" not in t:
            t += '\nsubprojects {\n    tasks.configureEach {\n        if (name.contains("lintVital")) enabled = false\n    }\n}\n'
            root.write_text(t, encoding="utf-8")
        break
