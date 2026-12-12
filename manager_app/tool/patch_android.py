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

# 2) المانيفست
mf = Path("android/app/src/main/AndroidManifest.xml")
s = mf.read_text(encoding="utf-8")
perms = ["INTERNET", "ACCESS_NETWORK_STATE", "REQUEST_IGNORE_BATTERY_OPTIMIZATIONS", "POST_NOTIFICATIONS"]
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
