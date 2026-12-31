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
        headers = {"Authorization": self._auth_header()}
        if data is not None:
            body = urllib.parse.urlencode(data).encode("utf-8")
            headers["Content-Type"] = "application/x-www-form-urlencoded"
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
        ch_mhz = _num(v.get("wl_channel"))
        return {
            "kind": "ddwrt",
            "role": "ap",
            "peers": len(clients),
            "lan": {},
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

    # ------------------------------------------------------------ تغيير القناة (تطبيق حي)
    @staticmethod
    def _form_fields(html: str, form_name: str = "wireless") -> List[Tuple[str, str]]:
        """بيطلّع كل حقول الفورم (name,value) — inputs (غير الأزرار) + selected option + textarea.
        بيعيد تشغيل نفس اللي المتصفح بيبعته (DD-WRT بيبعت الفورم كامل)."""
        # نقص الـ HTML على الفورم المطلوب
        fm = re.search(r"<form[^>]*name=['\"]%s['\"][\s\S]*?</form>" % re.escape(form_name), html, re.I)
        scope = fm.group(0) if fm else html
        fields = []  # type: List[Tuple[str, str]]
        # inputs
        for m in re.finditer(r"<input\b([^>]*)>", scope, re.I):
            attrs = m.group(1)
            n = re.search(r"\bname=['\"]([^'\"]+)['\"]", attrs, re.I)
            if not n:
                continue
            t = re.search(r"\btype=['\"]([^'\"]+)['\"]", attrs, re.I)
            typ = (t.group(1).lower() if t else "text")
            if typ in ("button", "submit", "reset", "file", "image"):
                continue
            val = re.search(r"\bvalue=['\"]([^'\"]*)['\"]", attrs, re.I)
            if typ in ("checkbox", "radio"):
                if re.search(r"\bchecked\b", attrs, re.I):
                    fields.append((n.group(1), val.group(1) if val else "on"))
                continue
            fields.append((n.group(1), val.group(1) if val else ""))
        # textareas
        for m in re.finditer(r"<textarea\b([^>]*)>([\s\S]*?)</textarea>", scope, re.I):
            n = re.search(r"\bname=['\"]([^'\"]+)['\"]", m.group(1), re.I)
            if n:
                fields.append((n.group(1), m.group(2)))
        # selects → القيمة المختارة (أو أول option لو مفيش selected)
        for m in re.finditer(r"<select\b([^>]*)>([\s\S]*?)</select>", scope, re.I):
            n = re.search(r"\bname=['\"]([^'\"]+)['\"]", m.group(1), re.I)
            if not n:
                continue
            opts = re.findall(r"<option\b([^>]*)>", m.group(2), re.I)
            chosen = None
            first = None
            for o in opts:
                ov = re.search(r"\bvalue=['\"]([^'\"]*)['\"]", o, re.I)
                oval = ov.group(1) if ov else ""
                if first is None:
                    first = oval
                if re.search(r"\bselected\b", o, re.I):
                    chosen = oval
                    break
            fields.append((n.group(1), chosen if chosen is not None else (first or "")))
        return fields

    def channel_options(self) -> List[Dict]:
        """خيارات القناة المتاحة من فورم الراديو: [{mhz, ch, label}]."""
        html = self._req("/Wireless_Basic.asp")
        field = "%s_channel" % self.radio
        m = re.search(r"<select\b[^>]*name=['\"]%s['\"][\s\S]*?</select>" % re.escape(field), html, re.I)
        out = []
        if not m:
            return out
        for om in re.finditer(r"<option\b([^>]*)>([\s\S]*?)</option>", m.group(0), re.I):
            ov = re.search(r"\bvalue=['\"]([^'\"]*)['\"]", om.group(1), re.I)
            mhz = _num(ov.group(1)) if ov else None
            label = re.sub(r"\s+", " ", om.group(2)).strip()
            out.append({"mhz": mhz, "ch": _MHZ_TO_CH.get(mhz), "label": label})
        return out

    def set_channel(self, mhz, channelbw=None) -> None:
        """تغيير قناة الراديو فورًا (ApplyTake). mhz=0 يعني Auto."""
        html = self._req("/Wireless_Basic.asp")
        fields = self._form_fields(html, "wireless")
        chan_field = "%s_channel" % self.radio
        bw_field = "%s_channelbw" % self.radio
        data = []  # type: List[Tuple[str, str]]
        seen_chan = seen_bw = False
        for (k, val) in fields:
            if k == chan_field:
                val = str(mhz)
                seen_chan = True
            elif k == bw_field and channelbw is not None:
                val = str(channelbw)
                seen_bw = True
            data.append((k, val))
        if not seen_chan:
            data.append((chan_field, str(mhz)))
        if channelbw is not None and not seen_bw:
            data.append((bw_field, str(channelbw)))
        # حقول التحكم لتطبيق حي
        ctrl = {"submit_button": "Wireless_Basic", "action": "ApplyTake",
                "submit_type": "save", "change_action": "gozila_cgi"}
        data = [(k, v) for (k, v) in data if k not in ctrl]
        for k, v in ctrl.items():
            data.append((k, v))
        self._req("/apply.cgi", data=urllib.parse.parse_qsl(urllib.parse.urlencode(data)), timeout=20)

    # ------------------------------------------------------------ Restart
    def reboot(self) -> None:
        self._req("/apply.cgi", data={"submit_button": "Management", "action": "Reboot"}, timeout=15)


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


if __name__ == "__main__":
    _ascii_test()
