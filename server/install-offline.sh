#!/bin/bash
# تحديث سيرفر الشحن ولوحة العميل من ملف (من غير GitHub ولا إنترنت على السيرفر)
# الاستخدام: فك الملف، وادخل على المجلد، وشغّل:  sudo bash install-offline.sh
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
APP=/opt/master-topup
SRC=/opt/master-src/server
STAMP=$(date +%Y%m%d-%H%M%S)

[ "$(id -u)" = "0" ] || { echo "شغّله بـ root (sudo)"; exit 1; }
[ -f "$HERE/server/app.py" ] || { echo "مش لاقي server/app.py جنب السكربت — فك الملف كامل الأول"; exit 1; }
[ -d "$APP" ] || { echo "مش لاقي $APP — السيرفر مش متسطّب بالطريقة المعتادة"; exit 1; }

echo "== فحص الملفات قبل التركيب"
# نفحص بنفس Python اللي السيرفر شغال بيها (python3 بتاعة النظام ممكن تكون 3.6 وأقدم من المطلوب)
PYC="$APP/venv/bin/python"
[ -x "$PYC" ] || { echo "مش لاقي $PYC — Master مش متسطّب هنا. للسيستم الجديد استخدم migrate-import.sh"; exit 1; }
for f in "$HERE"/server/*.py; do "$PYC" -m py_compile "$f" || { echo "الملف $f فيه مشكلة — مفيش حاجة اتغيرت"; exit 1; }; done

echo "== نسخة احتياطية: $APP/backup-$STAMP"
mkdir -p "$APP/backup-$STAMP"
cp -a "$APP"/*.py "$APP/backup-$STAMP/" 2>/dev/null || true
cp -a "$APP"/*.html "$APP/backup-$STAMP/" 2>/dev/null || true

echo "== تركيب ملفات السيرفر"
cp "$HERE"/server/*.py "$APP/"
cp "$HERE"/server/*.html "$APP/" 2>/dev/null || true
cp "$HERE"/server/requirements.txt "$APP/" 2>/dev/null || true

echo "== تركيب لوحة العميل (الويب / الآيفون)"
if [ -d "$HERE/server/portal" ]; then
  if [ -d /opt/master-src ]; then
    mkdir -p "$SRC"
    rm -rf "$SRC/portal.old" && [ -d "$SRC/portal" ] && mv "$SRC/portal" "$SRC/portal.old"
    cp -a "$HERE/server/portal" "$SRC/portal"
    # نخلي نسخة السيرفر في master-src زي اللي اتركّب
    cp "$HERE"/server/*.py "$SRC/" 2>/dev/null || true
  else
    rm -rf "$APP/portal.old" && [ -d "$APP/portal" ] && mv "$APP/portal" "$APP/portal.old"
    cp -a "$HERE/server/portal" "$APP/portal"
  fi
fi

echo "== إعادة تشغيل الخدمة"
systemctl restart master-topup
sleep 3
if systemctl is-active --quiet master-topup; then
  echo "تمام ✓ — السيرفر شغال بالنسخة الجديدة"
else
  echo "الخدمة ما اشتغلتش — برجّع النسخة القديمة"
  cp -a "$APP/backup-$STAMP"/*.py "$APP/"
  systemctl restart master-topup
  journalctl -u master-topup -n 20 --no-pager
  exit 1
fi

# برنامج المدير: ننشره على السيرفر علشان الموبايلات تسحب التحديث لوحدها (برنامج العميل بيتنشر من اللوحة زي ما هو)
if [ -f "$HERE/apk/Manager.apk" ]; then
  MK=$(grep -E '^MANAGER_KEY=' "$APP/.env" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '"'"'"' \r')
  if [ -n "$MK" ]; then
    sleep 2
    if curl -s -m 120 -o /dev/null -w "%{http_code}" -H "X-Manager-Key: $MK" -F app=manager \
        -F "notes=تحديث $STAMP" -F "file=@$HERE/apk/Manager.apk" http://127.0.0.1:8090/api/manager/app/upload | grep -q 200; then
      echo "برنامج المدير اتنشر ✓ — الموبايلات هتلاقي التحديث لوحدها"
    else
      echo "مقدرتش أنشر برنامج المدير على السيرفر — سطّبه يدوي"
    fi
  fi
fi

if ls "$HERE"/apk/*.apk >/dev/null 2>&1; then
  echo
  echo "برامج الموبايل موجودة في مجلد apk — انقلها للموبايل وسطّبها:"
  ls -1 "$HERE"/apk/*.apk
fi
