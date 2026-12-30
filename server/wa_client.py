# -*- coding: utf-8 -*-
"""عميل واتساب: بيبعت لخدمة Baileys المحلية (wa-gateway) على نفس السيرفر.
رسائل خدمة فقط (شحن / باقة / قرب انتهاء). الرقم والتفعيل من إعدادات المدير.
ملاحظة: مكتبة غير رسمية — الرقم ممكن يتحظر؛ التأخير وحد الساعة وقائمة الإيقاف متظبطين في الخدمة."""
import re

import requests

WA_KEYS = (
    "wa_enabled", "wa_url", "wa_key", "wa_company", "wa_country", "wa_number",
    "wa_on_deposit", "wa_on_addon", "wa_on_expiry", "wa_on_quota",
    "wa_tpl_deposit", "wa_tpl_addon", "wa_tpl_expiry", "wa_tpl_q80", "wa_tpl_q100",
    "wa_expiry_days", "wa_expiry_hour", "wa_min_delay", "wa_state",
)

DEFAULTS = {
    "wa_enabled": "0",
    "wa_url": "http://127.0.0.1:3001",   # لوحة SAS واتساب (sas-whatsapp-service)
    "wa_key": "",
    "wa_company": "",
    "wa_number": "",
    "wa_country": "20",
    "wa_on_deposit": "1",
    "wa_on_addon": "1",
    "wa_on_expiry": "1",
    "wa_on_quota": "1",
    "wa_expiry_days": "3",
    "wa_expiry_hour": "11",
    "wa_min_delay": "4",
    "wa_tpl_deposit": "أهلاً {name} 👋\nتم إضافة {amount} {cur} لرصيدك في {company}.\nرصيدك الحالي: {balance} {cur}.",
    "wa_tpl_addon": "تم تفعيل باقة {addon} ✅\nصالحة حتى {expiry}.\n{company}",
    "wa_tpl_expiry": "تنبيه ⏰ باقتك قربت تخلص — فاضل {days} يوم.\nجدّد من تطبيق {company} قبل الانقطاع.",
    "wa_tpl_q80": "تنبيه 📊 استهلكت 80٪ من باقتك.\nفاضل لك {remaining}.\nلو محتاج زيادة اشتري جيجات إضافية من تطبيق {company}.",
    "wa_tpl_q100": "خلصت جيجات باقتك ⚠️\nاستهلكت الباقة كلها. اشحن أو اشتري جيجات إضافية من تطبيق {company} علشان النت يرجع بسرعته.",
}


def enabled(cfg):
    return str(cfg.get("wa_enabled") or "0") in ("1", "true", "True", "on")


def fmt_number(raw, country="20"):
    """رقم مصري بأي صيغة -> 20xxxxxxxxxx (أرقام بس، من غير +)."""
    d = re.sub(r"\D", "", str(raw or ""))
    if not d:
        return ""
    if d.startswith("00"):
        d = d[2:]
    country = re.sub(r"\D", "", country or "20") or "20"
    if d.startswith(country) and len(d) >= len(country) + 9:
        return d
    if d.startswith("0"):
        d = d[1:]
    return country + d


def render(tpl, **kw):
    """استبدال {key} بالقيم من غير ما يقع على أي قوس زيادة."""
    out = tpl or ""
    for k, v in kw.items():
        out = out.replace("{" + k + "}", "" if v is None else str(v))
    return out


def send(cfg, number, text, timeout=100):
    """بيبعت عن طريق لوحة SAS واتساب: POST /send بالجسم {phone, message} + هيدر X-SAS-Key.
    اللوحة بتعمل تنسيق الرقم والحماية بنفسها. بيرجّع (ok, err)."""
    if not enabled(cfg):
        return False, "disabled"
    num = str(number or "").strip()
    if not num:
        return False, "no number"
    base = (cfg.get("wa_url") or DEFAULTS["wa_url"]).rstrip("/")
    headers = {"Content-Type": "application/json"}
    if cfg.get("wa_key"):
        headers["X-SAS-Key"] = cfg.get("wa_key")
    try:
        r = requests.post(base + "/send", json={"phone": num, "message": text}, headers=headers, timeout=timeout)
        try:
            data = r.json()
        except ValueError:
            data = {}
        if r.status_code >= 400 or not data.get("success"):
            return False, data.get("error") or ("http %s" % r.status_code)
        return True, None
    except requests.RequestException as e:
        return False, str(e)


def status(cfg, timeout=8):
    """حالة لوحة SAS: متصلة؟ وفيها جلسة واتساب شغّالة؟ بيرجّع dict أو None."""
    base = (cfg.get("wa_url") or DEFAULTS["wa_url"]).rstrip("/")
    try:
        r = requests.get(base + "/sessions", timeout=timeout)
        if r.status_code >= 400:
            return {"connected": False, "panel": True}
        data = r.json()
        rows = data.get("sessions") if isinstance(data, dict) else data
        if not isinstance(rows, list):
            rows = []
        def _st(x):
            return str(x.get("live_status") or x.get("status") or "").lower()
        conn = any(_st(x) == "connected" for x in rows if isinstance(x, dict))
        return {"connected": conn, "panel": True, "sessions": len(rows)}
    except (requests.RequestException, ValueError):
        return None
