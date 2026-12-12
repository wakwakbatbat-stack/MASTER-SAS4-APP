#!/usr/bin/env bash
# =====================================================================
#  تثبيت سيرفر الشحن (master-topup) — Ubuntu 18.04 أو أحدث
#  الاستخدام:  sudo bash install.sh
#  لو متسطّب قبل كده: بيحدّث الكود ويسيب الإعدادات زي ما هي.
# =====================================================================
set -e
DIR=/opt/master-topup
PORT=${PORT:-8090}
SRC="$(cd "$(dirname "$0")" && pwd)"

if [ "$(id -u)" -ne 0 ]; then
  echo "شغّله بـ sudo:  sudo bash install.sh"; exit 1
fi

echo "==> تثبيت المتطلبات..."
apt-get update -y -qq
apt-get install -y -qq python3 curl openssl >/dev/null

# السيرفر محتاج Python 3.8+. على Ubuntu 18.04 (Python 3.6) بنسطّب python3.8 جنب القديمة من غير ما نلمسها
PY=python3
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)'; then
  echo "==> Python $(python3 -V 2>&1 | cut -d' ' -f2) قديمة — هسطّب python3.8 جنبها (SAS مش هيتأثر)"
  apt-get install -y -qq software-properties-common >/dev/null || true
  add-apt-repository -y universe >/dev/null 2>&1 || true
  apt-get update -y -qq
  apt-get install -y python3.8 python3.8-venv python3.8-dev
  PY=python3.8
else
  apt-get install -y -qq python3-venv >/dev/null
fi
echo "==> هستخدم $($PY -V)"

echo "==> نسخ الملفات إلى $DIR"
mkdir -p "$DIR"
cp "$SRC"/*.py "$SRC"/panel.html "$SRC"/requirements.txt "$SRC"/.env.example "$DIR"/

if [ ! -f "$DIR/.env" ]; then
  echo
  echo "==> إعداد أول مرة (اضغط Enter عشان تاخد القيمة اللي بين القوسين)"
  read -r -p "عنوان SAS من الجهاز ده [http://127.0.0.1]: " SAS_HOST
  SAS_HOST=${SAS_HOST:-http://127.0.0.1}
  read -r -p "اسم مستخدم أدمن SAS: " SAS_USER
  read -r -s -p "باسورد أدمن SAS: " SAS_PASS; echo
  read -r -p "رقم فودافون كاش اللي العملاء يحوّلوا عليه (اختياري): " VF
  read -r -p "عنوان إنستاباي (اختياري، مثال name@instapay): " IPA
  KEY=$(openssl rand -hex 24)
  cp "$DIR/.env.example" "$DIR/.env"
  # نكتب القيم بأمان (حتى لو فيها رموز)
  python3 - "$DIR/.env" "$SAS_HOST" "$SAS_USER" "$SAS_PASS" "$VF" "$IPA" "$KEY" <<'PY'
import sys, re
path, host, user, pw, vf, ipa, key = sys.argv[1:]
s = open(path, encoding="utf-8").read()
def put(k, v, quote=False):
    global s
    if quote:  # بين علامتين ' عشان أي رموز في الباسورد تتقري زي ما هي
        v = "'" + v.replace("\\", "\\\\").replace("'", "\\'") + "'"
    line = f"{k}={v}"
    s = re.sub(rf"^{k}=.*$", lambda m: line, s, flags=re.M) if re.search(rf"^{k}=", s, re.M) else s + f"\n{line}\n"
put("SAS_HOST", host); put("SAS_ADMIN_USER", user); put("SAS_ADMIN_PASS", pw, quote=True)
put("PAY_VODAFONE_NUMBER", vf); put("PAY_INSTAPAY_ADDRESS", ipa); put("MANAGER_KEY", key)
open(path, "w", encoding="utf-8").write(s)
PY
  chmod 600 "$DIR/.env"
else
  echo "==> الإعدادات موجودة ($DIR/.env) — مش هغيّرها"
fi

echo "==> تجهيز بيئة Python (أول مرة بتاخد دقيقة أو اتنين)..."
if [ -d "$DIR/venv" ] && { [ ! -x "$DIR/venv/bin/pip" ] || ! "$DIR/venv/bin/python" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' 2>/dev/null; }; then
  rm -rf "$DIR/venv"   # venv ناقص أو بإصدار مش مناسب
fi
if [ ! -d "$DIR/venv" ]; then
  if ! $PY -m venv "$DIR/venv" 2>/dev/null || [ ! -x "$DIR/venv/bin/pip" ]; then
    # Ubuntu 18.04: python3.8 ناقصها ensurepip/distutils — نستخدم uv يجيب Python 3.11 كاملة في فولدر لوحدها
    rm -rf "$DIR/venv"
    echo "==> هسطّب Python 3.11 مستقلة عن طريق uv (مش هتأثر على النظام)"
    export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
    command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
    uv venv --seed -p 3.11 "$DIR/venv"
  fi
fi
"$DIR/venv/bin/pip" install -q --upgrade pip
"$DIR/venv/bin/pip" install -q -r "$DIR/requirements.txt"

cat > /etc/systemd/system/master-topup.service <<SVC
[Unit]
Description=Master Top-up Server
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=$DIR
ExecStart=$DIR/venv/bin/uvicorn app:app --host 0.0.0.0 --port $PORT
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
SVC
systemctl daemon-reload
systemctl enable -q master-topup
systemctl restart master-topup

# فتح البورت لو الفايرول شغال
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow "$PORT"/tcp >/dev/null && echo "==> اتفتح البورت $PORT في الفايرول"
fi

echo "==> فحص..."
sleep 3
KEY=$(grep '^MANAGER_KEY=' "$DIR/.env" | cut -d= -f2-)
if curl -fsS "http://127.0.0.1:$PORT/api/payment-info" >/dev/null; then
  echo "   ✓ السيرفر شغال على البورت $PORT"
else
  echo "   ✗ السيرفر مش بيرد. شوف السبب:  journalctl -u master-topup -n 50"
fi
PING=$(curl -fsS -H "X-Manager-Key: $KEY" "http://127.0.0.1:$PORT/api/manager/ping" || true)
if echo "$PING" | grep -q '"sas":true'; then
  echo "   ✓ دخول الأدمن على SAS شغال"
else
  echo "   ✗ دخول SAS فشل: $PING"
  echo "     عدّل SAS_HOST أو اليوزر/الباسورد في $DIR/.env وبعدها: systemctl restart master-topup"
fi

IP=$(hostname -I | awk '{print $1}')
echo
echo "================= خلصنا ================="
echo " مفتاح المدير (اكتبه في تطبيق المدير):"
echo "   $KEY"
echo " العنوان الداخلي:  http://$IP:$PORT"
echo " لوحة التحديثات:   http://$IP:$PORT/panel"
echo " الإعدادات:        $DIR/.env   (بعد أي تعديل: systemctl restart master-topup)"
echo " السجلات:          journalctl -u master-topup -f"
echo "========================================="
