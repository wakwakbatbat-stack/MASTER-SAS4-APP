#!/bin/bash
# فحص أمني للقراءة بس — مش بيغيّر ولا بيمسح أي حاجة على السيرفر.
# التشغيل:  sudo bash security-audit.sh
# النتيجة:  /root/audit-<التاريخ>.txt  (ابعتها)
# مش بيطبع باسوردات ولا محتوى ملفات .env

OUT="/root/audit-$(date +%Y%m%d-%H%M).txt"
exec > >(tee "$OUT") 2>&1
H(){ echo; echo "==================== $* ===================="; }
DAYS=30

H "الجهاز"
hostname; uname -a; cat /etc/os-release 2>/dev/null | head -3; uptime; date

H "يوزرات صلاحيتها root (UID 0) — المفروض root بس"
awk -F: '$3==0{print $1}' /etc/passwd

H "يوزرات تقدر تسجل دخول (ليها shell)"
grep -vE '(nologin|false|sync|halt|shutdown)$' /etc/passwd | cut -d: -f1,3,6,7

H "يوزرات اتعملت/اتعدلت مؤخرًا (passwd/shadow/group)"
ls -la --time-style=long-iso /etc/passwd /etc/shadow /etc/group /etc/sudoers 2>/dev/null

H "sudoers (مين ياخد root من غير باسورد)"
grep -rhvE '^\s*(#|$)' /etc/sudoers /etc/sudoers.d/ 2>/dev/null
ls -la --time-style=long-iso /etc/sudoers.d/ 2>/dev/null

H "مفاتيح SSH المسموح بيها (authorized_keys) لكل اليوزرات"
for d in /root /home/*; do
  for f in "$d/.ssh/authorized_keys" "$d/.ssh/authorized_keys2"; do
    [ -f "$f" ] && { echo "--- $f ($(stat -c %y "$f"))"; awk '{print $1, substr($2,1,20)"...", $3}' "$f"; }
  done
done

H "إعدادات SSH المهمة"
sshd -T 2>/dev/null | grep -iE '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|authorizedkeysfile|permitemptypasswords|allowusers)'

H "آخر تسجيلات دخول ناجحة"
last -n 30 -a 2>/dev/null | head -35

H "محاولات دخول فاشلة (عدد حسب IP)"
(lastb -a 2>/dev/null | awk '{print $NF}' | sort | uniq -c | sort -rn | head -15) || true
grep -hE 'Failed password|Invalid user' /var/log/auth.log* 2>/dev/null | grep -oE 'from [0-9.]+' | sort | uniq -c | sort -rn | head -15
H "دخول SSH ناجح من الـ auth.log"
grep -hE 'Accepted (password|publickey)' /var/log/auth.log* 2>/dev/null | tail -30

H "البورتات المفتوحة والبرنامج اللي فاتحها"
ss -tulpn 2>/dev/null

H "اتصالات طالعة شغالة دلوقتي (لعناوين برا الشبكة)"
ss -tnp state established 2>/dev/null | grep -vE '127\.0\.0\.1|\[::1\]|192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.' | head -60

H "عمليات شغالة من مكان غريب (/tmp /dev/shm /var/tmp أو ملف اتمسح)"
for p in /proc/[0-9]*; do
  exe=$(readlink "$p/exe" 2>/dev/null) || continue
  case "$exe" in /tmp/*|/dev/shm/*|/var/tmp/*|*"(deleted)"*|/run/user/*) echo "PID ${p#/proc/} -> $exe  :: $(tr '\0' ' ' < $p/cmdline | cut -c1-200)";; esac
done

H "أكتر العمليات استهلاك للمعالج (ماينر؟)"
ps -eo pid,user,%cpu,%mem,etime,cmd --sort=-%cpu | head -15

H "مهام مجدولة (cron) لكل اليوزرات"
for u in $(cut -d: -f1 /etc/passwd); do c=$(crontab -l -u "$u" 2>/dev/null | grep -vE '^\s*(#|$)'); [ -n "$c" ] && { echo "--- $u"; echo "$c"; }; done
H "cron النظام"
ls -la --time-style=long-iso /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/cron.weekly /etc/cron.monthly 2>/dev/null
grep -rhvE '^\s*(#|$)' /etc/crontab /etc/cron.d/ 2>/dev/null
H "systemd timers"
systemctl list-timers --all --no-pager 2>/dev/null | head -40

H "خدمات systemd مش من النظام (في /etc/systemd) + آخر تعديل"
find /etc/systemd/system /lib/systemd/system -name '*.service' -newermt "-${DAYS} days" -printf '%TY-%Tm-%Td %TH:%TM  %p\n' 2>/dev/null | sort
echo "--- الخدمات اللي شغالة:"
systemctl list-units --type=service --state=running --no-pager --no-legend 2>/dev/null | awk '{print $1}'
H "ExecStart للخدمات اللي في /etc/systemd/system"
grep -rh '^ExecStart' /etc/systemd/system/*.service /etc/systemd/system/*/*.service 2>/dev/null | sort -u

H "أماكن تشغيل تلقائي تانية"
for f in /etc/rc.local /etc/ld.so.preload /etc/profile /etc/bash.bashrc /root/.bashrc /root/.profile; do
  [ -f "$f" ] && echo "--- $f ($(stat -c %y "$f"))"
done
echo "--- ld.so.preload (المفروض فاضي أو مش موجود):"; cat /etc/ld.so.preload 2>/dev/null
echo "--- rc.local:"; grep -vE '^\s*(#|$)' /etc/rc.local 2>/dev/null
echo "--- سطور غريبة في bashrc/profile:"; grep -hnE 'curl|wget|base64|nc |/dev/tcp|python -c|bash -i' /root/.bashrc /root/.profile /etc/profile /etc/bash.bashrc /home/*/.bashrc 2>/dev/null

H "ملفات SUID (بتشتغل بصلاحية root) اتعدلت آخر ${DAYS} يوم"
find / -xdev -perm -4000 -type f -newermt "-${DAYS} days" -printf '%TY-%Tm-%Td  %p\n' 2>/dev/null

H "ملفات نظام اتعدلت آخر ${DAYS} يوم (/usr/bin /usr/sbin /bin /sbin)"
find /usr/bin /usr/sbin /bin /sbin -type f -newermt "-${DAYS} days" -printf '%TY-%Tm-%Td %TH:%TM  %p\n' 2>/dev/null | sort | tail -60

H "تحقق من ملفات الباكدجات (ملف نظام اتغير عن الأصلي)"
if command -v debsums >/dev/null; then debsums -c 2>/dev/null | head -50; else dpkg --verify 2>/dev/null | grep -E '^..5' | head -50; fi

H "ملفات تنفيذية في /tmp /dev/shm /var/tmp"
find /tmp /dev/shm /var/tmp -type f \( -perm -u+x -o -name '*.sh' -o -name '*.py' -o -name '*.elf' \) -printf '%TY-%Tm-%Td %TH:%TM %s %p\n' 2>/dev/null | head -40
find /tmp /dev/shm /var/tmp -name '.*' -printf '%p\n' 2>/dev/null | head -20

H "ويب شيل محتمل (PHP فيه أوامر خطيرة) في مواقع الويب و SAS"
for d in /var/www /opt/sas4 /opt/master-topup /usr/share/nginx /srv; do
  [ -d "$d" ] || continue
  grep -rlIE --include='*.php' --include='*.phtml' --include='*.php5' \
    'eval\s*\(\s*(base64_decode|gzinflate|str_rot13|\$_(POST|GET|REQUEST|COOKIE))|assert\s*\(\s*\$_|(system|shell_exec|passthru|exec|popen|proc_open)\s*\(\s*\$_(POST|GET|REQUEST|COOKIE)|preg_replace\s*\(.*/e' "$d" 2>/dev/null | head -40
done
H "ملفات PHP اتعدلت آخر ${DAYS} يوم في الويب و SAS"
for d in /var/www /opt/sas4; do [ -d "$d" ] && find "$d" -name '*.php' -newermt "-${DAYS} days" -printf '%TY-%Tm-%Td %TH:%TM  %p\n' 2>/dev/null | sort | tail -60; done

H "حاجات SAS غير رسمية (محاكي الترخيص واللوحة الإضافية)"
ls -la --time-style=long-iso /opt/sas4/bin/ 2>/dev/null
find / -xdev \( -iname '*emulator*' -o -iname '*bypass*' -o -iname '*unlimited*' -o -iname '*immune*' -o -iname '*lockdown*' -o -iname '*smart_updater*' \) -not -path '/proc/*' -not -path '/usr/share/*' -not -path '/usr/lib/*' 2>/dev/null | head -30
ls -la --time-style=long-iso /var/www/html/app/panel 2>/dev/null | head -30

H "يوزرات MySQL (مين يقدر يدخل من برا)"
mysql -N -e "SELECT user, host FROM mysql.user" 2>/dev/null || echo "(محتاج root بتاع MySQL — مش مشكلة)"

H "الفايروول"
iptables -S 2>/dev/null | head -60
ufw status verbose 2>/dev/null | head -30

H "Docker (لو موجود)"
docker ps -a 2>/dev/null | head -20

echo
echo "خلص. النتيجة في: $OUT"
