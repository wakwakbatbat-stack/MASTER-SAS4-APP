#!/usr/bin/env bash
# نشر كامل بأمر واحد على سيرفر الشحن:
#   - يثبّت مكتبات قراءة صور الإثبات (OCR: tesseract + pytesseract + Pillow)
#   - ينزّل أحدث حزمة Offline-Update (من /root/Offline-Update.zip لو موجودة، أو من GitHub بـ gh)
#   - يثبّت السيرفر + ينشر التطبيقات (install-offline.sh) ويعيد التشغيل
#
# شغّله كده:   cd /root/msrc && git pull && bash deploy.sh
set -e

REPO="wakwakbatbat-stack/MASTER-SAS4-APP"
VENVPIP="/opt/master-topup/venv/bin/pip"
WORK="/root/_mu"

echo "== (1/4) مكتبات قراءة الصور (OCR) =="
if ! command -v tesseract >/dev/null 2>&1; then
  apt-get install -y tesseract-ocr tesseract-ocr-ara || { apt-get update && apt-get install -y tesseract-ocr tesseract-ocr-ara; }
else
  echo "tesseract متسطّب بالفعل ($(tesseract --version 2>&1 | head -1))"
fi
if [ -x "$VENVPIP" ]; then
  "$VENVPIP" install pytesseract Pillow || true
else
  echo "⚠️ مالقيتش venv في /opt/master-topup — تخطّيت pytesseract/Pillow"
fi

echo "== (2/4) تجهيز حزمة التحديث =="
rm -rf "$WORK"; mkdir -p "$WORK"
if [ -f /root/Offline-Update.zip ]; then
  echo "استخدام /root/Offline-Update.zip الموجود"
  unzip -q -o /root/Offline-Update.zip -d "$WORK"
elif command -v gh >/dev/null 2>&1; then
  echo "تنزيل أحدث Offline-Update من GitHub..."
  RID="$(gh run list -R "$REPO" -w build.yml -s success -L 1 --json databaseId -q '.[0].databaseId')"
  [ -n "$RID" ] || { echo "❌ مالقيتش بناء ناجح على GitHub"; exit 1; }
  gh run download -R "$REPO" "$RID" -n Offline-Update -D "$WORK"
else
  echo "❌ محتاج تنزّل Offline-Update.zip في /root/ ، أو تسطّب gh وتسجّل دخول (gh auth login). وقفت."
  exit 1
fi

echo "== (3/4) تثبيت =="
cd "$WORK"
[ -f master-update.zip ] && unzip -q -o master-update.zip
cd "$(find "$WORK" -maxdepth 2 -name install-offline.sh -printf '%h' -quit)"
bash install-offline.sh

echo "== (4/4) إعادة تشغيل =="
systemctl restart master-topup 2>/dev/null || true
echo
echo "تمّ ✓  —  فاضل تحدّث برنامج المدير على الموبايل من داخل البرنامج."
