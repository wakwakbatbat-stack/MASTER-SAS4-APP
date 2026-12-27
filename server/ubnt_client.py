# -*- coding: utf-8 -*-
"""عميل أجهزة Ubiquiti airMAX AC (AirOS 8.x) — LiteBeam 5AC Gen2 / NanoStation Loco5AC.

الطريقة اللي اتجربت على الأجهزة الحقيقية (AirOS v8.7.25):
  1) POST https://<ip>/api/auth   جسم JSON {"username":..., "password":...}  → كوكيز جلسة
  2) GET  https://<ip>/status.cgi → JSON فيه كل حاجة (login.cgi و sta.cgi مش شغالين على الإصدار ده)

الحقول اللي بنقراها (كلها اتشافت في رد حقيقي):
  host.hostname / devmodel / fwversion / uptime / cpuload
  wireless.mode / frequency / chanbw / noisef / throughput.{tx,rx}
  wireless.sta[0].{signal, noisefloor, dl_linkscore, ul_linkscore, dl_capacity, ul_capacity,
                   dl_capacity_expect, ul_capacity_expect, lastip}
  wireless.sta[0].remote.{hostname, platform, signal, noisefloor, cpuload, uptime, mode, ipaddr[]}

ملاحظات:
  * وحدة السعة (capacity) والـ throughput = kbps — اتأكدت 2026-12-24: throughput.rx 7941 ↔ الصفحة 7.76–8.41 Mbps.
  * على الـ Station: sta[0] هو الـ AP (والإشارة هي اللي الـ Station بيستقبلها)، و remote هو الـ AP نفسه.
    على الـ AP (ap-ptp) المفروض sta[0] يكون الـ Station بنفس الحقول — ده لسه ماتجربش على جهاز AP.
  * مفيش أي حاجة بتتحدد من تخمين: لو حقل ناقص بيرجع None وماعندناش افتراض.
"""
import re

import requests

try:  # تحذير شهادة الجهاز الذاتية (self-signed) مش مفيد
    import urllib3
    urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)
except Exception:  # noqa
    pass


class UbntError(Exception):
    pass


_HOST_RE = re.compile(r"^[A-Za-z0-9]([A-Za-z0-9.\-]{0,253})?(:\d{1,5})?$")


def valid_host(h):
    return bool(h) and bool(_HOST_RE.match(h)) and "/" not in h


class Ubnt:
    def __init__(self, host, username, password, timeout=12, scheme="https"):
        if not valid_host(host):
            raise UbntError("عنوان الجهاز غير صحيح")
        self.host, self.username, self.password = host, username, password
        self.timeout, self.scheme = timeout, scheme
        self.s = requests.Session()
        self.s.verify = False
        self.logged_in = False

    def _url(self, path):
        return "%s://%s%s" % (self.scheme, self.host, path)

    def login(self):
        self.s.cookies.clear()
        try:
            r = self.s.post(self._url("/api/auth"), json={"username": self.username, "password": self.password},
                            timeout=self.timeout, allow_redirects=False)
        except requests.exceptions.Timeout:
            raise UbntError("الجهاز مابيردش (انتهت المهلة)")
        except requests.exceptions.ConnectionError:
            raise UbntError("مفيش اتصال بالجهاز")
        except requests.exceptions.RequestException as e:
            raise UbntError("خطأ اتصال: %s" % e.__class__.__name__)
        if r.status_code != 200 or not self.s.cookies:
            raise UbntError("الجهاز رفض الدخول (HTTP %s) — راجع اليوزر والباسورد" % r.status_code)
        # AirOS 8 بيرجّع X-CSRF-ID مع الدخول؛ القراية (GET) شغالة من غيره، بس writecfg رجّع 403 من غيره (2026-12-24)
        self.csrf = r.headers.get("X-CSRF-ID")
        self.logged_in = True

    def status(self):
        """بيرجّع JSON خام من status.cgi. لو الجلسة اتقفلت بيدخل تاني مرة واحدة."""
        for attempt in (1, 2):
            if not self.logged_in:
                self.login()
            try:
                r = self.s.get(self._url("/status.cgi"), timeout=self.timeout, allow_redirects=False)
            except requests.exceptions.Timeout:
                raise UbntError("الجهاز مابيردش (انتهت المهلة)")
            except requests.exceptions.RequestException as e:
                raise UbntError("خطأ اتصال: %s" % e.__class__.__name__)
            if r.status_code in (401, 403) and attempt == 1:
                self.logged_in = False
                continue
            if r.status_code != 200:
                raise UbntError("status.cgi رجّع HTTP %s" % r.status_code)
            try:
                return r.json()
            except ValueError:
                raise UbntError("رد الجهاز مش JSON")
        raise UbntError("فشل الدخول")


# ---------------------------------------------------------------- تلخيص الرد
def _num(v):
    if isinstance(v, bool) or v is None:
        return None
    if isinstance(v, (int, float)):
        return v
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def _mbps(v):
    v = _num(v)
    return None if v is None else round(v / 1000.0, 1)


def chains(p):
    """إشارة كل سلسلة (chain) زي صفحة الجهاز: «-49 (-53 / -52) Δ1 dBm».
    متطابقة مع الصفحة على 8 قراءات حقيقية: chain dBm = chainrssi[i] + (signal - rssi)، Δ = الفرق بين أول سلسلتين.
    السلسلة اللي قيمتها 0 مش موجودة (الجهاز 2x2)."""
    sig, rssi, cr = _num(p.get("signal")), _num(p.get("rssi")), p.get("chainrssi")
    if sig is None or rssi is None or not isinstance(cr, list):
        return None
    vals = [int(round(_num(v) + sig - rssi)) for v in cr if _num(v)]
    if not vals:
        return None
    return {"chains": vals, "delta": abs(vals[0] - vals[1]) if len(vals) > 1 else None}


def _cap(p, key):
    """السعة: على المستقبل في sta[0].dl_capacity، وعلى جهاز الإرسال جوه sta[0].airmax.
    اتأكدت 2026-12-24 على 91.91.91.249: airmax.dl_capacity 463320 = دايرة الطرف التاني 463.32،
    و airmax.ul_capacity 171990 = دايرة الجهاز نفسه 171.99 (dl = للمستقبل، ul = للإرسال)."""
    v = p.get(key)
    if v is None:
        v = (p.get("airmax") or {}).get(key)
    return _mbps(v)


def _snr(signal, noise):
    return None if signal is None or noise is None else int(round(signal - noise))


def role_of(mode):
    """ap-ptp / ap-ptmp / ap… = إرسال، sta-ptp / sta… = استقبال، غير كده = None"""
    m = str(mode or "").lower()
    if m.startswith("ap"):
        return "ap"
    if m.startswith("sta"):
        return "sta"
    return None


def _lan(st):
    """حالة كارت الشبكة eth0 من status.cgi: interfaces[].status.{plugged, speed, duplex}.
    أسماء الحقول دي لسه لازم تتأكد على رد جهاز حقيقي — لو مش موجودة بترجع None."""
    for itf in st.get("interfaces") or []:
        if not isinstance(itf, dict) or str(itf.get("ifname", "")).lower() not in ("eth0", "lan0"):
            continue
        s_ = itf.get("status") or {}
        speed = _num(s_.get("speed"))
        dup = s_.get("duplex")
        if isinstance(dup, str):
            full = dup.lower() in ("full", "1", "true")
        elif isinstance(dup, bool) or isinstance(dup, (int, float)):
            full = bool(dup)
        else:
            full = None
        plugged = s_.get("plugged")
        return {"speed": int(speed) if speed is not None else None, "full": full,
                "plugged": bool(plugged) if plugged is not None else None}
    return None


def _peer_summary(p, noisef=None):
    """ملخص طرف متوصل (مستقبل على جهاز الإرسال)."""
    rem = p.get("remote") or {}
    sig, noise = _num(p.get("signal")), _num(p.get("noisefloor", noisef))
    rsig, rnoise = _num(rem.get("signal")), _num(rem.get("noisefloor"))
    rip = rem.get("ipaddr")
    return {"hostname": rem.get("hostname"), "model": rem.get("platform"),
            "ip": (rip[0] if isinstance(rip, list) and rip else p.get("lastip")),
            "signal": sig, "snr": _snr(sig, noise), "rsignal": rsig, "rsnr": _snr(rsig, rnoise),
            "ch": chains(p), "rch": chains(rem),
            "dl_score": _num(p.get("dl_linkscore")), "ul_score": _num(p.get("ul_linkscore")),
            "dl_mbps": _cap(p, "dl_capacity"), "ul_mbps": _cap(p, "ul_capacity")}


def summarize(st):
    """بيحوّل status.cgi لقاموس صغير ثابت الشكل. أي حقل ناقص = None."""
    if not isinstance(st, dict):
        raise UbntError("رد غير متوقع من الجهاز")
    host, wl = st.get("host") or {}, st.get("wireless") or {}
    sta = wl.get("sta") or []
    peer = sta[0] if sta and isinstance(sta[0], dict) else {}
    rem = peer.get("remote") or {}
    thr = wl.get("throughput") or {}

    sig, noise = _num(peer.get("signal")), _num(peer.get("noisefloor", wl.get("noisef")))
    rsig, rnoise = _num(rem.get("signal")), _num(rem.get("noisefloor"))
    rip = rem.get("ipaddr")
    out = {
        "role": role_of(wl.get("mode")),
        "lan": _lan(st),
        "stations": [_peer_summary(x, wl.get("noisef")) for x in sta if isinstance(x, dict)],
        "device": {
            "hostname": host.get("hostname"), "model": host.get("devmodel"), "fw": host.get("fwversion"),
            "uptime": _num(host.get("uptime")), "cpu": _num(host.get("cpuload")),
            "mode": wl.get("mode"), "freq": _num(wl.get("frequency")), "chanbw": _num(wl.get("chanbw")),
            "distance": _num(wl.get("distance")),
        },
        "peers": len(sta),
        "local": {"signal": sig, "noise": noise, "snr": _snr(sig, noise), "ch": chains(peer)},
        "remote": {
            "hostname": rem.get("hostname"), "model": rem.get("platform"), "mode": rem.get("mode"),
            "ip": (rip[0] if isinstance(rip, list) and rip else peer.get("lastip")),
            "signal": rsig, "noise": rnoise, "snr": _snr(rsig, rnoise), "ch": chains(rem),
            "cpu": _num(rem.get("cpuload")), "uptime": _num(rem.get("uptime")),
        } if rem else None,
        "link": {
            "dl_score": _num(peer.get("dl_linkscore")), "ul_score": _num(peer.get("ul_linkscore")),
            "dl_mbps": _cap(peer, "dl_capacity"), "ul_mbps": _cap(peer, "ul_capacity"),
            "dl_expect_mbps": _mbps(peer.get("dl_capacity_expect")),
            "ul_expect_mbps": _mbps(peer.get("ul_capacity_expect")),
            "tx_mbps": _mbps(thr.get("tx")), "rx_mbps": _mbps(thr.get("rx")),
        },
    }
    return out


# ---------------------------------------------------------------- تقييم الجودة
DEFAULT_LIMITS = {"signal": -65, "score": 50, "snr": 25}
LEVELS = ("ok", "warn", "crit")


def evaluate(sm, limits=None, lan_expect=None):
    """بيرجّع (level, reasons). الحدود:
       warn لما القيمة تعدّي حد التنبيه، و crit لما تبعد عنه بهامش:
         الإشارة: 8 dB أسوأ — الـ link score: نص الحد — الـ SNR: 8 dB أقل.
       لو مفيش peer (الوصلة واقعة) = crit."""
    lim = dict(DEFAULT_LIMITS)
    lim.update(limits or {})
    reasons, level = [], 0

    def bump(lv, msg):
        nonlocal level
        reasons.append(msg)
        level = max(level, lv)

    if not sm.get("peers"):
        return "crit", ["مفيش طرف تاني متوصل (الوصلة واقعة)"]

    def check(name, val, warn_at, crit_at, label, unit, lower_is_worse=True):
        if val is None:
            return
        bad = val < warn_at if lower_is_worse else val > warn_at
        if not bad:
            return
        very = val <= crit_at if lower_is_worse else val >= crit_at
        bump(2 if very else 1, "%s %g%s (الحد %g)" % (label, val, unit, warn_at))

    stations = sm.get("stations") or []
    if sm.get("role") == "ap" and len(stations) > 1:
        # جهاز إرسال عليه أكتر من مستقبل: كل مستقبل بيتراجع لوحده
        for p in stations:
            who = " (%s)" % (p.get("hostname") or p.get("ip") or "مستقبل")
            check("sig", p.get("signal"), lim["signal"], lim["signal"] - 8, "إشارة" + who, " dBm")
            check("rsig", p.get("rsignal"), lim["signal"], lim["signal"] - 8, "إشارة الطرف التاني" + who, " dBm")
            check("snr", p.get("snr"), lim["snr"], lim["snr"] - 8, "SNR" + who, " dB")
            check("dl", p.get("dl_score"), lim["score"], lim["score"] / 2.0, "جودة التحميل" + who, "")
            check("ul", p.get("ul_score"), lim["score"], lim["score"] / 2.0, "جودة الرفع" + who, "")
    else:
        loc, rem, lk = sm["local"], sm.get("remote") or {}, sm["link"]
        check("sig", loc["signal"], lim["signal"], lim["signal"] - 8, "إشارة محلية", " dBm")
        check("rsig", rem.get("signal"), lim["signal"], lim["signal"] - 8, "إشارة الطرف التاني", " dBm")
        check("snr", loc["snr"], lim["snr"], lim["snr"] - 8, "SNR محلي", " dB")
        check("rsnr", rem.get("snr"), lim["snr"], lim["snr"] - 8, "SNR الطرف التاني", " dB")
        check("dl", lk["dl_score"], lim["score"], lim["score"] / 2.0, "جودة التحميل", "")
        check("ul", lk["ul_score"], lim["score"], lim["score"] / 2.0, "جودة الرفع", "")
    # سرعة كارت الشبكة: التنبيه بس لو المدير محدد السرعة المفروضة للجهاز ده
    lan = sm.get("lan") or {}
    if lan_expect:
        if lan.get("plugged") is False:
            bump(2, "كابل الشبكة مفصول")
        elif lan.get("speed") is not None and lan["speed"] < lan_expect:
            bump(1, "كارت الشبكة شغال %s والمفروض %s" % (lan["speed"], lan_expect))
        if lan.get("full") is False:
            bump(1, "كارت الشبكة Half duplex")
    return LEVELS[level], reasons


# ---------------------------------------------------------------- تغيير التردد وعرض الموجة (AirOS 8)
# كل ده متسجّل من صفحة الجهاز الحقيقي (LiteBeam 5AC، WA.V8.7.25) يوم 2026-12-24:
#   GET  /getcfg.cgi            → ملف الإعدادات نص (سطر لكل key=value)
#   GET  /api/regdomain         → {"data": [هيدر, "control center chan A width power ext ..", ...]}
#   POST /writecfg.cgi          → cfgData=<الملف كله بعد التعديل> + testmode=yes  (وضع Test: الجهاز يرجع لوحده لو مااتثبتش)
#        الصفحة بتشيل سطور users.N.password و system.cfg.editor.webui، وتضيف في الآخر
#        "\r\nsystem.cfg.editor.webui=<ISO time>"
#   POST /apply.cgi  apply=yes  → تثبيت.   POST /discard.cgi  d=0, testmode=yes → إلغاء.   GET /test_mode.cgi → العداد
# السطور اللي الصفحة بتغيّرها لما العرض يتغيّر (اتقرت من الطلب نفسه قبل ما يتبعت):
#   radio.1.chanbw, radio.1.freq (Control), radio.1.center.1.freq, radio.1.ieee_mode
#   80 → 11acvht80 | 60/50/40 → 11acvht40 | 30/20 → 11acvht20   (10 ميجا ماتسجّلتش → مش متاحة)
IEEE_BY_WIDTH = {80: "11acvht80", 60: "11acvht40", 50: "11acvht40", 40: "11acvht40",
                 30: "11acvht20", 20: "11acvht20"}
RADIO_KEYS = ("radio.1.chanbw", "radio.1.freq", "radio.1.center.1.freq", "radio.1.ieee_mode")
_PW_LINE = re.compile(r"^users\.\d+\.password$")


def parse_cfg(text):
    d = {}
    for ln in (text or "").splitlines():
        if "=" in ln:
            k, v = ln.split("=", 1)
            d[k.strip()] = v.strip()
    return d


def build_cfg(raw, changes, stamp):
    """نفس اللي الصفحة بتعمله: نفس الملف، من غير الباسوردات وختم المحرر، بالقيم الجديدة + ختم جديد."""
    out, seen = [], set()
    for ln in (raw or "").split("\n"):
        k = ln.rstrip("\r").split("=", 1)[0].strip()
        if _PW_LINE.match(k) or k == "system.cfg.editor.webui":
            continue
        if k in changes:
            ln = "%s=%s%s" % (k, changes[k], "\r" if ln.endswith("\r") else "")
            seen.add(k)
        out.append(ln)
    missing = set(changes) - seen
    if missing:
        raise UbntError("سطر ناقص في إعدادات الجهاز: %s" % ", ".join(sorted(missing)))
    return "\n".join(out).rstrip("\r\n") + "\r\nsystem.cfg.editor.webui=" + stamp


def parse_regdomain(js):
    """{width: {center: [control, ...]}} من /api/regdomain — العروض المعروفة بس."""
    out = {}
    for ln in (js or {}).get("data") or []:
        p = str(ln).split()
        if len(p) < 5:
            continue
        try:
            ctl, cen, w = int(p[0]), int(p[1]), int(p[4])
        except ValueError:
            continue        # سطر الهيدر
        if w not in IEEE_BY_WIDTH:
            continue
        lst = out.setdefault(w, {}).setdefault(cen, [])
        if ctl not in lst:
            lst.append(ctl)
    return out


def _ub_req(self, method, path, data=None, as_json=False):
    for attempt in (1, 2):
        if not self.logged_in:
            self.login()
        try:
            hdr = {"X-CSRF-ID": self.csrf} if getattr(self, "csrf", None) else {}
            r = self.s.request(method, self._url(path), data=data, headers=hdr, timeout=self.timeout,
                               allow_redirects=False)
        except requests.exceptions.Timeout:
            raise UbntError("الجهاز مابيردش (انتهت المهلة)")
        except requests.exceptions.RequestException as e:
            raise UbntError("خطأ اتصال: %s" % e.__class__.__name__)
        if r.status_code in (401, 403) and attempt == 1:
            self.logged_in = False
            continue
        if r.status_code != 200:
            raise UbntError("%s رجّع HTTP %s%s" % (path, r.status_code,
                                                  "" if getattr(self, "csrf", None) else " (مفيش X-CSRF-ID من الدخول)"))
        if as_json:
            try:
                return r.json()
            except ValueError:
                raise UbntError("رد %s مش JSON" % path)
        return r.text
    raise UbntError("فشل الدخول")


Ubnt._req = _ub_req
Ubnt.get_cfg = lambda self: self._req("GET", "/getcfg.cgi")
Ubnt.regdomain = lambda self: self._req("GET", "/api/regdomain", as_json=True)
Ubnt.test_mode = lambda self: self._req("GET", "/test_mode.cgi", as_json=True)
Ubnt.write_cfg_test = lambda self, cfg: self._req("POST", "/writecfg.cgi", {"cfgData": cfg, "testmode": "yes"})
Ubnt.apply_cfg = lambda self: self._req("POST", "/apply.cgi", {"apply": "yes"})
Ubnt.discard_test = lambda self: self._req("POST", "/discard.cgi", {"d": "0", "testmode": "yes"})


# إعادة تشغيل الجهاز (AirOS). reboot.cgi هو الإندبوينت المعروف في AirOS 6/8، بيطلب X-CSRF-ID زي writecfg.
# ملاحظة: ماتسجّلش من صفحة الجهاز بعد (مش زي باقي الطلبات)؛ لو firmware مختلف ورجّع 404 هنأكّده من الجهاز.
def _ub_reboot(self):
    try:
        return self._req("POST", "/reboot.cgi", {"reboot": "yes"})
    except UbntError as e:
        if "404" in str(e):
            return self._req("POST", "/api/reboot", {})   # بعض نسخ AirOS 8
        raise


Ubnt.reboot = _ub_reboot
