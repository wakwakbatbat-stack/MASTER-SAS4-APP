#!/usr/bin/env bash
# تثبيت خدمة واتساب (Baileys) على السيرفر وتشغيلها كخدمة systemd.
# استخدام:  bash install.sh [مفتاح اختياري]
# المفتاح لازم يطابق wa_key في إعدادات المدير (ولو سيبته فاضي الخدمة بتقبل من غير مفتاح — آمن لأنها على localhost بس).
set -e

DIR="/opt/master-wa"
PORT="${WA_PORT:-8099}"
KEY="${1:-}"

echo "== تثبيت خدمة واتساب في $DIR =="

# Node.js 20+ لازم (Baileys محتاجه). بنختار مسار node كامل ونتجاهل nvm/PATH تمامًا.
# ماينفعش نعتمد على `node` في الـ PATH لأن nvm ممكن يفرض نسخة قديمة.
NODE_BIN=""
ok_node() { [ -x "$1" ] && "$1" -e 'process.exit(process.versions.node.split(".")[0] >= 20 ? 0 : 1)' 2>/dev/null; }

find_node20() {
  for c in /opt/node-v20*-linux-x64-glibc-217/bin/node /usr/local/bin/node /usr/bin/node "$(command -v node 2>/dev/null)"; do
    if ok_node "$c"; then NODE_BIN="$c"; return 0; fi
  done
  return 1
}

install_node20() {
  glibc=$(ldd --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+$')
  gmaj=${glibc%%.*}; gmin=${glibc#*.}
  if [ "${gmaj:-0}" -gt 2 ] || { [ "${gmaj:-0}" -eq 2 ] && [ "${gmin:-0}" -ge 28 ]; }; then
    echo "== تثبيت Node 20 (nodesource) =="
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
    apt-get install -y nodejs
    NODE_BIN="/usr/bin/node"
  else
    echo "== النظام قديم (glibc $glibc) — تثبيت Node 20 نسخة glibc-217 =="
    apt-get install -y xz-utils curl >/dev/null 2>&1 || true
    base="https://unofficial-builds.nodejs.org/download/release"
    ver=$(curl -fsS "$base/index.tab" 2>/dev/null | awk -F'\t' '$1 ~ /^v20\./ && $3 ~ /glibc-217/ {print $1; exit}')
    [ -z "$ver" ] && { echo "مالقيتش نسخة Node 20 glibc-217"; exit 1; }
    echo "النسخة: $ver"
    dir="/opt/node-$ver-linux-x64-glibc-217"
    if [ ! -x "$dir/bin/node" ]; then
      curl -fSL "$base/$ver/node-$ver-linux-x64-glibc-217.tar.xz" -o /tmp/node20.tar.xz
      rm -rf "$dir"; tar -xf /tmp/node20.tar.xz -C /opt
    fi
    ln -sf "$dir/bin/node" /usr/local/bin/node
    ln -sf "$dir/bin/npm"  /usr/local/bin/npm
    ln -sf "$dir/bin/npx"  /usr/local/bin/npx
    NODE_BIN="$dir/bin/node"
  fi
}

find_node20 || install_node20
if ! ok_node "$NODE_BIN"; then echo "فشل تثبيت Node 20"; exit 1; fi
NODE_DIR="$(dirname "$NODE_BIN")"
echo "Node: $("$NODE_BIN" -v)  ($NODE_BIN)"

mkdir -p "$DIR"
cp -f index.js package.json "$DIR"/
cd "$DIR"

echo "== تنزيل المكتبات (ممكن تاخد دقيقة) =="
# نحط مسار node 20 في مقدمة الـ PATH عشان npm يستخدمه هو مش nvm
PATH="$NODE_DIR:$PATH" "$NODE_DIR/npm" install --omit=dev --no-audit --no-fund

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
