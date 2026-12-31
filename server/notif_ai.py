"""تحليل ذكي محلي لإشعارات برامج المحفظة وإنستاباي (من غير إنترنت ولا تكلفة).

الفكرة:
  1) بنطلّع كل الأرقام اللي ممكن تكون مبلغ، وندي كل رقم «نقاط» حسب الكلام اللي حواليه
     (جنيه / EGP / مبلغ / استلمت → نقاط زيادة، رصيد / رقم العملية / تاريخ → نقاط أقل).
  2) بنحدد هل الإشعار «وارد» (استلام فلوس) ولا «صادر» (دفع/تحويل منك).
  3) بنحسب «درجة ثقة» من 0 لـ 1.
  4) بيتعلم: كل ما تحويل من شكل إشعار معيّن يتأكد (موافقة يدوية أو إضافة تلقائية بمطابقة قوية)،
     بيحفظ «شكل» الإشعار (النص من غير الأرقام) ومكان المبلغ فيه ويزوّد عدّاد التأكيدات (hits).
     الثقة للشكل المتعلَّم بترتفع تدريجيًا مع كل تأكيد (LEARN_STEP لكل تأكيد) لحد ما توصل 100% —
     مش بتقفز 100% من أول مرة.
"""
import hashlib
import re

from sms_parser import normalize_digits, normalize_phone

_NUM = re.compile(r"(?<![\w.])(\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?)(?![\w])")
_PHONE = re.compile(r"(?:\+?20|0020)?0?1[0125]\d{8}")
_IPA = re.compile(r"[\w.\-]+@[\w.\-]+", re.I)
_TIME = re.compile(r"\b\d{1,2}:\d{2}(?::\d{2})?\b")
_DATE = re.compile(r"\b\d{1,4}[/\-]\d{1,2}[/\-]\d{1,4}\b")

_CURRENCY = r"(?:جنيه|جنيها|جنيهات|ج\.?\s?م\.?|جم|egp|le|l\.e|pound)"
_AMOUNT_WORDS = r"(?:مبلغ|بمبلغ|قيمة|قيمته|amount|of)"
_IN_WORDS = (r"استلام|استلمت|استقبال|استقبلت|وصلك|وصل\s?لك|تم\s+إيداع|تم\s+ايداع|تمت?\s+إضافة|تمت?\s+اضافة|أضيف|اضيف|"
             r"حول\s+لك|حوّل\s+لك|قام\s+بتحويل|received|credited|deposited|you\s+got|sent\s+you|incoming|added\s+to")
_OUT_WORDS = (r"تم\s+تحويل\s+مبلغ.*?(?:إلى|الى|لـ)|حولت|حوّلت|تم\s+خصم|خصم|تم\s+دفع|دفعت|سحب|شراء|"
              r"sent\s+to|transferred\s+to|you\s+sent|debited|withdraw|payment\s+to|paid")
_BAL_WORDS = r"(?:رصيد|رصيدك|الرصيد|balance|available|المتاح)"
_REF_WORDS = r"(?:رقم\s+العملي[ةه]|رقم\s+المعامل[ةه]|المرجع|مرجع|transaction|trx|ref|id|no\.?)"

# الزيادة التدريجية في ثقة الشكل المتعلَّم لكل تحويل اتأكد (hits). 0.05 → بتوصل 100% بعد ~3 تأكيدات
# فوق الأساس (مثلاً محفظة 0.85 → 0.90 → 0.95 → 1.00). غيّرها لو عايز الارتفاع أبطأ/أسرع.
LEARN_STEP = 0.05


def shape_of(text: str) -> str:
    """شكل الإشعار: النص بعد استبدال الأرقام والأسماء المتغيرة — علشان التعلم."""
    t = normalize_digits(text or "").lower()
    t = _IPA.sub("<ipa>", t)
    t = _PHONE.sub("<phone>", t)
    t = _NUM.sub("<n>", t)
    t = re.sub(r"\s+", " ", t).strip()
    return hashlib.sha1(t.encode()).hexdigest()[:20]


def _candidates(text: str):
    """كل الأرقام اللي ممكن تكون مبلغ، بالترتيب، ومعاها نقاطها."""
    t = normalize_digits(text)
    blocked = []
    for rx in (_PHONE, _TIME, _DATE, _IPA):
        blocked += [m.span() for m in rx.finditer(t)]
    out = []
    for m in _NUM.finditer(t):
        s, e = m.span()
        if any(bs <= s < be for bs, be in blocked):
            continue
        raw = m.group(1)
        try:
            val = round(float(raw.replace(",", "")), 2)
        except ValueError:
            continue
        if val <= 0:
            continue
        before = t[max(0, s - 28):s].lower()
        after = t[e:e + 16].lower()
        score = 0.0
        if re.search(_CURRENCY + r"\s*$", before) or re.match(r"\s*" + _CURRENCY, after):
            score += 2.0
        if re.search(_AMOUNT_WORDS + r"\s*(?:" + _CURRENCY + r")?\s*$", before):
            score += 1.5
        if re.search(r"(?:" + _IN_WORDS + r")[^\d]{0,15}$", before, re.I):
            score += 1.0
        if re.search(_BAL_WORDS + r"[^\d]{0,22}$", before, re.I):
            score -= 3.0
        if re.search(_REF_WORDS + r"[^\d]{0,6}$", before, re.I):
            score -= 3.0
        if "." not in raw and "," not in raw and len(raw) >= 7:
            score -= 2.0          # رقم طويل من غير كسور = غالبًا رقم عملية
        if "." in raw and len(raw.split(".")[1]) == 2:
            score += 0.5          # 150.00
        out.append({"value": val, "score": score, "index": len(out)})
    return out


def analyze(title: str, text: str, method: str = None, learned: dict = None):
    """يرجّع: incoming, amount, phone, confidence, shape, amount_index, reason"""
    full = f"{title or ''}\n{text or ''}".strip()
    t = normalize_digits(full)
    shape = shape_of(full)
    cands = _candidates(full)

    phone = ""
    m = _PHONE.search(t)
    if m:
        phone = normalize_phone(m.group(0))
    if not phone:
        m = _IPA.search(t)
        if m:
            phone = m.group(0).rstrip(".")

    # 1) شكل اتعلّمه قبل كده إنه مش استلام → نتجاهله فورًا بثقة كاملة
    if learned and learned.get("shape") == shape and not learned.get("incoming"):
        return {"incoming": False, "amount": None, "phone": phone, "confidence": 1.0, "shape": shape,
                "amount_index": None, "reason": "شكل إشعار متعلَّم إنه مش استلام"}

    inc = len(re.findall(_IN_WORDS, t, re.I))
    out = len(re.findall(_OUT_WORDS, t, re.I))
    incoming = inc > 0 and inc >= out
    if not cands:
        return {"incoming": incoming, "amount": None, "phone": phone, "confidence": 0.0, "shape": shape,
                "amount_index": None, "reason": "مفيش مبلغ في الإشعار"}

    best = max(cands, key=lambda c: (c["score"], -c["index"]))
    others = [c for c in cands if c is not best]
    second = max((c["score"] for c in others), default=-99)

    conf = 0.35
    if best["score"] >= 2:
        conf += 0.3
    elif best["score"] >= 1:
        conf += 0.15
    if best["score"] - second >= 2:
        conf += 0.2
    elif best["score"] - second >= 1:
        conf += 0.1
    if incoming:
        conf += 0.15
    if out and inc:
        conf -= 0.2
    if not incoming:
        conf = min(conf, 0.4)
    conf = max(0.0, min(1.0, round(conf, 2)))

    # 2) شكل متعلَّم إنه استلام → ناخد المبلغ من المكان المحفوظ، والثقة بترتفع تدريجيًا مع كل تحويل
    #    اتأكد (hits) لحد ما توصل 100% — مش بتقفز 100% من أول مرة (طلب المالك 2026-12-31).
    if learned and learned.get("shape") == shape and learned.get("incoming"):
        idx = learned.get("amount_index")
        if idx is not None and idx < len(cands):
            hits = int(learned.get("hits") or 0)
            base = conf if incoming else max(conf, 0.7)   # متعلَّم إنه استلام → أرضية معقولة
            gradual = max(0.0, min(1.0, round(base + LEARN_STEP * hits, 2)))
            return {"incoming": True, "outgoing": False, "amount": cands[idx]["value"], "phone": phone,
                    "confidence": gradual, "shape": shape, "amount_index": idx,
                    "reason": "شكل متعلَّم — الثقة بترتفع تدريجيًا (تأكيدات=%d)" % hits}

    return {"incoming": incoming, "outgoing": out > inc, "amount": best["value"], "phone": phone, "confidence": conf, "shape": shape,
            "amount_index": best["index"],
            "reason": "استلام" if incoming else ("صادر / مش تحويل وارد" if out else "مش واضح إنه استلام")}
