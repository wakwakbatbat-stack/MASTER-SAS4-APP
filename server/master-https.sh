#!/bin/bash
# لوحة الآيفون على https://<الدومين>/portal + سيرفر الشحن على /topup + شهادة Let's Encrypt حقيقية للساس
# الاستخدام:  bash /opt/master-src/server/master-https.sh prince2ahmed.ddns.net
set -e
DOMAIN="${1:-prince2ahmed.ddns.net}"
SITES=/etc/apache2/sites-enabled

echo "== 1) تحويل /portal و /topup لسيرفر الشحن (8090)"
a2enmod proxy proxy_http >/dev/null
cat > /etc/apache2/conf-available/master-portal.conf <<'EOF'
# لوحة الويب للآيفون (نفس برنامج العميل) + سيرفر الشحن على نفس https — اتعمل بـ master-https.sh
ProxyPass        /portal/ http://127.0.0.1:8090/portal/
ProxyPassReverse /portal/ http://127.0.0.1:8090/portal/
ProxyPass        /topup/  http://127.0.0.1:8090/
ProxyPassReverse /topup/  http://127.0.0.1:8090/
RedirectMatch ^/portal$ /portal/
RedirectMatch ^/$ /portal/
EOF
a2enconf master-portal >/dev/null
apache2ctl configtest
systemctl reload apache2
echo "تمام"

echo "== 2) شهادة Let's Encrypt لـ $DOMAIN"
CERT=$(grep -rhoP '^\s*SSLCertificateFile\s+\K\S+' $SITES | head -1)
KEY=$(grep -rhoP '^\s*SSLCertificateKeyFile\s+\K\S+' $SITES | head -1)
if [ -z "$CERT" ] || [ -z "$KEY" ]; then echo "مش لاقي مكان شهادة الساس في $SITES"; exit 1; fi
echo "شهادة الساس الحالية: $CERT  /  $KEY"
[ -f "$CERT.sas-backup" ] || cp -a "$CERT" "$CERT.sas-backup"
[ -f "$KEY.sas-backup" ] || cp -a "$KEY" "$KEY.sas-backup"
echo "اتعمل نسخة احتياطية: $CERT.sas-backup"

apt-get install -y socat curl >/dev/null
if [ ! -x ~/.acme.sh/acme.sh ]; then curl -s https://get.acme.sh | sh -s >/dev/null; fi
~/.acme.sh/acme.sh --set-default-ca --server letsencrypt >/dev/null
# التحقق بيتم على بورت 443 (الأباتشي بيقف ثواني وبيرجع) — مش محتاج بورت 80
~/.acme.sh/acme.sh --issue --alpn -d "$DOMAIN" \
  --pre-hook "systemctl stop apache2" --post-hook "systemctl start apache2" || [ $? -eq 2 ]
~/.acme.sh/acme.sh --install-cert -d "$DOMAIN" --key-file "$KEY" --fullchain-file "$CERT" \
  --reloadcmd "systemctl reload apache2"

echo
echo "== خلصت. الشهادة بتتجدد لوحدها كل ~60 يوم."
echo "اللوحة: https://$DOMAIN/portal/"
echo "للرجوع للشهادة القديمة: cp $CERT.sas-backup $CERT; cp $KEY.sas-backup $KEY; systemctl reload apache2"
