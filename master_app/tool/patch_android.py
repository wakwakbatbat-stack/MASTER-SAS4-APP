"""يظبط أندرويد بعد flutter create: الاسم، الإنترنت، HTTP، والتحديث التلقائي (FileProvider + تثبيت APK)."""
import re
import sys
from pathlib import Path

APP_NAME = sys.argv[1] if len(sys.argv) > 1 else "Master"
main = Path("android/app/src/main")

# 1) MainActivity بتاعتنا (بنفس الـ package اللي flutter create عمله)
acts = list(main.rglob("MainActivity.kt"))
if acts:
    act = acts[0]
    m = re.search(r"^package\s+([\w.]+)", act.read_text(encoding="utf-8"), re.M)
    pkg = m.group(1)
    act.write_text(Path("native/MainActivity.kt").read_text(encoding="utf-8").replace("__PACKAGE__", pkg), encoding="utf-8")
    (act.parent / "LanScanner.kt").write_text(
        Path("native/LanScanner.kt").read_text(encoding="utf-8").replace("__PACKAGE__", pkg), encoding="utf-8")
    (act.parent / "AlertsWorker.kt").write_text(
        Path("native/AlertsWorker.kt").read_text(encoding="utf-8").replace("__PACKAGE__", pkg), encoding="utf-8")
    print("MainActivity ->", act, pkg)

# 2) المانيفست
mf = main / "AndroidManifest.xml"
s = mf.read_text(encoding="utf-8")
for p in ("INTERNET", "REQUEST_INSTALL_PACKAGES", "POST_NOTIFICATIONS", "RECEIVE_BOOT_COMPLETED",
          "ACCESS_NETWORK_STATE", "ACCESS_WIFI_STATE", "CHANGE_WIFI_MULTICAST_STATE"):
    if f"android.permission.{p}" not in s:
        s = s.replace("<application", f'<uses-permission android:name="android.permission.{p}"/>\n    <application', 1)
s = re.sub(r'android:label="[^"]*"', f'android:label="{APP_NAME}"', s, count=1)
if "usesCleartextTraffic" not in s:
    s = s.replace("<application", '<application\n        android:usesCleartextTraffic="true"', 1)
if "AlertsWorker" not in s:
    s = s.replace("</application>", """
        <receiver android:name=".AlertsWorker" android:exported="false">
            <intent-filter>
                <action android:name="android.intent.action.BOOT_COMPLETED"/>
            </intent-filter>
        </receiver>
    </application>""", 1)
if "FileProvider" not in s:
    s = s.replace("</application>", """
        <provider
            android:name="androidx.core.content.FileProvider"
            android:authorities="${applicationId}.updates"
            android:exported="false"
            android:grantUriPermissions="true">
            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/update_paths"/>
        </provider>
    </application>""", 1)
mf.write_text(s, encoding="utf-8")

# 3) مسار ملفات التحديث
xml = main / "res/xml/update_paths.xml"
xml.parent.mkdir(parents=True, exist_ok=True)
xml.write_text('<?xml version="1.0" encoding="utf-8"?>\n<paths>\n    <cache-path name="updates" path="updates/"/>\n</paths>\n', encoding="utf-8")

# 4) androidx.core للـ FileProvider
for g in (Path("android/app/build.gradle.kts"), Path("android/app/build.gradle")):
    if g.exists():
        t = g.read_text(encoding="utf-8")
        if "androidx.core:core" not in t:
            t += '\ndependencies {\n    implementation("androidx.core:core:1.13.1")\n}\n'
            g.write_text(t, encoding="utf-8")
        print("gradle ->", g)
        break
print(s)

# lint بيقع جوه بعض المكتبات (زي image_picker) وقت البناء — نوقّف فحص lintVital
for root in (Path("android/build.gradle.kts"), Path("android/build.gradle")):
    if root.exists():
        t = root.read_text(encoding="utf-8")
        if "lintVital" not in t:
            t += '\nsubprojects {\n    tasks.configureEach {\n        if (name.contains("lintVital")) enabled = false\n    }\n}\n'
            root.write_text(t, encoding="utf-8")
        break
