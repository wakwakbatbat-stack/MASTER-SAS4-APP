#!/usr/bin/env bash
# تثبيت سيرفر الشحن على Ubuntu:  sudo bash install.sh
set -e
DIR=/opt/master-topup
PORT=${PORT:-8090}
apt-get update -y && apt-get install -y python3 python3-venv
mkdir -p $DIR && cp -r ./*.py ./panel.html requirements.txt $DIR/
[ -f $DIR/.env ] || cp .env.example $DIR/.env
if ! grep -q '^MANAGER_KEY=.\+' $DIR/.env; then
  KEY=$(openssl rand -hex 24); sed -i "s/^MANAGER_KEY=.*/MANAGER_KEY=$KEY/" $DIR/.env
  echo ">> مفتاح المدير (اكتبه في تطبيق المدير): $KEY"
fi
python3 -m venv $DIR/venv && $DIR/venv/bin/pip install -q -r $DIR/requirements.txt
cat > /etc/systemd/system/master-topup.service <<SVC
[Unit]
Description=Master Top-up Server
After=network-online.target
[Service]
WorkingDirectory=$DIR
ExecStart=$DIR/venv/bin/uvicorn app:app --host 0.0.0.0 --port $PORT
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
SVC
systemctl daemon-reload && systemctl enable --now master-topup
echo ">> شغال على port $PORT — عدّل $DIR/.env وبعدها: systemctl restart master-topup"
