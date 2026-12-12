#!/bin/bash
# لوحة الآيفون على http://<الدومين>:8888 — الأباتشي بيسمع على 8888 ويوزّع:
#   /portal/ → لوحة الويب (سيرفر الشحن 8090)    /topup/ → سيرفر الشحن    /user/ → الساس نفسه
# وبرنامج العميل (أندرويد) بيستخدم نفس البورت من بره بدل بورت 80
# الاستخدام:  bash /opt/master-src/server/master-portal.sh 8888
set -e
PORT="${1:-8888}"

# الإعداد القديم (https على 443) بيغيّر الصفحة الرئيسية للساس — بنشيله
a2disconf master-portal >/dev/null 2>&1 || true
rm -f /etc/apache2/conf-available/master-portal.conf

a2enmod proxy proxy_http >/dev/null
grep -qE "^\s*Listen\s+$PORT\s*$" /etc/apache2/ports.conf || echo "Listen $PORT" >> /etc/apache2/ports.conf
cat > /etc/apache2/sites-available/master-portal.conf <<CONF
# اتعمل بـ master-portal.sh
<VirtualHost *:$PORT>
    ProxyPass        /portal/ http://127.0.0.1:8090/portal/
    ProxyPassReverse /portal/ http://127.0.0.1:8090/portal/
    ProxyPass        /topup/  http://127.0.0.1:8090/
    ProxyPassReverse /topup/  http://127.0.0.1:8090/
    ProxyPass        /user/   http://127.0.0.1/user/
    ProxyPassReverse /user/   http://127.0.0.1/user/
    RedirectMatch ^/\$ /portal/
    RedirectMatch ^/portal\$ /portal/
</VirtualHost>
CONF
a2ensite master-portal >/dev/null
apache2ctl configtest
systemctl reload apache2
sleep 1
echo
echo "فحص محلي:"
printf '  اللوحة: '; curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:$PORT/portal/
printf '  الساس:  '; curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:$PORT/user/api/index.php/api/auth/me
printf '  الشحن:  '; curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:$PORT/topup/api/payment-info
echo
echo "اللوحة من بره: http://$(hostname -I | awk '{print $1}'):$PORT  (لازم تحويل البورت $PORT على الراوتر)"
