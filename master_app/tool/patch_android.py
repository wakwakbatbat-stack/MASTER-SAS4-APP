"""يظبط إعدادات أندرويد بعد `flutter create`: اسم التطبيق، صلاحية الإنترنت، والسماح بـ HTTP."""
import re, sys
from pathlib import Path

APP_NAME = sys.argv[1] if len(sys.argv) > 1 else "Master"
m = Path("android/app/src/main/AndroidManifest.xml")
s = m.read_text(encoding="utf-8")

if "android.permission.INTERNET" not in s:
    s = s.replace("<application", '<uses-permission android:name="android.permission.INTERNET"/>\n    <application', 1)
s = re.sub(r'android:label="[^"]*"', f'android:label="{APP_NAME}"', s, count=1)
if "usesCleartextTraffic" not in s:
    s = s.replace("<application", '<application\n        android:usesCleartextTraffic="true"', 1)
m.write_text(s, encoding="utf-8")
print(s)
