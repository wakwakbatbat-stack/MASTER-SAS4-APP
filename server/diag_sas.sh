#!/bin/bash
# تشخيص: بيجمع أسماء الحقول اللي لوحة SAS4 نفسها بتبعتها لكل عملية،
# والرد الخام من SAS لمشترك واحد. الناتج في /tmp/sas_diag.txt
# الاستخدام: bash /opt/master-src/server/diag_sas.sh [user_id]
OUT=/tmp/sas_diag.txt
exec > >(tee "$OUT") 2>&1

echo "===== SAS4 web files ====="
FILES=$(grep -rlE "user/addTraffic|addTraffic" /opt /var/www /srv /usr/share/nginx /home 2>/dev/null \
        --include=*.js --include=*.php --include=*.html | grep -v master-src | grep -v master-topup | head -20)
echo "$FILES"

for key in "addTraffic" "user/activate" "user/extend" "user/withdraw" "user/deposit" "changeProfile" "payDebt" \
           "user/overview" "extensionData" "allowedExtensions" "activationData"; do
  echo
  echo "===== $key ====="
  for f in $FILES; do
    grep -oE ".{0,900}${key}.{0,900}" "$f" 2>/dev/null | head -3 | cut -c1-2000
  done
done

echo
echo "===== raw SAS responses ====="
cd /opt/master-topup || exit 1
KEY=$(grep '^MANAGER_KEY=' .env | cut -d= -f2- | tr -d "'\"")
UID_=$1
if [ -z "$UID_" ]; then
  UID_=$(curl -s -H "X-Manager-Key: $KEY" http://127.0.0.1:8090/api/manager/users | python3 -c \
    "import sys,json; d=json.load(sys.stdin)['data']; print(d[0]['id'] if d else '')")
fi
echo "user id: $UID_"
curl -s -H "X-Manager-Key: $KEY" "http://127.0.0.1:8090/api/manager/users/$UID_/raw" | python3 -m json.tool --no-ensure-ascii 2>/dev/null \
  || curl -s -H "X-Manager-Key: $KEY" "http://127.0.0.1:8090/api/manager/users/$UID_/raw"
echo
echo "===== last server errors ====="
journalctl -u master-topup -n 60 --no-pager | grep -iE "error|SAS|500|422" | tail -30
echo
echo "تم — الملف: $OUT"
