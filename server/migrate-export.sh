#!/bin/bash
# تجهيز نسخة كاملة من نظام Master للنقل لسيستم تاني من غير إنترنت.
# بيشتغل على السيرفر القديم (اللي عليه النت). الناتج ملف واحد: /root/master-migrate-<التاريخ>.tar.gz
# فيه: الكود + الإعدادات (.env بمفتاح المدير) + قاعدة البيانات + صور التحويل + نسخ البرامج (APK)
#      + لوحة العميل + الشهادة وإعدادات 8443 + Python 3.11 مستقلة + كل المكتبات (wheels) + الخدمة
set -e
[ "$(id -u)" = "0" ] || { echo "شغّله بـ root"; exit 1; }

APP=/opt/master-topup
RT=/opt/master-runtime            # Python مستقلة (بتتنقل زي ما هي)
STAMP=$(date +%Y%m%d-%H%M)
WORK=$(mktemp -d /root/master-migrate-work.XXXXXX)
OUT=/root/master-migrate-$STAMP.tar.gz
[ -f "$APP/app.py" ] || { echo "مش لاقي $APP/app.py"; exit 1; }

echo "== 1) Python 3.11 مستقلة في $RT"
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
mkdir -p "$RT"
UV_PYTHON_INSTALL_DIR="$RT" uv python install 3.11 >/dev/null
PYBIN=$(ls -d "$RT"/cpython-3.11*/bin/python3.11 | head -1)
[ -x "$PYBIN" ] || { echo "ما قدرتش أجهز Python 3.11"; exit 1; }
echo "   $PYBIN"

echo "== 2) تنزيل كل المكتبات (wheels) للتركيب من غير نت"
mkdir -p "$WORK/wheels"
"$PYBIN" -m pip --version >/dev/null 2>&1 || "$PYBIN" -m ensurepip >/dev/null
"$PYBIN" -m pip wheel -q -w "$WORK/wheels" pip setuptools wheel
"$PYBIN" -m pip wheel -q -w "$WORK/wheels" -r "$APP/requirements.txt"
ls "$WORK/wheels" | sed 's/^/   /'

echo "== 3) وقف الخدمة لحظة عشان قاعدة البيانات تتنسخ سليمة"
systemctl stop master-topup || true

echo "== 4) تجميع الملفات"
LIST="$WORK/files.txt"
: > "$LIST"
add() { for p in "$@"; do [ -e "$p" ] && echo "${p#/}" >> "$LIST"; done; return 0; }
add "$APP" "$RT" /opt/master-src
add /etc/systemd/system/master-topup.service /usr/local/bin/master-update /usr/local/bin/master-update-run

# أي خدمة تانية بتاعة Master أو شغالة على 8443 / 8888
for f in /etc/systemd/system/*.service; do
  grep -qE "master|8443|8888" "$f" 2>/dev/null && add "$f"
done
# إعدادات Apache / Nginx اللي فيها 8443 أو 8888 أو Master
for f in /etc/apache2/sites-available/* /etc/apache2/sites-enabled/* /etc/apache2/conf-available/* \
         /etc/apache2/conf-enabled/* /etc/apache2/ports.conf /etc/nginx/sites-available/* /etc/nginx/sites-enabled/* \
         /etc/nginx/conf.d/*; do
  [ -f "$f" ] || continue
  grep -qE "8443|8888|master-topup|/portal|/topup" "$f" 2>/dev/null && add "$f"
done
# ملفات الشهادة اللي الإعدادات دي بتشاور عليها
CONFS=$(sed 's|^|/|' "$LIST" | grep -E "^/etc/" | while read -r f; do [ -f "$f" ] && echo "$f"; done)
if [ -n "$CONFS" ]; then
  grep -hoE "(SSLCertificate(Key|Chain)?File|ssl_certificate(_key)?|--ssl-(keyfile|certfile))[ =]+[^ ;\"']+" $CONFS 2>/dev/null \
    | awk '{print $NF}' | sed 's/^=//' | sort -u | while read -r c; do
      [ -e "$c" ] && { add "$c"; R=$(readlink -f "$c"); [ "$R" != "$c" ] && add "$R"; }
    done
fi
add /etc/letsencrypt /root/.acme.sh

echo "== 5) الملف النهائي"
cp "$0" "$WORK/" 2>/dev/null || true
[ -f "$APP/migrate-import.sh" ] && cp "$APP/migrate-import.sh" "$WORK/"
[ -f /opt/master-src/server/migrate-import.sh ] && cp /opt/master-src/server/migrate-import.sh "$WORK/"
{
  echo "تاريخ: $(date)"; echo "من: $(hostname)  $(lsb_release -ds 2>/dev/null)"
  echo "Python: $PYBIN"; echo; echo "== الملفات"; cat "$LIST"
  echo; echo "== البورتات اللي كانت شغالة"; ss -ltnp 2>/dev/null | grep -E ":(8090|8443|8888|80|443) " || true
} > "$WORK/REPORT.txt"
tar -C / -czf "$WORK/system.tar.gz" --exclude='opt/master-topup/backup-*' --exclude='opt/master-topup/venv' \
    --exclude='*.pyc' --exclude='__pycache__' -T "$LIST"

systemctl start master-topup || true

tar -C "$WORK" -czf "$OUT" system.tar.gz wheels REPORT.txt $(cd "$WORK" && ls *.sh 2>/dev/null)
rm -rf "$WORK"
( cd /root && sha256sum "$(basename "$OUT")" > "$OUT.sha256" )
echo
echo "تمام ✓  الملف جاهز:"
ls -lh "$OUT" "$OUT.sha256"
echo "انقل الملفين دول للسيستم الجديد (WinSCP / فلاشة) وشغّل migrate-import.sh عليه"
