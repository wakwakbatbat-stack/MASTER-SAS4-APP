#!/bin/bash
# فايروول سيرفر SAS + Master (192.168.70.77)
# مفتوح للنت:      8090 (برنامج Master)  8443 (بوابة Master)
# من الشبكة الداخلية بس: SSH 22، لوحة SAS 80/443، الراديوس 1812/1813، sas-go (2055/8080/8081/8880)، سجل الراديوس 5001
# الباقي كله مقفول من برا
LAN="192.168.0.0/16 10.0.0.0/8 172.16.0.0/12"

iptables -F INPUT
iptables -P INPUT ACCEPT
iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A INPUT -p icmp -j ACCEPT

# للنت
iptables -A INPUT -p tcp -m multiport --dports 8090,8443 -j ACCEPT
# لو عايز تفتح لوحة SAS نفسها من برا شيل الـ # من السطر الجاي (مش مستحسن)
# iptables -A INPUT -p tcp -m multiport --dports 80,443 -j ACCEPT

# من الشبكة الداخلية بس
for net in $LAN; do
  iptables -A INPUT -s "$net" -p tcp -m multiport --dports 22,80,443,5001,8080,8081,8880 -j ACCEPT
  iptables -A INPUT -s "$net" -p udp -m multiport --dports 1812,1813,2055 -j ACCEPT
done

iptables -A INPUT -j DROP

# IPv6: مفيش خدمة محتاجاه من برا
ip6tables -F INPUT
ip6tables -P INPUT ACCEPT
ip6tables -A INPUT -i lo -j ACCEPT
ip6tables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ip6tables -A INPUT -p ipv6-icmp -j ACCEPT
ip6tables -A INPUT -j DROP
