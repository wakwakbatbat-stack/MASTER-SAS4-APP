# -*- coding: utf-8 -*-
"""عميل واتساب: بيبعت لخدمة Baileys المحلية (wa-gateway) على نفس السيرفر.
رسائل خدمة فقط (شحن / باقة / قرب انتهاء). الرقم والتفعيل من إعدادات المدير.
ملاحظة: مكتبة غير رسمية — الرقم ممكن يتحظر؛ التأخير وحد الساعة وقائمة الإيقاف متظبطين في الخدمة."""
import re

import requests

WA_KEYS = (
    "wa_enabled", "wa_url", "wa_key", "wa_company", "wa_country", "wa_number",
    "wa_on_deposit", "wa_on_addon", "wa_on_expiry", "wa_on_quota", "wa_on_debt",
    "wa_tpl_deposit", "wa_tpl_addon", "wa_tpl_renew", "wa_tpl_expiry", "wa_tpl_expired", "wa_tpl_q80", "wa_tpl_q100", "wa_tpl_debt",
    "wa_expiry_days", "wa_expiry_hour", "wa_debt_hour", "wa_min_delay", "wa_state",
)

DEFAULTS = {
    "wa_enabled": "0",
    "wa_url": "http://127.0.0.1:8099",
    "wa_key": "",
    "wa_company": "",
    "wa_number": "",
    "wa_country": "20",
    "wa_on_deposit": "1",
    "wa_on_addon": "1",
    "wa_on_expiry": "1",
    "wa_on_quota": "1",
    "wa_on_debt": "0",
    "wa_expiry_days": "3",
    "wa_expiry_hour": "11",
    "wa_debt_hour": "11",
    "wa_min_delay": "4",
    "wa_tpl_deposit": "أهلاً {name} 👋\nتم إضافة {amount} {cur} لرصيدك في {company}.\nرصيدك الحالي: {balance} {cur}.",
    "wa_tpl_addon": "تم تفعيل باقة {addon} ✅\nصالحة حتى {expiry}.\n{company}",
    "wa_tpl_renew": "تم تجديد باقتك ✅\nصالحة حتى {expiry}.\n{company}",
    "wa_tpl_expiry": "تنبيه ⏰ باقتك قربت تخلص — فاضل {days} يوم.\nجدّد من تطبيق {company} قبل الانقطاع.",
    "wa_tpl_expired": "باقتك خلصت ⛔\nجدّد باقتك من تطبيق {company} علشان ترجع تتصل بالنت تاني.",
    "wa_tpl_q80": "تنبيه 📊 استهلكت 80٪ من باقتك.\nفاضل لك {remaining}.\nلو محتاج زيادة اشتري جيجات إضافية من تطبيق {company}.",
    "wa_tpl_q100": "خلصت جيجات باقتك ⚠️\nاستهلكت الباقة كلها. اشحن أو اشتري جيجات إضافية من تطبيق {company} علشان النت يرجع بسرعته.",
    "wa_tpl_debt": ("مساء الخير {name} 🌷\nحابين نذكّرك بلُطف إن عليك مبلغ مستحق {due} {cur} في {company}.\n"
                    "ياريت تسدّده في أقرب وقت يناسبك علشان الخدمة تفضل شغّالة من غير انقطاع.\n"
                    "لو سبق وسددت، تجاهل الرسالة — وشكراً لتعاملك معانا 🙏"),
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


def send(cfg, number, text, timeout=15):
    """بيبعت رسالة واحدة. بيرجّع (ok, err)."""
    if not enabled(cfg):
        return False, "disabled"
    num = fmt_number(number, cfg.get("wa_country") or "20")
    if not num:
        return False, "no number"
    base = (cfg.get("wa_url") or DEFAULTS["wa_url"]).rstrip("/")
    headers = {}
    if cfg.get("wa_key"):
        headers["X-WA-Key"] = cfg.get("wa_key")
    try:
        r = requests.post(base + "/send", json={"to": num, "text": text}, headers=headers, timeout=timeout)
        if r.status_code >= 400:
            body = ""
            try:
                body = r.json().get("err") or ""
            except ValueError:
                body = r.text[:200]
            return False, "gateway %s: %s" % (r.status_code, body)
        return True, None
    except requests.RequestException as e:
        return False, str(e)


def status(cfg, timeout=8):
    """حالة الخدمة (متصل/في انتظار QR). بيرجّع dict أو None."""
    base = (cfg.get("wa_url") or DEFAULTS["wa_url"]).rstrip("/")
    headers = {}
    if cfg.get("wa_key"):
        headers["X-WA-Key"] = cfg.get("wa_key")
    try:
        r = requests.get(base + "/status", headers=headers, timeout=timeout)
        if r.status_code >= 400:
            return None
        return r.json()
    except (requests.RequestException, ValueError):
        return None


def _headers(cfg):
    h = {}
    if cfg.get("wa_key"):
        h["X-WA-Key"] = cfg.get("wa_key")
    return h


def pair(cfg, number, timeout=20):
    """بيطلب كود ربط (8 حروف) من الخدمة. بيرجّع (dict, err)."""
    base = (cfg.get("wa_url") or DEFAULTS["wa_url"]).rstrip("/")
    try:
        r = requests.post(base + "/pair", json={"number": number}, headers=_headers(cfg), timeout=timeout)
        if r.status_code >= 400:
            return None, "gateway %s" % r.status_code
        return r.json(), None
    except (requests.RequestException, ValueError) as e:
        return None, str(e)


def logout(cfg, timeout=15):
    base = (cfg.get("wa_url") or DEFAULTS["wa_url"]).rstrip("/")
    try:
        r = requests.post(base + "/logout", headers=_headers(cfg), timeout=timeout)
        return r.status_code < 400
    except requests.RequestException:
        return False
