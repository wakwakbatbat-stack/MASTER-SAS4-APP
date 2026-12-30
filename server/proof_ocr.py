# -*- coding: utf-8 -*-
"""قراءة صورة إثبات التحويل (OCR) والتأكد من:
  - وجود عبارة تحويل زي «تم تحويل».
  - إن رقم المستلم (رقم محفظتك) ظاهر في الصورة.
يستخدم Tesseract (ara+eng). لو مش متسطّب، بيرجّع None (غير معروف) من غير ما يكسر أي حاجة.

تثبيت على السيرفر:
    apt-get install -y tesseract-ocr tesseract-ocr-ara
    /opt/master-topup/venv/bin/pip install pytesseract Pillow
"""
import re

from sms_parser import normalize_digits, normalize_phone, normalize_phone_digits_in

try:
    import pytesseract
    from PIL import Image
    _OK = True
except Exception:  # noqa: BLE001 — المكتبات ممكن تكون مش متسطّبة
    pytesseract = None
    Image = None
    _OK = False

# عبارات بتدل على إن التحويل تمّ (بعد تطبيع الأرقام وإزالة التطويل)
TRANSFER_HINTS = (
    "تم تحويل", "تم التحويل", "تم ارسال", "تم إرسال", "تم الدفع", "تم تحويل مبلغ",
    "حولت", "حوّلت", "حولت مبلغ", "transfer", "sent", "transferred", "payment successful",
)


def available():
    return _OK


def _clean(text):
    t = normalize_digits(text or "")
    t = t.replace("ـ", "")                       # شيل التطويل
    t = re.sub(r"[ \t]+", " ", t)
    return t


def ocr_text(path, timeout=25):
    """يرجّع نص الصورة، أو '' لو تعذّر."""
    if not _OK:
        return ""
    try:
        img = Image.open(path)
        try:
            img = img.convert("L")               # تدرّج رمادي بيحسّن القراءة
        except Exception:  # noqa: BLE001
            pass
        txt = pytesseract.image_to_string(img, lang="ara+eng", timeout=timeout)
        return txt or ""
    except Exception:  # noqa: BLE001 — أي فشل في OCR = غير معروف
        return ""


def verify(path, recipients, instapay=""):
    """بيرجّع (verified, snippet, reason):
       verified: True مؤكدة / False مقروءة بس مش مطابقة / None متعذّر القراءة أو OCR مش متاح.
       recipients: قائمة أرقام محفظتك (vodafone) المتوقّع ظهورها.
       instapay: عنوان إنستاباي (اختياري) — لو موجود بنقبل ظهوره كبديل للرقم."""
    if not _OK:
        return None, "", "OCR مش متاح على السيرفر"
    raw = ocr_text(path)
    if not raw.strip():
        return None, "", "تعذّر قراءة الصورة"
    text = _clean(raw)
    low = text.lower()
    snippet = re.sub(r"\s+", " ", text).strip()[:400]

    has_transfer = any(h.lower() in low for h in TRANSFER_HINTS)

    found_nums = set(n for n in normalize_phone_digits_in(text) if n)
    want = set(normalize_phone(r) for r in (recipients or []) if normalize_phone(r))
    num_ok = bool(want & found_nums)
    ipa_ok = bool(instapay) and instapay.strip().lower() in low

    recipient_ok = num_ok or ipa_ok

    if has_transfer and recipient_ok:
        return True, snippet, "تم العثور على «تم تحويل» ورقمك في الصورة"
    reasons = []
    if not has_transfer:
        reasons.append("مفيش عبارة «تم تحويل»")
    if not recipient_ok:
        reasons.append("رقمك مش ظاهر في الصورة" if want else "مفيش رقم مستلم متحدّد للمطابقة")
    return False, snippet, " و".join(reasons)
