"""قراءة رسائل التحويل (فودافون كاش / إنستاباي).

الأولوية للقوالب اللي المدير بيضيفها من تطبيق المدير، ولو مفيش قالب مطابق بيتم استخدام قراءة عامة.
صيغة القالب: نص الرسالة الحقيقية مع استبدال:
  {amount}  المبلغ
  {phone}   رقم المحوِّل (أو عنوان إنستاباي / الاسم)
  {ref}     رقم العملية
  {*}       أي جزء متغير مش مهم (اسم، تاريخ، رصيد...)
"""
import re

AR_DIGITS = str.maketrans("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789")


def normalize_digits(s: str) -> str:
    return (s or "").translate(AR_DIGITS).replace("٫", ".").replace("٬", ",")


def normalize_phone(s: str) -> str:
    """يرجّع الرقم بصيغة 01xxxxxxxxx أو '' لو مش رقم موبايل مصري."""
    d = re.sub(r"\D", "", normalize_digits(s))
    if d.startswith("0020"):
        d = d[4:]
    elif d.startswith("20") and len(d) == 12:
        d = d[2:]
    if len(d) == 10 and d.startswith("1"):
        d = "0" + d
    return d if re.fullmatch(r"01[0125]\d{8}", d) else ""


def parse_amount(s: str):
    s = normalize_digits(s).replace(",", "").strip().rstrip(".")
    try:
        return round(float(s), 2)
    except ValueError:
        return None


def detect_method(sender: str, body: str):
    t = f"{sender} {body}".lower()
    if re.search(r"vf-?cash|vodafone|فودافون", t):
        return "vodafone"
    if re.search(r"insta ?pay|انستا ?باي|إنستا ?باي|ipa|@instapay", t):
        return "instapay"
    return None


# ---------------- القوالب ----------------
_PLACEHOLDERS = {
    "{amount}": r"(?P<amount>[\d,]+(?:\.\d+)?)",
    "{phone}": r"(?P<phone>[^\n؛;،]+?)",
    "{ref}": r"(?P<ref>[A-Za-z0-9\-]+)",
    "{*}": r".*?",
}


def template_to_regex(template: str) -> str:
    t = normalize_digits(template.strip())
    parts = re.split(r"(\{amount\}|\{phone\}|\{ref\}|\{\*\})", t)
    out = []
    last = max((i for i, p in enumerate(parts) if p.strip()), default=-1)
    for i, p in enumerate(parts):
        if p == "{phone}" and i == last:
            out.append(r"(?P<phone>[^\s؛;،]+)")
        elif p in _PLACEHOLDERS:
            out.append(_PLACEHOLDERS[p])
        else:
            # المسافات والأسطر الجديدة تبقى مرنة
            chunks = [re.escape(c) for c in re.split(r"\s+", p)]
            out.append(r"\s*".join(chunks) if p.strip() == "" else r"\s+".join(chunks))
    return "".join(out)


def match_template(template: str, body: str):
    rx = template_to_regex(template)
    m = re.search(rx, normalize_digits(body), re.DOTALL | re.IGNORECASE)
    if not m:
        return None
    g = m.groupdict()
    return {
        "amount": parse_amount(g["amount"]) if g.get("amount") else None,
        "phone": (g.get("phone") or "").strip(),
        "ref": (g.get("ref") or "").strip() or None,
    }


# ---------------- القراءة العامة ----------------
_INCOMING = r"استلام|استقبال|تم\s+إيداع|تم\s+ايداع|تمت\s+إضافة|تم\s+إضافة|تم\s+اضافة|أضيف|اضيف|received|credited|deposited|incoming"
_OUTGOING = r"تم\s+تحويل\s+مبلغ.*?(?:إلى|الى)|تم\s+خصم|تم\s+دفع|sent\s+to|transferred\s+to|debited|withdraw"


def generic_parse(sender: str, body: str):
    b = normalize_digits(body)
    incoming = bool(re.search(_INCOMING, b, re.I))
    if not incoming or (re.search(_OUTGOING, b, re.I) and not re.search(r"استلام|received", b, re.I)):
        return None
    amount = None
    for rx in (
        r"(?:مبلغ|amount(?:\s+of)?|received|استلام)\s*(?:EGP|LE|جنيه|ج\.?م\.?)?\s*([\d,]+(?:\.\d+)?)",
        r"([\d,]+(?:\.\d+)?)\s*(?:EGP|LE|جنيه|جم|ج\.م)",
        r"(?:EGP|LE)\s*([\d,]+(?:\.\d+)?)",
    ):
        m = re.search(rx, b, re.I)
        if m:
            amount = parse_amount(m.group(1))
            if amount:
                break
    phone = ""
    m = re.search(r"(?:\+?2)?0?1[0125]\d{8}", b)
    if m:
        phone = normalize_phone(m.group(0))
    if not phone:
        m = re.search(r"[\w.\-]+@instapay", b, re.I)
        if m:
            phone = m.group(0)
    ref = None
    m = re.search(
        r"(?:رقم\s+العملي[ةه]|رقم\s+المعامل[ةه]|رقم\s+المرجع|Transaction\s*(?:ID|No\.?)|Trx\s*ID|Ref(?:erence)?(?:\s*No\.?)?)\s*[:：#]?\s*([A-Za-z0-9\-]{4,})",
        b, re.I)
    if m:
        ref = m.group(1)
    return {"amount": amount, "phone": phone, "ref": ref}


def parse_sms(sender: str, body: str, templates=None):
    """يرجّع dict فيه: incoming, method, amount, phone, ref, template_id, reason"""
    templates = templates or []
    for t in templates:
        if t.get("sender") and t["sender"].lower() not in (sender or "").lower():
            continue
        r = match_template(t["template"], body)
        if r and r["amount"]:
            return {"incoming": True, "method": t["method"], "template_id": t["id"], "reason": "template", **r}
    r = generic_parse(sender, body)
    if not r or not r["amount"]:
        return {"incoming": False, "method": detect_method(sender, body), "amount": None, "phone": "", "ref": None,
                "template_id": None, "reason": "لم يتم التعرف على الرسالة كتحويل وارد"}
    return {"incoming": True, "method": detect_method(sender, body), "template_id": None, "reason": "generic", **r}


def sender_matches(request_sender: str, method: str, sms_phone: str, sms_body: str) -> bool:
    rp, sp = normalize_phone(request_sender), normalize_phone(sms_phone)
    if rp and sp:
        return rp == sp
    if rp and rp in normalize_phone_digits_in(sms_body):
        return True
    # إنستاباي: عنوان IPA أو اسم
    rs = (request_sender or "").strip().lower()
    if rs and len(rs) >= 3:
        hay = f"{sms_phone} {sms_body}".lower()
        return rs in hay or rs.split("@")[0] in hay
    return False


def normalize_phone_digits_in(text: str) -> list:
    return [normalize_phone(x) for x in re.findall(r"(?:\+?2)?0?1[0125]\d{8}", normalize_digits(text))]
