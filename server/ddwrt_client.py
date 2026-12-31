# -*- coding: utf-8 -*-
"""
عميل DD-WRT لمجموعة الإشارة في برنامج المدير — أجهزة الاستقبال/الإرسال اللي بتشتغل DD-WRT
(زي TP-Link Archer C7 v2). كل الطلبات هنا متلقطة من جهاز حقيقي (CLAUDE.md §13) — مش تخمين.

- الدخول: HTTP Basic Auth على http (مش https زي UBNT).
- الحالة الحية:  GET /Status_Wireless.live.asp  → صيغة DD-WRT: بلوكات {var::value}.
    active_wireless = قائمة CSV بين علامات '  — 15 حقل لكل عميل بالترتيب:
    [mac, name, iface, uptime, txrate, rxrate, info, signal, noise, snr, quality_x10, ch1, ch2, ch3, ch4]
- تغيير القناة (تطبيق حي): GET Wireless_Basic.asp → ناخد كل حقول فورم wireless → نغيّر
    wlan<radio>_channel (بالتردد MHz: 0=Auto, 5180=ق36 … 5805=ق161) → POST apply.cgi
    بـ submit_button=Wireless_Basic & action=ApplyTake & submit_type=save & change_action=gozila_cgi.
- Restart: POST apply.cgi بـ submit_button=Management & action=Reboot.

يتبارس تحت Python 3.8 (typing.List/Optional، من غير walrus/match).
"""
import base64
import re
import socket
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Dict, List, Optional, Tuple


class DDWrtError(Exception):
    pass


# خريطة التردد MHz → رقم القناة (للعرض فقط؛ القيمة اللي بتتبعت للجهاز هي الـ MHz)
_MHZ_TO_CH = {
    0: 0, 2412: 1, 2417: 2, 2422: 3, 2427: 4, 2432: 5, 2437: 6, 2442: 7, 2447: 8,
    2452: 9, 2457: 10, 2462: 11, 2467: 12, 2472: 13, 2484: 14,
    5180: 36, 5200: 40, 5220: 44, 5240: 48, 5260: 52, 5280: 56, 5300: 60, 5320: 64,
    5500: 100, 5520: 104, 5540: 108, 5560: 112, 5580: 116, 5600: 120, 5620: 124,
    5640: 128, 5660: 132, 5680: 136, 5700: 140, 5720: 144, 5745: 149, 5765: 153,
    5785: 157, 5805: 161, 5825: 165,
}

# حقول العميل في active_wireless بالترتيب (CLAUDE.md §13)
_STA_FIELDS = ("mac", "name", "iface", "uptime", "txrate", "rxrate", "info",
               "signal", "noise", "snr", "quality10", "ch1", "ch2", "ch3", "ch4")

# nctrlsb (القناة الثانوية) لكل قناة في وضع VHT80 — ملتقط حي من دالة setChannelProperties
# بتاعة الجهاز نفسه يوم 2026-12-31 (مش تخمين). النمط بيتكرر كل 4 قنوات: ulu, ull, luu, lul.
_NCTRLSB_VHT80 = {
    5180: "ulu", 5200: "ull", 5220: "luu", 5240: "lul",
    5260: "ulu", 5280: "ull", 5300: "luu", 5320: "lul",
    5500: "ulu", 5520: "ull", 5540: "luu", 5560: "lul",
    5580: "ulu", 5600: "ull", 5620: "luu", 5640: "lul",
    5660: "ulu", 5680: "ull", 5700: "luu", 5720: "lul",
    5745: "ulu", 5765: "ull", 5785: "luu", 5805: "lul",
}


# كاش سرعة كارت الشبكة (منفذ الإيثرنت) لكل جهاز — السرعة نادرًا بتتغيّر فنكاشها
# عشان الـ poll مايفضلش ينفّذ أمر شل على الجهاز كل دورة. host -> (ts, dict)
_LAN_CACHE = {}          # type: Dict[str, Tuple[float, Dict]]
_LAN_TTL = 120.0

# أمر قراءة فقط بيجيب حالة/سرعة منافذ السويتش. أسماء أجهزة السويتش الشائعة على DD-WRT
# (switch0 على الأرشر C7؛ eth0/eth1 احتياطي لأجهزة تانية). grep link: عشان الرد يرجع صغير.
_SW_CMD = ("{ swconfig dev switch0 show; swconfig dev eth0 show; "
           "swconfig dev eth1 show; } 2>/dev/null | grep -i 'link:'")


def _lan_label(speed):
    if not speed:
        return None
    if speed >= 1000:
        return "جيجابت — 1000"
    if speed >= 100:
        return "%d ميجا" % speed
    return "%d ميجا" % speed


def valid_host(h: str) -> bool:
    h = (h or "").strip()
    if not h or len(h) > 100:
        return False
    return re.match(r"^[A-Za-z0-9._\-]+$", h) is not None


def _num(v):
    try:
        return int(v)
    except (TypeError, ValueError):
        try:
            return float(v)
        except (TypeError, ValueError):
            return None


class DDWrt:
    def __init__(self, host, username, password, timeout=10, radio="wlan1"):
        self.host = (host or "").strip()
        self.user = username or ""
        self.pw = password or ""
        self.timeout = timeout
        self.radio = radio  # راديو الـ 5 جيجا = wlan1 على الأرشر C7؛ 2.4 = wlan0

    # ------------------------------------------------------------ HTTP
    def _auth_header(self) -> str:
        raw = ("%s:%s" % (self.user, self.pw)).encode("utf-8")
        return "Basic " + base64.b64encode(raw).decode("ascii")

    def _req(self, path, data=None, timeout=None):
        """GET لو data=None، غير كده POST (data = dict → urlencoded)."""
        url = "http://%s%s" % (self.host, path if path.startswith("/") else "/" + path)
        body = None
        # DD-WRT بيرفض POST لـ apply.cgi من غير Referer/Origin (حماية CSRF — بيرجّع 400).
        # الروت كـ Referer مقبول (متأكّد حي 2026-12-31). نبعت User-Agent متصفح كمان.
        headers = {"Authorization": self._auth_header(),
                   "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                                 "(KHTML, like Gecko) Chrome/120.0 Safari/537.36"}
        if data is not None:
            body = urllib.parse.urlencode(data).encode("utf-8")
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            headers["Referer"] = "http://%s/" % self.host
            headers["Origin"] = "http://%s" % self.host
        req = urllib.request.Request(url, data=body, headers=headers,
                                     method="POST" if data is not None else "GET")
        try:
            with urllib.request.urlopen(req, timeout=timeout or self.timeout) as r:
                return r.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            if e.code == 401:
                raise DDWrtError("اليوزر أو الباسورد غلط (401)")
            raise DDWrtError("الجهاز رد بخطأ %s" % e.code)
        except (urllib.error.URLError, socket.timeout) as e:
            raise DDWrtError("مقدرتش أوصل للجهاز (%s)" % e.__class__.__name__)

    # ------------------------------------------------------------ parse live.asp
    @staticmethod
    def _blocks(text: str) -> Dict[str, str]:
        """بلوكات {var::value} → dict. القيم اللي فيها } جوه quotes نادرة على DD-WRT."""
        out = {}
        for m in re.finditer(r"\{(\w+)::([\s\S]*?)\}", text):
            out[m.group(1)] = m.group(2).strip()
        return out

    @staticmethod
    def _tokens(csv: str) -> List[str]:
        """'a','b','' → ['a','b','']"""
        return [m.group(1) for m in re.finditer(r"'((?:[^'\\]|\\.)*)'", csv)]

    def status(self) -> Dict:
        """بيرجّع الحالة الحية كاملة (AP + عملاء). بيرمي DDWrtError لو مش قادر يوصل/يدخل."""
        txt = self._req("/Status_Wireless.live.asp")
        b = self._blocks(txt)
        toks = self._tokens(b.get("active_wireless", ""))
        clients = []
        for i in range(0, len(toks) - len(_STA_FIELDS) + 1, len(_STA_FIELDS)):
            row = toks[i:i + len(_STA_FIELDS)]
            if not row[0] or ":" not in row[0]:   # أول حقل لازم MAC
                continue
            c = dict(zip(_STA_FIELDS, row))
            clients.append({
                "mac": c["mac"], "name": c["name"] or None, "iface": c["iface"],
                "uptime": c["uptime"], "txrate": c["txrate"], "rxrate": c["rxrate"],
                "info": c["info"], "signal": _num(c["signal"]), "noise": _num(c["noise"]),
                "snr": _num(c["snr"]),
                "quality": (_num(c["quality10"]) // 10 if _num(c["quality10"]) is not None else None),
            })
        return {
            "raw_vars": {k: v.strip("'") for k, v in b.items() if k not in ("active_wireless", "active_wds")},
            "clients": clients,
        }

    @staticmethod
    def _mbps(rate: str):
        """'234M' → 234 ، '1.2G' → 1200 (للعرض فقط)."""
        if not rate:
            return None
        m = re.match(r"\s*([0-9.]+)\s*([MGK]?)", rate)
        if not m:
            return None
        n = _num(m.group(1))
        if n is None:
            return None
        return n * {"G": 1000, "M": 1, "K": 0.001, "": 1}.get(m.group(2), 1)

    def summarize(self) -> Dict:
        """شكل متوافق مع summarize() بتاع UBNT عشان يعدّي في نفس مواسير الإشارة.
        role='ap' والعملاء في stations (كل واحد زي _peer_summary). local = أضعف عميل."""
        st = self.status()
        v = st["raw_vars"]
        clients = st["clients"]
        stations = []
        for c in clients:
            stations.append({
                "hostname": c["name"] or c["mac"], "model": c["info"], "ip": c["mac"],
                "signal": c["signal"], "snr": c["snr"], "rsignal": None, "rsnr": None,
                "ch": [c["ch1"], c["ch2"]] if False else None, "rch": None,
                "dl_score": None, "ul_score": None,
                "dl_mbps": self._mbps(c["txrate"]), "ul_mbps": self._mbps(c["rxrate"]),
                # إضافات DD-WRT للعرض
                "mac": c["mac"], "noise": c["noise"], "quality": c["quality"],
                "uptime": c["uptime"], "txrate": c["txrate"], "rxrate": c["rxrate"], "info": c["info"],
            })
        # أضعف عميل = مقياس صحة الـ AP (للتقييم والتاريخ)
        worst = None
        for c in clients:
            if c["signal"] is None:
                continue
            if worst is None or c["signal"] < worst["signal"]:
                worst = c
        # wl_channel جاي كنص زي "64 + 58 (5320 MHz VHT80)" — نطلّع التردد من جوه القوسين
        ch_str = v.get("wl_channel") or ""
        _mm = re.search(r"\((\d+)\s*MHz", ch_str)
        ch_mhz = int(_mm.group(1)) if _mm else _num(ch_str)
        lan = self.lan_speed()   # best-effort (مكاش 120ث) — {} لو ماقدرش، فالكارت مايتعرضش
        return {
            "kind": "ddwrt",
            "role": "ap",
            "peers": len(clients),
            "lan": lan,
            "device": {
                "hostname": v.get("router_name") or None, "model": "DD-WRT",
                "fw": v.get("wl_firmware") or None, "mode": "ap",
                "freq": ch_mhz, "chanbw": None, "uptime": None, "cpu": None,
                "ssid": v.get("wl_ssid"), "ap_mac": v.get("wl_mac"),
            },
            "channel_mhz": ch_mhz,
            "channel_ch": _MHZ_TO_CH.get(ch_mhz),
            "ssid": v.get("wl_ssid"),
            "stations": stations,
            "local": {
                "signal": worst["signal"] if worst else None,
                "noise": worst["noise"] if worst else None,
                "snr": worst["snr"] if worst else None, "ch": None,
            },
            "remote": None,
            "link": {"dl_score": None, "ul_score": None, "dl_mbps": None, "ul_mbps": None,
                     "dl_expect_mbps": None, "ul_expect_mbps": None, "tx_mbps": None, "rx_mbps": None},
        }

    # ------------------------------------------------------------ سرعة كارت الشبكة (منافذ الإيثرنت)
    def _run_cmd(self, cmd, timeout=20) -> str:
        """ينفّذ أمر قراءة عبر Command Shell بتاع DD-WRT (Administration → Commands).
        POST apply.cgi بـ submit_button=Ping … ping_ip=<الأمر> — والناتج بيرجع في جسم الرد
        (الصفحة بتحطه في var table=new Array(...)). ملتقط حي من الجهاز 2026-12-31 — مش تخمين.
        بنستخدمه لأمر قراءة ثابت بس (swconfig show) — مش منفذ أوامر عام."""
        data = {"submit_button": "Ping", "action": "ApplyTake", "submit_type": "start",
                "change_action": "gozila_cgi", "ping_ip": cmd}
        return self._req("/apply.cgi", data=data, timeout=timeout)

    def lan_speed(self, use_cache=True) -> Dict:
        """سرعة منفذ الإيثرنت المتصل (الكابل) — مفيش endpoint ويب بيعرضها على DD-WRT،
        فبنجيبها من swconfig عبر الـ Command Shell. الصيغة الحقيقية (ملتقطة حي):
            link: port:0 link:up speed:1000baseT full-duplex txflow rxflow        ← منفذ CPU داخلي
            link: port:2 link:up speed:1000baseT full-duplex txflow rxflow auto    ← المنفذ الفيزيائي
            link: port:1 link:down
        المنافذ الفيزيائية بتعمل autoneg (كلمة auto في آخر السطر)؛ منافذ الـ CPU الداخلية من غيرها.
        بيرجّع {} لو ماقدرش — وقتها الكارت مش بيتعرض. منكاش النتيجة 120 ثانية."""
        now_ = time.time()
        if use_cache:
            c = _LAN_CACHE.get(self.host)
            if c and now_ - c[0] < _LAN_TTL:
                return c[1]
        res = {}  # type: Dict
        try:
            body = self._run_cmd(_SW_CMD)
            ports = []
            for m in re.finditer(r"link:\s*port:(\d+)\s+link:(up|down)([^\"\\\n]*)", body, re.I):
                rest = m.group(3) or ""
                sp = re.search(r"speed:(\d+)baseT", rest, re.I)
                dup = re.search(r"(full|half)-duplex", rest, re.I)
                ports.append({
                    "port": int(m.group(1)),
                    "up": m.group(2).lower() == "up",
                    "speed": int(sp.group(1)) if sp else None,
                    "duplex": (dup.group(1).lower() if dup else None),
                    "auto": re.search(r"\bauto\b", rest, re.I) is not None,
                })
            phys = [p for p in ports if p["up"] and p["auto"]]
            pool = phys if phys else [p for p in ports if p["up"]]
            if pool:
                speeds = [p["speed"] for p in pool if p["speed"]]
                speed = min(speeds) if speeds else None
                res = {
                    "speed_mbps": speed,
                    "gigabit": speed is not None and speed >= 1000,
                    "duplex": pool[0]["duplex"],
                    "label": _lan_label(speed),
                    "physical": bool(phys),   # False = ماقدرناش نميّز منافذ CPU (مفيش auto)
                    "ports": [{"port": p["port"], "speed": p["speed"], "duplex": p["duplex"]}
                              for p in pool],
                }
        except DDWrtError:
            res = {}
        except Exception:  # noqa — الكارت ميزة ثانوية؛ أي عطل مايكسرش الحالة
            res = {}
        _LAN_CACHE[self.host] = (now_, res)
        return res

    # ------------------------------------------------------------ تغيير القناة (تطبيق حي)
    @staticmethod
    def _pick_radio(html: str, prefer: Optional[str] = None) -> str:
        """الراديو اللي عليه قناة تتغيّر = اللي عنده أكبر عدد اختيارات قنوات في الفورم.
        لو عرفنا راديو العميل المتصل (prefer) وعنده قنوات، نفضّله."""
        counts = {}
        for rad in ("wlan0", "wlan1", "wlan2"):
            m = re.search(r"name=['\"]%s_channel['\"][\s\S]*?</select>" % rad, html, re.I)
            counts[rad] = len(re.findall(r"<option", m.group(0))) if m else 0
        if prefer and counts.get(prefer, 0) > 0:
            return prefer
        best = max(counts, key=lambda k: counts[k])
        return best if counts[best] > 0 else (prefer or "wlan1")

    def _link_radio(self):
        """راديو الوصلة من iface العميل المتصل (لو موجود)."""
        try:
            ifaces = [c["iface"] for c in self.status()["clients"] if c.get("iface")]
            if ifaces:
                return max(set(ifaces), key=ifaces.count)
        except DDWrtError:
            pass
        return None

    def channel_options(self) -> List[Dict]:
        """قائمة قنوات VHT80 لجهاز الإرسال. بتتبني من الجدول الملتقط حي من الجهاز نفسه
        (_NCTRLSB_VHT80) — مش من صفحة الجهاز، لأن أسماء وقيم الخيارات في الصفحة بتتبني بالـ JS
        (مرة بتطلع فاضية ومرة من غير value) فالقراءة منها غير موثوقة."""
        out = [{"mhz": 0, "ch": None, "label": "تلقائي (Auto)"}]
        for mhz in sorted(_NCTRLSB_VHT80):
            ch = _MHZ_TO_CH.get(mhz)
            label = "قناة %d — %d MHz" % (ch, mhz) if ch is not None else "%d MHz" % mhz
            out.append({"mhz": mhz, "ch": ch, "label": label})
        return out

    @staticmethod
    def _bw_from_channel_str(s: str):
        """عرض الموجة من نص wl_channel الحي: '64 + 58 (5320 MHz VHT80)' → 80."""
        s = s or ""
        m = re.search(r"VHT(\d+)|HT(\d+)", s)
        if m:
            return int(m.group(1) or m.group(2))
        return None

    def set_channel(self, mhz) -> None:
        """تغيير قناة الراديو فورًا (ApplyTake) — إرسال مختصر مؤكّد حي يوم 2026-12-31:
        القناة + nctrlsb (من الجدول الملتقط) + عرض الموجة + النمط + حقول التحكم.
        بيحافظ على باقي الإعدادات (SNR/العميل بيرجعوا). mhz=0 = Auto.
        مدعوم على VHT80 (وضع الأرشر C7 عند المالك). عرض تاني غير مدعوم (nctrlsb مختلف) → خطأ واضح."""
        mhz = int(mhz)
        # الراديو الفعّال من iface العميل المتصل (الصفحة غير موثوقة للقراءة) + عرض الموجة الحالي
        bw = None
        try:
            st = self.status()
            ifaces = [c["iface"] for c in st["clients"] if c.get("iface")]
            if ifaces:
                self.radio = max(set(ifaces), key=ifaces.count)
            bw = self._bw_from_channel_str(st["raw_vars"].get("wl_channel", ""))
        except DDWrtError:
            pass
        if mhz != 0 and bw not in (80, None):
            raise DDWrtError("تغيير القناة مدعوم على VHT80 بس دلوقتي — غيّرها من لوحة الجهاز")
        bw = bw or 80
        pre = self.radio  # wlan0 / wlan1
        data = {
            "submit_button": "Wireless_Basic", "action": "ApplyTake",
            "submit_type": "save", "change_action": "gozila_cgi",
            "%s_net_mode" % pre: "mixed",
            "%s_channelbw" % pre: str(bw),
            "%s_channel" % pre: str(mhz),
        }
        if mhz != 0:
            nc = _NCTRLSB_VHT80.get(mhz)
            if nc:
                data["%s_nctrlsb" % pre] = nc
                data["wl%s_nctrlsb" % pre[-1]] = nc   # الحقل المخفي القديم wl1_nctrlsb كمان
        self._req("/apply.cgi", data=data, timeout=20)

    # ------------------------------------------------------------ Restart
    def reboot(self) -> None:
        """أمر إعادة التشغيل (مؤكّد حي: submit_button=Management + action=Reboot على apply.cgi).
        الجهاز بيقطع الاتصال وهو بيعمل restart، فأي خطأ اتصال بعد الإرسال = نجاح (مش فشل)."""
        try:
            # commit=1 ضروري عشان apply.cgi ينفّذ فعلاً (ملتقط حي 2026-12-31 — من غيره مابيعملش restart)
            self._req("/apply.cgi", data={"submit_button": "Management", "action": "Reboot",
                                          "submit_type": "", "change_action": "", "commit": "1"}, timeout=12)
        except DDWrtError as e:
            if "401" in str(e):   # 401 بس = فشل حقيقي (مفتاح/دخول غلط)
                raise
            # غير كده (قطع اتصال/timeout) = الجهاز بدأ يعمل restart — عادي


def _ascii_test():
    """اختبار تحليل محلي من غير شبكة."""
    sample = ("{wl_mac::AC:22:11:55:E1:4B}{wl_ssid::'KTTTT'}{wl_channel::5320}"
              "{active_wireless::'EC:08:6B:D6:A5:05','','wlan1','0:10:06','234M','260M',"
              "'VHT80SGI','-62','-95','33','760','-63','-70','0','0'}")
    d = DDWrt("x", "u", "p")
    b = d._blocks(sample)
    toks = d._tokens(b["active_wireless"])
    assert len(toks) == 15, toks
    assert toks[0] == "EC:08:6B:D6:A5:05" and toks[7] == "-62" and toks[9] == "33"
    print("parse OK:", b.get("wl_ssid"), "clients tokens:", len(toks))

    # تحليل ناتج swconfig الحقيقي (ملتقط حي من .250) — زى ما بيرجع جوه var table=new Array(...)
    lan_body = ('var table = new Array( "\\tlink: port:0 link:up speed:1000baseT full-duplex txflow rxflow ",'
                '"\\tlink: port:1 link:down","\\tlink: port:2 link:up speed:1000baseT full-duplex txflow rxflow auto",'
                '"\\tlink: port:3 link:down","\\tlink: port:6 link:up speed:1000baseT full-duplex txflow rxflow ");')
    ports = []
    for m in re.finditer(r"link:\s*port:(\d+)\s+link:(up|down)([^\"\\\n]*)", lan_body, re.I):
        rest = m.group(3) or ""
        sp = re.search(r"speed:(\d+)baseT", rest, re.I)
        ports.append({"port": int(m.group(1)), "up": m.group(2).lower() == "up",
                      "speed": int(sp.group(1)) if sp else None,
                      "auto": re.search(r"\bauto\b", rest, re.I) is not None})
    phys = [p for p in ports if p["up"] and p["auto"]]
    assert len(ports) == 5, ports
    assert [p["port"] for p in phys] == [2], phys          # بس المنفذ الفيزيائي (auto)
    assert phys[0]["speed"] == 1000, phys
    assert _lan_label(1000).startswith("جيجابت") and _lan_label(100) == "100 ميجا"
    print("lan parse OK: physical port", phys[0]["port"], "=", _lan_label(phys[0]["speed"]))


if __name__ == "__main__":
    _ascii_test()
