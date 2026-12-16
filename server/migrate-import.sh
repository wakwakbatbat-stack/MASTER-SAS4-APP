#!/bin/bash
# تركيب نظام Master على سيستم جديد من غير إنترنت، من الملف اللي عمله migrate-export.sh
# الاستخدام:  bash migrate-import.sh /root/master-migrate-XXXX.tar.gz
set -e
[ "$(id -u)" = "0" ] || { echo "شغّله بـ root"; exit 1; }
PKG="$1"
[ -f "$PKG" ] || { echo "الاستخدام: bash migrate-import.sh /root/master-migrate-XXXX.tar.gz"; exit 1; }
if [ -f "$PKG.sha256" ]; then
  ( cd "$(dirname "$PKG")" && sha256sum -c "$(basename "$PKG").sha256" ) || { echo "الملف بايظ أو ناقص — انقله تاني"; exit 1; }
fi

APP=/opt/master-topup
WORK=$(mktemp -d /root/master-import.XXXXXX)
echo "== 1) فك الملف"
tar -C "$WORK" -xzf "$PKG"
[ -f "$WORK/system.tar.gz" ] || { echo "الملف مش من migrate-export.sh"; exit 1; }

if [ -d "$APP" ]; then
  B=/root/master-before-import-$(date +%Y%m%d-%H%M)
  echo "== فيه نظام قديم هنا — نسخة احتياطية منه في $B"
  systemctl stop master-topup 2>/dev/null || true
  mkdir -p "$B" && cp -a "$APP" "$B/" && [ -f /etc/systemd/system/master-topup.service ] && cp -a /etc/systemd/system/master-topup.service "$B/" || true
fi

echo "== 2) نسخ الملفات لأماكنها (الكود، الإعدادات، قاعدة البيانات، الصور، الشهادة، الخدمة)"
tar -C / -xzf "$WORK/system.tar.gz"
chmod 600 "$APP/.env" 2>/dev/null || true

echo "== 3) تجهيز Python والمكتبات من غير نت"
PYBIN=$(ls -d /opt/master-runtime/cpython-3.11*/bin/python3.11 2>/dev/null | head -1)
[ -x "$PYBIN" ] || { echo "مش لاقي Python المستقلة في /opt/master-runtime"; exit 1; }
rm -rf "$APP/venv"
"$PYBIN" -m venv "$APP/venv"
"$APP/venv/bin/pip" install -q --no-index --find-links "$WORK/wheels" --upgrade pip setuptools wheel
"$APP/venv/bin/pip" install -q --no-index --find-links "$WORK/wheels" -r "$APP/requirements.txt"
echo "   المكتبات اتسطّبت ✓"

echo "== 4) عنوان SAS على السيستم ده"
CUR=$(grep -E '^SAS_HOST=' "$APP/.env" | cut -d= -f2-)
echo "   العنوان الحالي في الإعدادات: $CUR"
read -r -p "   لو SAS على السيستم الجديد ليه عنوان تاني اكتبه (مثال http://192.168.1.10)، أو Enter للإبقاء: " NEW
if [ -n "$NEW" ]; then
  sed -i "s|^SAS_HOST=.*|SAS_HOST=$NEW|" "$APP/.env"
  echo "   اتغيّر لـ $NEW"
fi

echo "== 5) تشغيل الخدمات"
systemctl daemon-reload
for f in /etc/systemd/system/*.service; do
  n=$(basename "$f")
  tar -tzf "$WORK/system.tar.gz" | grep -qx "etc/systemd/system/$n" && { systemctl enable -q "$n"; systemctl restart "$n" || true; }
done

if [ -d /etc/apache2 ] && tar -tzf "$WORK/system.tar.gz" | grep -q '^etc/apache2/'; then
  echo "   Apache: تفعيل الموديولات وإعادة التشغيل"
  a2enmod -q ssl proxy proxy_http headers rewrite >/dev/null 2>&1 || true
  for s in $(tar -tzf "$WORK/system.tar.gz" | grep '^etc/apache2/sites-available/' | xargs -n1 basename 2>/dev/null); do
    a2ensite -q "$s" >/dev/null 2>&1 || true
  done
  apache2ctl configtest && systemctl reload apache2 || echo "   ⚠ إعدادات Apache فيها مشكلة — شوف apache2ctl configtest"
elif tar -tzf "$WORK/system.tar.gz" | grep -q '^etc/apache2/'; then
  echo "   ⚠ الشهادة كانت شغالة على Apache، وApache مش متسطّب هنا — بورت 8443 مش هيشتغل لحد ما يتسطّب"
fi
if [ -d /etc/nginx ] && tar -tzf "$WORK/system.tar.gz" | grep -q '^etc/nginx/'; then
  nginx -t && systemctl reload nginx || echo "   ⚠ إعدادات Nginx فيها مشكلة — شوف nginx -t"
fi

PORT=$(grep -oE -- '--port [0-9]+' /etc/systemd/system/master-topup.service | awk '{print $2}')
PORT=${PORT:-8090}
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow "$PORT"/tcp >/dev/null; ufw allow 8443/tcp >/dev/null; echo "   اتفتحت البورتات في الفايرول"
fi

echo "== 6) فحص"
sleep 4
if systemctl is-active --quiet master-topup && curl -fsS "http://127.0.0.1:$PORT/api/payment-info" >/dev/null; then
  echo "تمام ✓  سيرفر Master شغال على البورت $PORT"
else
  echo "⚠ الخدمة مش بترد — آخر سطور اللوج:"
  journalctl -u master-topup -n 25 --no-pager
  exit 1
fi
ss -ltn | grep -q ':8443 ' && echo "تمام ✓  بورت 8443 (الشهادة) شغال" || echo "ملحوظة: بورت 8443 مش شغال (لو كنت مستخدمه)"
KEY=$(grep '^MANAGER_KEY=' "$APP/.env" | cut -d= -f2-)
echo
echo "مفتاح المدير زي ما هو (اتنقل من السيستم القديم): ${KEY:0:6}…"
echo "لو عنوان السيرفر الجديد مختلف: غيّر العنوان في برنامج المدير والعميل، أو ظبّط تحويل البورتات (8090 و 8443) على الراوتر للجهاز الجديد"
rm -rf "$WORK"
