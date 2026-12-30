#!/usr/bin/env bash
# تثبيت خدمة واتساب (Baileys) على السيرفر وتشغيلها كخدمة systemd.
# استخدام:  bash install.sh [مفتاح اختياري]
# المفتاح لازم يطابق wa_key في إعدادات المدير (ولو سيبته فاضي الخدمة بتقبل من غير مفتاح — آمن لأنها على localhost بس).
set -e

DIR="/opt/master-wa"
PORT="${WA_PORT:-8099}"
KEY="${1:-}"

echo "== تثبيت خدمة واتساب في $DIR =="

# Node.js 20+ لازم يكون متسطّب (Baileys محتاجه). بنكتشف النظام ونثبّت المناسب تلقائيًا.
node_major() { command -v node >/dev/null 2>&1 && node -p "process.versions.node.split('.')[0]" 2>/dev/null || echo 0; }

install_node20() {
  glibc=$(ldd --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+$')
  gmaj=${glibc%%.*}; gmin=${glibc#*.}
  if [ "${gmaj:-0}" -gt 2 ] || { [ "${gmaj:-0}" -eq 2 ] && [ "${gmin:-0}" -ge 28 ]; }; then
    echo "== تثبيت Node 20 (nodesource) =="
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
    apt-get install -y nodejs
  else
    echo "== النظام قديم (glibc $glibc) — تثبيت Node 20 نسخة glibc-217 =="
    apt-get install -y xz-utils curl >/dev/null 2>&1 || true
    base="https://unofficial-builds.nodejs.org/download/release"
    ver=$(curl -fsSL "$base/index.tab" | awk -F'\t' 'NR>1 && $1 ~ /^v20\./ && $3 ~ /glibc-217/ {print $1; exit}')
    [ -z "$ver" ] && { echo "مالقيتش نسخة Node 20 glibc-217"; exit 1; }
    echo "النسخة: $ver"
    dir="/opt/node-$ver-linux-x64-glibc-217"
    curl -fSL "$base/$ver/node-$ver-linux-x64-glibc-217.tar.xz" -o /tmp/node20.tar.xz
    rm -rf "$dir"; tar -xf /tmp/node20.tar.xz -C /opt
    ln -sf "$dir/bin/node" /usr/local/bin/node
    ln -sf "$dir/bin/npm"  /usr/local/bin/npm
    ln -sf "$dir/bin/npx"  /usr/local/bin/npx
    hash -r
  fi
}

if [ "$(node_major)" -lt 20 ]; then
  echo "Node 20+ مش موجود (الحالي: $(command -v node >/dev/null 2>&1 && node -v || echo 'لا يوجد')) — هيتثبّت الآن…"
  install_node20
fi
NODE_BIN="$(command -v node)"
echo "Node: $(node -v)  ($NODE_BIN)"
if [ "$(node_major)" -lt 20 ]; then echo "فشل تثبيت Node 20"; exit 1; fi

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
ExecStart=$NODE_BIN $DIR/index.js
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
