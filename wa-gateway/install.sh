#!/usr/bin/env bash
# تثبيت خدمة واتساب (Baileys) على السيرفر وتشغيلها كخدمة systemd.
# استخدام:  bash install.sh [مفتاح اختياري]
# المفتاح لازم يطابق wa_key في إعدادات المدير (ولو سيبته فاضي الخدمة بتقبل من غير مفتاح — آمن لأنها على localhost بس).
set -e

DIR="/opt/master-wa"
PORT="${WA_PORT:-8099}"
KEY="${1:-}"

echo "== تثبيت خدمة واتساب في $DIR =="

# Node.js لازم يكون متسطّب (18+). لو مش موجود:
if ! command -v node >/dev/null 2>&1; then
  echo "Node.js مش متسطّب. سطّبه الأول:"
  echo "  curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -"
  echo "  sudo apt-get install -y nodejs"
  exit 1
fi
echo "Node: $(node -v)"

mkdir -p "$DIR"
cp -f index.js package.json "$DIR"/
cd "$DIR"

echo "== تنزيل المكتبات (ممكن تاخد دقيقة) =="
npm install --omit=dev --no-audit --no-fund

# خدمة systemd
cat > /etc/systemd/system/master-wa.service <<UNIT
[Unit]
Description=Master WhatsApp gateway (Baileys)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$DIR
Environment=WA_PORT=$PORT
Environment=WA_HOST=127.0.0.1
Environment=WA_KEY=$KEY
ExecStart=$(command -v node) $DIR/index.js
Restart=always
RestartSec=5
User=root

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable master-wa
systemctl restart master-wa
sleep 2

echo
echo "== تمّ. الخدمة شغّالة على 127.0.0.1:$PORT =="
echo "دلوقتي اعمل تسجيل دخول بالـ QR:"
echo "  journalctl -u master-wa -f        # هيطلع QR في الشاشة — امسحه من واتساب الرقم المخصص (الأجهزة المرتبطة)"
echo "أو من المتصفح على السيرفر:  http://127.0.0.1:$PORT/qr"
echo
echo "بعد ما يتصل، فعّل الواتساب من إعدادات برنامج المدير وحط اسم الشركة والمفتاح (لو حطيت مفتاح هنا)."
