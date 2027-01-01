"""سيرفر الشحن بالتحويل — الوسيط بين تطبيق العميل (Master) وتطبيق المدير.

العميل: يسجّل طلب (الطريقة + الرقم المحوَّل منه + المبلغ).
المدير: يبعت رسائل التحويل اللي بتوصل موبايله، والسيرفر يطابقها ويضيف الرصيد في SAS4.
"""
import base64
import hashlib
import logging
import os
import re
import requests
import sqlite3
import threading
import time
from datetime import datetime, timedelta
from typing import List, Optional

try:  # Python 3.9+
    from zoneinfo import ZoneInfo
except ImportError:  # Python 3.8
    try:
        from backports.zoneinfo import ZoneInfo
    except ImportError:  # آخر حل: توقيت القاهرة كفرق ثابت
        from datetime import timedelta, timezone as _tz

        def ZoneInfo(_name):  # noqa: N802
            return _tz(timedelta(hours=int(os.getenv("TZ_OFFSET_HOURS", "2"))))

from dotenv import load_dotenv
import json
import shutil

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Response, UploadFile
from fastapi.responses import FileResponse, HTMLResponse
from pydantic import BaseModel

from sas_client import SasAdmin, SasError, SasUserVerifier
from sms_parser import normalize_phone, parse_sms, sender_matches
import proof_ocr
from notif_ai import analyze as analyze_notification, shape_of

load_dotenv(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env"), interpolate=False)

SAS_HOST = os.getenv("SAS_HOST", "http://127.0.0.1")
MANAGER_KEY = os.getenv("MANAGER_KEY", "")
DB_PATH = os.getenv("DB_PATH", os.path.join(os.path.dirname(os.path.abspath(__file__)), "topup.db"))
WAIT_SECONDS = int(os.getenv("TOPUP_WAIT_SECONDS", "300"))       # مدة انتظار رسالة التحويل
PROOF_HOURS = int(os.getenv("PROOF_WINDOW_HOURS", "24"))          # مدة رفع صورة التحويل بعدها
PROOF_DIR = os.getenv("PROOF_DIR", os.path.join(os.path.dirname(os.path.abspath(__file__)), "proofs"))
os.makedirs(PROOF_DIR, exist_ok=True)
RELEASE_DIR = os.getenv("RELEASE_DIR", os.path.join(os.path.dirname(os.path.abspath(__file__)), "releases"))
os.makedirs(RELEASE_DIR, exist_ok=True)
ADDONS_ENABLED = os.getenv("ADDONS_ENABLED", "0") == "1"   # فعّلها بعد ما تجرب على مشترك تجريبي
ADDON_ENDPOINT = os.getenv("ADDON_ENDPOINT", "user/addon")
ADDON_CHARGE = os.getenv("ADDON_CHARGE", "withdraw")       # withdraw = السيرفر يخصم السعر | sas = SAS بيخصم لوحده
APPS = {"client": "تطبيق العميل (Master)", "manager": "تطبيق المدير"}
OPEN_STATUSES = ("pending", "awaiting_proof", "review")
SMS_WINDOW_MIN = int(os.getenv("SMS_MATCH_WINDOW_MINUTES", "120"))
MIN_AMOUNT = float(os.getenv("MIN_AMOUNT", "10"))
MAX_AMOUNT = float(os.getenv("MAX_AMOUNT", "20000"))
ALLOWED_SENDERS = [s.strip().lower() for s in os.getenv("ALLOWED_SMS_SENDERS", "").split(",") if s.strip()]
TZ = ZoneInfo(os.getenv("TZ_NAME", "Africa/Cairo"))
CURRENCY = os.getenv("CURRENCY", "ج.م")

PAY_INFO = {
    "vodafone": os.getenv("PAY_VODAFONE_NUMBER", ""),
    "instapay": os.getenv("PAY_INSTAPAY_ADDRESS", ""),
    "note": os.getenv("PAY_NOTE", "حوّل المبلغ الأول، وبعدها سجّل الطلب بنفس الرقم اللي حوّلت منه."),
    "min": MIN_AMOUNT,
    "max": MAX_AMOUNT,
    # التنبيه اللي بيظهر للعميل أول ما يسجّل طلب التحويل (المدير بيكتبه من الإعدادات) — {minutes} = المدة
    "timer_notice": "⏰ ابدأ عملية التحويل دلوقتي قبل ما الـ {minutes} دقايق يخلصوا، من نفس الرقم اللي كتبته وبنفس المبلغ بالظبط. "
                    "لو الوقت خلص قبل ما التحويل يوصل، هتحتاج ترفع صورة الإيصال وتستنى المراجعة.",
}

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("topup")


class _HideTokens(logging.Filter):
    """توكن بوت تيليجرام مايظهرش في اللوج (رسايل الأخطاء بتحتوي على رابط فيه التوكن)"""
    _re = re.compile(r"bot\d+:[A-Za-z0-9_-]{20,}")

    def filter(self, record):
        try:
            msg = record.getMessage()
            if "bot" in msg:
                record.msg, record.args = self._re.sub("bot***", msg), ()
        except Exception:  # noqa
            pass
        return True


log.addFilter(_HideTokens())

sas_admin = SasAdmin(SAS_HOST, os.getenv("SAS_ADMIN_USER", ""), os.getenv("SAS_ADMIN_PASS", ""),
                     os.getenv("SAS_DEPOSIT_ENDPOINT", "user/deposit"))
sas_users = SasUserVerifier(SAS_HOST)

app = FastAPI(title="Master Top-up Server")

# ---------------------------------------------------------------- DB
_db_lock = threading.RLock()
_db = sqlite3.connect(DB_PATH, check_same_thread=False)
_db.row_factory = sqlite3.Row
_db.executescript("""
CREATE TABLE IF NOT EXISTS requests(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT NOT NULL, sas_user_id TEXT,
  method TEXT NOT NULL, sender TEXT NOT NULL, amount REAL NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending',
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  sms_id INTEGER, note TEXT
);
CREATE TABLE IF NOT EXISTS sms(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  sender TEXT, body TEXT, received_at INTEGER, created_at INTEGER,
  method TEXT, amount REAL, phone TEXT, ref TEXT, template_id INTEGER,
  hash TEXT UNIQUE, status TEXT, request_id INTEGER, note TEXT
);
CREATE TABLE IF NOT EXISTS settings(
  key TEXT PRIMARY KEY, value TEXT, updated_at INTEGER
);
CREATE TABLE IF NOT EXISTS messages(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  target TEXT NOT NULL,            -- '*' للكل أو اسم المشترك
  title TEXT, body TEXT NOT NULL, level TEXT DEFAULT 'info',
  created_at INTEGER, expires_at INTEGER
);
CREATE TABLE IF NOT EXISTS message_acks(
  message_id INTEGER NOT NULL, username TEXT NOT NULL, seen_at INTEGER,
  PRIMARY KEY(message_id, username)
);
CREATE TABLE IF NOT EXISTS addon_orders(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT, sas_user_id TEXT, addon_id TEXT, addon_name TEXT, price REAL,
  status TEXT, note TEXT, created_at INTEGER
);
CREATE TABLE IF NOT EXISTS templates(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT, method TEXT NOT NULL, sender TEXT, template TEXT NOT NULL, created_at INTEGER
);
""")
for col in ("customer_name TEXT", "customer_phone TEXT", "proof_path TEXT", "proof_at INTEGER",
            # إضافة تلقائية بعد رفع الصورة + حكم المدير بعدها (ok / suspect)
            "auto_credited INTEGER", "verdict TEXT", "verdict_at INTEGER",
            "proof_verified INTEGER", "proof_ocr TEXT"):
    try:
        _db.execute(f"ALTER TABLE requests ADD COLUMN {col}")
    except sqlite3.OperationalError:
        pass
# الإشعارات بتتخزن في نفس جدول sms مع أعمدة زيادة
for col in ("source TEXT", "confidence REAL", "package TEXT", "shape TEXT", "amount_index INTEGER"):
    try:
        _db.execute(f"ALTER TABLE sms ADD COLUMN {col}")
    except sqlite3.OperationalError:
        pass
_db.execute("""CREATE TABLE IF NOT EXISTS charge_diag(
  id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER, job_id TEXT, mode TEXT, ok INTEGER, data TEXT)""")
_db.execute("""CREATE TABLE IF NOT EXISTS notif_shapes(
  shape TEXT PRIMARY KEY, method TEXT, amount_index INTEGER, incoming INTEGER, hits INTEGER, updated_at INTEGER)""")
_db.commit()


def q(sql, args=(), one=False, commit=False):
    with _db_lock:
        cur = _db.execute(sql, args)
        if commit:
            _db.commit()
            return cur.lastrowid
        rows = [dict(r) for r in cur.fetchall()]
        return (rows[0] if rows else None) if one else rows


def now() -> int:
    return int(time.time())


def fmt(ts):
    return datetime.fromtimestamp(ts, TZ).strftime("%Y-%m-%d %H:%M") if ts else None


METHOD_NAMES = {"vodafone": "فودافون كاش", "instapay": "إنستاباي"}
STATUS_NAMES = {
    "pending": "في انتظار تأكيد التحويل",
    "awaiting_proof": "لم يصل التأكيد — ارفع صورة التحويل",
    "review": "قيد المراجعة من الإدارة",
    "completed": "تمت إضافة الرصيد",
    "rejected": "مرفوض",
    "expired": "انتهت مدة الطلب",
    "failed": "تم التحويل — جاري الإضافة يدويًا",
    "cancelled": "ملغي",
}


def present_request(r):
    return {
        **r,
        "method_name": METHOD_NAMES.get(r["method"], r["method"]),
        "status_name": STATUS_NAMES.get(r["status"], r["status"]),
        "created": fmt(r["created_at"]),
        "updated": fmt(r["updated_at"]),
        "wait_until": r["created_at"] + WAIT_SECONDS if r["status"] == "pending" else None,
        "server_now": now(),
        "has_proof": bool(r.get("proof_path")),
        "proof_verified": (None if r.get("proof_verified") is None else bool(r.get("proof_verified"))),
        "proof_ocr": r.get("proof_ocr") or "",
        "auto_credited": bool(r.get("auto_credited")),
        "verdict": r.get("verdict"),
        "needs_review": bool(r.get("auto_credited")) and not r.get("verdict"),
        "evidence": _evidence(r.get("sms_id")),
        "proof_deadline": fmt(r["created_at"] + PROOF_HOURS * 3600) if r["status"] == "awaiting_proof" else None,
    }


def _evidence(sms_id):
    if not sms_id:
        return None
    n = q("SELECT sender, body, confidence, source FROM sms WHERE id=?", (sms_id,), one=True)
    if not n:
        return None
    return {"app": n["sender"], "text": n["body"], "confidence": n["confidence"], "source": n["source"] or "sms"}


def present_sms(s):
    return {**s, "received": fmt(s["received_at"]), "method_name": METHOD_NAMES.get(s["method"] or "", s["method"])}


def expire_old():
    t = now()
    # بعد 300 ثانية من غير رسالة تحويل: العميل يقدر يرفع صورة التحويل
    q("UPDATE requests SET status='awaiting_proof', updated_at=? WHERE status='pending' AND created_at < ?",
      (t, t - WAIT_SECONDS), commit=True)
    q("UPDATE requests SET status='expired', updated_at=? WHERE status='awaiting_proof' AND created_at < ?",
      (t, t - PROOF_HOURS * 3600), commit=True)


# ---------------------------------------------------------------- matching
_match_lock = threading.Lock()


def complete_request(req, sms_id=None, amount=None, by="auto"):
    amount = amount or req["amount"]
    comment = f"شحن {METHOD_NAMES.get(req['method'], req['method'])} من {req['sender']} — طلب #{req['id']} ({by})"
    try:
        sas_admin.deposit(req["username"], req["sas_user_id"], amount, comment)
    except SasError as e:
        log.error("deposit failed for request %s: %s", req["id"], e)
        q("UPDATE requests SET status='failed', sms_id=COALESCE(?, sms_id), note=?, updated_at=? WHERE id=?",
          (sms_id, str(e), now(), req["id"]), commit=True)
        return False, str(e)
    q("UPDATE requests SET status='completed', amount=?, sms_id=COALESCE(?, sms_id), note=?, updated_at=? WHERE id=?",
      (amount, sms_id, by, now(), req["id"]), commit=True)
    log.info("request %s completed: %s %s to %s", req["id"], amount, CURRENCY, req["username"])
    try:
        _wa_notify_deposit(req["username"], req["sas_user_id"], amount)
    except Exception as e:  # noqa: BLE001 — الإشعار ماينفعش يكسر الشحن
        log.error("wa deposit notify: %s", e)
    return True, None


def try_match():
    """يطابق الرسائل اللي لسه متطابقتش مع الطلبات المعلّقة."""
    with _match_lock:
        expire_old()
        # الرسالة لو اتأخرت ووصلت بعد المهلة أو بعد رفع الصورة، برضه بتأكد الطلب
        pending = q("SELECT * FROM requests WHERE status IN ('pending','awaiting_proof','review') ORDER BY created_at")
        if not pending:
            _match_notifications()   # إشعار متأخر ممكن يأكد طلب اتضاف تلقائي بعد الصورة
            return
        smss = q("SELECT * FROM sms WHERE status='unmatched' AND COALESCE(source,'sms')!='notification' AND received_at > ? ORDER BY received_at",
                 (now() - SMS_WINDOW_MIN * 60,))
        used = set()
        for s in smss:
            for r in pending:
                if r["id"] in used:
                    continue
                if s["method"] and s["method"] != r["method"]:
                    continue
                # المطابقة برقم المحوِّل (مش بالمبلغ) — العميل ممكن يكتب مبلغ غلط
                if not sender_matches(r["sender"], r["method"], s["phone"] or "", s["body"] or ""):
                    continue
                # التحويل لازم يكون بعد (أو قبل بقليل) تسجيل الطلب
                if s["received_at"] < r["created_at"] - SMS_WINDOW_MIN * 60:
                    continue
                used.add(r["id"])
                amt = float(s["amount"]) if s["amount"] is not None else None   # المبلغ الفعلي المحوَّل
                by = "auto"
                if amt is not None and abs(amt - float(r["amount"])) > 0.01:
                    by = "auto | العميل كتب %g والمحوَّل فعلاً %g" % (float(r["amount"]), amt)
                q("UPDATE sms SET status='matched', request_id=? WHERE id=?", (r["id"], s["id"]), commit=True)
                complete_request(r, sms_id=s["id"], amount=amt, by=by)
                break
        _match_notifications()


AUTO_CONFIDENCE = float(os.getenv("NOTIF_AUTO_CONFIDENCE", "0.75"))


def _auto_topup_on():
    """توجل رئيسي: الشحن التلقائي (إضافة الرصيد تلقائيًا) مفعّل ولا لأ. الافتراضي مفعّل."""
    row = q("SELECT value FROM settings WHERE key='auto_topup'", one=True)
    return True if not row or row["value"] is None else str(row["value"]).strip() in ("1", "true", "True", "on", "")


def _match_notifications():
    """مطابقة إشعارات المحفظة وإنستاباي مع الطلبات:
    - فودافون كاش: بالرقم اللي العميل كتبه قبل التحويل (لازم يطابق الرقم اللي في الإشعار) + المبلغ
    - إنستاباي: بالمبلغ بس (تحويل لحظي) — أقدم طلب معلّق بنفس المبلغ
    - لو التحليل مش متأكد أو الرقم مش موجود/مختلف → الطلب يروح «قيد المراجعة»"""
    # الإشعار ممكن يوصل متأخر (موبايل المدير كان من غير نت) — بنحسب المهلة من وقت وصوله للسيرفر،
    # وبنطابقه حتى مع الطلبات اللي العميل رفع لها صورة (قيد المراجعة) أو اللي مدتها خلصت
    notifs = q("SELECT * FROM sms WHERE source='notification' AND status IN ('unmatched','uncertain') "
               "AND (received_at > ? OR created_at > ?) ORDER BY received_at",
               (now() - SMS_WINDOW_MIN * 60, now() - SMS_WINDOW_MIN * 60))
    for n in notifs:
        if n["amount"] is None:
            continue
        # كل الطلبات في المهلة (من غير فلترة بالمبلغ) — العميل ممكن يكتب مبلغ غلط
        in_window = q("SELECT * FROM requests WHERE created_at BETWEEN ? AND ? AND ("
                      "status IN ('pending','awaiting_proof','expired') OR (status='review' AND sms_id IS NULL)) "
                      "ORDER BY created_at",
                      (n["received_at"] - SMS_WINDOW_MIN * 60, n["received_at"] + SMS_WINDOW_MIN * 60))
        phone = normalize_phone(n["phone"] or "")
        # (1) المطابقة بالرقم المحوِّل أولًا — بغض النظر عن المبلغ المكتوب. نشحن المبلغ الفعلي من الإشعار.
        #     (نفس الرقم = نفس التحويل حتى لو الطريقة مختلفة، زي AxisPay اللي بيستقبل فودافون كاش وإنستاباي)
        same_phone = [r for r in in_window if phone and normalize_phone(r["sender"]) == phone]
        # (2) احتياطي بالمبلغ (لإنستاباي اللحظي اللي مفيهوش رقم محوِّل، أو لو الرقم مش موجود)
        amt_match = [r for r in in_window if abs(float(r["amount"]) - float(n["amount"])) <= 0.01]
        cands = [r for r in amt_match if r["method"] == n["method"]]
        if not same_phone and not cands:
            # الطلب ممكن يكون اتضاف تلقائي بعد الصورة قبل ما الإشعار يوصل → الإشعار يأكده (بالرقم، المبلغ ممكن يختلف)
            auto = [r for r in q("SELECT * FROM requests WHERE status='completed' AND auto_credited=1 AND sms_id IS NULL "
                                 "AND created_at BETWEEN ? AND ? ORDER BY created_at",
                                 (n["received_at"] - SMS_WINDOW_MIN * 60, n["received_at"] + SMS_WINDOW_MIN * 60))
                    if phone and normalize_phone(r["sender"]) == phone]
            if auto and (n["confidence"] or 0) >= AUTO_CONFIDENCE:
                a = auto[0]
                q("UPDATE sms SET status='matched', request_id=? WHERE id=?", (a["id"], n["id"]), commit=True)
                q("UPDATE requests SET sms_id=?, verdict=COALESCE(verdict,'ok'), verdict_at=COALESCE(verdict_at,?), "
                  "note=? WHERE id=?", (n["id"], now(), (a.get("note") or "") + " | اتأكد بإشعار التحويل", a["id"]), commit=True)
            continue
        sure = (n["confidence"] or 0) >= AUTO_CONFIDENCE and n["status"] == "unmatched"
        credit = float(n["amount"])   # المبلغ الفعلي المحوَّل (مش المكتوب)
        if same_phone:
            target, ok = same_phone[0], sure
            why = f"ثقة التحليل {int((n['confidence'] or 0) * 100)}%"
        elif n["method"] == "instapay":
            target, ok = cands[0], sure
            why = f"ثقة التحليل {int((n['confidence'] or 0) * 100)}%"
        else:
            target, ok = cands[0], False
            why = (("رقم المحوِّل في الإشعار (" + phone + ") مختلف عن الرقم اللي العميل كتبه") if phone else
                   "الإشعار مفيهوش رقم المحوِّل")
        if ok and not _auto_topup_on():
            # الشحن التلقائي موقوف: الإشعار طابق بس بنسيبه للمراجعة اليدوية
            ok = False
            why = "الشحن التلقائي موقوف — طابق الإشعار، محتاج موافقة يدوية"
        diff = abs(float(target["amount"]) - credit) > 0.01
        if ok:
            by = "auto-notification"
            if diff:   # العميل كتب مبلغ غلط — نسجّل الفرق في النوت
                by = "auto-notification | العميل كتب %g والمحوَّل فعلاً %g" % (float(target["amount"]), credit)
            q("UPDATE sms SET status='matched', request_id=? WHERE id=?", (target["id"], n["id"]), commit=True)
            complete_request(target, sms_id=n["id"], amount=credit, by=by)   # المبلغ الفعلي
            # إضافة تلقائية ناجحة بمطابقة قوية (رقم المحوِّل مطابق أو إنستاباي + ثقة عالية) →
            # نتعلّم شكل الإشعار ومكان المبلغ فيه، فالمرة الجاية بنفس الشكل بتتقري بثقة 100% من غير
            # تدخل يدوي. (قبل كده التعلّم كان بس عند الموافقة اليدوية، فأشكال المحافظ كانت بتفضل ~85%.)
            try:
                _learn_from(n["id"], incoming=True)
            except Exception as e:  # noqa: BLE001 — التعلّم ميكسرش الشحن أبدًا
                log.warning("auto-learn shape: %s", e)
            continue
        note = "مراجعة: " + why
        if diff:
            note += " — المكتوب %g والمحوَّل فعلاً %g" % (float(target["amount"]), credit)
        q("UPDATE requests SET status='review', sms_id=?, note=?, updated_at=? WHERE id=?",
          (n["id"], note, now(), target["id"]), commit=True)
        q("UPDATE sms SET status='review', request_id=? WHERE id=?", (target["id"], n["id"]), commit=True)


def client_user(authorization: str = Header(default="")):
    token = (authorization[7:] if authorization.startswith("Bearer ") else authorization).strip()
    if not token:
        raise HTTPException(401, "سجّل دخول الأول")
    try:
        u = sas_users.verify(token)
    except SasError as e:
        raise HTTPException(503, str(e))
    if not u:
        raise HTTPException(401, "انتهت الجلسة، سجّل دخول تاني")
    return u


def manager_auth(x_manager_key: str = Header(default="")):
    if not MANAGER_KEY or x_manager_key != MANAGER_KEY:
        raise HTTPException(401, "مفتاح المدير غير صحيح")
    return True


# ---------------------------------------------------------------- client API
class TopupIn(BaseModel):
    method: str
    sender: str
    amount: float


PAY_KEYS = ("vodafone", "instapay", "note", "timer_notice")


def current_pay_info():
    """بيانات التحويل: اللي المدير غيّرها من التطبيق، وإلا القيم اللي في .env"""
    info = dict(PAY_INFO)
    updated = None
    for row in q("SELECT * FROM settings WHERE key IN ('pay_vodafone','pay_instapay','pay_note','pay_timer_notice',"
                 "'pay_max_vodafone','pay_max_instapay')"):
        if row["key"] == "pay_timer_notice" and not (row["value"] or "").strip():
            continue   # فاضي = التنبيه الافتراضي
        info[row["key"][4:]] = row["value"] or ""
        updated = max(updated or 0, row["updated_at"] or 0)
    # أقصى مبلغ لكل طريقة (المدير بيحدده من الإعدادات)، وإلا MAX_AMOUNT
    for m in ("vodafone", "instapay"):
        try:
            v = float(info.get(f"max_{m}") or 0)
        except (TypeError, ValueError):
            v = 0
        info[f"max_{m}"] = v if v > 0 else MAX_AMOUNT
    info["max"] = max(info["max_vodafone"], info["max_instapay"])
    info.update({"currency": CURRENCY, "wait_seconds": WAIT_SECONDS, "updated": fmt(updated)})
    return info


@app.get("/api/payment-info")
def payment_info(response: Response):
    response.headers["Cache-Control"] = "no-store"
    return current_pay_info()


@app.post("/api/topup")
def create_topup(body: TopupIn, user=Depends(client_user)):
    method = body.method.strip().lower()
    if method not in METHOD_NAMES:
        raise HTTPException(400, "طريقة الدفع غير معروفة")
    pay = current_pay_info()
    mx = pay.get(f"max_{method}") or MAX_AMOUNT
    if not (MIN_AMOUNT <= body.amount <= mx):
        raise HTTPException(400, f"المبلغ لازم يكون بين {MIN_AMOUNT:g} و {mx:g} {CURRENCY}")
    sender = body.sender.strip()
    own_numbers = {normalize_phone(pay.get("vodafone") or "")} - {""}
    own_ipa = (pay.get("instapay") or "").strip().lower()
    wrong_number = "خطأ في الرقم، برجاء إدخال رقمك الذي تريد التحويل منه"
    if normalize_phone(sender) and normalize_phone(sender) in own_numbers:
        raise HTTPException(400, wrong_number)
    if own_ipa and sender.lower() in (own_ipa, own_ipa.split("@")[0]):
        raise HTTPException(400, wrong_number)
    if method == "vodafone":
        sender = normalize_phone(sender)
        if not sender:
            raise HTTPException(400, "اكتب رقم فودافون كاش اللي هتحوّل منه صح (11 رقم)")
    elif len(sender) < 3:
        raise HTTPException(400, "اكتب رقم الموبايل أو عنوان إنستاباي اللي هتحوّل منه")

    expire_old()
    marks = ",".join("?" * len(OPEN_STATUSES))
    if q(f"SELECT id FROM requests WHERE username=? AND status IN ({marks})", (user["username"], *OPEN_STATUSES), one=True):
        raise HTTPException(409, "عندك طلب لسه مفتوح. كمّله أو الغيه الأول")
    other = q(f"SELECT id FROM requests WHERE status IN ({marks}) AND lower(sender)=lower(?) AND username<>?",
              (*OPEN_STATUSES, sender, user["username"]), one=True)
    if other:
        raise HTTPException(409, "الرقم ده عليه طلب تاني قيد المراجعة، كلّم الدعم")

    name, phone = user.get("name") or "", user.get("phone") or ""
    if not name or not phone:
        try:
            for u in load_users():
                if str(u["username"]).lower() == user["username"].lower():
                    name = name or (u.get("name") or "")
                    phone = phone or (u.get("phone") or "")
                    break
        except Exception:
            pass

    rid = q("INSERT INTO requests(username, sas_user_id, method, sender, amount, created_at, updated_at, customer_name, customer_phone) "
            "VALUES(?,?,?,?,?,?,?,?,?)",
            (user["username"], str(user["id"]) if user["id"] else None, method, sender, round(body.amount, 2), now(), now(),
             name, phone), commit=True)
    log.info("new request %s: %s %s %s from %s", rid, user["username"], method, body.amount, sender)
    try_match()  # لو رسالة التحويل وصلت قبل الطلب
    return present_request(q("SELECT * FROM requests WHERE id=?", (rid,), one=True))


@app.get("/api/topup")
def my_topups(user=Depends(client_user)):
    expire_old()
    rows = q("SELECT * FROM requests WHERE username=? ORDER BY id DESC LIMIT 20", (user["username"],))
    return {"data": [present_request(r) for r in rows]}


@app.delete("/api/topup/{rid}")
def cancel_topup(rid: int, user=Depends(client_user)):
    r = q("SELECT * FROM requests WHERE id=? AND username=?", (rid, user["username"]), one=True)
    if not r:
        raise HTTPException(404, "الطلب مش موجود")
    if r["status"] not in ("pending", "awaiting_proof"):
        raise HTTPException(400, "الطلب ده مينفعش يتلغي")
    q("UPDATE requests SET status='cancelled', updated_at=? WHERE id=?", (now(), rid), commit=True)
    return {"ok": True}


class ProofIn(BaseModel):
    image_base64: str


@app.post("/api/topup/{rid}/proof")
def upload_proof(rid: int, body: ProofIn, user=Depends(client_user)):
    """بعد انتهاء مهلة الـ 300 ثانية: العميل يرفع صورة التحويل وتروح للمدير يراجعها."""
    expire_old()
    r = q("SELECT * FROM requests WHERE id=? AND username=?", (rid, user["username"]), one=True)
    if not r:
        raise HTTPException(404, "الطلب مش موجود")
    if r["status"] == "pending":
        raise HTTPException(400, "استنى لحد ما مهلة التأكيد التلقائي تخلص")
    if r["status"] not in ("awaiting_proof", "review"):
        raise HTTPException(400, "الطلب ده مينفعش يترفعله صورة")
    try:
        data = base64.b64decode(body.image_base64.split(",")[-1], validate=False)
    except Exception:
        raise HTTPException(400, "الصورة مش سليمة")
    if len(data) > 6 * 1024 * 1024:
        raise HTTPException(400, "الصورة كبيرة قوي (أقصى حاجة 6 ميجا)")
    ext = "jpg" if data[:3] == b"\xff\xd8\xff" else "png" if data[:8] == b"\x89PNG\r\n\x1a\n" else \
        "webp" if data[8:12] == b"WEBP" else None
    if not ext:
        raise HTTPException(400, "لازم تكون صورة (JPG أو PNG)")
    path = os.path.join(PROOF_DIR, f"{rid}.{ext}")
    with open(path, "wb") as f:
        f.write(data)
    # قراءة الصورة (OCR) والتأكد من «تم تحويل» + رقم المستلم (رقم محفظتك)
    pverified, pocr = None, ""
    try:
        prow = {x["key"]: x["value"] for x in
                q("SELECT key, value FROM settings WHERE key IN ('pay_vodafone','pay_instapay')")}
        recips = [prow.get("pay_vodafone") or PAY.get("vodafone") or ""]
        ipa = prow.get("pay_instapay") or PAY.get("instapay") or ""
        v, _snip, reason = proof_ocr.verify(path, recips, instapay=ipa)
        pverified = (1 if v else 0) if v is not None else None
        pocr = ((("✔ " if v else "✖ ") + reason) if v is not None else reason)[:300]
    except Exception as _e:  # noqa: BLE001 — فشل OCR ماينفعش يكسر رفع الصورة
        log.warning("proof ocr: %s", _e)
    q("UPDATE requests SET status='review', proof_path=?, proof_at=?, proof_verified=?, proof_ocr=?, updated_at=? WHERE id=?",
      (path, now(), pverified, pocr, now(), rid), commit=True)
    log.info("proof uploaded for request %s (verified=%s)", rid, pverified)
    return present_request(q("SELECT * FROM requests WHERE id=?", (rid,), one=True))


@app.get("/api/manager/requests/{rid}/proof", dependencies=[Depends(manager_auth)])
def get_proof(rid: int):
    r = q("SELECT proof_path FROM requests WHERE id=?", (rid,), one=True)
    if not r or not r["proof_path"] or not os.path.exists(r["proof_path"]):
        raise HTTPException(404, "مفيش صورة للطلب ده")
    return FileResponse(r["proof_path"])


# ---------------------------------------------------------------- الرسائل المنبثقة للعملاء
def purge_messages():
    t = now()
    with _db_lock:
        _db.execute("DELETE FROM message_acks WHERE message_id IN (SELECT id FROM messages WHERE expires_at < ?)", (t,))
        _db.execute("DELETE FROM messages WHERE expires_at < ?", (t,))
        _db.commit()


@app.get("/api/messages")
def my_messages(response: Response, user=Depends(client_user)):
    """الرسائل اللي لسه العميل مشافهاش (مرة واحدة بس)."""
    response.headers["Cache-Control"] = "no-store"
    purge_messages()
    rows = q("SELECT m.id, m.title, m.body, m.level, m.created_at FROM messages m "
             "WHERE (m.target='*' OR lower(m.target)=lower(?)) "
             "AND NOT EXISTS (SELECT 1 FROM message_acks a WHERE a.message_id=m.id AND lower(a.username)=lower(?)) "
             "ORDER BY m.id", (user["username"], user["username"]))
    return {"data": [{**r, "created": fmt(r["created_at"])} for r in rows]}


@app.post("/api/messages/{mid}/seen")
def message_seen(mid: int, user=Depends(client_user)):
    """العميل قفل الرسالة: متظهرش تاني. ولو كانت ليه هو بس، تتمسح نهائيًا."""
    m = q("SELECT * FROM messages WHERE id=?", (mid,), one=True)
    if not m:
        return {"ok": True}
    if m["target"] != "*" and m["target"].lower() == user["username"].lower():
        q("DELETE FROM messages WHERE id=?", (mid,), commit=True)
        q("DELETE FROM message_acks WHERE message_id=?", (mid,), commit=True)
    else:
        q("INSERT OR IGNORE INTO message_acks(message_id, username, seen_at) VALUES(?,?,?)",
          (mid, user["username"], now()), commit=True)
    return {"ok": True}


# ---------------------------------------------------------------- الباقات الإضافية للعميل (extended)
def _client_uid(user):
    uid = user.get("id")
    if not uid:
        uid = sas_or_502(sas_admin.find_user_id, user["username"])
    if not uid:
        raise HTTPException(404, "مش لاقيين حسابك في SAS")
    return int(uid)


@app.get("/api/extensions")
def client_extensions(response: Response, user=Depends(client_user)):
    """الباقات الإضافية المتاحة للعميل + رصيده (من SAS بصلاحية الإدارة)."""
    response.headers["Cache-Control"] = "no-store"
    uid = _client_uid(user)
    return {"data": user_extensions(uid)["data"], "balance": _user_balance(uid)}


class ClientExtIn(BaseModel):
    extension_id: int


@app.post("/api/extensions/buy")
def client_buy_extension(body: ClientExtIn, user=Depends(client_user)):
    """شراء باقة إضافية من رصيد العميل — نفس طلب لوحة SAS بالظبط:
    user/extend {user_id, profile_id: <الباقة الإضافية>, method: user_balance, transaction_id}"""
    import uuid as _uuid
    uid = _client_uid(user)
    ext = next((e for e in user_extensions(uid)["data"] if str(e["id"]) == str(body.extension_id)), None)
    if not ext:
        raise HTTPException(400, "الباقة دي مش متاحة لاشتراكك")
    bal = _user_balance(uid)
    price = ext.get("price")
    if price is not None and bal < price:
        raise HTTPException(400, f"رصيدك {bal:g} {CURRENCY} مش كفاية — سعر الباقة {price:g} {CURRENCY}")
    res = sas_or_502(sas_admin.call, "POST", "user/extend",
                     {"user_id": uid, "profile_id": ext["id"], "method": "user_balance",
                      "transaction_id": _uuid.uuid4().hex}, "الباقة الإضافية")
    _cache.pop(f"ov:{uid}", None)
    log.info("client %s bought extension %s (%s)", user["username"], ext["id"], ext.get("name"))
    return {"ok": True, "name": ext.get("name"), "price": price, "message": res.get("message") if isinstance(res, dict) else None}


# ---------------------------------------------------------------- manager API
class SmsIn(BaseModel):
    sender: str = ""
    body: str
    received_at: Optional[int] = None  # milliseconds


class ApproveIn(BaseModel):
    amount: Optional[float] = None


class RejectIn(BaseModel):
    note: Optional[str] = None


class PayInfoIn(BaseModel):
    vodafone: str = ""
    instapay: str = ""
    note: str = ""
    timer_notice: Optional[str] = None
    max_vodafone: Optional[float] = None   # أقصى مبلغ للتحويل الواحد
    max_instapay: Optional[float] = None


class MessageIn(BaseModel):
    target: str = "*"          # "*" = كل المشتركين، أو اسم مشترك
    title: str = ""
    body: str
    level: str = "info"        # info | warning | maintenance
    expires_hours: float = 24


class TemplateIn(BaseModel):
    name: str = ""
    method: str
    sender: str = ""
    template: str


@app.get("/api/manager/ping", dependencies=[Depends(manager_auth)])
def ping():
    try:
        sas_admin.login()
        return {"ok": True, "sas": True}
    except SasError as e:
        return {"ok": True, "sas": False, "error": str(e)}


class NotifIn(BaseModel):
    package: str = ""
    app_name: str = ""
    method: str
    title: str = ""
    text: str = ""
    posted_at: Optional[int] = None  # milliseconds


@app.post("/api/manager/notification", dependencies=[Depends(manager_auth)])
def ingest_notification(nf: NotifIn):
    method = nf.method if nf.method in METHOD_NAMES else None
    body = "\n".join(x for x in (nf.title.strip(), nf.text.strip()) if x)
    if not body or not method:
        return {"status": "ignored"}
    received = int(nf.posted_at / 1000) if nf.posted_at else now()
    learned = q("SELECT * FROM notif_shapes WHERE shape=?", (shape_of(body),), one=True)
    a = analyze_notification(nf.title, nf.text, method, learned)
    if a["amount"] is None or a.get("outgoing") or (not a["incoming"] and a["confidence"] >= 1.0):
        status = "ignored"          # مفيش مبلغ، أو صادر، أو شكل متعلَّم إنه مش تحويل
    elif a["incoming"] and a["confidence"] >= AUTO_CONFIDENCE:
        status = "unmatched"
    else:
        status = "uncertain"
    h = hashlib.sha256(f"notif|{nf.package}|{body}|{received // 60}".encode()).hexdigest()
    try:
        sid = q("INSERT INTO sms(sender, body, received_at, created_at, method, amount, phone, ref, template_id, hash, status, note, "
                "source, confidence, package, shape, amount_index) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (nf.app_name or nf.package, body, received, now(), method, a["amount"], a["phone"], None, None, h, status,
                 a["reason"], "notification", a["confidence"], nf.package, a["shape"], a["amount_index"]), commit=True)
    except sqlite3.IntegrityError:
        return {"status": "duplicate", "analysis": a}
    if status != "ignored":
        try_match()
    row = q("SELECT * FROM sms WHERE id=?", (sid,), one=True)
    return {"status": row["status"], "request_id": row["request_id"], "analysis": a}


def _learn_from(sms_id, incoming=True):
    n = q("SELECT * FROM sms WHERE id=? AND source='notification'", (sms_id,), one=True) if sms_id else None
    if not n or not n.get("shape"):
        return
    q("INSERT INTO notif_shapes(shape, method, amount_index, incoming, hits, updated_at) VALUES(?,?,?,?,1,?) "
      "ON CONFLICT(shape) DO UPDATE SET amount_index=excluded.amount_index, incoming=excluded.incoming, "
      "hits=notif_shapes.hits+1, updated_at=excluded.updated_at",
      (n["shape"], n["method"], n["amount_index"], 1 if incoming else 0, now()), commit=True)


@app.post("/api/manager/notifications/{nid}/undo-not-transfer", dependencies=[Depends(manager_auth)])
def notification_undo_not_transfer(nid: int):
    """رجوع في «مش تحويل»: الإشعار يرجع للمطابقة والتحليل ينسى إن الشكل ده مش تحويل"""
    n = q("SELECT * FROM sms WHERE id=? AND source='notification'", (nid,), one=True)
    if not n:
        raise HTTPException(404, "الإشعار مش موجود")
    if n.get("shape"):
        q("DELETE FROM notif_shapes WHERE shape=? AND incoming=0", (n["shape"],), commit=True)
    q("UPDATE sms SET status=?, note=? WHERE id=?",
      ("unmatched" if (n.get("confidence") or 0) >= AUTO_CONFIDENCE else "uncertain", "رجوع من «مش تحويل»", nid), commit=True)
    try_match()
    row = q("SELECT * FROM sms WHERE id=?", (nid,), one=True)
    return {"ok": True, "status": row["status"], "request_id": row["request_id"]}


@app.post("/api/manager/notifications/{nid}/not-transfer", dependencies=[Depends(manager_auth)])
def notification_not_transfer(nid: int):
    """المدير بيعلّم إن الإشعار ده مش تحويل وارد — والتحليل بيتعلم الشكل ده."""
    _learn_from(nid, incoming=False)
    q("UPDATE sms SET status='ignored', note='المدير: مش تحويل' WHERE id=?", (nid,), commit=True)
    return {"ok": True}


@app.post("/api/manager/sms", dependencies=[Depends(manager_auth)])
def ingest_sms(s: SmsIn):
    if ALLOWED_SENDERS and not any(a in s.sender.lower() for a in ALLOWED_SENDERS):
        return {"status": "ignored", "reason": "المرسل مش من الجهات المسموحة"}
    received = int(s.received_at / 1000) if s.received_at else now()
    templates = q("SELECT * FROM templates")
    p = parse_sms(s.sender, s.body, templates)
    h = hashlib.sha256(f"{p.get('ref') or ''}|{s.sender}|{s.body.strip()}".encode()).hexdigest()
    status = "unmatched" if p["incoming"] else "ignored"
    try:
        sid = q("INSERT INTO sms(sender, body, received_at, created_at, method, amount, phone, ref, template_id, hash, status, note) "
                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                (s.sender, s.body, received, now(), p["method"], p["amount"], p["phone"], p["ref"], p["template_id"], h,
                 status, None if p["incoming"] else p["reason"]), commit=True)
    except sqlite3.IntegrityError:
        return {"status": "duplicate", "parsed": p}
    if p["incoming"]:
        try_match()
    row = q("SELECT * FROM sms WHERE id=?", (sid,), one=True)
    return {"status": row["status"], "request_id": row["request_id"], "parsed": p}


class ParseIn(BaseModel):
    sender: str = ""
    body: str
    template: Optional[str] = None
    method: Optional[str] = None


@app.post("/api/manager/parse", dependencies=[Depends(manager_auth)])
def test_parse(s: ParseIn):
    """تجربة رسالة — ولو اتبعت قالب، بيتجرب القالب ده لوحده قبل حفظه."""
    if s.template:
        templates = [{"id": 0, "method": s.method or "vodafone", "sender": "", "template": s.template}]
        r = parse_sms(s.sender, s.body, templates)
        r["template_matched"] = r.get("template_id") == 0
        return r
    return parse_sms(s.sender, s.body, q("SELECT * FROM templates"))


@app.get("/api/manager/requests", dependencies=[Depends(manager_auth)])
def list_requests(status: Optional[str] = None):
    expire_old()
    if status:
        rows = q("SELECT * FROM requests WHERE status=? ORDER BY id DESC LIMIT 200", (status,))
    else:
        rows = q("SELECT * FROM requests ORDER BY CASE WHEN status='completed' AND auto_credited=1 AND verdict IS NULL THEN 0 "
                 "WHEN status='review' THEN 1 WHEN status='failed' THEN 2 WHEN status='pending' THEN 3 "
                 "WHEN status='awaiting_proof' THEN 4 ELSE 5 END, id DESC LIMIT 200")
    return {"data": [present_request(r) for r in rows]}


@app.post("/api/manager/requests/{rid}/approve", dependencies=[Depends(manager_auth)])
def approve(rid: int, body: ApproveIn):
    r = q("SELECT * FROM requests WHERE id=?", (rid,), one=True)
    if not r:
        raise HTTPException(404, "الطلب مش موجود")
    if r["status"] == "completed":
        raise HTTPException(400, "الطلب ده اتضاف قبل كده")
    ok, err = complete_request(r, amount=body.amount, by="manual-proof" if r.get("proof_path") else "manual")
    if not ok:
        raise HTTPException(502, err)
    if r.get("sms_id") and (body.amount is None or abs(float(body.amount) - float(r["amount"])) <= 0.01):
        _learn_from(r["sms_id"], incoming=True)
        q("UPDATE sms SET status='matched' WHERE id=?", (r["sms_id"],), commit=True)
    return present_request(q("SELECT * FROM requests WHERE id=?", (rid,), one=True))


@app.post("/api/manager/requests/{rid}/reject", dependencies=[Depends(manager_auth)])
def reject(rid: int, body: RejectIn):
    q("UPDATE requests SET status='rejected', note=?, updated_at=? WHERE id=? AND status IN ('pending','awaiting_proof','review','failed')",
      (body.note, now(), rid), commit=True)
    return present_request(q("SELECT * FROM requests WHERE id=?", (rid,), one=True))


@app.get("/api/manager/pending-count", dependencies=[Depends(manager_auth)])
def pending_count():
    """عدد الطلبات اللي مستنية موافقة المدير (للإشعار والرقم اللي على أيقونة البرنامج)."""
    expire_old()
    rows = q("SELECT id, username, amount, method FROM requests WHERE status IN ('review','failed') "
             "OR (status='awaiting_proof' AND proof_path IS NOT NULL) "
             "OR (status='completed' AND auto_credited=1 AND verdict IS NULL) ORDER BY id DESC")
    last = rows[0] if rows else None
    out = {"count": len(rows), "last_id": last["id"] if last else 0,
           "last": f"{last['username']} — {last['amount']:g} {CURRENCY} ({METHOD_NAMES.get(last['method'], last['method'])})" if last else ""}
    try:   # تذاكر الدعم: جديدة أو فيها رد جديد من المشترك (حتى لو قديمة)
        out.update(_tickets_unread())
    except Exception as e:  # noqa
        log.warning("tickets count: %s", e)
    # إشعارات تحويل البرنامج شاكك فيها (أو تحويل وصل ومفيش طلب مطابق)
    sus = q("SELECT id, amount, sender FROM sms WHERE source='notification' AND status IN ('uncertain','unmatched') "
            "AND created_at > ? ORDER BY id DESC", (now() - 24 * 3600,))
    out.update(suspect=len(sus), suspect_last_id=sus[0]["id"] if sus else 0,
               suspect_last=f"{sus[0]['amount'] or 0:g} {CURRENCY} — {sus[0]['sender'] or ''}" if sus else "")
    try:   # تنبيه خطوط WE (قرب الخلوص / الرصيد مش كفاية)
        a = _we_state().get("alert")
        # we_data: بيتغيّر بس لما بيانات الخط تتحدّث بأرقام جديدة — المدير لو مسح الإشعار مايرجعش غير لما يتغيّر
        _q = _we_state().get("quota") or {}
        out["we_data"] = "%s|%s" % (_q.get("remaining_gb"), _we_state().get("balance"))
        if a:
            sent = (_we_state().get("alert_sent") or {}).get("at", 0)
            out.update(we=1, we_sig=f"{a['level']}|{a['title']}|{sent}", we_title=a["title"], we_text=a["text"],
                       we_level=a["level"])
        else:
            pa = _we_plan_state()
            if pa.get("title"):
                out.update(we=1, we_sig=f"plan|{pa['key']}|{pa.get('sent_at', 0)}", we_title=pa["title"],
                           we_text=pa["text"], we_level=pa.get("level", "info"))
            else:
                out.update(we=0, we_sig="")
    except Exception as e:  # noqa
        log.warning("we alert: %s", e)
    try:   # تنبيه الشحن الآلي (كمبيوتر الشحن مش متصل / الشحن فشل)
        out.update(_ag_pending())
    except Exception as e:  # noqa
        log.warning("agent alert: %s", e)
    try:   # تنبيه إشارة أجهزة Ubiquiti
        out.update(_sig_pending())
    except Exception as e:  # noqa
        log.warning("signal alert: %s", e)
    return out


@app.get("/api/manager/sms", dependencies=[Depends(manager_auth)])
def list_sms():
    return {"data": [present_sms(s) for s in q("SELECT * FROM sms ORDER BY id DESC LIMIT 200")]}


@app.get("/api/manager/payment-info", dependencies=[Depends(manager_auth)])
def get_pay_info():
    return current_pay_info()


@app.post("/api/manager/payment-info", dependencies=[Depends(manager_auth)])
def set_pay_info(body: PayInfoIn):
    vf = body.vodafone.strip()
    if vf and not normalize_phone(vf):
        raise HTTPException(400, "رقم فودافون كاش مش صحيح (11 رقم)")
    values = {"vodafone": normalize_phone(vf) if vf else "", "instapay": body.instapay.strip(), "note": body.note.strip()}
    if body.timer_notice is not None:
        values["timer_notice"] = body.timer_notice.strip()
    for m in ("vodafone", "instapay"):
        v = getattr(body, f"max_{m}")
        if v is not None:
            if v < MIN_AMOUNT or v > 1000000:
                raise HTTPException(400, f"أقصى مبلغ لازم يكون من {MIN_AMOUNT:g} لحد 1000000")
            values[f"max_{m}"] = f"{v:g}"
    if not values["vodafone"] and not values["instapay"]:
        raise HTTPException(400, "لازم تكتب رقم فودافون كاش أو عنوان إنستاباي على الأقل")
    for k, v in values.items():
        q("INSERT INTO settings(key, value, updated_at) VALUES(?,?,?) "
          "ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
          (f"pay_{k}", v, now()), commit=True)
    log.info("payment info updated: %s", values)
    return current_pay_info()


# ---------------------------------------------------------------- المشتركين والبروفيلات
_cache = {}
_cache_lock = threading.Lock()


def cached(key, ttl, fn, refresh=False):
    with _cache_lock:
        c = _cache.get(key)
        if c and not refresh and c[0] > time.time():
            return c[1]
    val = fn()
    with _cache_lock:
        _cache[key] = (time.time() + ttl, val)
    return val


def _first(d, *keys):
    for k in keys:
        cur = d
        for part in k.split("."):
            cur = cur.get(part) if isinstance(cur, dict) else None
        if cur not in (None, ""):
            return cur
    return None


def norm_profile(p):
    return {
        "id": _first(p, "id", "profile_id"),
        "name": _first(p, "name", "profile_name") or "-",
        "price": _first(p, "price", "unit_price", "cost"),
        "type": _first(p, "type", "service_type"),
        "speed": _first(p, "speed", "downrate", "download_rate", "rate_limit"),
        "traffic": _first(p, "traffic", "traffic_limit", "quota"),
        "duration": _first(p, "duration", "expiration_value", "expiration_amount"),
        "enabled": _first(p, "enabled", "status"),
    }


def norm_user(u, profiles_by_id):
    pid = _first(u, "profile_id", "profile_details.id", "profile.id")
    pname = _first(u, "profile_details.name", "profile_name", "profile.name") or \
        (profiles_by_id.get(str(pid), {}).get("name") if pid is not None else None)
    name = " ".join(x for x in [_first(u, "firstname") or "", _first(u, "lastname") or ""] if x).strip()
    return {
        "id": _first(u, "id"),
        "username": _first(u, "username") or "-",
        "name": name or _first(u, "name"),
        "profile_id": pid,
        "profile_name": pname or "-",
        "expiration": _first(u, "expiration"),
        "remaining_days": _first(u, "remaining_days"),
        "balance": _first(u, "balance"),
        "phone": _first(u, "phone", "mobile"),
        "parent": _first(u, "parent_username", "parent_details.username"),
        "enabled": _first(u, "enabled"),
        "online": _first(u, "online_status", "online"),
        "mac": _first(u, "mac", "mac_address"),
        "ip": _first(u, "static_ip", "framedipaddress"),
        "available_traffic": _first(u, "available_traffic"),   # بايت، null = غير محدود
        "debt_days": _first(u, "debt_days"),
        "traffic_limited": (profiles_by_id.get(str(pid), {}) if pid is not None else {}).get("traffic_limited"),
    }


_EXP_UNITS = {0: "يوم", 1: "شهر", 2: "ساعة", 3: "دقيقة"}   # زي لوحة SAS: profileExpiryResolver


def _profile_full(p):
    """الباقة بالسعر والحجم والمدة: جدول index/profile + تفاصيل profile/{id}"""
    pid = _first(p, "id", "profile_id")
    d = {}
    try:
        d = _profile_details(pid) or {}
    except Exception:  # noqa
        d = {}
    row = dict(p)
    for k, v in d.items():
        if row.get(k) in (None, ""):
            row[k] = v
    n = norm_profile(row)
    mb = _num(row.get("traffic_amount"))
    if n["traffic"] is None and mb:
        n["traffic"] = (f"{mb / 1024:g} GB" if mb >= 1024 else f"{mb:g} MB")
    amt = _num(row.get("expiration_amount"))
    if amt:
        n["duration"] = f"{amt:g} {_EXP_UNITS.get(int(_num(row.get('expiration_unit')) or 0), 'يوم')}"
    rate = _num(row.get("downrate"))
    n["speed"] = f"{rate:g}" if rate else None
    n["visible"] = str(row.get("available_ucp")) == "1"   # ظاهرة للعميل في برنامجه
    # الباقة محدودة بكمية تحميل؟ (limit_traffic في فورم الباقة) — غير المحدودة بتنتهي بالأيام بس
    n["traffic_limited"] = str(row.get("limit_traffic")).lower() in ("1", "true") and bool(mb)
    if n["price"] is not None:
        try:
            n["price"] = round(float(n["price"]) * (1 + float(_num(row.get("vat")) or 0)), 2)
        except (TypeError, ValueError):
            pass
    return n


def load_profiles(refresh=False):
    def fn():
        if refresh:
            _cache.pop("all_profiles", None)
        rows = _all_profiles()
        # من غير الـ Extension (type 3) — دي بتظهر في "خدمة إضافية"
        rows = [r for r in rows if str(_first(r, "type")) != "3"]
        return [_profile_full(r) for r in rows]
    return cached("profiles", 300, fn, refresh)


def load_users(refresh=False):
    def fn():
        try:
            by_id = {str(p["id"]): p for p in load_profiles()}
        except SasError:
            by_id = {}
        return [norm_user(u, by_id) for u in sas_admin.list_users()]
    return cached("users", 60, fn, refresh)


@app.get("/api/manager/users", dependencies=[Depends(manager_auth)])
def manager_users(refresh: bool = False):
    try:
        users = load_users(refresh)
    except SasError as e:
        raise HTTPException(502, str(e))
    return {"data": users, "total": len(users)}


@app.get("/api/manager/profiles", dependencies=[Depends(manager_auth)])
def manager_profiles(refresh: bool = False):
    try:
        profiles = load_profiles(refresh)
    except SasError as e:
        raise HTTPException(502, str(e))
    counts = {}
    try:
        for u in load_users(refresh):
            k = str(u["profile_id"]) if u["profile_id"] is not None else u["profile_name"]
            counts[k] = counts.get(k, 0) + 1
    except SasError:
        pass
    for p in profiles:
        p["users_count"] = counts.get(str(p["id"]), counts.get(p["name"], 0))
    return {"data": profiles, "total": len(profiles)}


class ProfileIn(BaseModel):
    fields: dict
    base_id: Optional[int] = None


_PROFILE_SKIP = {"id", "created_at", "updated_at", "deleted_at", "created_by"}


def _drop_profile_caches(pid=None):
    for k in ("profiles", "all_profiles", "users"):
        _cache.pop(k, None)
    if pid is not None:
        _cache.pop(f"prof:{pid}", None)


@app.get("/api/manager/profiles/{pid}", dependencies=[Depends(manager_auth)])
def profile_get(pid: int):
    status, j = sas_or_502(sas_admin.request, "GET", f"profile/{pid}")
    if status >= 400:
        raise HTTPException(502, f"SAS رد بخطأ ({status})")
    return {"data": _data(j)}


@app.put("/api/manager/profiles/{pid}", dependencies=[Depends(manager_auth)])
def profile_update(pid: int, body: ProfileIn):
    """تعديل الباقة: بنبعت بيانات الباقة كاملة زي فورم لوحة SAS بعد تعديل الحقول المطلوبة."""
    status, j = sas_or_502(sas_admin.request, "GET", f"profile/{pid}")
    cur = _data(j)
    if not cur:
        raise HTTPException(404, "الباقة مش موجودة")
    cur.update({k: v for k, v in body.fields.items() if k not in _PROFILE_SKIP})
    sas_or_502(sas_admin.call, "PUT", f"profile/{pid}", cur, "تعديل الباقة")
    _drop_profile_caches(pid)
    return {"ok": True}


@app.post("/api/manager/profiles", dependencies=[Depends(manager_auth)])
def profile_create(body: ProfileIn):
    """باقة جديدة: بناخد إعدادات باقة موجودة كأساس (علشان كل حقول SAS المطلوبة تكون موجودة) ونغيّر اللي اتكتب."""
    base_id = body.base_id
    if base_id is None:
        rows = load_profiles(True)
        if not rows:
            raise HTTPException(400, "مفيش باقة موجودة ناخد منها الإعدادات")
        base_id = rows[0]["id"]
    status, j = sas_or_502(sas_admin.request, "GET", f"profile/{base_id}")
    data = {k: v for k, v in _data(j).items() if k not in _PROFILE_SKIP}
    data.update({k: v for k, v in body.fields.items() if k not in _PROFILE_SKIP})
    if not str(data.get("name") or "").strip():
        raise HTTPException(400, "اكتب اسم الباقة")
    res = sas_or_502(sas_admin.call, "POST", "profile", data, "إضافة الباقة")
    _drop_profile_caches()
    return {"ok": True, "id": (res.get("data") or {}).get("id") if isinstance(res, dict) and isinstance(res.get("data"), dict) else None}


@app.delete("/api/manager/profiles/{pid}", dependencies=[Depends(manager_auth)])
def profile_delete(pid: int):
    n = sum(1 for u in load_users(True) if str(u.get("profile_id")) == str(pid))
    if n:
        raise HTTPException(400, f"مينفعش تمسح الباقة دي — عليها {n} مشترك")
    sas_or_502(sas_admin.call, "DELETE", f"profile/{pid}", None, "حذف الباقة")
    _drop_profile_caches(pid)
    log.warning("profile %s deleted by manager", pid)
    return {"ok": True}


@app.post("/api/manager/messages", dependencies=[Depends(manager_auth)])
def send_message(m: MessageIn):
    if not m.body.strip():
        raise HTTPException(400, "اكتب نص الرسالة")
    target = m.target.strip() or "*"
    level = m.level if m.level in ("info", "warning", "maintenance") else "info"
    hours = min(max(m.expires_hours, 0.25), 24 * 30)
    mid = q("INSERT INTO messages(target, title, body, level, created_at, expires_at) VALUES(?,?,?,?,?,?)",
            (target, m.title.strip(), m.body.strip(), level, now(), now() + int(hours * 3600)), commit=True)
    log.info("message %s sent to %s", mid, target)
    return {"id": mid, "ok": True}


@app.get("/api/manager/messages", dependencies=[Depends(manager_auth)])
def sent_messages():
    purge_messages()
    rows = q("SELECT m.*, (SELECT COUNT(*) FROM message_acks a WHERE a.message_id=m.id) AS seen "
             "FROM messages m ORDER BY m.id DESC LIMIT 100")
    return {"data": [{**r, "created": fmt(r["created_at"]), "expires": fmt(r["expires_at"])} for r in rows]}


@app.delete("/api/manager/messages/{mid}", dependencies=[Depends(manager_auth)])
def delete_message(mid: int):
    q("DELETE FROM messages WHERE id=?", (mid,), commit=True)
    q("DELETE FROM message_acks WHERE message_id=?", (mid,), commit=True)
    return {"ok": True}


# ---------------------------------------------------------------- الباقات الإضافية (Addons)
def norm_addon(a):
    traffic = _first(a, "traffic", "traffic_limit", "quota", "rx_tx", "download")
    return {
        "id": _first(a, "id", "addon_id"),
        "name": _first(a, "name", "addon_name") or "-",
        "price": _first(a, "price", "unit_price", "cost"),
        "traffic": traffic,
        "description": _first(a, "description", "notes", "comment"),
        "enabled": _first(a, "enabled", "status"),
    }


def load_addons(refresh=False):
    def fn():
        rows = [norm_addon(a) for a in sas_admin.list_addons()]
        # المتوقفة في SAS متظهرش للعميل
        return [a for a in rows if a["id"] is not None and str(a["enabled"]).lower() not in ("0", "false", "disabled")]
    return cached("addons", 300, fn, refresh)


class AddonBuyIn(BaseModel):
    addon_id: int


@app.get("/api/addons")
def client_addons(response: Response, user=Depends(client_user)):
    response.headers["Cache-Control"] = "no-store"
    if not ADDONS_ENABLED:
        return {"enabled": False, "data": []}
    try:
        return {"enabled": True, "currency": CURRENCY, "data": load_addons()}
    except SasError as e:
        raise HTTPException(502, str(e))


_addon_lock = threading.Lock()


@app.post("/api/addons/buy")
def buy_addon(body: AddonBuyIn, user=Depends(client_user)):
    if not ADDONS_ENABLED:
        raise HTTPException(400, "الباقات الإضافية مش متاحة دلوقتي")
    try:
        addon = next((a for a in load_addons() if str(a["id"]) == str(body.addon_id)), None)
    except SasError as e:
        raise HTTPException(502, str(e))
    if not addon:
        raise HTTPException(404, "الباقة دي مش موجودة")
    price = float(addon["price"] or 0)
    with _addon_lock:  # طلب واحد في نفس الوقت عشان الرصيد ميتخصمش مرتين
        try:
            uid = user["id"] or sas_admin.find_user_id(user["username"])
            info = sas_admin.get_user(uid)
            balance = float(_first(info, "balance", "credit") or 0)
        except (SasError, ValueError, TypeError) as e:
            raise HTTPException(502, f"تعذر التأكد من رصيدك: {e}")
        if price > 0 and balance + 0.001 < price:
            raise HTTPException(402, f"رصيدك {balance:g} {CURRENCY} مش كفاية. سعر الباقة {price:g} {CURRENCY}، اشحن الأول")
        comment = f"باقة إضافية {addon['name']} — من التطبيق"
        oid = q("INSERT INTO addon_orders(username, sas_user_id, addon_id, addon_name, price, status, created_at) VALUES(?,?,?,?,?,?,?)",
                (user["username"], str(uid), str(addon["id"]), addon["name"], price, "pending", now()), commit=True)
        try:
            sas_admin.add_addon(uid, addon["id"], comment, ADDON_ENDPOINT)
        except SasError as e:
            q("UPDATE addon_orders SET status='failed', note=? WHERE id=?", (str(e), oid), commit=True)
            raise HTTPException(502, "تعذر إضافة الباقة، جرّب تاني أو كلّم الدعم")
        if ADDON_CHARGE == "withdraw" and price > 0:
            try:
                sas_admin.withdraw(uid, price, comment)
            except SasError as e:
                # الباقة اتضافت بس الخصم فشل: يظهر للمدير
                q("UPDATE addon_orders SET status='charge_failed', note=? WHERE id=?", (str(e), oid), commit=True)
                log.error("addon %s added for %s but withdraw failed: %s", addon["id"], user["username"], e)
                return {"ok": True, "addon": addon}
        q("UPDATE addon_orders SET status='done' WHERE id=?", (oid,), commit=True)
    log.info("addon %s (%s) for %s", addon["name"], price, user["username"])
    try:
        _wa_notify_addon(info, addon)
    except Exception as e:  # noqa: BLE001
        log.error("wa addon notify: %s", e)
    return {"ok": True, "addon": addon}


@app.get("/api/manager/addon-orders", dependencies=[Depends(manager_auth)])
def addon_orders():
    rows = q("SELECT * FROM addon_orders ORDER BY id DESC LIMIT 200")
    return {"data": [{**r, "created": fmt(r["created_at"])} for r in rows]}


# ---------------------------------------------------------------- تحديثات التطبيقات
def get_release(app_name):
    row = q("SELECT value FROM settings WHERE key=?", (f"release_{app_name}",), one=True)
    if not row:
        return None
    try:
        return json.loads(row["value"])
    except ValueError:
        return None


@app.get("/api/app/latest")
def app_latest(response: Response, app: str = "client"):
    """التطبيق بيسأل: فيه نسخة أحدث؟"""
    response.headers["Cache-Control"] = "no-store"
    r = get_release(app)
    if not r or not os.path.exists(os.path.join(RELEASE_DIR, f"{app}.apk")):
        return {"available": False}
    return {"available": True, **r, "url": f"/api/app/download/{app}"}


@app.get("/api/app/download/{app_name}")
def app_download(app_name: str):
    path = os.path.join(RELEASE_DIR, f"{app_name}.apk")
    if app_name not in APPS or not os.path.exists(path):
        raise HTTPException(404, "مفيش تحديث")
    return FileResponse(path, media_type="application/vnd.android.package-archive", filename=f"{app_name}.apk")


@app.post("/api/manager/app/upload", dependencies=[Depends(manager_auth)])
def app_upload(app: str = Form("client"), notes: str = Form(""), force: bool = Form(False),
               version_code: Optional[int] = Form(None), file: UploadFile = File(...)):
    if app not in APPS:
        raise HTTPException(400, "اختار التطبيق")
    tmp = os.path.join(RELEASE_DIR, f".{app}.upload")
    h = hashlib.sha256()
    size = 0
    with open(tmp, "wb") as out:
        while chunk := file.file.read(1024 * 1024):
            h.update(chunk)
            size += len(chunk)
            if size > 200 * 1024 * 1024:
                out.close()
                os.remove(tmp)
                raise HTTPException(400, "الملف كبير قوي")
            out.write(chunk)
    vc, vn, pkg = version_code, None, None
    try:
        from pyaxmlparser import APK
        a = APK(tmp)
        vc = int(a.version_code) if a.version_code else vc
        vn, pkg = a.version_name, a.package
    except Exception as e:
        log.warning("could not read apk metadata: %s", e)
    if not vc:
        os.remove(tmp)
        raise HTTPException(400, "مقدرتش أقرا رقم النسخة من الملف. اتأكد إنه APK سليم")
    old = get_release(app)
    if old and old.get("package") and pkg and old["package"] != pkg:
        os.remove(tmp)
        raise HTTPException(400, f"الملف ده لتطبيق تاني ({pkg})، مش {APPS[app]}")
    shutil.move(tmp, os.path.join(RELEASE_DIR, f"{app}.apk"))
    meta = {"version_code": vc, "version_name": vn or str(vc), "package": pkg, "notes": notes.strip(),
            "force": bool(force), "size": size, "sha256": h.hexdigest(), "uploaded": fmt(now())}
    q("INSERT INTO settings(key, value, updated_at) VALUES(?,?,?) "
      "ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
      (f"release_{app}", json.dumps(meta, ensure_ascii=False), now()), commit=True)
    log.info("new %s release %s (%s bytes)", app, vc, size)
    return meta


@app.get("/api/manager/app/releases", dependencies=[Depends(manager_auth)])
def app_releases():
    return {k: get_release(k) for k in APPS}


@app.get("/Master.apk")
def app_direct_apk():
    """لينك مباشر لتحميل برنامج العميل (آخر نسخة مرفوعة)."""
    path = os.path.join(RELEASE_DIR, "client.apk")
    if not os.path.exists(path):
        raise HTTPException(404, "لسه مفيش نسخة مرفوعة")
    return FileResponse(path, media_type="application/vnd.android.package-archive", filename="Master.apk")


@app.get("/app", response_class=HTMLResponse)
def app_landing():
    """صفحة تحميل البرنامج للعملاء — تتبعت لهم كلينك."""
    r = get_release("client") or {}
    ver = r.get("version") or r.get("version_name") or ""
    has = os.path.exists(os.path.join(RELEASE_DIR, "client.apk"))
    btn = ('<a class="btn" href="/Master.apk">تحميل البرنامج</a>' if has
           else '<div class="btn off">البرنامج هيكون متاح قريب</div>')
    return f"""<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>تحميل برنامج Master</title>
<style>body{{margin:0;font-family:system-ui,sans-serif;background:#0E1117;color:#E5E7EB;display:flex;min-height:100vh;align-items:center;justify-content:center}}
.c{{width:min(92vw,420px);background:#171B24;border-radius:22px;padding:28px;text-align:center;border:1px solid #262b36}}
.logo{{width:76px;height:76px;border-radius:22px;margin:0 auto 14px;background:linear-gradient(135deg,#4F46E5,#A5B4FC);display:flex;align-items:center;justify-content:center;font-size:36px;font-weight:800;color:#fff}}
h1{{margin:0 0 6px;font-size:24px}} p{{color:#9CA3AF;margin:4px 0}}
.btn{{display:block;margin:22px 0 12px;padding:16px;border-radius:16px;background:#4F46E5;color:#fff;text-decoration:none;font-size:18px;font-weight:700}}
.off{{background:#374151}} ol{{text-align:right;color:#cbd5e1;font-size:14px;line-height:1.9;padding-right:20px}}</style></head>
<body><div class="c"><div class="logo">M</div><h1>Master</h1><p>متابعة الاستهلاك والشحن والباقات</p>
<p style="font-size:13px">{('الإصدار ' + str(ver)) if ver else ''}</p>{btn}
<ol><li>دوس «تحميل البرنامج» وافتح الملف بعد ما يخلص.</li>
<li>لو الموبايل طلب، اسمح بـ «تثبيت تطبيقات غير معروفة».</li>
<li>دوس «تثبيت»، وسجّل دخول بنفس بيانات الإنترنت بتاعتك.</li></ol></div></body></html>"""


@app.get("/panel", response_class=HTMLResponse)
def panel():
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "panel.html"), encoding="utf-8") as f:
        return f.read()


# ---------------------------------------------------------------- إدارة المشترك (تطبيق المدير)
def _data(j):
    return j.get("data") if isinstance(j, dict) and isinstance(j.get("data"), dict) else (j if isinstance(j, dict) else {})


def _days_left(expiration):
    import math
    for fmt_ in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d"):
        try:
            exp = datetime.strptime(str(expiration)[: 19 if "%H" in fmt_ else 10], fmt_)
            return max(0, math.ceil((exp - datetime.now()).total_seconds() / 86400))
        except (TypeError, ValueError):
            continue
    return None


def sas_or_502(fn, *a, **kw):
    try:
        return fn(*a, **kw)
    except SasError as e:
        log.warning("SAS error on %s: %s", a[:3] if a else fn, e)
        raise HTTPException(502, str(e))


def _all_profiles():
    """كل الباقات من جدول SAS (index/profile)، ولو فشل من list/profile."""
    def fn():
        try:
            rows = sas_admin.list_profiles_table()
            if rows:
                return rows
        except SasError as e:
            log.warning("index/profile: %s", e)
        return sas_admin.list_profiles()
    return cached("all_profiles", 300, fn)


@app.get("/api/manager/probe", dependencies=[Depends(manager_auth)])
def sas_probe(path: str):
    """للتشخيص فقط: قراءة أول 3 صفوف من جدول في SAS (index/... أو report/...) — مفيش أي تعديل."""
    path = path.strip().lstrip("/")
    if re.fullmatch(r"(resources|forms?|config|settings)(/[A-Za-z_]+)*", path):
        # قراءة بس لإعدادات اللوحة (تعريف الفورمات) — GET على مسارات قراءة معروفة بس
        status, j = sas_or_502(sas_admin.request, "GET", path)
        return {"path": path, "status": status, "body": j}
    if not re.fullmatch(r"(index|report)/[A-Za-z_]+(/\d+)?", path):
        raise HTTPException(400, "مسار غير مسموح")
    status, j = sas_or_502(sas_admin.request, "POST", path,
                           {"page": 1, "count": 3, "sortBy": "created_at", "direction": "desc", "search": ""})
    return {"path": path, "status": status, "body": j}


@app.get("/api/manager/profiles/all", dependencies=[Depends(manager_auth)])
def all_profiles_raw():
    """للتشخيص: جدول الباقات زي ما SAS بيرجعه."""
    try:
        rows = sas_admin.list_profiles_table()
        src = "index/profile"
    except SasError as e:
        rows, src = sas_admin.list_profiles(), f"list/profile ({e})"
    return {"source": src, "count": len(rows), "data": rows}


def _profile_details(pid):
    """profile/{id} من SAS: traffic_amount بالميجا، price و vat."""
    if pid in (None, ""):
        return {}
    def fn():
        status, j = sas_admin.request("GET", f"profile/{pid}")
        return _data(j) if status < 400 else {}
    try:
        return cached(f"prof:{pid}", 600, fn)
    except SasError:
        return {}


def _profile_limit_bytes(pid, pname=None):
    """حد الباقة بالبايت من profile/{id} (traffic_amount بالميجا لو limit_traffic=1)."""
    d = _profile_details(pid)
    try:
        mb = float(d.get("traffic_amount") or 0)
    except (TypeError, ValueError):
        mb = 0
    if mb > 0 and str(d.get("limit_traffic", 1)) != "0":
        return mb * 1024 * 1024
    return None


def _num(v):
    """«EGP 340.00» أو "340.000" → 340.0"""
    if isinstance(v, (int, float)):
        return float(v)
    m = re.search(r"-?\d+(?:\.\d+)?", str(v or "").replace(",", ""))
    return float(m.group(0)) if m else None


def _user_balance(uid):
    status, j = sas_or_502(sas_admin.request, "GET", f"user/{uid}")
    return _num(_first(_data(j), "balance")) or 0.0


def _activation_data(uid):
    status, j = sas_or_502(sas_admin.request, "GET", f"user/activationData/{uid}")
    return _data(j)


def _mask(v):
    if isinstance(v, dict):
        return {k: ("***" if "pass" in str(k).lower() or "secret" in str(k).lower() else _mask(x)) for k, x in v.items()}
    if isinstance(v, list):
        return [_mask(x) for x in v]
    return v


@app.get("/api/manager/users/{uid}/raw", dependencies=[Depends(manager_auth)])
def user_raw(uid: int):
    """للتشخيص: الرد الخام من SAS لكل الطلبات الخاصة بالمشترك."""
    out = {}
    for path in (f"user/overview/{uid}", f"user/{uid}", f"user/debt/{uid}", f"user/activationData/{uid}",
                 f"user/extensionData/{uid}", f"allowedExtensions/{uid}", f"user/refundData/{uid}"):
        try:
            status, j = sas_admin.request("GET", path)
            out[path] = {"status": status, "body": _mask(j)}
        except SasError as e:
            out[path] = {"error": str(e)}
    try:
        u = _data(out.get(f"user/{uid}", {}).get("body"))
        pid = _first(u, "profile_id", "profile_details.id")
        if pid is not None:
            status, j = sas_admin.request("GET", f"profile/{pid}")
            out[f"profile/{pid}"] = {"status": status, "body": _mask(j)}
    except SasError as e:
        out["profile"] = {"error": str(e)}
    return out


def _detail_online(info):
    """حالة الاتصال في صفحة التفاصيل = نفس مصدر القائمة (index/user). fallback لحقل user/{id}."""
    try:
        o = sas_admin.user_online(_first(info, "username"))
        if o is not None:
            return o
    except SasError:
        pass
    return _first(info, "online_status", "online")


@app.get("/api/manager/users/{uid}/overview", dependencies=[Depends(manager_auth)])
def user_overview(uid: int, refresh: bool = False):
    """المتبقي من الباقة (جيجا + نسبة) والأيام والرصيد والدين — لكل مشترك."""
    def fn():
        info = {}
        try:
            status, j = sas_admin.request("GET", f"user/overview/{uid}")
            if status < 400:
                info.update(_data(j))
        except SasError:
            pass
        try:
            status, j = sas_admin.request("GET", f"user/{uid}")
            if status < 400:
                for k, v in _data(j).items():
                    info.setdefault(k, v)
        except SasError:
            pass
        if not info:
            raise SasError("تعذر قراءة بيانات المشترك من SAS")
        debt = None
        try:
            status, j = sas_admin.request("GET", f"user/debt/{uid}")
            if status < 400:
                d = _data(j)
                debt = _first(d, "total", "debt") if isinstance(d, dict) else d
        except SasError:
            pass
        rem_f = _num(info.get("remaining_rxtx"))          # بايت، ممكن سالب
        lim_f = _profile_limit_bytes(_first(info, "profile_id"))
        exp = _first(info, "expiration", "expiration_date")
        days = _first(info, "remaining_days")
        return {
            "id": uid,
            "username": _first(info, "username"),
            "profile_id": _first(info, "profile_id", "profile_details.id"),
            "profile_name": _first(info, "profile_name", "profile_details.name", "profile.name"),
            "expiration": exp,
            "remaining_days": int(float(days)) if days not in (None, "") else _days_left(exp),
            "remaining_traffic": rem_f,
            "traffic_limit": lim_f,
            "percent": max(0.0, min(100.0, round(rem_f / lim_f * 100, 1))) if rem_f is not None and lim_f else None,
            "balance": _num(_first(info, "balance", "credit")),
            "debt": abs(_num(debt) or 0) if debt is not None else None,
            # حالة الاتصال من نفس مصدر القائمة (index/user) عشان تطابق القائمة؛ fallback لحقل التفاصيل
            "online": _detail_online(info),
            "enabled": _first(info, "enabled"),
        }
    return cached(f"ov:{uid}", 90, lambda: sas_or_502(fn), refresh)


@app.get("/api/manager/users/{uid}", dependencies=[Depends(manager_auth)])
def user_get(uid: int):
    status, j = sas_or_502(sas_admin.request, "GET", f"user/{uid}")
    if status >= 400:
        raise HTTPException(502, f"SAS رد بخطأ ({status})")
    return {"data": _data(j)}


class UserEditIn(BaseModel):
    fields: dict


@app.put("/api/manager/users/{uid}", dependencies=[Depends(manager_auth)])
def user_edit(uid: int, body: UserEditIn):
    """تعديل بيانات المشترك (الاسم، الموبايل، العنوان، كلمة السر...)؛ تغيير اليوزر بيروح على user/rename."""
    status, j = sas_or_502(sas_admin.request, "GET", f"user/{uid}")
    current = dict(_data(j))
    changes = {k: v for k, v in body.fields.items() if v is not None}
    new_username = changes.pop("username", None)
    if new_username and new_username != current.get("username"):
        sas_or_502(sas_admin.call, "POST", f"user/rename/{uid}", {"new_username": new_username}, "تغيير اسم المستخدم")
        current["username"] = new_username
    password = changes.pop("password", None)
    if password:
        sas_or_502(sas_admin.call, "POST", "user/password",
                   {"user_id": uid, "new_password": password, "confirm_password": password}, "تغيير كلمة السر")
    if changes:
        merged = {k: v for k, v in current.items() if not isinstance(v, (dict, list))}
        merged.update(changes)
        sas_or_502(sas_admin.call, "PUT", f"user/{uid}", merged, "حفظ البيانات")
    _cache.pop(f"ov:{uid}", None)
    _cache.pop("users", None)
    return {"ok": True}


@app.delete("/api/manager/users/{uid}", dependencies=[Depends(manager_auth)])
def user_delete(uid: int):
    sas_or_502(sas_admin.call, "DELETE", f"user/{uid}", None, "حذف المشترك")
    _cache.pop("users", None)
    log.warning("user %s deleted by manager", uid)
    return {"ok": True}


@app.get("/api/manager/users/{uid}/extensions", dependencies=[Depends(manager_auth)])
def user_extensions(uid: int):
    """نفس لوحة SAS: user/extensionData/{user} ← profile_id، ثم allowedExtensions/{profile_id}."""
    status, j = sas_or_502(sas_admin.request, "GET", f"user/extensionData/{uid}")
    pid = _first(_data(j), "profile_id")
    if pid is None:
        return {"data": []}
    status, j = sas_or_502(sas_admin.request, "GET", f"allowedExtensions/{pid}")
    rows = SasAdmin._rows(j)
    # باقات الجيجات الإضافية في SAS اسمها فيه «extended» — بنعرضها كلها لو الباقة مش محدد لها خدمات
    try:
        allowed = {str(_first(r, "id")) for r in rows}
        rows = rows + [{"id": _first(p, "id"), "name": _first(p, "name")} for p in _all_profiles()
                       if "extend" in str(_first(p, "name") or "").lower() and str(_first(p, "id")) not in allowed]
    except SasError:
        pass
    out = []
    for r in rows:
        eid = _first(r, "id")
        d = _profile_details(eid)
        price = _num(d.get("price") if d else _first(r, "price"))
        vat = _num(d.get("vat")) if d else 0
        cost = round(price + price * (vat or 0), 2) if price is not None else None
        out.append({"id": eid, "name": _first(r, "name") or d.get("name") or "-", "price": cost,
                    "traffic_mb": d.get("traffic_amount") if d else None})
    return {"data": out}


# ---------------------------------------------------------------- الاستهلاك والجلسات (نفس طلبات لوحة SAS)
def _traffic(uid, report_type, month, year):
    """user/traffic {report_type, month, year, user_id} → rx (تحميل) / tx (رفع) / total بالبايت لكل يوم أو شهر"""
    status, j = sas_or_502(sas_admin.request, "POST", "user/traffic",
                           {"report_type": report_type, "month": month, "year": year, "user_id": uid})
    d = _data(j) if isinstance(j, dict) else {}
    def arr(k):
        out = []
        for v in (d.get(k) or []):
            try:
                out.append(float(v or 0))
            except (TypeError, ValueError):
                out.append(0.0)
        return out
    rx, tx, total = arr("rx"), arr("tx"), arr("total")
    if not total:
        total = [a + b for a, b in zip(rx, tx)]
    return {"type": report_type, "month": month, "year": year, "rx": rx, "tx": tx, "total": total,
            "sum_rx": sum(rx), "sum_tx": sum(tx), "sum_total": sum(total)}


@app.get("/api/manager/users/{uid}/traffic", dependencies=[Depends(manager_auth)])
def user_traffic(uid: int, type: str = "daily", month: Optional[int] = None, year: Optional[int] = None):
    t = datetime.now(TZ) if TZ else datetime.now()
    return _traffic(uid, "monthly" if type == "monthly" else "daily", month or t.month, year or t.year)


@app.get("/api/manager/users/{uid}/sessions", dependencies=[Depends(manager_auth)])
def user_sessions(uid: int, page: int = 1, count: int = 50):
    """index/UserSessions/{id} — الأحدث الأول"""
    status, j = sas_or_502(sas_admin.request, "POST", f"index/UserSessions/{uid}",
                           {"page": page, "count": count, "sortBy": "acctstarttime", "direction": "desc", "search": ""})
    rows = SasAdmin._rows(j)
    return {"data": rows, "total": SasAdmin._total(j)}


@app.get("/api/my/traffic")
def my_traffic(type: str = "daily", month: Optional[int] = None, year: Optional[int] = None, user=Depends(client_user)):
    """استهلاك العميل (لاختيار يوم أو شهر معيّن في برنامج العميل)"""
    t = datetime.now(TZ) if TZ else datetime.now()
    return _traffic(_client_uid(user), "monthly" if type == "monthly" else "daily", month or t.month, year or t.year)


def _sessions_between(uid, d_from, d_to):
    """جلسات المشترك اللي بدأت بين يومين (شاملين) — index/UserSessions/{id} الأحدث الأول، بنقلب الصفحات لحد ما نعدي البداية"""
    lo, hi = d_from.strftime("%Y-%m-%d"), d_to.strftime("%Y-%m-%d")
    out = []
    for page in range(1, 31):
        status, j = sas_or_502(sas_admin.request, "POST", f"index/UserSessions/{uid}",
                               {"page": page, "count": 100, "sortBy": "acctstarttime", "direction": "desc", "search": ""})
        rows = SasAdmin._rows(j)
        if not rows:
            break
        for r in rows:
            day = str(r.get("acctstarttime") or "")[:10]
            if lo <= day <= hi:
                out.append(r)
        last = str(rows[-1].get("acctstarttime") or "")[:10]
        if len(rows) < 100 or (last and last < lo):
            break
    return out


@app.get("/api/my/sessions")
def my_sessions(date_from: str, date_to: Optional[str] = None, user=Depends(client_user)):
    """جلسات العميل في يوم أو فترة (YYYY-MM-DD) — لتفاصيل الاستهلاك اليومي والشهري"""
    try:
        f = datetime.strptime(date_from[:10], "%Y-%m-%d")
        t = datetime.strptime((date_to or date_from)[:10], "%Y-%m-%d")
    except ValueError:
        raise HTTPException(400, "التاريخ غلط")
    rows = _sessions_between(_client_uid(user), f, t)
    def num(v):
        try:
            return float(v or 0)
        except (TypeError, ValueError):
            return 0.0
    data = [{
        "start": r.get("acctstarttime"), "stop": r.get("acctstoptime"),
        "duration": r.get("acctsessiontime"), "ip": r.get("framedipaddress"),
        "mac": r.get("callingstationid"), "download": num(r.get("acctoutputoctets")),
        "upload": num(r.get("acctinputoctets")),
        "profile": (r.get("profile_details") or {}).get("name") if isinstance(r.get("profile_details"), dict) else None,
        "terminate": r.get("acctterminatecause"), "nas": r.get("nasipaddress"), "device": r.get("oui"),
    } for r in rows]
    return {"data": data, "count": len(data),
            "sum_download": sum(x["download"] for x in data), "sum_upload": sum(x["upload"] for x in data)}


@app.get("/api/manager/users/{uid}/activation", dependencies=[Depends(manager_auth)])
def user_activation_data(uid: int):
    status, j = sas_or_502(sas_admin.request, "GET", f"user/activationData/{uid}")
    return {"data": _data(j)}


class UserActionIn(BaseModel):
    action: str
    amount: Optional[float] = None
    unit: Optional[str] = None            # GB | MB
    method: Optional[str] = None          # manager | user
    as_debt: bool = False                 # تسجيل التفعيل كدين على المشترك
    profile_id: Optional[int] = None
    extension_id: Optional[int] = None
    immediate: bool = True
    days: Optional[int] = None            # تعديل الأيام: موجب زيادة، سالب نقصان
    comment: str = ""


def _disconnect(uid):
    """طرد المشترك من جلسته الحالية — نفس لوحة SAS: GET user/disconnect/userid/{id}"""
    try:
        sas_admin.request("GET", f"user/disconnect/userid/{uid}")
        return True
    except SasError as e:
        log.warning("disconnect %s failed: %s", uid, e)
        return False


def _parse_dt(v):
    for fmt_ in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            return datetime.strptime(str(v)[:19], fmt_)
        except (ValueError, TypeError):
            continue
    return None


@app.post("/api/manager/users/{uid}/action", dependencies=[Depends(manager_auth)])
def user_action(uid: int, a: UserActionIn):
    import uuid as _uuid
    tid = _uuid.uuid4().hex
    note = a.comment or "من تطبيق المدير"
    act = a.action
    if act == "activate":
        # نفس طلب لوحة SAS: user/activate {method, user_id, units, money_collected, comments, user_price, issue_invoice, transaction_id, activation_units}
        ad = _activation_data(uid)
        price = _num(ad.get("n_required_amount")) or _num(ad.get("user_price")) or 0
        base = {"user_id": uid, "units": 1, "activation_units": 1, "money_collected": 1, "issue_invoice": 1,
                "user_price": ad.get("user_price"), "comments": note, "transaction_id": tid, "pin": ""}
        if a.method == "user":
            bal = _num(ad.get("user_balance")) or 0
            if bal >= price:
                res = sas_or_502(sas_admin.call, "POST", "user/activate", {**base, "method": "user_balance"}, "التفعيل")
            else:
                # الرصيد مش مكفي: تفعيل من رصيد المدير وخصم السعر من رصيد المشترك (الباقي بالسالب)
                res = sas_or_502(sas_admin.call, "POST", "user/activate",
                                 {**base, "method": "credit", "comments": note + " (من رصيد المشترك)"}, "التفعيل")
                sas_or_502(sas_admin.call, "POST", "user/withdraw",
                           {"user_id": uid, "amount": price, "comment": "تجديد الباقة — الباقي بالسالب",
                            "transaction_id": _uuid.uuid4().hex}, "خصم سعر الباقة من رصيد المشترك")
        else:
            res = sas_or_502(sas_admin.call, "POST", "user/activate", {**base, "method": "credit"}, "التفعيل")
        try:  # إشعار واتساب للعميل بتجديد الباقة (نفس زرار الباقة الإضافية)
            _wa_notify_renew(sas_admin.get_user(uid))
        except Exception as e:  # noqa: BLE001 — الإشعار ماينفعش يكسر التجديد
            log.error("wa renew notify: %s", e)
    elif act == "change_profile":
        if not a.profile_id:
            raise HTTPException(400, "اختار الباقة")
        res = sas_or_502(sas_admin.call, "POST", "user/changeProfile",
                         {"user_id": uid, "profile_id": a.profile_id,
                          "change_type": "immediate" if a.immediate else "schedule"}, "تغيير الباقة")
    elif act in ("deposit", "withdraw"):
        if not a.amount or a.amount <= 0:
            raise HTTPException(400, "اكتب المبلغ")
        res = sas_or_502(sas_admin.call, "POST", f"user/{act}",
                         {"user_id": uid, "amount": a.amount, "comment": note, "transaction_id": tid},
                         "الإيداع" if act == "deposit" else "السحب")
    elif act == "add_traffic":
        # نفس لوحة SAS: user/addTraffic {user_id, target: rxtx_mbytes, amount (ميجا), comment, transaction_id}
        if not a.amount:
            raise HTTPException(400, "اكتب الكمية")
        mb = a.amount * (1024 if (a.unit or "GB").upper() == "GB" else 1)
        res = sas_or_502(sas_admin.call, "POST", "user/addTraffic",
                         {"user_id": uid, "target": "rxtx_mbytes", "amount": round(mb, 3), "comment": note,
                          "transaction_id": tid}, "إضافة الرصيد")
    elif act == "extend":
        # نفس لوحة SAS: user/extend {user_id, profile_id: <الخدمة>, method: user_balance, transaction_id}
        if not a.extension_id:
            raise HTTPException(400, "اختار الخدمة الإضافية")
        ext = next((e for e in user_extensions(uid)["data"] if str(e["id"]) == str(a.extension_id)), None)
        if not ext:
            raise HTTPException(400, "الخدمة دي مش متاحة لباقة المشترك")
        bal = _user_balance(uid)
        price = ext.get("price")
        if price is not None and bal < price:
            raise HTTPException(400, f"رصيد المشترك {bal:g} {CURRENCY} مش كفاية — سعر الخدمة {price:g} {CURRENCY}")
        res = sas_or_502(sas_admin.call, "POST", "user/extend",
                         {"user_id": uid, "profile_id": a.extension_id, "method": "user_balance",
                          "transaction_id": tid}, "الخدمة الإضافية")
    elif act == "pay_debt":
        status, j = sas_or_502(sas_admin.request, "GET", f"user/debt/{uid}")
        total = abs(_num(_first(_data(j), "total")) or 0)
        amount = a.amount or total
        if amount <= 0:
            raise HTTPException(400, "مفيش دين على المشترك")
        res = sas_or_502(sas_admin.call, "POST", "user/payDebt",
                         {"user_id": uid, "amount": amount, "comment": note, "transaction_id": tid,
                          "is_loan": False}, "دفع الدين")
    elif act == "end":
        # إنهاء الباقة: الانتهاء = دلوقتي — نفس لوحة SAS: POST user/expiration {expiration, id}
        res = sas_or_502(sas_admin.call, "POST", "user/expiration",
                         {"expiration": datetime.now().strftime("%Y-%m-%d %H:%M:%S"), "id": uid}, "إنهاء الباقة")
        _disconnect(uid)
    elif act in ("enable", "disable"):
        # نفس لوحة SAS: POST user/enable | user/disable {user_ids: [id]} — الباقة والرصيد زي ما هم
        res = sas_or_502(sas_admin.call, "POST", f"user/{act}", {"user_ids": [uid]},
                         "التشغيل" if act == "enable" else "الإيقاف")
        if act == "disable":
            _disconnect(uid)   # يطرده من الجلسة الحالية علشان الإيقاف يتنفذ فورًا
    elif act == "disconnect":
        if not _disconnect(uid):
            raise HTTPException(502, "تعذر طرد المشترك من الجلسة")
        res = {"message": "تم طرد المشترك من الجلسة"}
    elif act == "set_days":
        # تعديل تاريخ الانتهاء بالأيام — نفس لوحة SAS: POST user/expiration {expiration, id}
        if not a.days:
            raise HTTPException(400, "اكتب عدد الأيام")
        status, j = sas_or_502(sas_admin.request, "GET", f"user/{uid}")
        cur = _parse_dt(_first(_data(j), "expiration"))
        nowdt = datetime.now().replace(microsecond=0)
        base = cur if cur and (cur > nowdt or a.days < 0) else nowdt
        new_exp = max(base + timedelta(days=a.days), nowdt)
        res = sas_or_502(sas_admin.call, "POST", "user/expiration",
                         {"expiration": new_exp.strftime("%Y-%m-%d %H:%M:%S"), "id": uid}, "تعديل الأيام")
        if new_exp <= nowdt:
            _disconnect(uid)
        _cache.pop(f"ov:{uid}", None)
        log.info("manager set_days %s on user %s: %s -> %s", a.days, uid, cur, new_exp)
        return {"ok": True, "message": "تم تعديل الأيام", "expiration": new_exp.strftime("%Y-%m-%d %H:%M:%S")}
    else:
        raise HTTPException(400, "عملية غير معروفة")
    _cache.pop(f"ov:{uid}", None)
    log.info("manager action %s on user %s: %s", act, uid, a.dict(exclude_none=True))
    msg = res.get("message") if isinstance(res, dict) else None
    return {"ok": True, "message": msg}


@app.get("/api/manager/templates", dependencies=[Depends(manager_auth)])
def list_templates():
    return {"data": q("SELECT * FROM templates ORDER BY id")}


@app.post("/api/manager/templates", dependencies=[Depends(manager_auth)])
def add_template(t: TemplateIn):
    if t.method not in METHOD_NAMES:
        raise HTTPException(400, "طريقة الدفع غير معروفة")
    if "{amount}" not in t.template:
        raise HTTPException(400, "القالب لازم يكون فيه {amount} مكان المبلغ")
    tid = q("INSERT INTO templates(name, method, sender, template, created_at) VALUES(?,?,?,?,?)",
            (t.name, t.method, t.sender.strip(), t.template.strip(), now()), commit=True)
    return q("SELECT * FROM templates WHERE id=?", (tid,), one=True)


@app.delete("/api/manager/templates/{tid}", dependencies=[Depends(manager_auth)])
def delete_template(tid: int):
    q("DELETE FROM templates WHERE id=?", (tid,), commit=True)
    return {"ok": True}


# ---------------------------------------------------------------- سجل الرصيد (من SAS: index/UserJournal/{id})
# كل صف: created_at, cr (اللي استلم), dr (اللي اتخصم منه), amount, operation, description, balance (رصيد المشترك بعدها), crid, drid
_db.execute("""CREATE TABLE IF NOT EXISTS journal(
  uid INTEGER NOT NULL, jid INTEGER NOT NULL, username TEXT, created_at TEXT, amount REAL, inbound INTEGER,
  operation TEXT, description TEXT, balance REAL, cr TEXT, dr TEXT, PRIMARY KEY(uid, jid))""")
_db.execute("CREATE INDEX IF NOT EXISTS journal_date ON journal(created_at)")
_db.execute("""CREATE TABLE IF NOT EXISTS journal_sync(uid INTEGER PRIMARY KEY, max_id INTEGER, synced_at INTEGER)""")
_db.commit()
_journal_state = {"running": False, "last": None, "error": None, "progress": None}
_journal_lock = threading.Lock()
JOURNAL_EVERY_MIN = int(os.getenv("JOURNAL_SYNC_MINUTES", "10"))

_OP_WORDS = [
    ("activat", "تفعيل / تجديد باقة"), ("renew", "تفعيل / تجديد باقة"), ("extend", "باقة إضافية"),
    ("extension", "باقة إضافية"), ("addon", "خدمة إضافية"), ("traffic", "إضافة جيجا"), ("refund", "استرجاع"),
    ("debt", "سداد مديونية"), ("loan", "سلفة"), ("card", "كارت شحن"), ("voucher", "كارت شحن"),
    ("compensat", "تعويض"), ("profile", "تغيير الباقة"), ("invoice", "فاتورة"), ("transfer", "تحويل رصيد"),
]


def journal_label(op, inbound):
    l = (op or "").lower()
    for k, v in _OP_WORDS:
        if k in l:
            return v
    if "withdraw" in l:
        return "سحب من الرصيد"
    if inbound:
        return "شحن رصيد"
    if "intermediate" in l or "deposit" in l:
        return "خصم من الرصيد (دفع عملية)"
    return "خصم من الرصيد"


def _journal_sync_user(uid, username):
    known = (q("SELECT max_id FROM journal_sync WHERE uid=?", (uid,), one=True) or {}).get("max_id") or 0
    top = known
    for page in range(1, 101):
        status, j = sas_admin.request("POST", f"index/UserJournal/{uid}",
                                      {"page": page, "count": 100, "sortBy": "created_at", "direction": "desc", "search": ""})
        if status >= 400:
            raise SasError(f"SAS رفض سجل المشترك {username} ({status})")
        rows = SasAdmin._rows(j)
        if not rows:
            break
        with _db_lock:
            for r in rows:
                try:
                    jid = int(r.get("id"))
                except (TypeError, ValueError):
                    continue
                top = max(top, jid)
                inbound = 1 if str(r.get("crid")) == str(uid) else 0
                _db.execute("INSERT OR IGNORE INTO journal VALUES(?,?,?,?,?,?,?,?,?,?,?)", (
                    uid, jid, username, str(r.get("created_at") or ""), _num(r.get("amount")) or 0.0, inbound,
                    r.get("operation"), r.get("description"), _num(r.get("balance")), r.get("cr"), r.get("dr")))
            _db.commit()
        ids = [int(r["id"]) for r in rows if str(r.get("id", "")).isdigit()]
        if len(rows) < 100 or (known and ids and min(ids) <= known):
            break
    q("INSERT OR REPLACE INTO journal_sync(uid, max_id, synced_at) VALUES(?,?,?)", (uid, top, now()), commit=True)


def journal_sync():
    if not _journal_lock.acquire(blocking=False):
        return False
    _journal_state.update(running=True, error=None)
    try:
        users = load_users(refresh=True)
        for i, u in enumerate(users):
            _journal_state["progress"] = f"{i + 1}/{len(users)}"
            if u.get("id") is None:
                continue
            try:
                _journal_sync_user(int(u["id"]), u.get("username"))
            except SasError as e:
                _journal_state["error"] = str(e)
                log.warning("journal sync %s: %s", u.get("username"), e)
        _journal_state["last"] = now()
    except Exception as e:  # noqa
        _journal_state["error"] = str(e)
        log.exception("journal sync failed")
    finally:
        _journal_state.update(running=False, progress=None)
        _journal_lock.release()
    return True


def _journal_loop():
    time.sleep(30)
    while True:
        try:
            journal_sync()
        except Exception:  # noqa
            log.exception("journal loop")
        time.sleep(JOURNAL_EVERY_MIN * 60)


threading.Thread(target=_journal_loop, daemon=True, name="journal").start()


def _journal_status():
    return {"running": _journal_state["running"], "progress": _journal_state["progress"],
            "last_sync": fmt(_journal_state["last"]), "error": _journal_state["error"]}


@app.post("/api/manager/journal/sync", dependencies=[Depends(manager_auth)])
def journal_sync_now():
    if not _journal_state["running"]:
        threading.Thread(target=journal_sync, daemon=True).start()
        time.sleep(0.3)
    return _journal_status()


@app.get("/api/manager/journal", dependencies=[Depends(manager_auth)])
def journal_list(date_from: str, date_to: Optional[str] = None, direction: str = "all", search: str = "",
                 uid: Optional[int] = None, group: str = "day", limit: int = 500):
    """سجل الرصيد في فترة: العمليات + إجمالي الشحن والخصم + تقسيم بالأيام أو الشهور"""
    lo, hi = date_from[:10], (date_to or date_from)[:10]
    where = ["substr(created_at,1,10) BETWEEN ? AND ?"]
    args = [lo, hi]
    if direction in ("in", "out"):
        where.append("inbound=?")
        args.append(1 if direction == "in" else 0)
    if uid:
        where.append("uid=?")
        args.append(uid)
    if search.strip():
        where.append("(username LIKE ? OR cr LIKE ? OR dr LIKE ? OR operation LIKE ? OR description LIKE ?)")
        args += [f"%{search.strip()}%"] * 5
    w = " AND ".join(where)
    tot = q(f"SELECT COUNT(*) n, COALESCE(SUM(CASE WHEN inbound=1 THEN amount END),0) tin, "
            f"COALESCE(SUM(CASE WHEN inbound=0 THEN amount END),0) tout, "
            f"SUM(inbound=1) nin, SUM(inbound=0) nout FROM journal WHERE {w}", args, one=True) or {}
    ln = 7 if group == "month" else 10
    buckets = q(f"SELECT substr(created_at,1,{ln}) k, COALESCE(SUM(CASE WHEN inbound=1 THEN amount END),0) tin, "
                f"COALESCE(SUM(CASE WHEN inbound=0 THEN amount END),0) tout, COUNT(*) n "
                f"FROM journal WHERE {w} GROUP BY k ORDER BY k DESC", args)
    rows = q(f"SELECT * FROM journal WHERE {w} ORDER BY created_at DESC, jid DESC LIMIT ?", args + [max(1, min(limit, 2000))])
    for r in rows:
        r["label"] = journal_label(r["operation"], r["inbound"])
        r["source"] = r["cr"] if not r["inbound"] else r["dr"]   # الطرف التاني في العملية
    return {"data": rows, "buckets": buckets,
            "total_in": tot.get("tin") or 0, "total_out": tot.get("tout") or 0,
            "net": (tot.get("tin") or 0) - (tot.get("tout") or 0),
            "count": tot.get("n") or 0, "count_in": tot.get("nin") or 0, "count_out": tot.get("nout") or 0,
            "sync": _journal_status()}



# ---------------------------------------------------------------- تذاكر الدعم (نفس لوحة SAS)
# index/tickets (جدول) — GET ticket/{id} — POST ticket {thread_id, message} — POST ticket/close {thread_id, is_solved}
# POST ticket/create {user_id, subject} — DELETE ticket/{id}
def _tickets_table(refresh=False):
    def fn():
        status, j = sas_admin.request("POST", "index/tickets",
                                      {"page": 1, "count": 200, "sortBy": "id", "direction": "desc", "search": ""})
        if status >= 400:
            raise SasError(f"SAS رفض قائمة التذاكر ({status})")
        return SasAdmin._rows(j)
    return cached("tickets", 45, fn, refresh)


def _ticket_user(t):
    ud = t.get("user_details") if isinstance(t.get("user_details"), dict) else {}
    return _first(t, "username", "user_details.username") or ud.get("username") or \
        " ".join(x for x in [ud.get("firstname") or "", ud.get("lastname") or ""] if x) or "-"


@app.get("/api/manager/tickets", dependencies=[Depends(manager_auth)])
def tickets_list(refresh: bool = False):
    rows = sas_or_502(_tickets_table, refresh)
    data = [{
        "id": t.get("id"), "subject": t.get("subject"), "username": _ticket_user(t),
        "name": " ".join(x for x in [_first(t, "user_details.firstname") or "", _first(t, "user_details.lastname") or ""] if x),
        "user_id": _first(t, "user_id", "user_details.id"),
        "closed": str(t.get("closed")) == "1", "solved": str(t.get("solved")) == "1",
        "created_at": t.get("created_at"), "updated_at": t.get("updated_at"),
    } for t in rows]
    seen = {r["tid"]: r["sig"] for r in q("SELECT tid, sig FROM ticket_seen")}
    for d in data:
        if not d["closed"]:
            try:
                d["unread"] = seen.get(int(d["id"])) != _ticket_sig(int(d["id"]))
            except Exception:  # noqa
                d["unread"] = False
    return {"data": data, "open": sum(1 for d in data if not d["closed"])}


_db.execute("CREATE TABLE IF NOT EXISTS ticket_seen(tid INTEGER PRIMARY KEY, sig TEXT, seen_at INTEGER)")
_db.commit()


def _ticket_msgs(d, depth=0):
    """رسايل التذكرة من رد SAS — أول قايمة فيها message"""
    if depth > 3 or d is None:
        return []
    if isinstance(d, list):
        if any(isinstance(x, dict) and ("message" in x or "body" in x) for x in d):
            return [x for x in d if isinstance(x, dict)]
        return []
    if isinstance(d, dict):
        for k in ("messages", "replies", "thread", "posts", "data"):
            r = _ticket_msgs(d.get(k), depth + 1)
            if r:
                return r
        for v in d.values():
            if isinstance(v, (list, dict)):
                r = _ticket_msgs(v, depth + 1)
                if r:
                    return r
    return []


def _ticket_sig(tid):
    """بصمة المحادثة: عدد الرسايل + وقت آخر رسالة — بتتغير مع أي رد جديد"""
    def fn():
        status, j = sas_admin.request("GET", f"ticket/{tid}")
        msgs = _ticket_msgs(_data(j))
        last = msgs[-1] if msgs else {}
        return f"{len(msgs)}|{last.get('created_at') or last.get('id') or ''}"
    return cached(f"tsig:{tid}", 50, fn)


def _mark_ticket_seen(tid):
    _cache.pop(f"tsig:{tid}", None)
    try:
        sig = _ticket_sig(tid)
    except Exception:  # noqa
        return
    q("INSERT OR REPLACE INTO ticket_seen(tid, sig, seen_at) VALUES(?,?,?)", (tid, sig, now()), commit=True)


def _tickets_unread():
    open_t = [t for t in _tickets_table() if str(t.get("closed")) != "1"]
    seen = {r["tid"]: r["sig"] for r in q("SELECT tid, sig FROM ticket_seen")}
    unread, sigs, last = [], [], None
    for t in open_t:
        tid = int(t.get("id") or 0)
        try:
            sig = _ticket_sig(tid)
        except Exception:  # noqa
            continue
        if seen.get(tid) != sig:
            unread.append(t)
            sigs.append(f"{tid}:{sig}")
    if unread:
        last = max(unread, key=lambda t: int(t.get("id") or 0))
    return {"tickets": len(unread), "tickets_open": len(open_t),
            "ticket_sig": hashlib.sha1(",".join(sorted(sigs)).encode()).hexdigest()[:16] if sigs else "",
            "ticket_last_id": int(last["id"]) if last else 0,
            "ticket_last": f"{_ticket_user(last)} — {last.get('subject') or ''}" if last else ""}


@app.get("/api/manager/tickets/{tid}", dependencies=[Depends(manager_auth)])
def ticket_get(tid: int):
    status, j = sas_or_502(sas_admin.request, "GET", f"ticket/{tid}")
    if status >= 400:
        raise HTTPException(502, f"SAS رد بخطأ ({status})")
    _mark_ticket_seen(tid)   # المدير فتح المحادثة = اتقرت
    return {"data": _data(j)}


class TicketMsgIn(BaseModel):
    message: str


@app.post("/api/manager/tickets/{tid}/reply", dependencies=[Depends(manager_auth)])
def ticket_reply(tid: int, m: TicketMsgIn):
    if len(m.message.strip()) < 2:
        raise HTTPException(400, "اكتب الرد")
    sas_or_502(sas_admin.call, "POST", "ticket", {"thread_id": tid, "message": m.message.strip()}, "الرد")
    _cache.pop("tickets", None)
    _mark_ticket_seen(tid)   # ردّك مش رسالة جديدة محتاجة تنبيه
    return {"ok": True}


class TicketCloseIn(BaseModel):
    solved: bool = True


@app.post("/api/manager/tickets/{tid}/close", dependencies=[Depends(manager_auth)])
def ticket_close(tid: int, c: TicketCloseIn):
    sas_or_502(sas_admin.call, "POST", "ticket/close", {"thread_id": tid, "is_solved": c.solved}, "قفل التذكرة")
    _cache.pop("tickets", None)
    return {"ok": True}


@app.delete("/api/manager/tickets/{tid}", dependencies=[Depends(manager_auth)])
def ticket_delete(tid: int):
    sas_or_502(sas_admin.call, "DELETE", f"ticket/{tid}", None, "حذف التذكرة")
    _cache.pop("tickets", None)
    return {"ok": True}


# ---------------------------------------------------------------- مشترك جديد + الكروت (نفس لوحة SAS)
def _manager_id():
    """رقم المدير اللي داخل بيه السيرفر (auth → client.id) — بيتحط owner للكروت و parent للمشترك."""
    def fn():
        try:
            status, j = sas_admin.request("GET", "auth")
            c = (j or {}).get("client") or (_data(j) or {}).get("client") or {}
            if c.get("id"):
                return int(c["id"])
        except Exception:  # noqa
            pass
        return 1
    return cached("mgr_id", 3600, fn)


class NewUserIn(BaseModel):
    username: str
    password: str
    profile_id: int
    firstname: str = ""
    lastname: str = ""
    phone: str = ""
    address: str = ""
    notes: str = ""
    enabled: bool = True
    simultaneous_sessions: int = 1


@app.post("/api/manager/users", dependencies=[Depends(manager_auth)])
def user_create(u: NewUserIn):
    """نفس فورم user_form في لوحة SAS: POST user"""
    name = u.username.strip()
    if not re.fullmatch(r"[a-zA-Z.@_0-9:-]+", name):
        raise HTTPException(400, "اسم المستخدم: حروف إنجليزي وأرقام و . @ _ - بس")
    if len(u.password) < 1:
        raise HTTPException(400, "اكتب كلمة السر")
    payload = {
        "username": name, "enabled": 1 if u.enabled else 0, "password": u.password, "confirm_password": u.password,
        "profile_id": u.profile_id, "parent_id": _manager_id(), "site_id": None, "mac_auth": False,
        "use_separate_portal_password": False, "group_id": None,
        "firstname": u.firstname, "lastname": u.lastname, "company": "", "email": "", "phone": u.phone, "city": "",
        "address": u.address, "apartment": "", "street": "", "contract_id": "", "national_id": "", "notes": u.notes,
        "simultaneous_sessions": u.simultaneous_sessions, "user_type": 0, "restricted": False,
    }
    res = sas_or_502(sas_admin.call, "POST", "user", payload, "إضافة المشترك")
    _cache.pop("users", None)
    uid = None
    try:
        uid = sas_admin.find_user_id(name)
    except Exception:  # noqa
        pass
    return {"ok": True, "id": uid, "message": res.get("message") if isinstance(res, dict) else None}


def _table(path, page=1, count=50, sort="id", direction="desc", search=""):
    status, j = sas_or_502(sas_admin.request, "POST", path,
                           {"page": page, "count": count, "sortBy": sort, "direction": direction, "search": search})
    if status >= 400:
        raise HTTPException(502, f"SAS رد بخطأ ({status})")
    return {"data": SasAdmin._rows(j), "total": SasAdmin._total(j)}


@app.get("/api/manager/cards/series", dependencies=[Depends(manager_auth)])
def cards_series(page: int = 1, search: str = ""):
    return _table("index/series", page, 50, "series_date", "desc", search)


@app.get("/api/manager/cards/series/{series}", dependencies=[Depends(manager_auth)])
def cards_series_get(series: str, page: int = 1, search: str = ""):
    status, j = sas_or_502(sas_admin.request, "GET", f"cards/series/{series}")
    cards = _table(f"index/card/{series}", page, 50, "id", "asc", search)
    return {"series": _data(j), **cards}


class CardSearchIn(BaseModel):
    keyword: str
    type: str = "serial"


@app.post("/api/manager/cards/search", dependencies=[Depends(manager_auth)])
def cards_search(s: CardSearchIn):
    status, j = sas_or_502(sas_admin.request, "POST", "cards/search", {"type": s.type, "keyword": s.keyword.strip()})
    if isinstance(j, dict) and str(j.get("status")) == "-1":
        raise HTTPException(404, "الكارت مش موجود")
    return {"data": _data(j)}


class CardGenIn(BaseModel):
    type: int = 0                 # 0 كارت شحن رصيد، 1 مشترك مسبق الدفع
    qty: int
    value: float
    expiration: str               # YYYY-MM-DD
    prefix: str = ""
    pin_size: int = 8
    auto_activate: bool = False
    profile_id: Optional[int] = None
    addon_id: Optional[int] = None
    username_size: int = 8
    password_size: int = 4
    sim_sessions: int = 1
    password_username: bool = False
    use_fixed_password: bool = False
    fixed_password: str = ""
    mac_login: bool = False


@app.post("/api/manager/cards/generate", dependencies=[Depends(manager_auth)])
def cards_generate(g: CardGenIn):
    """نفس cards_generator_refill_form / cards_generator_user_form: POST card/generate"""
    if g.qty < 1 or g.qty > 10000:
        raise HTTPException(400, "العدد من 1 لـ 10000")
    owner = _manager_id()
    if g.type == 1:
        if not g.profile_id:
            raise HTTPException(400, "اختار الباقة")
        p = {"type": 1, "qty": g.qty, "value": g.value, "expiration": g.expiration, "profile_id": g.profile_id,
             "prefix": g.prefix, "username_size": g.username_size, "password_size": g.password_size,
             "mac_login": 1 if g.mac_login else 0, "sim_sessions": g.sim_sessions, "owner": owner,
             "password_username": 1 if g.password_username else 0, "use_fixed_password": 1 if g.use_fixed_password else 0,
             "fixed_password": g.fixed_password}
    else:
        p = {"type": 0, "qty": g.qty, "value": g.value, "expiration": g.expiration, "prefix": g.prefix,
             "pin_size": g.pin_size, "auto_activate": 1 if g.auto_activate else 0,
             "profile_id": g.profile_id if g.auto_activate else None, "owner": owner, "addon_id": g.addon_id}
    res = sas_or_502(sas_admin.call, "POST", "card/generate", p, "توليد الكروت")
    return {"ok": True, "message": res.get("message") if isinstance(res, dict) else None}


@app.post("/api/manager/cards/series/{series}/{act}", dependencies=[Depends(manager_auth)])
def cards_series_act(series: str, act: str):
    if act not in ("suspend", "release"):
        raise HTTPException(400, "عملية غير معروفة")
    sas_or_502(sas_admin.call, "GET", f"series/{act}/{series}", None, "الإيقاف" if act == "suspend" else "التشغيل")
    return {"ok": True}


@app.delete("/api/manager/cards/series/{series}", dependencies=[Depends(manager_auth)])
def cards_series_delete(series: str):
    sas_or_502(sas_admin.call, "GET", f"series/delete/{series}", None, "حذف السلسلة")
    return {"ok": True}


class SeriesExpiryIn(BaseModel):
    series: list
    new_expiry: str     # YYYY-MM-DD


@app.post("/api/manager/cards/expiry", dependencies=[Depends(manager_auth)])
def cards_series_expiry(e: SeriesExpiryIn):
    sas_or_502(sas_admin.call, "POST", "series/changeExpiry", {"series": e.series, "new_expiry": e.new_expiry[:10]},
               "تغيير الانتهاء")
    return {"ok": True}


def _all_series():
    out, page = [], 1
    while page <= 50:
        t = _table("index/series", page, 200, "series_date", "desc")
        out += t["data"]
        if len(t["data"]) < 200:
            break
        page += 1
    return out


@app.post("/api/manager/cards/purge-expired", dependencies=[Depends(manager_auth)])
def cards_purge_expired(confirm: bool = False):
    """السلاسل اللي تاريخ انتهائها عدّى — من غير confirm بيرجّع القائمة بس، وبـ confirm بيحذفها (series/bulkDelete)"""
    today = datetime.now().strftime("%Y-%m-%d")
    expired = [s for s in _all_series() if str(s.get("expiration") or "")[:10] and str(s.get("expiration"))[:10] < today]
    names = [s.get("series") for s in expired if s.get("series")]
    if confirm and names:
        sas_or_502(sas_admin.call, "POST", "series/bulkDelete", names, "مسح المنتهي")
    return {"count": len(names), "series": expired if not confirm else names, "deleted": bool(confirm and names)}


# القوالب: cardDesign (GET/POST) و cardDesign/{id} (GET/PUT/DELETE) — {name, items, is_public}
@app.get("/api/manager/cards/designs", dependencies=[Depends(manager_auth)])
def designs_list():
    status, j = sas_or_502(sas_admin.request, "GET", "cardDesign")
    d = _data(j)
    return {"data": d if isinstance(d, list) else SasAdmin._rows(j)}


@app.get("/api/manager/cards/designs/{did}", dependencies=[Depends(manager_auth)])
def designs_get(did: int):
    status, j = sas_or_502(sas_admin.request, "GET", f"cardDesign/{did}")
    return {"data": _data(j)}


class DesignIn(BaseModel):
    name: str
    items: list
    is_public: bool = False


@app.post("/api/manager/cards/designs", dependencies=[Depends(manager_auth)])
def designs_create(d: DesignIn):
    res = sas_or_502(sas_admin.call, "POST", "cardDesign", {"id": -1, "name": d.name, "items": d.items, "is_public": d.is_public},
                     "حفظ القالب")
    return {"ok": True, "id": res.get("id") if isinstance(res, dict) else None}


@app.put("/api/manager/cards/designs/{did}", dependencies=[Depends(manager_auth)])
def designs_update(did: int, d: DesignIn):
    sas_or_502(sas_admin.call, "PUT", f"cardDesign/{did}", {"id": did, "name": d.name, "items": d.items, "is_public": d.is_public},
               "حفظ القالب")
    return {"ok": True}


@app.delete("/api/manager/cards/designs/{did}", dependencies=[Depends(manager_auth)])
def designs_delete(did: int):
    sas_or_502(sas_admin.call, "DELETE", f"cardDesign/{did}", None, "حذف القالب")
    return {"ok": True}



# ---------------------------------------------------------------- لوحة الويب (آيفون) — نفس برنامج العميل
# بتتبني على GitHub وتتحط في server/portal (جوه نسخة git على السيرفر)، وبتتقدّم على /portal
_PORTAL = os.getenv("PORTAL_DIR") or next((d for d in ("/opt/master-src/server/portal",
                                                      os.path.join(os.path.dirname(os.path.abspath(__file__)), "portal"))
                                           if os.path.isfile(os.path.join(d, "index.html"))), None)
if _PORTAL:
    from fastapi.staticfiles import StaticFiles
    app.mount("/portal", StaticFiles(directory=_PORTAL, html=True), name="portal")


# اللوحة شغالة كمان على نفس بورت سيرفر الشحن (8090) من غير أي إعداد في الراوتر:
#   /           → اللوحة
#   /user/...   → بوابة المشترك في SAS (نفس اللي بيستخدمه برنامج العميل)
#   /topup/...  → نفس API سيرفر الشحن (اللوحة بتنادي عليه بالاسم ده)
@app.middleware("http")
async def _topup_prefix(request, call_next):
    p = request.scope.get("path", "")
    if p == "/topup" or p.startswith("/topup/"):
        request.scope["path"] = p[len("/topup"):] or "/"
        request.scope["raw_path"] = request.scope["path"].encode()
    return await call_next(request)


@app.get("/", include_in_schema=False)
def _root():
    from fastapi.responses import RedirectResponse
    return RedirectResponse("/portal/" if _PORTAL else "/app")


from fastapi import Request as _Req  # noqa: E402


@app.api_route("/user/{path:path}", methods=["GET", "POST", "PUT", "DELETE"], include_in_schema=False)
async def _sas_user_proxy(path: str, request: _Req):
    """بوابة المشترك في SAS عن طريق سيرفر الشحن — علشان اللوحة وبرنامج العميل يشتغلوا من بره على 8090"""
    import asyncio
    body = await request.body()
    hdrs = {k: v for k, v in request.headers.items() if k.lower() in ("authorization", "content-type", "accept", "accept-language")}
    url = f"{SAS_HOST.rstrip('/')}/user/{path}"
    def go():
        return requests.request(request.method, url, params=dict(request.query_params), data=body or None,
                                headers=hdrs, timeout=30, allow_redirects=False)
    try:
        r = await asyncio.get_event_loop().run_in_executor(None, go)
    except requests.RequestException:
        raise HTTPException(502, "تعذر الاتصال بسيرفر SAS")
    keep = {k: v for k, v in r.headers.items() if k.lower() in ("content-type", "cache-control", "location")}
    return Response(content=r.content, status_code=r.status_code, headers=keep)


@app.get("/api/my/journal")
def my_journal(count: int = 20, user=Depends(client_user)):
    """حركات رصيد العميل من سجل SAS (index/UserJournal) — إضافة رصيد أو سحب، بالمبلغ والرصيد بعدها"""
    uid = _client_uid(user)
    status, j = sas_or_502(sas_admin.request, "POST", f"index/UserJournal/{uid}",
                           {"page": 1, "count": max(1, min(count, 100)), "sortBy": "created_at", "direction": "desc", "search": ""})
    out = []
    for r in SasAdmin._rows(j):
        inbound = str(r.get("crid")) == str(uid)
        out.append({"id": r.get("id"), "created_at": r.get("created_at"), "amount": _num(r.get("amount")) or 0,
                    "inbound": inbound, "kind": "إضافة رصيد" if inbound else "سحب",
                    "label": journal_label(r.get("operation"), inbound), "description": r.get("description"),
                    "balance": _num(r.get("balance"))})
    return {"data": out}



DELETABLE = ("pending", "awaiting_proof", "expired", "cancelled", "rejected")


def _delete_request(r):
    if r.get("proof_path"):
        try:
            os.remove(r["proof_path"])
        except OSError:
            pass
    q("UPDATE sms SET request_id=NULL WHERE request_id=?", (r["id"],), commit=True)
    q("DELETE FROM requests WHERE id=?", (r["id"],), commit=True)


@app.delete("/api/manager/requests/{rid}", dependencies=[Depends(manager_auth)])
def request_delete(rid: int):
    """مسح طلب مش مكتمل (اتعمل ومتحوّلش، أو مترفعتش صورة، أو انتهى/اتلغى/اترفض) — الطلبات اللي تمت مبتتمسحش"""
    r = q("SELECT * FROM requests WHERE id=?", (rid,), one=True)
    if not r:
        raise HTTPException(404, "الطلب مش موجود")
    if r["status"] not in DELETABLE:
        raise HTTPException(400, "الطلب ده مينفعش يتمسح (" + STATUS_NAMES.get(r["status"], r["status"]) + ")")
    _delete_request(r)
    return {"ok": True}


@app.post("/api/manager/requests/purge", dependencies=[Depends(manager_auth)])
def requests_purge():
    """مسح كل الطلبات اللي انتهت مدتها أو اتلغت أو اترفضت أو مستنية صورة ومترفعتش بعد ما وقتها خلص"""
    expire_old()
    rows = q("SELECT * FROM requests WHERE status IN ('expired','cancelled','rejected') "
             "OR (status='awaiting_proof' AND proof_path IS NULL AND created_at < ?)", (now() - PROOF_HOURS * 3600,))
    for r in rows:
        _delete_request(r)
    return {"ok": True, "deleted": len(rows)}


@app.delete("/api/manager/notifications/{nid}", dependencies=[Depends(manager_auth)])
def notification_delete(nid: int):
    """مسح إشعار تحويل من القائمة (تحويل جه من غير طلب، أو متجاهل) — الإشعارات اللي اتأكد بيها طلب مبتتمسحش"""
    n = q("SELECT * FROM sms WHERE id=?", (nid,), one=True)
    if not n:
        raise HTTPException(404, "الإشعار مش موجود")
    if n["status"] == "matched":
        raise HTTPException(400, "الإشعار ده اتأكد بيه طلب شحن — مينفعش يتمسح")
    q("UPDATE requests SET sms_id=NULL WHERE sms_id=?", (nid,), commit=True)
    q("DELETE FROM sms WHERE id=?", (nid,), commit=True)
    return {"ok": True}


@app.post("/api/manager/notifications/purge", dependencies=[Depends(manager_auth)])
def notifications_purge(kind: str = "all"):
    """مسح جماعي: unmatched = تحويلات من غير طلب، ignored = المتجاهلة، all = الاتنين + المش متأكد منها"""
    statuses = {"unmatched": ("unmatched",), "ignored": ("ignored", "duplicate"),
                "all": ("unmatched", "uncertain", "ignored", "duplicate")}.get(kind)
    if not statuses:
        raise HTTPException(400, "نوع غير معروف")
    rows = q(f"SELECT id FROM sms WHERE status IN ({','.join('?' * len(statuses))})", statuses)
    for r in rows:
        q("UPDATE requests SET sms_id=NULL WHERE sms_id=?", (r["id"],), commit=True)
        q("DELETE FROM sms WHERE id=?", (r["id"],), commit=True)
    return {"ok": True, "deleted": len(rows)}


# ---------------------------------------------------------------- تنبيهات الاستهلاك والتجديد للعميل
USAGE_STEPS = (100, 90, 75)
DAY_STEPS = (1, 2, 3)


def _fmt_gb(b):
    return f"{b / 1024 ** 3:.1f} GB" if b >= 1024 ** 3 else f"{b / 1024 ** 2:.0f} MB"


@app.get("/api/my/usage-alerts")
def my_usage_alerts(response: Response, user=Depends(client_user)):
    """التنبيهات المستحقة دلوقتي: استهلاك 75٪/90٪/100٪، وفاضل 3/2/1 يوم على التجديد، والباقة خلصت.
    كل تنبيه ليه key ثابت مربوط بتاريخ الانتهاء — البرنامج بيظهره مرة واحدة، ومع التجديد الدورة بتبدأ من جديد."""
    response.headers["Cache-Control"] = "no-store"
    uid = _client_uid(user)
    status, j = sas_or_502(sas_admin.request, "GET", f"user/overview/{uid}")
    ov = _data(j) or {}
    exp_s = str(ov.get("expiration") or "")
    cycle = exp_s[:16]
    out = []
    # الاستهلاك
    try:
        limit = _profile_limit_bytes(ov.get("profile_id"))
        remaining = _num(ov.get("remaining_rxtx"))
        if limit and remaining is not None:
            total = max(limit, remaining)
            pct = max(0.0, min(100.0, (1 - remaining / total) * 100)) if total else 0
            for step in USAGE_STEPS:
                if pct >= step:
                    if step == 100:
                        title, body = "خلصت جيجات الباقة", "استهلكت باقتك كلها. اشحن أو اشتري جيجات إضافية علشان النت يرجع بسرعته."
                    else:
                        title = f"استهلكت {step}٪ من باقتك"
                        body = f"فاضل {_fmt_gb(max(remaining, 0))} من باقة {ov.get('profile_name') or ''}. لو محتاج زيادة اشتري جيجات إضافية من البرنامج."
                    out.append({"key": f"u{step}|{cycle}", "kind": "usage", "title": title, "body": body})
                    break
    except Exception as e:  # noqa
        log.warning("usage alert %s: %s", uid, e)
    # الأيام
    exp = _parse_dt(exp_s)
    if exp:
        secs = (exp - datetime.now()).total_seconds()
        if secs <= 0:
            out.append({"key": f"d0|{cycle}", "kind": "days", "title": "باقتك انتهت",
                        "body": "مدة الباقة خلصت. جدّد دلوقتي من البرنامج علشان النت يرجع."})
        else:
            days = int(secs // 86400) + 1   # فاضل كام يوم (اليوم الجاري محسوب)
            for d in DAY_STEPS:
                if days <= d:
                    word = {1: "بكرة", 2: "بعد يومين", 3: "بعد 3 أيام"}[d] if d > 1 or secs > 3600 * 12 else "النهارده"
                    out.append({"key": f"d{d}|{cycle}", "kind": "days", "title": f"تجديد الباقة {word}",
                                "body": f"باقتك بتنتهي {exp.strftime('%Y-%m-%d %H:%M')}. اشحن رصيدك وجدّد قبل المعاد علشان النت ميقفش."})
                    break
    return {"data": out}


# ---------------------------------------------------------------- ظهور الباقة للعميل + الخدمات الإضافية لكل باقة
# من فورم الباقة في لوحة SAS: available_ucp (switch) و extension_allowed_profiles (أرقام الباقات الأساسية،
# متخزنة على الباقة الإضافية type=3 نفسها)
def _ids(v):
    out = []
    for x in v or []:
        x = x.get("id") if isinstance(x, dict) else x
        try:
            out.append(int(x))
        except (TypeError, ValueError):
            pass
    return out


def _put_profile(pid, changes):
    status, j = sas_or_502(sas_admin.request, "GET", f"profile/{pid}")
    cur = _data(j)
    if not cur:
        raise HTTPException(404, "الباقة مش موجودة")
    cur.update(changes)
    sas_or_502(sas_admin.call, "PUT", f"profile/{pid}", cur, "تعديل الباقة")
    _drop_profile_caches(pid)


@app.get("/api/manager/profiles/{pid}/extensions", dependencies=[Depends(manager_auth)])
def profile_extensions(pid: int):
    exts = [p for p in _all_profiles() if str(_first(p, "type")) == "3"]
    out = []
    for e in exts:
        eid = int(_first(e, "id"))
        d = _profile_details(eid) or {}
        out.append({"id": eid, "name": _first(e, "name") or d.get("name"),
                    "price": _num(d.get("price")), "traffic_mb": _num(d.get("traffic_amount")),
                    "allowed": pid in _ids(d.get("extension_allowed_profiles"))})
    status, j = sas_or_502(sas_admin.request, "GET", f"profile/{pid}")
    cur = _data(j) or {}
    return {"data": out, "visible": str(cur.get("available_ucp")) == "1"}


class ProfileExtrasIn(BaseModel):
    visible: Optional[bool] = None
    extensions: Optional[List[int]] = None


@app.put("/api/manager/profiles/{pid}/extras", dependencies=[Depends(manager_auth)])
def profile_extras(pid: int, body: ProfileExtrasIn):
    if body.visible is not None:
        _put_profile(pid, {"available_ucp": 1 if body.visible else 0})
    changed = 0
    if body.extensions is not None:
        want = set(body.extensions)
        for e in [p for p in _all_profiles() if str(_first(p, "type")) == "3"]:
            eid = int(_first(e, "id"))
            _cache.pop(f"prof:{eid}", None)
            d = _profile_details(eid) or {}
            cur = _ids(d.get("extension_allowed_profiles"))
            has = pid in cur
            if (eid in want) != has:
                new = [x for x in cur if x != pid] + ([pid] if eid in want else [])
                _put_profile(eid, {"extension_allowed_profiles": new})
                changed += 1
    return {"ok": True, "changed": changed}


# ---------------------------------------------------------------- باقات السرعة المخفضة (FUP) لاختيار «الباقة بعد الحد اليومي/الحجم/الانتهاء»
# نفس فورم الباقة في لوحة SAS: الاختيارات من list/profile/2 + None
@app.get("/api/manager/profile-fup", dependencies=[Depends(manager_auth)])
def profile_fup_list():
    status, j = sas_or_502(sas_admin.request, "GET", "list/profile/2")
    rows = j.get("data") if isinstance(j, dict) else j
    out = []
    for r in rows or []:
        if isinstance(r, dict) and r.get("id") is not None:
            out.append({"id": int(r["id"]), "name": r.get("name")})
    return {"data": out}



# ---------------------------------------------------------------- إضافة الرصيد تلقائياً بعد رفع صورة التحويل
# العميل رفع الصورة ومحدش راجعها خلال N دقيقة (المدير مش متاح أو برنامجه مش متصل) → الرصيد يتضاف
# والطلب يفضل "محتاج مراجعة" لحد ما المدير يقول سليمة أو مشبوهة (ومع مشبوهة يقدر يسحب المبلغ).
AUTO_PROOF_DEFAULT = int(os.getenv("AUTO_PROOF_MINUTES", "1"))


def auto_proof_minutes():
    row = q("SELECT value FROM settings WHERE key='auto_proof_minutes'", one=True)
    try:
        return max(0, int(row["value"])) if row and str(row["value"]).strip() != "" else AUTO_PROOF_DEFAULT
    except (TypeError, ValueError):
        return AUTO_PROOF_DEFAULT


def auto_credit_proofs():
    mins = auto_proof_minutes()
    if mins <= 0 or not _auto_topup_on():
        return 0
    done = 0
    with _match_lock:
        # proof_verified=0 معناها OCR قرأ الصورة ولقاها مش مطابقة → تفضل للمراجعة اليدوية.
        # NULL (متعذّر القراءة/OCR مش متاح) أو 1 (مؤكدة) → تتشحن تلقائيًا بعد المهلة زي الأول.
        rows = q("SELECT * FROM requests WHERE status='review' AND proof_path IS NOT NULL AND sms_id IS NULL "
                 "AND (proof_verified IS NULL OR proof_verified=1) "
                 "AND proof_at IS NOT NULL AND proof_at < ?", (now() - mins * 60,))
        for r in rows:
            # تأكيد إن محدش غيّر الطلب في اللحظة دي
            cur = q("SELECT status FROM requests WHERE id=?", (r["id"],), one=True)
            if not cur or cur["status"] != "review":
                continue
            ok, err = complete_request(r, by="auto-proof")
            if ok:
                q("UPDATE requests SET auto_credited=1 WHERE id=?", (r["id"],), commit=True)
                done += 1
                log.info("request %s auto-credited after proof (%s min)", r["id"], mins)
    return done


def _auto_proof_loop():
    while True:
        try:
            auto_credit_proofs()
        except Exception as e:  # noqa
            log.warning("auto proof loop: %s", e)
        time.sleep(15)


threading.Thread(target=_auto_proof_loop, daemon=True, name="auto-proof").start()


class AutoProofIn(BaseModel):
    minutes: int
    auto_topup: Optional[bool] = None


@app.get("/api/manager/auto-proof", dependencies=[Depends(manager_auth)])
def get_auto_proof():
    pending = q("SELECT COUNT(*) AS n FROM requests WHERE status='completed' AND auto_credited=1 AND verdict IS NULL", one=True)
    return {"minutes": auto_proof_minutes(), "needs_review": pending["n"] if pending else 0,
            "auto_topup": _auto_topup_on(), "ocr_available": proof_ocr.available()}


@app.put("/api/manager/auto-proof", dependencies=[Depends(manager_auth)])
def set_auto_proof(body: AutoProofIn):
    m = max(0, min(int(body.minutes), 24 * 60))
    q("INSERT OR REPLACE INTO settings(key, value, updated_at) VALUES('auto_proof_minutes', ?, ?)", (str(m), now()), commit=True)
    if body.auto_topup is not None:
        q("INSERT OR REPLACE INTO settings(key, value, updated_at) VALUES('auto_topup', ?, ?)",
          ("1" if body.auto_topup else "0", now()), commit=True)
    return {"minutes": m, "auto_topup": _auto_topup_on()}


# ================================================================ تخفيف حجم البيانات: مسح صور/سجلات التحويلات القديمة
def _int_setting(key, default=0):
    r = q("SELECT value FROM settings WHERE key=?", (key,), one=True)
    try:
        return int(float(r["value"])) if r and r["value"] not in (None, "") else default
    except (TypeError, ValueError):
        return default


def retention_cleanup():
    """مسح تلقائي لتخفيف حجم البيانات — بيلمس بس الطلبات اللي «تمت» (status='completed'):
       proof_keep_days = يمسح صورة التحويل الأقدم من المدة دي (يسيب السجل نفسه).
       tx_keep_days    = يمسح سجل التحويل كله الأقدم من المدة دي (السجل + صورته).
       0 = مقفول (مفيش مسح). العُمر بيتحسب من updated_at (وقت الإكمال)."""
    t = now()
    imgs = recs = 0
    pd = _int_setting("proof_keep_days", 0)
    if pd > 0:
        cut = t - pd * 86400
        for r in q("SELECT id, proof_path FROM requests WHERE status='completed' "
                   "AND proof_path IS NOT NULL AND proof_path != '' AND updated_at < ?", (cut,)):
            try:
                if r["proof_path"] and os.path.exists(r["proof_path"]):
                    os.remove(r["proof_path"])
            except OSError:
                pass
            q("UPDATE requests SET proof_path=NULL WHERE id=?", (r["id"],), commit=True)
            imgs += 1
    td = _int_setting("tx_keep_days", 0)
    if td > 0:
        cut = t - td * 86400
        for r in q("SELECT * FROM requests WHERE status='completed' AND updated_at < ?", (cut,)):
            _delete_request(r)   # بيمسح صورة الطلب كمان
            recs += 1
    return imgs, recs


class RetentionIn(BaseModel):
    proof_keep_days: Optional[int] = None
    tx_keep_days: Optional[int] = None


@app.get("/api/manager/retention", dependencies=[Depends(manager_auth)])
def get_retention():
    n_img = 0
    try:
        n_img = sum(1 for f in os.listdir(PROOF_DIR) if os.path.isfile(os.path.join(PROOF_DIR, f)))
    except OSError:
        pass
    done = q("SELECT COUNT(*) AS n FROM requests WHERE status='completed'", one=True)
    return {"proof_keep_days": _int_setting("proof_keep_days", 0),
            "tx_keep_days": _int_setting("tx_keep_days", 0),
            "proof_count": n_img,
            "completed_count": (done["n"] if done else 0)}


@app.put("/api/manager/retention", dependencies=[Depends(manager_auth)])
def set_retention(body: RetentionIn):
    if body.proof_keep_days is not None:
        q("INSERT OR REPLACE INTO settings(key, value, updated_at) VALUES('proof_keep_days', ?, ?)",
          (str(max(0, min(int(body.proof_keep_days), 3650))), now()), commit=True)
    if body.tx_keep_days is not None:
        q("INSERT OR REPLACE INTO settings(key, value, updated_at) VALUES('tx_keep_days', ?, ?)",
          (str(max(0, min(int(body.tx_keep_days), 3650))), now()), commit=True)
    imgs, recs = retention_cleanup()   # طبّق فورًا بعد الحفظ
    return {"proof_keep_days": _int_setting("proof_keep_days", 0),
            "tx_keep_days": _int_setting("tx_keep_days", 0),
            "cleaned_images": imgs, "cleaned_records": recs}


def _retention_loop():
    import time as _t
    _t.sleep(90)   # استنى بعد الإقلاع
    while True:
        try:
            retention_cleanup()
        except Exception as e:  # noqa: BLE001 — التنظيف ميوقفش السيرفر
            log.warning("retention: %s", e)
        _t.sleep(6 * 3600)   # كل 6 ساعات


threading.Thread(target=_retention_loop, daemon=True, name="retention").start()


class VerdictIn(BaseModel):
    verdict: str                 # ok | suspect
    withdraw: bool = False       # مع "مشبوهة": اسحب المبلغ من رصيد المشترك
    disable: bool = False        # مع "مشبوهة": وقّف المشترك


@app.post("/api/manager/requests/{rid}/verdict", dependencies=[Depends(manager_auth)])
def request_verdict(rid: int, body: VerdictIn):
    r = q("SELECT * FROM requests WHERE id=?", (rid,), one=True)
    if not r:
        raise HTTPException(404, "الطلب مش موجود")
    if body.verdict not in ("ok", "suspect"):
        raise HTTPException(400, "الحكم لازم يكون سليمة أو مشبوهة")
    if r["status"] != "completed":
        raise HTTPException(400, "الطلب ده لسه ما اتضافش")
    notes = []
    if body.verdict == "suspect":
        uid = r.get("sas_user_id") or sas_admin.find_user_id(r["username"])
        if body.withdraw and r.get("verdict") != "suspect":
            sas_or_502(sas_admin.withdraw, uid, r["amount"], f"سحب تحويل مشبوه — طلب #{rid}")
            notes.append("اتسحب المبلغ")
        if body.disable:
            sas_or_502(sas_admin.call, "POST", "user/disable", {"user_ids": [int(uid)]}, "إيقاف المشترك")
            try:
                _disconnect(uid)
            except Exception:  # noqa
                pass
            notes.append("المشترك اتوقف")
    note = (r.get("note") or "") + (f" | مشبوهة: {'، '.join(notes)}" if notes else "")
    q("UPDATE requests SET verdict=?, verdict_at=?, note=? WHERE id=?",
      (body.verdict, now(), note if body.verdict == "suspect" else r.get("note"), rid), commit=True)
    return present_request(q("SELECT * FROM requests WHERE id=?", (rid,), one=True))


# ================================================================ خطوط WE: متابعة الكمية + شحن تلقائي + تنبيهات
# الحساب بيتقري من my.te.eg (we_client). الباسورد بيتحفظ على السيرفر بس وعمره ما بيرجع للبرنامج.
import json as _json
from we_client import WE, WEError, NeedCaptcha

WE_KEYS = ("we_number", "we_password", "we_auto", "we_threshold", "we_warn", "we_addon_inst", "we_addon_name",
           "we_interval", "tg_token", "tg_chat", "we_state",
           "mail_host", "mail_port", "mail_user", "mail_pass", "mail_to", "we_bal_packs", "we_session", "we_total_gb", "we_warn_gb", "we_crit_gb",
           "we_plan_remind", "we_plan_days", "we_plan_state")
q("CREATE TABLE IF NOT EXISTS we_log (id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER, level TEXT, text TEXT)",
  commit=True)
_we_lock = threading.Lock()


def _we_get():
    d = {r["key"][0:]: r["value"] for r in q("SELECT key, value FROM settings WHERE key IN (%s)" %
                                              ",".join("?" * len(WE_KEYS)), WE_KEYS)}
    d.setdefault("we_auto", "1")
    d.setdefault("we_threshold", "10")
    d.setdefault("we_warn", "20")
    d.setdefault("we_interval", "15")
    d.setdefault("we_bal_packs", "2")
    d.setdefault("we_plan_remind", "1")
    d.setdefault("we_plan_days", "3")
    return d


def _we_set(**kv):
    for k, v in kv.items():
        q("INSERT OR REPLACE INTO settings(key, value, updated_at) VALUES(?, ?, ?)", (k, "" if v is None else str(v), now()),
          commit=True)


def _we_state():
    try:
        return _json.loads(_we_get().get("we_state") or "{}")
    except ValueError:
        return {}


def _we_log(level, text):
    q("INSERT INTO we_log(at, level, text) VALUES(?, ?, ?)", (now(), level, text), commit=True)
    q("DELETE FROM we_log WHERE id < (SELECT MAX(id) - 500 FROM we_log)", commit=True)
    log.info("WE [%s] %s", level, text)


def _tg_send(text, cfg=None):
    cfg = cfg or _we_get()
    tok, chat = (cfg.get("tg_token") or "").strip(), (cfg.get("tg_chat") or "").strip()
    if not tok or not chat:
        return False, "تيليجرام مش متظبط"
    try:
        r = requests.post(f"https://api.telegram.org/bot{tok}/sendMessage",
                          json={"chat_id": chat, "text": text}, timeout=15)
        ok = r.ok and (r.json() or {}).get("ok")
        return bool(ok), "" if ok else (r.json() or {}).get("description", f"HTTP {r.status_code}")
    except Exception as e:  # noqa
        return False, str(e)


def _tg_send_photo(image_data_url, caption, cfg=None):
    """صورة (data:image/...;base64,...) على تيليجرام — بيرجّع (ok, message_id أو الخطأ)."""
    import base64
    cfg = cfg or _we_get()
    tok, chat = (cfg.get("tg_token") or "").strip(), (cfg.get("tg_chat") or "").strip()
    if not tok or not chat:
        return False, "تيليجرام مش متظبط"
    try:
        raw = base64.b64decode((image_data_url or "").split(",")[-1])
        r = requests.post(f"https://api.telegram.org/bot{tok}/sendPhoto", data={"chat_id": chat, "caption": caption},
                          files={"photo": ("captcha.jpg", raw, "image/jpeg")}, timeout=30)
        j = r.json() if r.content else {}
        if j.get("ok"):
            return True, (j.get("result") or {}).get("message_id")
        return False, j.get("description", f"HTTP {r.status_code}")
    except Exception as e:  # noqa
        return False, str(e)


# ---------------------------------------------------------------- كود صورة WE عن طريق تيليجرام
# لما WE يطلب الكود: الصورة بتتبعت على تيليجرام، والمدير يرد بالكود (رسالة نصية في نفس الشات) والسيرفر يكمّل الدخول.
# الكود بيكتبه إنسان — مفيش أي قراية آلية للصورة.
_TG_CODE_RE = re.compile(r"^[A-Za-z0-9]{3,8}$")


def _we_tg_captcha(image, force=False):
    st = _we_state()
    cap = st.get("captcha") or {}
    if not image:
        return
    if not force and now() - int(cap.get("tg_at") or 0) < 30 * 60:
        return   # مبعوتة من شوية — مش هنزحم الشات
    # للمدير ولجروبات الكابتشا — أول رد صح بيتاخد
    msgs = _tg_broadcast_photo(image, _CAP_CAPTION + "\n(المدير يقدر يبعت الكود كرسالة عادية، أو /captcha لصورة تانية)")
    if msgs:
        cap.update(tg_at=now(), tg_msgs=msgs)
        st["captcha"] = cap
        _we_set(we_state=_json.dumps(st, ensure_ascii=False))


def _we_new_captcha_to_tg():
    """صورة جديدة من WE وتتبعت على تيليجرام."""
    cfg = _we_get()
    c = WE(cfg["we_number"], cfg.get("we_password") or "").captcha()
    if not c.get("requireInteraction"):
        return _we_login_code(c.get("token") or "", "")
    st = _we_state()
    st["captcha"] = {"key": c.get("token") or "", "image": c.get("captcha") or "", "at": now()}
    _we_set(we_state=_json.dumps(st, ensure_ascii=False))
    _we_tg_captcha(st["captcha"]["image"], force=True)
    return False, "اتبعتت صورة جديدة"


def _we_login_code(key, code):
    """دخول WE بالكود — (ok, رسالة)."""
    cfg = _we_get()
    we = WE(cfg["we_number"], cfg["we_password"])
    try:
        with _we_lock:
            we.login(img_key=key, img_code=code)
    except WEError as e:
        st = _we_state()
        st.pop("captcha", None)
        _we_set(we_state=_json.dumps(st, ensure_ascii=False))
        return False, str(e)
    st = _we_state()
    st.pop("captcha", None)
    _we_set(we_state=_json.dumps(st, ensure_ascii=False), we_session=_json.dumps(we.export(), ensure_ascii=False))
    _we_log("info", "اتسجل الدخول لحساب WE ✓")
    return True, "اتسجل الدخول ✓"


_TG_OFF = {"v": None}
_AR_DIG = str.maketrans("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789")


def _tg_norm(t):
    """الكود زي ما اتكتب: من غير مسافات/علامات مخفية، والأرقام العربي تبقى إنجليزي"""
    t = re.sub(r"[\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]", "", t).strip().translate(_AR_DIG)
    return t.replace(" ", "") if _TG_CODE_RE.match(t.replace(" ", "")) else t


def _tg_offset_get():
    """رقم آخر رسالة تيليجرام اتعالجت — في مفتاح لوحده (كان جوه we_state ومتابعة WE بتكتب فوقه فيرجع صفر)"""
    if _TG_OFF["v"] is None:
        r = q("SELECT value FROM settings WHERE key='tg_offset'", one=True)
        try:
            _TG_OFF["v"] = int(r["value"]) if r and r["value"] else int(_we_state().get("tg_offset") or 0)
        except (TypeError, ValueError):
            _TG_OFF["v"] = 0
    return _TG_OFF["v"]


def _tg_offset_set(v):
    _TG_OFF["v"] = v
    q("INSERT INTO settings(key, value, updated_at) VALUES('tg_offset', ?, ?) "
      "ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at", (str(v), now()), commit=True)


def _tg_loop():
    """بيستقبل ردود تيليجرام (getUpdates) — من الشات المتظبط بس."""
    time.sleep(30)
    while True:
        cfg = _we_get()
        tok, chat = (cfg.get("tg_token") or "").strip(), (cfg.get("tg_chat") or "").strip()
        if not tok or not chat:
            time.sleep(60)
            continue
        try:
            off = _tg_offset_get()
            r = requests.get(f"https://api.telegram.org/bot{tok}/getUpdates",
                             params={"offset": off, "timeout": 25, "allowed_updates": '["message"]'}, timeout=40)
            j = r.json() if r.content else {}
            if not j.get("ok"):
                time.sleep(60)
                continue
            for u in j.get("result") or []:
                _tg_offset_set(int(u.get("update_id", 0)) + 1)
                m = u.get("message") or {}
                mchat = str((m.get("chat") or {}).get("id"))
                text = _tg_norm(m.get("text") or "")
                if mchat != chat:
                    # جروبات الكابتشا: رد (Reply) على صورة الكابتشا بس — أي حاجة تانية بتتجاهل
                    _tg_group_msg(mchat, m, text)
                    continue
                try:
                    if _tg_handle_owner(text):      # أوامر الشحن: من شات المدير بس
                        continue
                except Exception as e:  # noqa
                    log.warning("tg owner cmd: %s", e)
                    _tg_send(f"⚠️ حصل خطأ: {e}")
                    continue
                if _TG_CODE_RE.match(text) and _tg_captcha_answer(text, mchat, None, "المدير"):
                    continue                        # كابتشا برنامج الشحن (الكمبيوتر)
                if text.lower() in ("/captcha", "captcha", "كود"):
                    try:
                        ok, msg = _we_new_captcha_to_tg()
                        if ok:
                            _tg_send("✅ WE دخل من غير كود")
                            threading.Thread(target=we_check, daemon=True).start()
                    except Exception as e:  # noqa
                        _tg_send(f"⚠️ مقدرتش أجيب صورة: {e}")
                    continue
                cap = st.get("captcha") or {}
                if cap.get("key") and _TG_CODE_RE.match(text):
                    ok, msg = _we_login_code(cap["key"], text)
                    if ok:
                        _tg_broadcast_text("✓ اتحلت")
                        _tg_send("✅ اتسجل الدخول لحساب WE — المتابعة رجعت تشتغل")
                        threading.Thread(target=we_check, daemon=True).start()
                    else:
                        _tg_broadcast_text("❌ الكود غلط — دي صورة جديدة")
                        try:
                            _we_new_captcha_to_tg()
                        except Exception as e:  # noqa
                            _tg_send(f"⚠️ مقدرتش أجيب صورة جديدة: {e}")
        except Exception as e:  # noqa
            log.warning("tg loop: %s", e)
            time.sleep(30)


def _tg_group_msg(mchat, m, text):
    """رد في جروب كابتشا: لازم يكون Reply على صورة الكابتشا اللي اتبعتت للجروب ده."""
    try:
        if text.split("@")[0].lower() == "/id":   # رقم الجروب — عشان المدير يضيفه في جروبات الكابتشا
            _tg_to(mchat, "sendMessage", {"text": f"رقم الجروب ده: {mchat}\nانسخه وضيفه في برنامج المدير ← الشحن الآلي ← جروبات الكابتشا"})
            return
        groups = {str(g.get("id")): g for g in _ag_jget(_ag_cfg(), "tg_cap_groups", [])
                  if isinstance(g, dict) and g.get("on", True)}
        g = groups.get(mchat)
        if not g or not _TG_CODE_RE.match(text):
            return
        frm = m.get("from") or {}
        if g.get("users") and str(frm.get("id")) not in [str(x) for x in g["users"]]:
            return
        # Reply على الصورة، أو رسالة عادية لو البوت بيشوف رسايل الجروب (Privacy مقفول في BotFather)
        reply_to = (m.get("reply_to_message") or {}).get("message_id")
        who = (frm.get("first_name") or "") + ((" " + frm["last_name"]) if frm.get("last_name") else "")
        if _tg_captcha_answer(text, mchat, reply_to, who.strip() or "جروب"):
            return
        # كابتشا دخول السيرفر لحساب WE
        st = _we_state()
        cap = st.get("captcha") or {}
        if cap.get("key") and mchat in {str(k) for k in (cap.get("tg_msgs") or {})} and \
                (reply_to is None or str((cap.get("tg_msgs") or {}).get(mchat)) == str(reply_to)):
            ok, msg = _we_login_code(cap["key"], text)
            if ok:
                _tg_broadcast_text("✓ اتحلت" + (f" (رد {who.strip()})" if who.strip() else ""))
                threading.Thread(target=we_check, daemon=True).start()
            else:
                _tg_broadcast_text("❌ الكود غلط — دي صورة جديدة")
                _we_new_captcha_to_tg()
    except Exception as e:  # noqa
        log.warning("tg group: %s", e)


threading.Thread(target=_tg_loop, daemon=True, name="tg").start()


def _mail_send(subject, text, cfg=None):
    """إيميل عن طريق SMTP (Gmail: smtp.gmail.com:587 وباسورد تطبيق App Password)."""
    import smtplib
    import ssl
    from email.mime.text import MIMEText
    cfg = cfg or _we_get()
    host, user, pw, to = (cfg.get("mail_host") or "").strip(), (cfg.get("mail_user") or "").strip(), \
        cfg.get("mail_pass") or "", (cfg.get("mail_to") or "").strip()
    if not host or not user or not pw or not to:
        return False, "الإيميل مش متظبط"
    try:
        port = int(cfg.get("mail_port") or 587)
        msg = MIMEText(text, "plain", "utf-8")
        msg["Subject"], msg["From"], msg["To"] = subject, user, to
        ctx = ssl.create_default_context()
        if port == 465:
            srv = smtplib.SMTP_SSL(host, port, timeout=20, context=ctx)
        else:
            srv = smtplib.SMTP(host, port, timeout=20)
            srv.starttls(context=ctx)
        srv.login(user, pw)
        srv.sendmail(user, [x.strip() for x in to.split(",") if x.strip()], msg.as_string())
        srv.quit()
        return True, ""
    except Exception as e:  # noqa
        return False, str(e)


def _we_alert(level, title, text, repeat_minutes=0):
    """تنبيه لبرنامج المدير (pending-count) + تيليجرام. critical بيتكرر كل repeat_minutes لحد ما يتحل."""
    st = _we_state()
    key = f"{level}|{title}"
    last = st.get("alert_sent", {})
    due = key != last.get("key") or (repeat_minutes and now() - int(last.get("at", 0)) >= repeat_minutes * 60)
    st["alert"] = {"level": level, "title": title, "text": text, "since": st.get("alert", {}).get("since")
                   if st.get("alert", {}).get("title") == title else now()}
    if due:
        st["alert_sent"] = {"key": key, "at": now()}
        icon = "🚨" if level == "critical" else ("⚠️" if level == "warn" else "✅")
        _tg_send(f"{icon} {title}\n{text}")
        _mail_send(f"{icon} {title}", text)
        _we_log(level, f"{title} — {text}")
    _we_set(we_state=_json.dumps(st, ensure_ascii=False))


def _we_clear_alert():
    st = _we_state()
    if st.get("alert"):
        st.pop("alert", None)
        st.pop("alert_sent", None)
        _we_set(we_state=_json.dumps(st, ensure_ascii=False))


def _we_plan_state():
    try:
        return _json.loads(_we_get().get("we_plan_state") or "{}")
    except ValueError:
        return {}


def _we_plan_remind(cfg, plan, bal, addon_price):
    """تذكير بتجديد الباقة الأساسية — من غير تجديد تلقائي أبدًا.
    الرصيد المطلوب = تمن الباقة الأساسية + تمن الباقة الإضافية اللي محجوز للشحن التلقائي."""
    ps = {}
    if cfg.get("we_plan_remind") == "1" and plan and plan.get("renewal_at") and plan.get("price"):
        try:
            days = float(cfg.get("we_plan_days") or 3)
        except ValueError:
            days = 3
        left = (plan["renewal_at"] - now()) / 86400
        extra = float(addon_price or 0) if cfg.get("we_auto") == "1" else 0
        need = float(plan["price"]) + extra
        if left <= days:
            when = time.strftime("%Y-%m-%d", time.localtime(plan["renewal_at"]))
            enough = bal >= need
            title = "تجديد باقة WE الأساسية قرب" if enough else "رصيد WE مش كفاية لتجديد الباقة الأساسية"
            text = (f"الخط {cfg['we_number']}: «{plan['name']}» بتتجدد يوم {when} (فاضل {max(0, left):.0f} يوم) "
                    f"وسعرها {plan['price']:g} ج.م.\nالرصيد {bal:g} ج.م"
                    + (f" — المطلوب {need:g} ج.م (الباقة الأساسية + {extra:g} ج.م محجوزين للباقة الإضافية)" if extra else
                       f" — المطلوب {need:g} ج.م")
                    + ("" if enough else f"\nناقص {need - bal:g} ج.م — اشحن الرصيد قبل الميعاد.")
                    + "\nالبرنامج مش بيجدد الباقة الأساسية تلقائي.")
            old = _we_plan_state()
            key = f"{plan['renewal_at']}|{enough}"
            ps = {"level": "info" if enough else "warn", "title": title, "text": text, "since": old.get("since") or now(),
                  "key": key, "sent_at": old.get("sent_at", 0) if old.get("key") == key else 0}
            # مرة في اليوم (ولما الحالة تتغير)
            if now() - int(ps["sent_at"]) >= 24 * 3600:
                ps["sent_at"] = now()
                icon = "📅" if enough else "⚠️"
                _tg_send(f"{icon} {title}\n{text}")
                _mail_send(f"{icon} {title}", text)
                _we_log("info" if enough else "warn", f"{title} — {text}")
    _we_set(we_plan_state=_json.dumps(ps, ensure_ascii=False))


def _we_connect(cfg):
    """جلسة WE: نستخدم المحفوظة لو لسه شغالة، وإلا تسجيل دخول جديد.
    لو WE طلب كابتشا → التنبيه بيوصل للمدير يكتب الكود من برنامج المدير (مفيش حل تلقائي للكابتشا)."""
    we = WE(cfg["we_number"], cfg["we_password"])
    try:
        saved = _json.loads(cfg.get("we_session") or "{}")
    except ValueError:
        saved = {}
    if saved and we.restore(saved) and we.alive():
        return we
    try:
        we.login()
    except NeedCaptcha as c:
        st = _we_state()
        st["captcha"] = {"key": c.key, "image": c.image, "at": now()}
        _we_set(we_state=_json.dumps(st, ensure_ascii=False), we_session="")
        _we_alert("critical", "WE محتاج تسجيل دخول",
                  "اكتب الكود اللي في الصورة (اتبعتت على تيليجرام — رد عليها بالكود) أو من «خطوط WE» في برنامج المدير — "
                  "المتابعة والتنبيهات واقفين لحد ما تدخل.", 60)
        _we_tg_captcha(c.image)
        raise WEError("محتاج كود الصورة (كابتشا) — اتبعتت على تيليجرام")
    _we_set(we_session=_json.dumps(we.export(), ensure_ascii=False))
    return we


def we_check(force_renew=False):
    """قراية الكمية والرصيد، وشحن الباقة الإضافية لو الكمية وصلت للحد."""
    cfg = _we_get()
    if not cfg.get("we_number") or not cfg.get("we_password"):
        return {"ok": False, "error": "رقم الخط أو الباسورد مش متسجلين"}
    with _we_lock:
        st = _we_state()
        try:
            we = _we_connect(cfg)
            body = we.body
            qt = we.quota()
            bal = we.balance()
        except WEError as e:
            st = _we_state()     # _we_connect ممكن يكون حفظ كابتشا وتنبيه
            st.update(last_error=str(e), checked_at=now())
            _we_set(we_state=_json.dumps(st, ensure_ascii=False))
            _we_log("error", f"فشل القراية: {e}")
            return {"ok": False, "error": str(e)}
        _we_set(we_session=_json.dumps(we.export(), ensure_ascii=False))
        if (st.get("alert") or {}).get("title") == "WE محتاج تسجيل دخول":
            st.pop("alert", None)
            st.pop("alert_sent", None)
        st.pop("captcha", None)
        sub = body.get("subscriber") or {}
        st.update(checked_at=now(), last_error="", balance=bal, quota=qt,
                  customer=(body.get("customer") or {}).get("custName"),
                  plan=sub.get("primaryOfferingEnName") or sub.get("primaryOfferingName"))
        try:
            st["plan_info"] = we.plan()
        except WEError:
            pass
        _we_set(we_state=_json.dumps(st, ensure_ascii=False))
        try:
            _we_plan_remind(cfg, st.get("plan_info"), bal, 0)
        except Exception as e:  # noqa
            log.warning("we plan remind: %s", e)

        # تنبيهات بمجموع الجيجات المتبقية في الحساب (الأساسية + أي باقات إضافية)
        rem = qt.get("remaining_gb")
        try:
            warn_gb = float(cfg.get("we_warn_gb") or 200)
            crit_gb = float(cfg.get("we_crit_gb") or 50)
        except ValueError:
            warn_gb, crit_gb = 200.0, 50.0
        result = {"ok": True, "remaining_gb": rem, "balance": bal}
        link = "\nاشحن من هنا: https://my.te.eg/echannel/#/tomoreaddon"
        if rem is not None:
            try:   # الشحن الآلي (برنامج الويندوز)
                _ag_on_quota(float(rem), bal)
            except Exception as e:  # noqa
                log.warning("agent quota hook: %s", e)
        if rem is None:
            return result
        if rem <= crit_gb:
            _we_alert("critical", "باقة WE هتخلص!",
                      f"الخط {cfg['we_number']}: فاضل {rem:g} جيجا بس (الحد الأخير {crit_gb:g} جيجا) — اشحن دلوقتي." + link, 30)
            result["level"] = "critical"
        elif rem <= warn_gb:
            _we_alert("warn", "باقة WE بتقل",
                      f"الخط {cfg['we_number']}: فاضل {rem:g} جيجا (حد التنبيه الأول {warn_gb:g} جيجا)." + link, 12 * 60)
            result["level"] = "warn"
        else:
            _we_clear_alert()
        return result

def _we_keepalive():
    """طلب خفيف كل 4 دقايق عشان جلسة WE ما تنتهيش (ونتجنب الكابتشا)."""
    cfg = _we_get()
    if not cfg.get("we_session") or not cfg.get("we_number"):
        return
    try:
        we = WE(cfg["we_number"], cfg.get("we_password") or "")
        if not (we.restore(_json.loads(cfg["we_session"])) and we.alive()):
            log.info("WE session expired")
    except Exception as e:  # noqa
        log.warning("we keepalive: %s", e)


def _we_loop():
    time.sleep(60)
    last = 0
    while True:
        cfg = _we_get()
        try:
            mins = max(5, int(cfg.get("we_interval") or 15))
        except ValueError:
            mins = 15
        try:
            if cfg.get("we_number") and cfg.get("we_password"):
                if now() - last >= mins * 60:
                    last = now()
                    we_check()
                else:
                    _we_keepalive()
        except Exception as e:  # noqa
            log.warning("we loop: %s", e)
        time.sleep(240)


threading.Thread(target=_we_loop, daemon=True, name="we-lines").start()


@app.get("/api/manager/we", dependencies=[Depends(manager_auth)])
def we_status():
    cfg = _we_get()
    st = _we_state()
    return {
        "settings": {"number": cfg.get("we_number", ""), "has_password": bool(cfg.get("we_password")),
                     "warn_gb": float(cfg.get("we_warn_gb") or 200), "crit_gb": float(cfg.get("we_crit_gb") or 50),
                     "interval": int(cfg.get("we_interval") or 15),
                     "tg_chat": cfg.get("tg_chat", ""), "has_tg_token": bool(cfg.get("tg_token")),
                     "mail_host": cfg.get("mail_host", ""), "mail_port": int(cfg.get("mail_port") or 587),
                     "mail_user": cfg.get("mail_user", ""), "mail_to": cfg.get("mail_to", ""),
                     "has_mail_pass": bool(cfg.get("mail_pass")),
                     "plan_remind": cfg.get("we_plan_remind") == "1",
                     "plan_days": float(cfg.get("we_plan_days") or 3)},
        "plan": st.get("plan_info"),
        "plan_alert": {k: v for k, v in _we_plan_state().items() if k in ("level", "title", "text")} or None,
        "state": {k: st.get(k) for k in ("checked_at", "last_error", "balance", "quota", "customer", "plan",
                                         "alert")},
        "need_captcha": bool(st.get("captcha")),
        "session": bool(cfg.get("we_session")),
        "log": [dict(r) for r in q("SELECT at, level, text FROM we_log ORDER BY id DESC LIMIT 40")],
    }


class WESettingsIn(BaseModel):
    number: Optional[str] = None
    password: Optional[str] = None     # فاضي = سيب القديم
    warn_gb: Optional[float] = None      # أول تنبيه لما مجموع الجيجات يوصل للرقم ده
    crit_gb: Optional[float] = None      # التنبيه الأخير الشديد
    interval: Optional[int] = None
    tg_token: Optional[str] = None     # فاضي = سيب القديم
    tg_chat: Optional[str] = None
    mail_host: Optional[str] = None
    mail_port: Optional[int] = None
    mail_user: Optional[str] = None
    mail_pass: Optional[str] = None    # فاضي = سيب القديم
    mail_to: Optional[str] = None
    plan_remind: Optional[bool] = None   # تذكير بتجديد الباقة الأساسية (من غير تجديد تلقائي)
    plan_days: Optional[float] = None    # قبل الميعاد بكام يوم


@app.put("/api/manager/we/settings", dependencies=[Depends(manager_auth)])
def we_settings(body: WESettingsIn):
    kv = {}
    if body.number is not None:
        kv["we_number"] = body.number.strip()
    if body.password:
        kv["we_password"] = body.password
    w = body.warn_gb if body.warn_gb is not None else float(_we_get().get("we_warn_gb") or 200)
    c = body.crit_gb if body.crit_gb is not None else float(_we_get().get("we_crit_gb") or 50)
    if c < 0 or w < 0 or c > w:
        raise HTTPException(400, "التنبيه الأخير لازم يكون أقل من (أو يساوي) التنبيه الأول")
    if body.warn_gb is not None:
        kv["we_warn_gb"] = f"{body.warn_gb:g}"
    if body.crit_gb is not None:
        kv["we_crit_gb"] = f"{body.crit_gb:g}"
    if body.interval is not None:
        kv["we_interval"] = str(max(5, min(int(body.interval), 240)))
    if body.tg_token:
        kv["tg_token"] = body.tg_token.strip()
    if body.tg_chat is not None:
        kv["tg_chat"] = body.tg_chat.strip()
    for f in ("mail_host", "mail_user", "mail_to"):
        v = getattr(body, f)
        if v is not None:
            kv[f] = v.strip()
    if body.mail_port is not None:
        kv["mail_port"] = str(body.mail_port)
    if body.mail_pass:
        kv["mail_pass"] = body.mail_pass
    if body.plan_remind is not None:
        kv["we_plan_remind"] = "1" if body.plan_remind else "0"
        if not body.plan_remind:
            kv["we_plan_state"] = "{}"
    if body.plan_days is not None:
        kv["we_plan_days"] = f"{max(0, min(body.plan_days, 30)):g}"
    _we_set(**kv)
    return we_status()


@app.post("/api/manager/we/check", dependencies=[Depends(manager_auth)])
def we_check_now():
    return {"result": we_check(), **we_status()}


@app.post("/api/manager/we/telegram-test", dependencies=[Depends(manager_auth)])
def we_tg_test():
    ok, err = _tg_send("✅ تجربة تنبيهات خطوط WE من سيرفر Master")
    if not ok:
        raise HTTPException(400, f"ما وصلتش: {err}")
    return {"ok": True}


@app.post("/api/manager/we/mail-test", dependencies=[Depends(manager_auth)])
def we_mail_test():
    ok, err = _mail_send("✅ تجربة تنبيهات خطوط WE", "الرسالة دي من سيرفر Master — التنبيهات هتوصل على الإيميل ده.")
    if not ok:
        raise HTTPException(400, f"ما وصلش: {err}")
    return {"ok": True}


@app.get("/api/manager/we/captcha", dependencies=[Depends(manager_auth)])
def we_captcha():
    """صورة كابتشا جديدة من WE (المدير يكتب الكود اللي فيها)."""
    cfg = _we_get()
    if not cfg.get("we_number"):
        raise HTTPException(400, "سجّل رقم الخط الأول")
    try:
        c = WE(cfg["we_number"], cfg.get("we_password") or "").captcha()
    except WEError as e:
        raise HTTPException(502, str(e))
    st = _we_state()
    st["captcha"] = {"key": c.get("token") or "", "image": c.get("captcha") or "", "at": now()}
    _we_set(we_state=_json.dumps(st, ensure_ascii=False))
    if not c.get("requireInteraction"):
        # WE مش طالب كود دلوقتي → ندخل على طول
        we = WE(cfg["we_number"], cfg.get("we_password") or "")
        try:
            with _we_lock:
                we.login(img_key=c.get("token") or "", img_code="")
        except WEError as e:
            raise HTTPException(400, str(e))
        st.pop("captcha", None)
        _we_set(we_state=_json.dumps(st, ensure_ascii=False), we_session=_json.dumps(we.export(), ensure_ascii=False))
        _we_log("info", "اتسجل الدخول لحساب WE ✓ (من غير كود)")
        we_check()
        return {"image": "", "required": False, "logged_in": True}
    return {"image": st["captcha"]["image"], "required": True}


class WELoginIn(BaseModel):
    code: str = ""


@app.post("/api/manager/we/login", dependencies=[Depends(manager_auth)])
def we_login(body: WELoginIn):
    cfg = _we_get()
    if not cfg.get("we_number") or not cfg.get("we_password"):
        raise HTTPException(400, "سجّل رقم الخط والباسورد الأول")
    cap = _we_state().get("captcha") or {}
    if not cap.get("key"):
        raise HTTPException(400, "هات صورة كود جديدة الأول")
    we = WE(cfg["we_number"], cfg["we_password"])
    try:
        with _we_lock:
            we.login(img_key=cap["key"], img_code=body.code.strip())
    except WEError as e:
        st = _we_state()
        st.pop("captcha", None)        # الكود بيتستخدم مرة واحدة
        _we_set(we_state=_json.dumps(st, ensure_ascii=False))
        raise HTTPException(400, f"{e} — هات صورة جديدة وجرّب تاني")
    _we_set(we_session=_json.dumps(we.export(), ensure_ascii=False))
    _we_log("info", "اتسجل الدخول لحساب WE ✓")
    return {"result": we_check(), **we_status()}


# ---------------------------------------------------------------- شحن رصيد WE بكارت مسجل (يدوي)
# الـ CVV بيتكتب كل مرة من برنامج المدير، بيتبعت لـ WE في نفس الطلب، ومش بيتحفظ ولا بيتسجل في أي حتة.
@app.get("/api/manager/we/cards", dependencies=[Depends(manager_auth)])
def we_cards():
    cfg = _we_get()
    if not cfg.get("we_number") or not cfg.get("we_password"):
        raise HTTPException(400, "سجّل رقم الخط والباسورد الأول")
    try:
        return {"data": _we_connect(cfg).cards()}
    except WEError as e:
        raise HTTPException(502, str(e))


class WEPayIn(BaseModel):
    card_id: str
    amount: float
    cvv: str


@app.post("/api/manager/we/pay", dependencies=[Depends(manager_auth)])
def we_pay(body: WEPayIn):
    cvv = (body.cvv or "").strip()
    if not re.fullmatch(r"\d{3,4}", cvv):
        raise HTTPException(400, "الـ CVV لازم 3 أو 4 أرقام")
    if not (1 <= body.amount <= 20000):
        raise HTTPException(400, "المبلغ لازم يكون بين 1 و 20000 ج.م")
    cfg = _we_get()
    try:
        we = _we_connect(cfg)
        card = next((c for c in we.cards() if c["id"] == body.card_id), None)
        if not card:
            raise HTTPException(400, "الكارت ده مش موجود في حساب WE")
        before = we.balance()
        with _we_lock:
            r = we.pay_card(body.card_id, body.amount, cvv)
    except WEError as e:
        _we_log("warn", f"شحن رصيد {body.amount:g} ج.م بالكارت اترفض: {e}")
        raise HTTPException(400, str(e))
    finally:
        cvv = None  # noqa
    label = f"{card['brand']} ****{card['last4']}"
    if not r.get("ok"):
        _we_log("warn", f"شحن {body.amount:g} ج.م بـ {label}: {r.get('error')}")
        raise HTTPException(400, r.get("error") or "الدفع ما كملش")
    time.sleep(3)
    try:
        after = we.balance()
    except WEError:
        after = None
    _we_log("info", f"اتشحن {body.amount:g} ج.م بـ {label} (عملية {r.get('transaction')})"
            + (f" — الرصيد {before:g} ← {after:g} ج.م" if after is not None else ""))
    res = we_check()
    return {"ok": True, "transaction": r.get("transaction"), "before": before, "after": after, "check": res}


# ================================================================ الباك أب التلقائي
# بيشتغل جوه السيرفر نفسه (thread) — برنامج المدير بيظبط الإعدادات بس، مش لازم يكون مفتوح.
import backup as _bk  # noqa: E402

BACKUP_DIR = os.getenv("BACKUP_DIR", os.path.join(os.path.dirname(os.path.abspath(__file__)), "backups"))
ENV_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env")
BK_KEYS = ("bk_hours", "bk_keep", "bk_tg", "bk_proofs", "bk_pass", "bk_last", "bk_status", "bk_sas", "bk_sas_acct")
_bk_lock = threading.Lock()


def _bk_get():
    d = {r["key"]: r["value"] for r in q("SELECT key, value FROM settings WHERE key IN (%s)" %
                                          ",".join("?" * len(BK_KEYS)), BK_KEYS)}
    d.setdefault("bk_hours", "24")
    d.setdefault("bk_keep", "10")
    d.setdefault("bk_tg", "1")
    d.setdefault("bk_proofs", "0")
    d.setdefault("bk_sas", "1")
    d.setdefault("bk_sas_acct", "0")
    return d


def _bk_set(**kv):
    _we_set(**kv)


def _bk_files():
    if not os.path.isdir(BACKUP_DIR):
        return []
    out = []
    for f in os.listdir(BACKUP_DIR):
        if f.endswith((".mbk", ".zip")):
            p = os.path.join(BACKUP_DIR, f)
            out.append({"name": f, "size": os.path.getsize(p), "created_at": int(os.path.getmtime(p))})
    return sorted(out, key=lambda x: x["created_at"], reverse=True)


def backup_now(reason="تلقائي", send_tg=None):
    cfg = _bk_get()
    with _bk_lock:
        os.makedirs(BACKUP_DIR, mode=0o700, exist_ok=True)
        with _db_lock:
            data, info = _bk.make(_db, ENV_PATH, PROOF_DIR, cfg.get("bk_proofs") == "1", cfg.get("bk_pass") or "",
                                  with_sas=cfg.get("bk_sas") == "1", sas_acct=cfg.get("bk_sas_acct") == "1")
        stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime())
        name = f"master-backup-{stamp}.{'mbk' if info['encrypted'] else 'zip'}"
        path = os.path.join(BACKUP_DIR, name)
        n = 1
        while os.path.exists(path):
            n += 1
            base, ext = name.rsplit(".", 1)
            path = os.path.join(BACKUP_DIR, f"{base}-{n}.{ext}")
        name = os.path.basename(path)
        with open(path, "wb") as f:
            f.write(data)
        os.chmod(path, 0o600)
        # نسيب آخر N نسخة بس
        try:
            keep = max(1, int(float(cfg.get("bk_keep") or 10)))
        except ValueError:
            keep = 10
        for old in _bk_files()[keep:]:
            try:
                os.remove(os.path.join(BACKUP_DIR, old["name"]))
            except OSError:
                pass
        tg_ok, tg_err = None, ""
        if send_tg if send_tg is not None else cfg.get("bk_tg") == "1":
            wc = _we_get()
            tok, chat = (wc.get("tg_token") or "").strip(), (wc.get("tg_chat") or "").strip()
            if tok and chat:
                cap = (f"💾 باك أب Master ({reason})\n{time.strftime('%Y-%m-%d %H:%M')} — "
                       f"{info['size'] / 1048576:.2f} ميجا"
                       + ("\n🗄 فيه قاعدة SAS4 (المشتركين والباقات والأرصدة"
                          + (" + سجلات الاستهلاك)" if info.get("sas_acct") else ")") if info.get("sas") else "")
                       + ("\n🔒 مشفّر بباسورد الباك أب" if info["encrypted"] else "\n⚠️ مش مشفّر — حط باسورد للباك أب")
                       + "\nللاسترجاع: برنامج المدير ← الباك أب ← استرجاع من ملف"
                       + ("\n(قاعدة SAS بتترجع يدوي من السيرفر)" if info.get("sas") else ""))
                tg_ok, tg_err = _bk.tg_send_file(tok, chat, name, data, cap)
            else:
                tg_ok, tg_err = False, "تيليجرام مش متظبط (من إعدادات خطوط WE)"
        status = {"at": now(), "name": name, "size": info["size"], "encrypted": info["encrypted"],
                  "proofs": info["proofs"], "sas": info.get("sas"), "sas_acct": info.get("sas_acct"),
                  "reason": reason, "tg": tg_ok, "tg_err": tg_err}
        _bk_set(bk_last=now(), bk_status=_json.dumps(status, ensure_ascii=False))
        log.info("backup %s (%s bytes) tg=%s %s", name, info["size"], tg_ok, tg_err)
        return status


def _bk_loop():
    time.sleep(90)
    while True:
        try:
            cfg = _bk_get()
            hours = float(cfg.get("bk_hours") or 0)
            if hours > 0 and now() - int(cfg.get("bk_last") or 0) >= hours * 3600:
                backup_now("تلقائي")
        except Exception as e:  # noqa
            log.warning("backup loop: %s", e)
            try:
                _bk_set(bk_last=now(), bk_status=_json.dumps({"at": now(), "error": str(e)}, ensure_ascii=False))
                _tg_send(f"⚠️ الباك أب التلقائي فشل: {e}")
            except Exception:  # noqa
                pass
        time.sleep(60)


threading.Thread(target=_bk_loop, daemon=True, name="backup").start()


def _bk_view():
    cfg = _bk_get()
    try:
        st = _json.loads(cfg.get("bk_status") or "{}")
    except ValueError:
        st = {}
    wc = _we_get()
    return {"settings": {"hours": float(cfg.get("bk_hours") or 0), "keep": int(float(cfg.get("bk_keep") or 10)),
                         "tg": cfg.get("bk_tg") == "1", "proofs": cfg.get("bk_proofs") == "1",
                         "sas": cfg.get("bk_sas") == "1", "sas_acct": cfg.get("bk_sas_acct") == "1",
                         "has_pass": bool(cfg.get("bk_pass"))},
            "tg_ready": bool((wc.get("tg_token") or "").strip() and (wc.get("tg_chat") or "").strip()),
            "last": st, "next_at": (int(cfg.get("bk_last") or 0) + int(float(cfg.get("bk_hours") or 0) * 3600))
            if float(cfg.get("bk_hours") or 0) > 0 else None,
            "files": _bk_files()}


@app.get("/api/manager/backup", dependencies=[Depends(manager_auth)])
def bk_status():
    return _bk_view()


class BackupSettingsIn(BaseModel):
    hours: Optional[float] = None       # كل كام ساعة (0 = مقفول)
    keep: Optional[int] = None          # يحتفظ بكام نسخة على السيرفر
    tg: Optional[bool] = None           # يبعت على تيليجرام
    proofs: Optional[bool] = None       # يضم صور التحويل
    password: Optional[str] = None      # باسورد التشفير ("" = شيل الباسورد)
    sas: Optional[bool] = None          # يضم قاعدة SAS4 (المشتركين والباقات والأرصدة)
    sas_acct: Optional[bool] = None     # يضم سجلات الاستهلاك (radacct) — كبيرة


@app.put("/api/manager/backup/settings", dependencies=[Depends(manager_auth)])
def bk_settings(body: BackupSettingsIn):
    kv = {}
    if body.hours is not None:
        kv["bk_hours"] = f"{max(0, min(body.hours, 24 * 30)):g}"
    if body.keep is not None:
        kv["bk_keep"] = str(max(1, min(body.keep, 200)))
    if body.tg is not None:
        kv["bk_tg"] = "1" if body.tg else "0"
    if body.proofs is not None:
        kv["bk_proofs"] = "1" if body.proofs else "0"
    if body.sas is not None:
        kv["bk_sas"] = "1" if body.sas else "0"
    if body.sas_acct is not None:
        kv["bk_sas_acct"] = "1" if body.sas_acct else "0"
    if body.password is not None:
        if body.password and len(body.password) < 6:
            raise HTTPException(400, "باسورد الباك أب لازم 6 حروف على الأقل")
        kv["bk_pass"] = body.password
    _bk_set(**kv)
    return _bk_view()


@app.post("/api/manager/backup/now", dependencies=[Depends(manager_auth)])
def bk_now():
    try:
        st = backup_now("يدوي")
    except Exception as e:  # noqa
        raise HTTPException(500, f"الباك أب فشل: {e}")
    return {"result": st, **_bk_view()}


def _bk_restart_soon():
    """بعد الاسترجاع: نقفل العملية وsystemd (Restart=always) يشغّلها تاني بالبيانات الجديدة."""
    def _bye():
        time.sleep(2)
        os._exit(0)
    threading.Thread(target=_bye, daemon=True).start()


def _bk_do_restore(blob, password, env, proofs):
    cfg = _bk_get()
    pw = password if password else (cfg.get("bk_pass") or "")
    try:
        _bk.read(blob, pw)          # نتأكد إن الملف سليم والباسورد صح قبل ما نلمس أي حاجة
    except _bk.BackupError as e:
        raise HTTPException(400, str(e))
    try:
        backup_now("قبل الاسترجاع", send_tg=False)   # نسخة أمان من الوضع الحالي
    except Exception as e:  # noqa
        raise HTTPException(500, f"مقدرتش أعمل نسخة أمان قبل الاسترجاع: {e}")
    try:
        with _db_lock:
            r = _bk.restore(blob, pw, _db, ENV_PATH, PROOF_DIR, env, proofs)
    except _bk.BackupError as e:
        raise HTTPException(400, str(e))
    log.warning("backup restored: %s", r)
    try:
        _tg_send("♻️ اتعمل استرجاع باك أب على سيرفر Master: " + "، ".join(r["restored"]))
    except Exception:  # noqa
        pass
    _bk_restart_soon()
    return {"ok": True, **r, "note": "السيرفر هيعيد تشغيل نفسه خلال ثواني"}


class BackupRestoreIn(BaseModel):
    name: str
    password: Optional[str] = None
    env: bool = False
    proofs: bool = True


@app.post("/api/manager/backup/restore", dependencies=[Depends(manager_auth)])
def bk_restore(body: BackupRestoreIn):
    name = os.path.basename(body.name)
    path = os.path.join(BACKUP_DIR, name)
    if not os.path.isfile(path):
        raise HTTPException(404, "النسخة دي مش موجودة")
    with open(path, "rb") as f:
        blob = f.read()
    return _bk_do_restore(blob, body.password, body.env, body.proofs)


@app.post("/api/manager/backup/restore-upload", dependencies=[Depends(manager_auth)])
async def bk_restore_upload(file: UploadFile = File(...), password: Optional[str] = Form(None),
                            env: bool = Form(False), proofs: bool = Form(True)):
    blob = await file.read()
    if len(blob) > 500 * 1024 * 1024:
        raise HTTPException(400, "الملف كبير أوي")
    return _bk_do_restore(blob, password, env, proofs)


@app.delete("/api/manager/backup/{name}", dependencies=[Depends(manager_auth)])
def bk_delete(name: str):
    path = os.path.join(BACKUP_DIR, os.path.basename(name))
    if os.path.isfile(path):
        os.remove(path)
    return _bk_view()


# ================================================================ مراقبة إشارة أجهزة Ubiquiti (وصلات PtP)
# السيرفر بيدخل على جهاز واحد من كل وصلة (الأفضل الـ Station) ويسحب status.cgi كل دقيقة:
# بيانات الجهاز + الطرف التاني (remote) في رد واحد. التنبيه على تيليجرام (نفس إعدادات WE) + برنامج المدير.
# قسمين: إرسال (AP) واستقبال (Station) — النوع من wireless.mode أو يحدده المدير بإيده.
# سرعة كارت الشبكة: بتظهر دايمًا، والتنبيه بس لو المدير حدد السرعة المفروضة للجهاز (lan_expect).
# أرقام الأجهزة (IP/يوزر/باسورد) بتتخزن هنا بس ومابترجعش للتطبيق أبدًا.
from concurrent.futures import ThreadPoolExecutor  # noqa: E402
import ubnt_client as _ub  # noqa: E402
import ddwrt_client as _ddwrt  # noqa: E402

q("""CREATE TABLE IF NOT EXISTS sig_devices(
  id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, host TEXT UNIQUE NOT NULL,
  username TEXT NOT NULL, password TEXT NOT NULL, enabled INTEGER DEFAULT 1, created_at INTEGER,
  level TEXT DEFAULT 'unknown', pend_level TEXT, pend_n INTEGER DEFAULT 0, fails INTEGER DEFAULT 0,
  checked_at INTEGER, ok_at INTEGER, error TEXT, last_json TEXT, reasons TEXT, alert_at INTEGER DEFAULT 0)""",
  commit=True)
q("""CREATE TABLE IF NOT EXISTS sig_history(
  device_id INTEGER NOT NULL, at INTEGER NOT NULL, signal REAL, rsignal REAL, snr REAL, rsnr REAL,
  dl_score REAL, ul_score REAL, dl_mbps REAL, ul_mbps REAL)""", commit=True)
q("CREATE INDEX IF NOT EXISTS sig_history_dev_at ON sig_history(device_id, at)", commit=True)
for _col in ("role TEXT", "lan_expect INTEGER DEFAULT 0", "kind TEXT DEFAULT 'ubnt'"):     # أعمدة جديدة (لو الجدول اتعمل قبل كده من غيرها)
    try:
        q("ALTER TABLE sig_devices ADD COLUMN " + _col, commit=True)
    except Exception:  # noqa — العمود موجود
        pass

SIG_MAX_DEVICES = 40
SIG_REPEAT_MIN = 180          # لو لسه وحشة: تذكير كل 3 ساعات
SIG_CONFIRM_POLLS = 2         # القراءة الجديدة لازم تتكرر مرتين ورا بعض قبل ما الحالة تتغيّر (يمنع الرجّة)
_SIG_DEFAULTS = {"sig_interval": "60", "sig_limit_dbm": "-65", "sig_limit_score": "50", "sig_limit_snr": "25",
                 "sig_offline_after": "3", "sig_alerts": "1", "sig_keep_days": "7"}
_sig_clients = {}
_sig_clients_lock = threading.Lock()
_sig_busy = {}                # قفل لكل جهاز: فحصين لنفس الجهاز مايشتغلوش مع بعض
_sig_busy_lock = threading.Lock()
SIG_LAN_SPEEDS = (0, 10, 100, 1000)   # 0 = من غير تنبيه


def _sig_dev_lock(did):
    with _sig_busy_lock:
        lk = _sig_busy.get(did)
        if lk is None:
            lk = _sig_busy[did] = threading.Lock()
        return lk


def _sig_log_raw():
    r = q("SELECT value FROM settings WHERE key='sig_log'", one=True)
    return (r["value"] if r else "") or "[]"


def _sig_log(level, text):
    """سجل الإشارة لوحده (آخر 100) — منفصل عن سجل WE."""
    try:
        lg = _json.loads(_sig_log_raw())
    except ValueError:
        lg = []
    lg.insert(0, {"at": now(), "level": level, "text": text})
    _we_set(sig_log=_json.dumps(lg[:100], ensure_ascii=False))


def _sig_cfg():
    d = dict(_SIG_DEFAULTS)
    keys = tuple(_SIG_DEFAULTS)
    for r in q("SELECT key, value FROM settings WHERE key IN (%s)" % ",".join("?" * len(keys)), keys):
        if r["value"] not in (None, ""):
            d[r["key"]] = r["value"]
    return d


def _sig_limits(cfg):
    return {"signal": float(cfg["sig_limit_dbm"]), "score": float(cfg["sig_limit_score"]),
            "snr": float(cfg["sig_limit_snr"])}


def _sig_client(d):
    key = (d["host"], d["username"], d["password"])
    with _sig_clients_lock:
        c = _sig_clients.get(d["id"])
        if not c or c[0] != key:
            c = (key, _ub.Ubnt(d["host"], d["username"], d["password"]))
            _sig_clients[d["id"]] = c
        return c[1]


def _sig_label(d):
    return "%s (%s)" % (d["name"] or d["host"], d["host"])


def _sig_line(sm):
    if not sm:
        return ""
    lo, re_, lk = sm["local"], sm.get("remote") or {}, sm["link"]

    def v(x, u=""):
        return "—" if x is None else ("%g%s" % (x, u))
    return ("إشارة %s / %s — SNR %s / %s — جودة %s↓ %s↑" %
            (v(lo["signal"], " dBm"), v(re_.get("signal"), " dBm"), v(lo["snr"]), v(re_.get("snr")),
             v(lk["dl_score"]), v(lk["ul_score"])))


def _sig_notify(d, old, new, reasons, sm, err, cfg, repeat=False):
    if cfg.get("sig_alerts") != "1":
        return False
    lab = _sig_label(d)
    if new == "ok":
        if old not in ("warn", "crit", "offline"):
            return False
        title, text = "✅ %s رجعت طبيعية" % lab, _sig_line(sm)
    elif new == "offline":
        title = "📡 %s مابيردش" % lab
        text = "فشل %s فحوصات ورا بعض. %s" % (d.get("fails") or cfg["sig_offline_after"], err or "")
    else:
        icon = "🚨" if new == "crit" else "⚠️"
        title = "%s%s جودة وصلة %s" % ("(تذكير) " if repeat else "", icon, lab)
        text = "\n".join(["- " + r for r in reasons] + [_sig_line(sm)])
    msg = "%s\n%s" % (title, text)
    try:
        _tg_send(msg)
    except Exception as e:  # noqa
        log.warning("signal telegram: %s", e)
    _sig_log("critical" if new in ("crit", "offline") else ("warn" if new == "warn" else "info"), title)
    return True


def _sig_ddwrt_evaluate(sm, limits):
    """تقييم AP بتاع DD-WRT: الجهاز واصل = تمام على الأقل؛ أي عميل إشارته/SNR وحشة = تنبيه.
    صفر عملاء = تمام (AP فاضي مش خطأ، بخلاف وصلة نقطة-لنقطة)."""
    lim = dict(_ub.DEFAULT_LIMITS)
    lim.update(limits or {})
    level, reasons = 0, []

    def bump(lv, msg):
        nonlocal level
        reasons.append(msg)
        level = max(level, lv)

    for p in (sm.get("stations") or []):
        who = " (%s)" % (p.get("hostname") or p.get("ip") or "عميل")
        s = p.get("signal")
        if s is not None and s < lim["signal"]:
            bump(2 if s <= lim["signal"] - 8 else 1, "إشارة%s %g dBm (الحد %g)" % (who, s, lim["signal"]))
        n = p.get("snr")
        if n is not None and n < lim["snr"]:
            bump(2 if n <= lim["snr"] - 8 else 1, "SNR%s %g (الحد %g)" % (who, n, lim["snr"]))
    return _ub.LEVELS[level], reasons


def _sig_apply(d, sm, err, cfg):
    t = now()
    cur = d["level"] or "unknown"
    new, reasons, fails, pend_level, pend_n = cur, [], d["fails"] or 0, d["pend_level"], d["pend_n"] or 0
    if sm:
        if _sig_is_ddwrt(d):
            raw, reasons = _sig_ddwrt_evaluate(sm, _sig_limits(cfg))
        else:
            raw, reasons = _ub.evaluate(sm, _sig_limits(cfg), d.get("lan_expect") or None)
        fails = 0
        if cur in ("unknown", "offline"):
            new, pend_level, pend_n = raw, None, 0
        elif raw == cur:
            pend_level, pend_n = None, 0
        else:
            pend_n = pend_n + 1 if pend_level == raw else 1
            pend_level = raw
            if pend_n >= SIG_CONFIRM_POLLS:
                new, pend_level, pend_n = raw, None, 0
        q("INSERT INTO sig_history(device_id, at, signal, rsignal, snr, rsnr, dl_score, ul_score, dl_mbps, ul_mbps) "
          "VALUES(?,?,?,?,?,?,?,?,?,?)",
          (d["id"], t, sm["local"]["signal"], (sm.get("remote") or {}).get("signal"), sm["local"]["snr"],
           (sm.get("remote") or {}).get("snr"), sm["link"]["dl_score"], sm["link"]["ul_score"],
           sm["link"]["dl_mbps"], sm["link"]["ul_mbps"]), commit=True)
    else:
        fails += 1
        if fails >= int(cfg["sig_offline_after"]):
            new = "offline"
    alert_at = d["alert_at"] or 0
    d2 = dict(d, fails=fails)
    if new != cur:
        if _sig_notify(d2, cur, new, reasons, sm, err, cfg):
            alert_at = t
        elif new in ("warn", "crit", "offline"):
            alert_at = t
    elif new in ("warn", "crit", "offline") and t - alert_at >= SIG_REPEAT_MIN * 60:
        if _sig_notify(d2, cur, new, reasons or _sig_json(d.get("reasons"), []), sm or _sig_json(d.get("last_json"), None),
                       err or d.get("error"), cfg, repeat=True):
            alert_at = t
    q("UPDATE sig_devices SET level=?, pend_level=?, pend_n=?, fails=?, checked_at=?, alert_at=?, error=?"
      + (", ok_at=?, last_json=?, reasons=?" if sm else "") + " WHERE id=?",
      (new, pend_level, pend_n, fails, t, alert_at, None if sm else err)
      + ((t, _json.dumps(sm, ensure_ascii=False), _json.dumps(reasons, ensure_ascii=False)) if sm else ())
      + (d["id"],), commit=True)


def _sig_json(s, default):
    try:
        return _json.loads(s) if s else default
    except ValueError:
        return default


def _sig_poll(d, cfg=None, fresh=False):
    lk = _sig_dev_lock(d["id"])
    if not lk.acquire(timeout=30 if fresh else 0):
        return            # فيه فحص شغال لنفس الجهاز
    try:
        d = q("SELECT * FROM sig_devices WHERE id=?", (d["id"],), one=True) or d   # أحدث حالة بعد القفل
        _sig_poll_locked(d, cfg, fresh)
    finally:
        lk.release()


def _sig_is_ddwrt(d):
    return (d.get("kind") or "ubnt") == "ddwrt"


def _sig_poll_locked(d, cfg=None, fresh=False):
    cfg = cfg or _sig_cfg()
    sm = err = None
    try:
        if _sig_is_ddwrt(d):
            sm = _ddwrt.DDWrt(d["host"], d["username"], d["password"]).summarize()
        else:
            cl = _ub.Ubnt(d["host"], d["username"], d["password"]) if fresh else _sig_client(d)
            sm = _ub.summarize(cl.status())
    except (_ub.UbntError, _ddwrt.DDWrtError) as e:
        err = str(e)
    except Exception as e:  # noqa
        log.warning("signal poll %s: %s", d.get("host"), e.__class__.__name__)
        err = "خطأ غير متوقع"
    _sig_apply(d, sm, err, cfg)


def _sig_safe(d, cfg):
    if _sig_radio_busy(d["id"]):
        return            # بيتغيّر تردده دلوقتي: الوصلة هتقطع شوية عن قصد — من غير تنبيه
    try:
        _sig_poll(d, cfg)
    except Exception as e:  # noqa
        log.warning("signal device %s: %s", d.get("host"), e)


def _sig_loop():
    time.sleep(45)
    last_purge = 0
    while True:
        started = time.time()
        cfg = _sig_cfg()
        try:
            devs = q("SELECT * FROM sig_devices WHERE enabled=1")
            if devs:
                with ThreadPoolExecutor(max_workers=4) as ex:
                    list(ex.map(lambda x: _sig_safe(x, cfg), devs))
            if now() - last_purge > 3600:
                last_purge = now()
                days = max(1, min(int(float(cfg["sig_keep_days"])), 60))
                q("DELETE FROM sig_history WHERE at < ?", (now() - days * 86400,), commit=True)
        except Exception as e:  # noqa
            log.warning("signal loop: %s", e)
        try:
            interval = max(30, min(int(float(cfg["sig_interval"])), 600))
        except ValueError:
            interval = 60
        time.sleep(max(5, interval - (time.time() - started)))


threading.Thread(target=_sig_loop, daemon=True, name="signal").start()


def _sig_view(r):
    sm = _sig_json(r.get("last_json"), None)
    return {"id": r["id"], "name": r["name"], "host": r["host"], "username": r["username"],
            "has_password": bool(r["password"]), "enabled": bool(r["enabled"]),
            "level": r["level"] or "unknown", "reasons": _sig_json(r.get("reasons"), []),
            "checked_at": r["checked_at"], "ok_at": r["ok_at"], "error": r["error"], "fails": r["fails"] or 0,
            "role_set": r.get("role") or "", "role": r.get("role") or (sm or {}).get("role") or "sta",
            "lan_expect": r.get("lan_expect") or 0, "kind": r.get("kind") or "ubnt", "data": sm}


def _sig_settings_view(cfg):
    return {"interval": int(float(cfg["sig_interval"])), "limit_dbm": float(cfg["sig_limit_dbm"]),
            "limit_score": float(cfg["sig_limit_score"]), "limit_snr": float(cfg["sig_limit_snr"]),
            "offline_after": int(float(cfg["sig_offline_after"])), "alerts": cfg["sig_alerts"] == "1",
            "keep_days": int(float(cfg["sig_keep_days"]))}


@app.get("/api/manager/signal", dependencies=[Depends(manager_auth)])
def sig_status():
    rows = q("SELECT * FROM sig_devices ORDER BY name COLLATE NOCASE, id")
    devs = [_sig_view(r) for r in rows]
    counts = {"ok": 0, "warn": 0, "crit": 0, "offline": 0, "unknown": 0}
    for d in devs:
        if d["enabled"]:
            counts[d["level"] if d["level"] in counts else "unknown"] += 1
    try:
        lg = _json.loads(_sig_log_raw())[:30]
    except ValueError:
        lg = []
    return {"devices": devs, "counts": counts, "settings": _sig_settings_view(_sig_cfg()), "server_time": now(),
            "log": lg}


class SigDeviceIn(BaseModel):
    name: Optional[str] = None
    host: Optional[str] = None
    username: Optional[str] = None
    password: Optional[str] = None      # فاضي = سيب القديم
    enabled: Optional[bool] = None
    role: Optional[str] = None          # "" = تلقائي، ap = إرسال، sta = استقبال
    lan_expect: Optional[int] = None    # 0 = من غير تنبيه، 10 / 100 / 1000
    kind: Optional[str] = None          # "ubnt" (افتراضي، AirOS/LiteBeam) أو "ddwrt"


def _sig_check_extra(body):
    if body.role is not None and body.role not in ("", "ap", "sta"):
        raise HTTPException(400, "نوع الجهاز غير صحيح")
    if getattr(body, "kind", None) is not None and body.kind not in ("", "ubnt", "ddwrt"):
        raise HTTPException(400, "نوع الجهاز غير مدعوم")
    if body.lan_expect is not None and body.lan_expect not in SIG_LAN_SPEEDS:
        raise HTTPException(400, "سرعة الكارت لازم تكون 10 أو 100 أو 1000 أو من غير تنبيه")


def _sig_clean_host(h):
    h = (h or "").strip()
    if not _ub.valid_host(h):
        raise HTTPException(400, "عنوان الجهاز غير صحيح (IP أو اسم بس، من غير http://)")
    return h


def _sig_get(did):
    r = q("SELECT * FROM sig_devices WHERE id=?", (did,), one=True)
    if not r:
        raise HTTPException(404, "الجهاز مش موجود")
    return r


def _sig_kick(did):
    def run():
        r = q("SELECT * FROM sig_devices WHERE id=? AND enabled=1", (did,), one=True)
        if r:
            _sig_safe(r, _sig_cfg())
    threading.Thread(target=run, daemon=True).start()


@app.post("/api/manager/signal/devices", dependencies=[Depends(manager_auth)])
def sig_add(body: SigDeviceIn):
    host = _sig_clean_host(body.host)
    user, pw = (body.username or "").strip(), body.password or ""
    if not user or not pw:
        raise HTTPException(400, "اليوزر والباسورد مطلوبين")
    _sig_check_extra(body)
    if q("SELECT COUNT(*) AS n FROM sig_devices", one=True)["n"] >= SIG_MAX_DEVICES:
        raise HTTPException(400, "وصلت للحد الأقصى للأجهزة")
    if q("SELECT 1 FROM sig_devices WHERE host=?", (host,), one=True):
        raise HTTPException(409, "الجهاز ده مضاف قبل كده")
    did = q("INSERT INTO sig_devices(name, host, username, password, enabled, created_at, role, lan_expect, kind) "
            "VALUES(?,?,?,?,1,?,?,?,?)",
            ((body.name or "").strip() or host, host, user, pw, now(), body.role or None, body.lan_expect or 0,
             (body.kind or "ubnt")),
            commit=True)
    _sig_kick(did)
    return sig_status()


@app.put("/api/manager/signal/devices/{did}", dependencies=[Depends(manager_auth)])
def sig_edit(did: int, body: SigDeviceIn):
    r = _sig_get(did)
    _sig_check_extra(body)
    kv, reset = {}, False
    if body.role is not None:
        kv["role"] = body.role or None
    if body.lan_expect is not None:
        kv["lan_expect"] = body.lan_expect
    if body.name is not None:
        kv["name"] = body.name.strip() or r["host"]
    if body.host is not None and body.host.strip() != r["host"]:
        host = _sig_clean_host(body.host)
        if q("SELECT 1 FROM sig_devices WHERE host=? AND id<>?", (host, did), one=True):
            raise HTTPException(409, "الجهاز ده مضاف قبل كده")
        kv["host"], reset = host, True
    if body.username is not None and body.username.strip() and body.username.strip() != r["username"]:
        kv["username"], reset = body.username.strip(), True
    if body.password:
        kv["password"], reset = body.password, True
    if body.enabled is not None:
        kv["enabled"] = 1 if body.enabled else 0
    if reset:
        kv.update(level="unknown", pend_level=None, pend_n=0, fails=0, error=None)
        with _sig_clients_lock:
            _sig_clients.pop(did, None)
    if kv:
        q("UPDATE sig_devices SET %s WHERE id=?" % ", ".join("%s=?" % k for k in kv), tuple(kv.values()) + (did,),
          commit=True)
        _sig_kick(did)
    return sig_status()


@app.delete("/api/manager/signal/devices/{did}", dependencies=[Depends(manager_auth)])
def sig_delete(did: int):
    _sig_get(did)
    q("DELETE FROM sig_devices WHERE id=?", (did,), commit=True)
    q("DELETE FROM sig_history WHERE device_id=?", (did,), commit=True)
    with _sig_clients_lock:
        _sig_clients.pop(did, None)
    return sig_status()


class SigTestIn(BaseModel):
    id: Optional[int] = None            # لو موجود والباسورد فاضي بيستخدم المحفوظ
    host: Optional[str] = None
    username: Optional[str] = None
    password: Optional[str] = None
    kind: Optional[str] = None          # "ubnt" (افتراضي) أو "ddwrt"


@app.post("/api/manager/signal/devices/test", dependencies=[Depends(manager_auth)])
def sig_test(body: SigTestIn):
    host, user, pw = (body.host or "").strip(), (body.username or "").strip(), body.password or ""
    kind = (body.kind or "").strip() or "ubnt"
    if body.id:
        r = _sig_get(body.id)
        # الباسورد المحفوظ بيتبعت بس لنفس عنوان الجهاز المحفوظ — لو العنوان اتغيّر لازم تكتب الباسورد
        if not pw and host and host != r["host"]:
            raise HTTPException(400, "غيّرت عنوان الجهاز: اكتب الباسورد تاني للتجربة")
        host, user, pw = host or r["host"], user or r["username"], pw or r["password"]
        kind = body.kind or r.get("kind") or "ubnt"
    host = _sig_clean_host(host)
    if not user or not pw:
        raise HTTPException(400, "اليوزر والباسورد مطلوبين")
    try:
        if kind == "ddwrt":
            sm = _ddwrt.DDWrt(host, user, pw).summarize()
            level, reasons = _sig_ddwrt_evaluate(sm, _sig_limits(_sig_cfg()))
        else:
            sm = _ub.summarize(_ub.Ubnt(host, user, pw).status())
            level, reasons = _ub.evaluate(sm, _sig_limits(_sig_cfg()))
    except (_ub.UbntError, _ddwrt.DDWrtError) as e:
        return {"ok": False, "error": str(e)}
    return {"ok": True, "summary": sm, "level": level, "reasons": reasons}


@app.post("/api/manager/signal/devices/{did}/check", dependencies=[Depends(manager_auth)])
def sig_check(did: int):
    r = _sig_get(did)
    _sig_poll(r, fresh=True)
    return _sig_view(_sig_get(did))


@app.get("/api/manager/signal/devices/{did}/history", dependencies=[Depends(manager_auth)])
def sig_history(did: int, hours: int = 24):
    _sig_get(did)
    hours = max(1, min(hours, 24 * 7))
    rows = q("SELECT at, signal, rsignal, snr, rsnr, dl_score, ul_score, dl_mbps, ul_mbps FROM sig_history "
             "WHERE device_id=? AND at>=? ORDER BY at", (did, now() - hours * 3600))
    step = max(1, -(-len(rows) // 300))     # أقصى 300 نقطة للرسم
    return {"hours": hours, "points": rows[::step]}


# ---------------------------------------------------------------- تغيير التردد / عرض الموجة (جهاز الإرسال بس)
# الأمان: التغيير بيتبعت بوضع Test بس. السيرفر يستنى لحد ما المستقبل يرجع يتصل على الإعدادات الجديدة
# وبعدها يثبّت (apply). لو مااتصلش قبل ما عداد الـ Test يخلص → إلغاء، والجهاز يرجع للقديم لوحده كمان.
SIG_RADIO_WAIT = 170          # ثانية (عداد الـ Test في AirOS حوالي 180)
_sig_radio_jobs = {}          # did -> حالة آخر عملية (في الذاكرة بس)
_sig_radio_lock = threading.Lock()


def _sig_radio_busy(did):
    with _sig_radio_lock:
        j = _sig_radio_jobs.get(did)
        return bool(j and j.get("state") == "running")


def _sig_radio_set(did, **kv):
    with _sig_radio_lock:
        j = _sig_radio_jobs.setdefault(did, {})
        j.update(kv)
        j["updated_at"] = now()


def _sig_radio_info(cl):
    st = cl.status()
    raw = cl.get_cfg()
    cfg = _ub.parse_cfg(raw)
    reg = _ub.parse_regdomain(cl.regdomain())
    wl = st.get("wireless") or {}
    def _i(k):
        v = _ub._num(cfg.get(k))
        return None if v is None else int(v)
    cur = {"chanbw": _i("radio.1.chanbw"), "control": _i("radio.1.freq"), "center": _i("radio.1.center.1.freq"), "ieee_mode": cfg.get("radio.1.ieee_mode"),
           "mode": wl.get("mode"), "stations": len(wl.get("sta") or [])}
    return st, raw, cfg, reg, cur


def _sig_radio_check(cur):
    if _ub.role_of(cur.get("mode")) != "ap":
        raise HTTPException(400, "تغيير التردد بيتعمل من جهاز الإرسال (AP) بس — المستقبل بيتبعه لوحده")
    if not str(cur.get("ieee_mode") or "").startswith("11acvht"):
        raise HTTPException(400, "وضع الراديو على الجهاز ده (%s) غير مدعوم في البرنامج" % cur.get("ieee_mode"))


@app.get("/api/manager/signal/devices/{did}/radio", dependencies=[Depends(manager_auth)])
def sig_radio_get(did: int):
    r = _sig_get(did)
    with _sig_radio_lock:
        job = dict(_sig_radio_jobs.get(did) or {})
    if job.get("state") == "running":
        return {"job": job}
    try:
        _, _, _, reg, cur = _sig_radio_info(_ub.Ubnt(r["host"], r["username"], r["password"]))
    except _ub.UbntError as e:
        raise HTTPException(502, str(e))
    widths = {str(w): [[c, ctl] for c, ctl in sorted(reg[w].items())] for w in sorted(reg, reverse=True)}
    return {"current": cur, "widths": widths, "job": job or None,
            "supported": _ub.role_of(cur["mode"]) == "ap" and str(cur["ieee_mode"] or "").startswith("11acvht")}


@app.get("/api/manager/signal/devices/{did}/radio/job", dependencies=[Depends(manager_auth)])
def sig_radio_job(did: int):
    _sig_get(did)
    with _sig_radio_lock:
        return {"job": dict(_sig_radio_jobs.get(did) or {}) or None}


@app.post("/api/manager/signal/devices/{did}/reboot", dependencies=[Depends(manager_auth)])
def sig_reboot(did: int):
    d = _sig_get(did)
    lab = _sig_label(d)

    def run():
        try:
            if _sig_is_ddwrt(d):
                _ddwrt.DDWrt(d["host"], d["username"], d["password"], timeout=10).reboot()
            else:
                _ub.Ubnt(d["host"], d["username"], d["password"], timeout=8).reboot()
            _sig_log("warn", "🔁 %s: اتبعت أمر إعادة التشغيل — الجهاز هيرجع خلال دقيقة-دقيقتين" % lab)
        except (_ub.UbntError, _ddwrt.DDWrtError) as e:
            _sig_log("warn", "🔁 %s: فشل أمر إعادة التشغيل (%s)" % (lab, e))
        except Exception as e:  # noqa
            log.warning("reboot %s: %s", d["host"], e)

    # الجهاز بيقطع الاتصال وهو بيعمل restart، فمننتظرش الرد
    threading.Thread(target=run, daemon=True, name="reboot").start()
    return {"ok": True, "msg": "اتبعت أمر إعادة التشغيل لـ %s — هيرجع خلال دقيقة-دقيقتين" % lab}


# ---------------------------------------------------------------- DD-WRT: قراءة/تغيير القناة
@app.get("/api/manager/signal/devices/{did}/ddwrt/channels", dependencies=[Depends(manager_auth)])
def sig_ddwrt_channels(did: int):
    d = _sig_get(did)
    if not _sig_is_ddwrt(d):
        raise HTTPException(400, "الجهاز ده مش DD-WRT")
    cl = _ddwrt.DDWrt(d["host"], d["username"], d["password"])
    try:
        opts = cl.channel_options()
        sm = cl.summarize()
    except _ddwrt.DDWrtError as e:
        raise HTTPException(502, str(e))
    return {"current_mhz": sm.get("channel_mhz"), "current_ch": sm.get("channel_ch"), "options": opts}


class SigDDWrtChanIn(BaseModel):
    mhz: int                      # التردد (0 = Auto، 5180 = ق36 … إلخ)
    bw: Optional[int] = None      # اختياري: 20/2040/40/80/10/5


@app.post("/api/manager/signal/devices/{did}/ddwrt/channel", dependencies=[Depends(manager_auth)])
def sig_ddwrt_set_channel(did: int, body: SigDDWrtChanIn):
    d = _sig_get(did)
    if not _sig_is_ddwrt(d):
        raise HTTPException(400, "الجهاز ده مش DD-WRT")
    lab = _sig_label(d)

    def run():
        try:
            _ddwrt.DDWrt(d["host"], d["username"], d["password"], timeout=20).set_channel(body.mhz)
            _sig_log("info", "📶 %s: اتبعت أمر تغيير القناة لـ %s MHz — الوايرلس ممكن يقطع ثواني" %
                     (lab, body.mhz or "Auto"))
        except _ddwrt.DDWrtError as e:
            _sig_log("warn", "📶 %s: فشل تغيير القناة (%s)" % (lab, e))
        except Exception as e:  # noqa
            log.warning("ddwrt channel %s: %s", d["host"], e)

    # تغيير القناة بيعيد تشغيل الوايرلس، فالاتصال ممكن يقطع شوية — مننتظرش الرد
    threading.Thread(target=run, daemon=True, name="ddwrt-chan").start()
    return {"ok": True, "msg": "اتبعت أمر تغيير القناة لـ %s — الوايرلس ممكن يقطع ثواني ويرجع" % (body.mhz or "Auto")}


class SigRadioIn(BaseModel):
    chanbw: int
    center: int
    control: int


def _sig_radio_run(d, old, new, raw):
    did, lab = d["id"], _sig_label(d)
    cl = _ub.Ubnt(d["host"], d["username"], d["password"], timeout=8)
    desc = "عرض %s، سنتر %s، كنترول %s" % (new["radio.1.chanbw"], new["radio.1.center.1.freq"], new["radio.1.freq"])
    try:
        cfg_txt = _ub.build_cfg(raw, new, time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime()))
        cl.write_cfg_test(cfg_txt)
    except _ub.UbntError as e:
        _sig_radio_set(did, state="failed", msg="الجهاز رفض التجربة: %s — مفيش حاجة اتغيرت" % e)
        _sig_log("warn", "📶 %s: فشل تغيير التردد (%s)" % (lab, e))
        return
    _sig_radio_set(did, msg="اتبعت بوضع Test — مستني المستقبل يتصل (الوصلة ممكن تقطع حوالي دقيقة)")
    started, deadline, seen_tm = time.time(), time.time() + SIG_RADIO_WAIT, False
    while time.time() < deadline:
        time.sleep(5)
        try:
            if not seen_tm:
                tm = cl.test_mode() or {}
                if tm.get("active") and _ub._num(tm.get("time_left")):
                    deadline = min(deadline, time.time() + float(tm["time_left"]) - 10)
                    seen_tm = True
            wl = cl.status().get("wireless") or {}
            ok = (_ub._num(wl.get("chanbw")) == int(new["radio.1.chanbw"])
                  and _ub._num(wl.get("frequency")) == int(new["radio.1.freq"]) and (wl.get("sta") or []))
            _sig_radio_set(did, waited=int(time.time() - started),
                           msg="مستني المستقبل يتصل… (%s ث)" % int(time.time() - started))
            if ok:
                cl.apply_cfg()
                time.sleep(3)
                chk = _ub.parse_cfg(cl.get_cfg())
                good = all(chk.get(k) == v for k, v in new.items())
                _sig_radio_set(did, state="done" if good else "failed",
                               msg=("اتثبّت ✓ %s — المستقبل متصل" % desc) if good else
                               "اتعمل Apply بس الإعدادات المقروءة مختلفة — راجع الجهاز")
                _sig_log("info" if good else "warn", "📶 %s: %s %s" % (lab, "اتغيّر لـ" if good else "راجع", desc))
                return
        except _ub.UbntError:
            cl.logged_in = False     # الوصلة واقعة أو الجلسة اتقفلت — نكمل محاولة
        except Exception as e:  # noqa
            log.warning("radio job %s: %s", d["host"], e)
    try:
        cl.discard_test()
        back = "اتلغى ورجع للقديم"
    except _ub.UbntError:
        back = "الجهاز هيرجع للقديم لوحده لما عداد التجربة يخلص"
    _sig_radio_set(did, state="reverted",
                   msg="المستقبل مااتصلش على %s — %s (%s، سنتر %s، كنترول %s)" %
                   (desc, back, old.get("radio.1.chanbw"), old.get("radio.1.center.1.freq"), old.get("radio.1.freq")))
    _sig_log("warn", "📶 %s: المستقبل مااتصلش على %s — %s" % (lab, desc, back))


@app.post("/api/manager/signal/devices/{did}/radio", dependencies=[Depends(manager_auth)])
def sig_radio_set(did: int, body: SigRadioIn):
    d = _sig_get(did)
    if _sig_radio_busy(did):
        raise HTTPException(409, "فيه تغيير شغال على الجهاز ده")
    cl = _ub.Ubnt(d["host"], d["username"], d["password"])
    try:
        _, raw, cfg, reg, cur = _sig_radio_info(cl)
    except _ub.UbntError as e:
        raise HTTPException(502, str(e))
    _sig_radio_check(cur)
    if body.chanbw not in _ub.IEEE_BY_WIDTH or body.control not in (reg.get(body.chanbw) or {}).get(body.center, []):
        raise HTTPException(400, "التوليفة دي (عرض/سنتر/كنترول) مش مسموحة على الجهاز")
    if not cur["stations"]:
        raise HTTPException(400, "مفيش مستقبل متصل دلوقتي — مش هغيّر حاجة (مش هقدر أتأكد إن التغيير نجح)")
    new = {"radio.1.chanbw": str(body.chanbw), "radio.1.freq": str(body.control),
           "radio.1.center.1.freq": str(body.center), "radio.1.ieee_mode": _ub.IEEE_BY_WIDTH[body.chanbw]}
    old = {k: cfg.get(k) for k in _ub.RADIO_KEYS}
    if all(old.get(k) == v for k, v in new.items()):
        raise HTTPException(400, "دي نفس الإعدادات الحالية")
    with _sig_radio_lock:
        _sig_radio_jobs[did] = {"state": "running", "started_at": now(), "updated_at": now(), "waited": 0,
                                "msg": "بيبعت الإعدادات بوضع Test…", "new": new, "old": old}
    threading.Thread(target=_sig_radio_run, args=(dict(d), old, new, raw), daemon=True, name="radio").start()
    return {"job": dict(_sig_radio_jobs[did])}


class SigSettingsIn(BaseModel):
    interval: Optional[int] = None
    limit_dbm: Optional[float] = None
    limit_score: Optional[float] = None
    limit_snr: Optional[float] = None
    offline_after: Optional[int] = None
    alerts: Optional[bool] = None
    keep_days: Optional[int] = None


@app.put("/api/manager/signal/settings", dependencies=[Depends(manager_auth)])
def sig_settings(body: SigSettingsIn):
    kv = {}
    if body.interval is not None:
        kv["sig_interval"] = str(max(30, min(body.interval, 600)))
    if body.limit_dbm is not None:
        if not -95 <= body.limit_dbm <= -30:
            raise HTTPException(400, "حد الإشارة لازم يكون بين -95 و -30 dBm")
        kv["sig_limit_dbm"] = "%g" % body.limit_dbm
    if body.limit_score is not None:
        if not 5 <= body.limit_score <= 95:
            raise HTTPException(400, "حد جودة الوصلة لازم يكون بين 5 و 95")
        kv["sig_limit_score"] = "%g" % body.limit_score
    if body.limit_snr is not None:
        if not 5 <= body.limit_snr <= 45:
            raise HTTPException(400, "حد SNR لازم يكون بين 5 و 45")
        kv["sig_limit_snr"] = "%g" % body.limit_snr
    if body.offline_after is not None:
        kv["sig_offline_after"] = str(max(1, min(body.offline_after, 10)))
    if body.alerts is not None:
        kv["sig_alerts"] = "1" if body.alerts else "0"
    if body.keep_days is not None:
        kv["sig_keep_days"] = str(max(1, min(body.keep_days, 60)))
    if kv:
        _we_set(**kv)
    return sig_status()


def _sig_pending():
    """تنبيه الإشارة لبرنامج المدير (pending-count): الأجهزة اللي حالتها وحشة دلوقتي."""
    rows = q("SELECT id, name, host, level, alert_at, reasons, error FROM sig_devices "
             "WHERE enabled=1 AND level IN ('warn','crit','offline') ORDER BY id")
    if not rows or _sig_cfg().get("sig_alerts") != "1":
        return {"sig": 0, "sig_sig": ""}
    names = {"warn": "ضعيفة", "crit": "وحشة جدًا", "offline": "مابيردش"}
    lines = []
    for r in rows[:6]:
        why = _sig_json(r["reasons"], [])
        lines.append("%s: %s%s" % (r["name"] or r["host"], names.get(r["level"], r["level"]),
                                   (" — " + why[0]) if why and r["level"] != "offline" else ""))
    if len(rows) > 6:
        lines.append("+ %d جهاز تاني" % (len(rows) - 6))
    crit = any(r["level"] in ("crit", "offline") for r in rows)
    sig = ";".join("%s:%s:%s" % (r["id"], r["level"], r["alert_at"] or 0) for r in rows)
    return {"sig": len(rows), "sig_sig": sig, "sig_level": "critical" if crit else "warn",
            "sig_title": "تنبيه إشارة الوصلات (%d)" % len(rows), "sig_text": "\n".join(lines)}


# ═══════════════════════ ترجمة رسايل الأخطاء للعميل ═══════════════════════
# برنامج العميل بيكلّم SAS مباشرة، وبعض ردود SAS بتيجي بالإنجليزي (مفاتيح rsp_… أو جمل).
# بدل ما نخمّن الترجمة: نقرا ملفات الترجمة العربي بتاعة لوحة SAS نفسها من على الجهاز (نفس اللي اللوحة بتعرضه)،
# والرسايل اللي مالهاش ترجمة بتتسجّل عند المدير عشان تتضاف.
_I18N = {"at": 0, "map": {}}
_AR_RE = re.compile("[\u0600-\u06FF]")


def _flatten_i18n(d, prefix, out):
    for k, v in d.items():
        if isinstance(v, dict):
            _flatten_i18n(v, prefix + str(k) + ".", out)
        elif isinstance(v, str) and _AR_RE.search(v):
            out[(prefix + str(k)).lower()] = v
            out.setdefault(str(k).lower(), v)


def _sas_arabic_map():
    if _I18N["map"] and now() - _I18N["at"] < 6 * 3600:
        return _I18N["map"]
    found = {}
    root = "/opt/sas4/site"
    try:
        for base, dirs, files in os.walk(root):
            if base.count(os.sep) - root.count(os.sep) > 7:
                dirs[:] = []
                continue
            dirs[:] = [x for x in dirs if x not in ("node_modules", "vendor", "storage", ".git")]
            for fn in files:
                low = fn.lower()
                if not low.endswith(".json") or not (low.startswith("ar") or "/ar/" in base.lower() + "/"):
                    continue
                path = os.path.join(base, fn)
                try:
                    if os.path.getsize(path) > 3 * 1024 * 1024:
                        continue
                    with open(path, encoding="utf-8") as f:
                        data = _json.load(f)
                    if isinstance(data, dict):
                        _flatten_i18n(data, "", found)
                except Exception:  # noqa
                    continue
    except Exception as e:  # noqa
        log.warning("sas i18n: %s", e)
    _I18N.update(at=now(), map=found)
    return found


@app.get("/api/i18n")
def client_i18n(response: Response):
    """ترجمة رسايل SAS للعربي (من ملفات لوحة SAS نفسها) — برنامج العميل بيستخدمها للرسايل اللي مش عنده"""
    response.headers["Cache-Control"] = "max-age=3600"
    return {"ar": _sas_arabic_map()}


class ClientErrIn(BaseModel):
    msg: str
    where: Optional[str] = None


_cerr_last = {}


@app.post("/api/client-error")
def client_error(body: ClientErrIn, request: _Req):
    """برنامج العميل بيبلّغ عن رسالة خطأ ملهاش ترجمة عربي (بيظهر للعميل رسالة عربي عامة)"""
    ip = request.client.host if request.client else "-"
    t = now()
    if t - _cerr_last.get(ip, 0) < 10:
        return {"ok": True}
    _cerr_last[ip] = t
    msg = (body.msg or "").strip()[:300]
    if not msg:
        return {"ok": True}
    r = q("SELECT value FROM settings WHERE key='client_errors'", one=True)
    try:
        lst = _json.loads(r["value"]) if r and r["value"] else []
    except ValueError:
        lst = []
    for e in lst:
        if e.get("msg") == msg:
            e["n"] = int(e.get("n") or 0) + 1
            e["at"] = t
            e["where"] = (body.where or "")[:60]
            break
    else:
        lst.insert(0, {"msg": msg, "where": (body.where or "")[:60], "at": t, "n": 1})
    lst.sort(key=lambda e: -int(e.get("at") or 0))
    q("INSERT INTO settings(key, value, updated_at) VALUES('client_errors', ?, ?) "
      "ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
      (_json.dumps(lst[:60], ensure_ascii=False), t), commit=True)
    return {"ok": True}


@app.get("/api/manager/client-errors", dependencies=[Depends(manager_auth)])
def manager_client_errors():
    r = q("SELECT value FROM settings WHERE key='client_errors'", one=True)
    try:
        return {"data": _json.loads(r["value"]) if r and r["value"] else []}
    except ValueError:
        return {"data": []}


@app.delete("/api/manager/client-errors", dependencies=[Depends(manager_auth)])
def manager_client_errors_clear():
    q("DELETE FROM settings WHERE key='client_errors'", commit=True)
    return {"data": []}


# ═══════════════════════ الشحن الآلي لباقة WE (برنامج الويندوز) ═══════════════════════
# برنامج على كمبيوتر ويندوز شغال على طول، بيفتح كروم الحقيقي بحساب WE ويشحن الباقة الإضافية
# بنفس الضغطات اللي المدير بيعملها. السيرفر هو اللي بيقرر إمتى (الجيجات قربت تخلص + حدود اليوم/الشهر)،
# والبرنامج مابيعملش حاجة غير بأمر من السيرفر. الكروت والـ CVV على الكمبيوتر بس — عمرها ما بتوصل هنا.
import hashlib as _hashlib  # noqa: E402
import hmac as _hmac  # noqa: E402
import secrets as _secrets  # noqa: E402

_AG_DEFAULTS = {
    "ag_enabled": "0",          # الشحن الآلي شغال؟
    "ag_paused": "0",           # /stop من تيليجرام
    "ag_test": "1",             # وضع تجربة: بيمشي لحد Confirm ومايدوسش
    "ag_at_gb": "0",            # يشتري لما المتبقي يقل عن كده (0 = مقفول)
    "ag_day_max": "1",          # أقصى عدد شراء في اليوم
    "ag_month_max": "2",        # أقصى عدد شراء في الشهر
    "ag_offer_name": "Giga tank 2000 GB",
    "ag_offer_price": "2000",   # جنيه — لو السعر في الصفحة مختلف مايشتريش
    "ag_pay_order": '["balance","card1","card2"]',
    "ag_pay_mode": "auto",      # auto: مباشر وبعدين المتصفح | direct: مباشر بس | browser: المتصفح بس
    "ag_charge_hidden": "0",    # 1 = الشحن خفي (المتصفح مايظهرش على شاشة موبايل الشحن) | 0 = ظاهر فوق القفل
    "ag_card_month_max": "{}",  # {"card1": 4000} جنيه في الشهر لكل كارت (0/فاضي = من غير حد)
    "ag_ai": "1",               # الاستعانة بالـ AI لو الصفحة اتغيرت
    "ag_key_hash": "",          # بصمة مفتاح الربط (المفتاح نفسه مايتحفظش)
    "ag_state": "{}",
    "tg_cap_groups": "[]",      # جروبات الكابتشا [{id, name, on, users:[]}]
}
_ag_lock = threading.Lock()
_ag_cond = threading.Condition(_ag_lock)


def _ag_cfg():
    d = dict(_AG_DEFAULTS)
    keys = tuple(_AG_DEFAULTS)
    for r in q("SELECT key, value FROM settings WHERE key IN (%s)" % ",".join("?" * len(keys)), keys):
        if r["value"] not in (None, ""):
            d[r["key"]] = r["value"]
    return d


def _ag_jget(cfg, k, default):
    try:
        v = _json.loads(cfg.get(k) or "")
        return v if isinstance(v, type(default)) else default
    except ValueError:
        return default


def _ag_state():
    return _ag_jget(_ag_cfg(), "ag_state", {})


def _ag_save(st):
    _we_set(ag_state=_json.dumps(st, ensure_ascii=False))


_ag_rw = threading.RLock()   # قراءة/تعديل/حفظ ag_state من أكتر من thread — من غيره رد الكابتشا كان بيتمسح


def _ag_int(cfg, k):
    try:
        return int(float(cfg.get(k) or 0))
    except ValueError:
        return 0


def _cairo_day(t):
    return time.strftime("%Y-%m-%d", time.gmtime(t + 2 * 3600))


def _ag_counts(st, t=None):
    """عدد مرات الشراء الحقيقي (مش تجربة) النهارده والشهر ده، والمصروف من كل كارت الشهر ده."""
    t = t or now()
    day, month = _cairo_day(t), _cairo_day(t)[:7]
    d = m = 0
    spend = {}
    for p in st.get("purchases") or []:
        if not p.get("ok") or p.get("test"):
            continue
        pd = _cairo_day(int(p.get("at") or 0))
        if p.get("kind") == "topup":          # شحن رصيد بس — مش شراء باقة
            if pd[:7] == month:
                for c in p.get("card_topups") or []:
                    spend[c.get("slot")] = spend.get(c.get("slot"), 0) + float(c.get("amount") or 0)
            continue
        if pd == day:
            d += 1
        if pd[:7] == month:
            m += 1
            for c in p.get("card_topups") or []:
                spend[c.get("slot")] = spend.get(c.get("slot"), 0) + float(c.get("amount") or 0)
    return d, m, spend


def _ag_online(st):
    return now() - int(st.get("last_seen") or 0) < 180


def _tg_targets(cfg_we=None, groups_only=False):
    """الشات بتاع المدير + جروبات الكابتشا الشغالة."""
    cfg_we = cfg_we or _we_get()
    out = [] if groups_only else [(cfg_we.get("tg_chat") or "").strip()]
    for g in _ag_jget(_ag_cfg(), "tg_cap_groups", []):
        if isinstance(g, dict) and g.get("on", True) and str(g.get("id") or "").strip():
            out.append(str(g["id"]).strip())
    return [c for c in out if c]


def _tg_to(chat, method, data=None, files=None):
    tok = (_we_get().get("tg_token") or "").strip()
    if not tok or not chat:
        return None
    try:
        r = requests.post(f"https://api.telegram.org/bot{tok}/{method}", data=dict(data or {}, chat_id=chat),
                          files=files, timeout=30)
        j = r.json() if r.content else {}
        return (j.get("result") or {}).get("message_id") if j.get("ok") else None
    except Exception as e:  # noqa
        log.warning("tg %s: %s", method, e)
        return None


def _tg_broadcast_photo(image_data_url, caption, on_sent=None):
    """صورة الكابتشا للمدير ولكل جروبات الكابتشا — بيرجّع {chat: message_id}."""
    import base64
    try:
        raw = base64.b64decode((image_data_url or "").split(",")[-1])
    except Exception:  # noqa
        return {}
    out = {}
    for chat in _tg_targets():
        mid = _tg_to(chat, "sendPhoto", {"caption": caption}, {"photo": ("captcha.jpg", raw, "image/jpeg")})
        if mid:
            out[chat] = mid
            if on_sent:
                on_sent(chat, mid)
    return out


def _tg_broadcast_text(text, groups=True):
    for chat in (_tg_targets() if groups else _tg_targets()[:1]):
        _tg_to(chat, "sendMessage", {"text": text})


_CAP_CAPTION = ("من فضلك ادخل بيانات الصورة التى امامك بدقة\n"
                "(الأحسن تكتبها كرد «Reply» على الصورة — أول رد صح بس اللي بيتاخد)")


def _ag_alert(level, title, text, repeat_minutes=0):
    """تنبيه الشحن الآلي: تيليجرام للمدير + برنامج المدير (pending-count)."""
    st = _ag_state()
    a = st.get("alert") or {}
    t = now()
    same = a.get("title") == title
    if same and repeat_minutes and t - int(a.get("sent_at") or 0) < repeat_minutes * 60:
        return
    if same and not repeat_minutes:
        return
    st["alert"] = {"level": level, "title": title, "text": text, "at": a.get("at") if same else t, "sent_at": t}
    _ag_save(st)
    _tg_send(("🚨 " if level == "critical" else ("⚠️ " if level == "warn" else "✅ ")) + title + "\n" + text)


def _ag_clear_alert(titles=None):
    st = _ag_state()
    a = st.get("alert") or {}
    if a and (titles is None or a.get("title") in titles):
        st.pop("alert", None)
        _ag_save(st)


def _ag_new_job(kind, force=False, by="auto", extra=None):
    """أمر شحن جديد للبرنامج. kind: auto | manual | test | topup (شحن رصيد بس بمبلغ من المدير)"""
    with _ag_cond:
        st = _ag_state()
        j = st.get("job") or {}
        if j.get("status") in ("pending", "running"):
            # شحنة معلّقة: عدّى عليها وقت طويل (الموبايل وقع أو التقرير ماوصلش)، أو اتبعتلها أمر وقف من زمان
            age = now() - (j.get("created_at") or 0)
            stuck = age > 600 or (j.get("stop") and age > 120)
            if not (force or stuck):
                return None, "فيه عملية شحن شغالة بالفعل"
            j.update(status="failed", error="اتلغت (الشحنة السابقة علّقت)")
            st["job"] = j; _ag_save(st)
        cfg = _ag_cfg()
        test = kind == "test" or (cfg["ag_test"] == "1" and kind != "topup")   # شحن الرصيد اليدوي أمر صريح من المدير
        job = {"id": _secrets.token_hex(6), "kind": kind, "test": test, "force": bool(force), "by": by,
               "status": "pending", "created_at": now()}
        if extra:
            job.update(extra)
        st["job"] = job
        _ag_save(st)
        _ag_cond.notify_all()
    return job, ""


def _ag_on_quota(rem, bal):
    """بيتنده بعد كل قراية لخط WE: هل نبعت أمر شحن؟"""
    cfg = _ag_cfg()
    at = _ag_int(cfg, "ag_at_gb")
    st = _ag_state()
    st["last_quota"] = {"rem": rem, "bal": bal, "at": now()}
    if at > 0 and rem > at:
        st.pop("dip", None)            # رجعنا فوق الحد — النزلة الجاية تتحسب جديدة
        _ag_save(st)
        _ag_clear_alert(("كل طرق الشحن فشلت", "الشحن الآلي وصل للحد"))
        return
    _ag_save(st)
    if cfg["ag_enabled"] != "1" or cfg["ag_paused"] == "1" or at <= 0 or rem > at or cfg["ag_test"] == "1":
        return
    if st.get("dip"):
        return                          # النزلة دي اتعملها أمر قبل كده
    d, m, _ = _ag_counts(st)
    if d >= _ag_int(cfg, "ag_day_max") or m >= _ag_int(cfg, "ag_month_max"):
        _ag_alert("warn", "الشحن الآلي وصل للحد",
                  f"فاضل {rem:g} جيجا ومش هشحن: اتشحن {d} مرة النهارده و{m} مرة الشهر ده "
                  f"(الحد {cfg['ag_day_max']} في اليوم و{cfg['ag_month_max']} في الشهر).\n"
                  "تقدر تشحن بإيدك بـ /charge force", 6 * 60)
        return
    if not _ag_online(st):
        _ag_alert("critical", "موبايل الشحن مش متصل",
                  f"فاضل {rem:g} جيجا والمفروض يشحن، بس موبايل الشحن مابيردش من {_ago_ar(st.get('last_seen'))}.", 30)
        return
    job, err = _ag_new_job("auto")
    if job:
        st = _ag_state()
        st["dip"] = {"at": now(), "job": job["id"]}
        _ag_save(st)
        _tg_send(f"⏳ الجيجات قربت تخلص (فاضل {rem:g}) — بعت أمر شحن {cfg['ag_offer_name']} لموبايل الشحن")


def _ago_ar(t):
    if not t:
        return "ماتصلش خالص"
    s = now() - int(t)
    if s < 120:
        return "دقيقة"
    if s < 3600:
        return f"{s // 60} دقيقة"
    if s < 86400:
        return f"{s // 3600} ساعة"
    return f"{s // 86400} يوم"


def _ag_watch():
    """كل دقيقة: الكمبيوتر بيرد؟ أمر علّق؟ تكرار تنبيه الفشل."""
    time.sleep(60)
    while True:
        try:
            cfg = _ag_cfg()
            st = _ag_state()
            if cfg.get("ag_key_hash"):
                # موبايل واحد بيعمل كل حاجة: مفيش نَغ "مش متصل" وهو فاضي. تنبيه "الجيجات قربت تخلص
                # والموبايل مش راد" لسه بيشتغل من مسار الشحن لأنه مهم. نمسح أي تنبيه "مش متصل" لما يرجع online.
                if _ag_online(st):
                    _ag_clear_alert(("موبايل الشحن مش متصل",))
            j = st.get("job") or {}
            if j.get("status") == "pending" and now() - int(j.get("created_at") or 0) > 15 * 60:
                j.update(status="failed", error="البرنامج مااستلمش الأمر خلال 15 دقيقة")
                st["job"] = j
                _ag_save(st)
                _ag_alert("critical", "كل طرق الشحن فشلت", "أمر الشحن ماوصلش لموبايل الشحن خلال 15 دقيقة.", 30)
            if j.get("status") == "running" and now() - int(j.get("started_at") or 0) > 20 * 60:
                j.update(status="failed", error="البرنامج بدأ الشحن ومارجعش بنتيجة خلال 20 دقيقة")
                st["job"] = j
                _ag_save(st)
                _ag_alert("critical", "كل طرق الشحن فشلت", j["error"], 30)
            a = st.get("alert") or {}
            if a.get("title") == "كل طرق الشحن فشلت" and now() - int(a.get("sent_at") or 0) > 30 * 60:
                a["sent_at"] = now()
                st["alert"] = a
                _ag_save(st)
                rem = (st.get("last_quota") or {}).get("rem")
                _tg_send("🚨 تذكير: الشحن الآلي لسه فاشل" + (f" — فاضل {rem:g} جيجا" if rem is not None else "")
                         + "\n" + (a.get("text") or "") + "\nاشحن بإيدك: https://my.te.eg/echannel/#/tomoreaddon")
        except Exception as e:  # noqa
            log.warning("agent watch: %s", e)
        time.sleep(60)


threading.Thread(target=_ag_watch, daemon=True, name="agent-watch").start()


# ---------------------------------------------------------------- واجهة برنامج الويندوز
def agent_auth(x_agent_key: str = Header(default="")):
    h = _ag_cfg().get("ag_key_hash") or ""
    if not h or not x_agent_key or not _hmac.compare_digest(
            _hashlib.sha256(x_agent_key.encode()).hexdigest(), h):
        raise HTTPException(401, "مفتاح الربط غلط — اعمل مفتاح جديد من برنامج المدير")
    return True


def _ag_seen():
    """«متصل» = البرنامج الأساسي بيسأل على أوامر (مش شاشة الإعداد)"""
    with _ag_rw:
        st = _ag_state()
        st["last_seen"] = now()
        _ag_save(st)


def _we_acct_id():
    """رقم حساب WE (acctId) من رد تسجيل دخول السيرفر نفسه — نفس اللي we_client بيستخدمه لقايمة الكروت"""
    try:
        b = (_json.loads(_we_get().get("we_session") or "{}").get("body") or {})
        return str((b.get("account") or {}).get("acctId") or (b.get("subscriber") or {}).get("accountId") or "")
    except Exception:  # noqa
        return ""


def _ag_job_payload(job):
    cfg = _ag_cfg()
    st = _ag_state()
    d, m, spend = _ag_counts(st)
    limits = _ag_jget(cfg, "ag_card_month_max", {})
    order = [x for x in _ag_jget(cfg, "ag_pay_order", []) if isinstance(x, str)]
    allow = {}
    for slot in order:
        if slot == "balance":
            continue
        lim = float(limits.get(slot) or 0)
        allow[slot] = None if lim <= 0 else max(0.0, lim - spend.get(slot, 0.0))
    lq = st.get("last_quota") or {}
    return {"id": job["id"], "kind": job["kind"], "test": job["test"], "offer_name": cfg["ag_offer_name"],
            "we_number": (_we_get().get("we_number") or ""), "we_acct": _we_acct_id(), "stop": bool(job.get("stop")),
            "topup": ({"amount": job.get("amount"), "slot": job.get("slot")} if job.get("kind") == "topup" else None),
            "offer_price": float(cfg["ag_offer_price"] or 0), "pay_order": order, "card_allow": allow,
            "pay_mode": "browser", "hidden": cfg.get("ag_charge_hidden") == "1",
            "ai": cfg["ag_ai"] == "1", "balance": lq.get("bal"), "remaining_gb": lq.get("rem")}


class AgentHelloIn(BaseModel):
    version: Optional[str] = None
    cards: Optional[list] = None      # [{slot, label, last4}] — من غير CVV
    machine: Optional[str] = None


@app.post("/api/agent/hello", dependencies=[Depends(agent_auth)])
def agent_hello(body: AgentHelloIn):
    if (body.version or "") == "setup":
        return {"ok": True, "server_time": now()}   # اختبار من شاشة الإعداد — مش البرنامج نفسه
    _ag_seen()
    st = _ag_state()
    cards = []
    for c in body.cards or []:
        if isinstance(c, dict):
            last4 = "".join(ch for ch in str(c.get("last4") or "") if ch.isdigit())[-4:]
            cards.append({"slot": str(c.get("slot") or "")[:10], "label": str(c.get("label") or "")[:30], "last4": last4,
                          "has_cvv": c.get("has_cvv") is not False})
    first = not st.get("hello_at")
    st.update(version=(body.version or "")[:20], machine=(body.machine or "")[:40], cards=cards, hello_at=now())
    _ag_save(st)
    if first:
        _tg_send("📱 موبايل الشحن اتربط بالسيرفر ✓")
    return {"ok": True, "server_time": now()}


@app.get("/api/agent/poll", dependencies=[Depends(agent_auth)])
def agent_poll(wait: int = 25):
    """long-poll: بيرجع أمر الشحن لو فيه (ويعلّمه شغال)، غير كده بيرجع فاضي بعد wait ثانية."""
    _ag_seen()
    deadline = time.time() + max(1, min(wait, 50))
    with _ag_cond:
        while True:
            st = _ag_state()
            j = st.get("job") or {}
            if j.get("status") == "pending":
                j.update(status="running", started_at=now())
                st["job"] = j
                _ag_save(st)
                return {"job": _ag_job_payload(j)}
            left = deadline - time.time()
            if left <= 0:
                return {"job": None}
            _ag_cond.wait(timeout=min(left, 5))


class AgentPingIn(BaseModel):
    job_id: Optional[str] = None


@app.post("/api/agent/ping", dependencies=[Depends(agent_auth)])
def agent_ping(body: AgentPingIn):
    """موبايل الشحن شغال في أمر — لسه موجود. stop=True لو المدير وقف الشحن (يوقف قبل أي دفع)"""
    _ag_seen()
    j = _ag_state().get("job") or {}
    return {"ok": True, "stop": bool(j.get("stop")) and (not body.job_id or j.get("id") == body.job_id)}


@app.post("/api/agent/we-refresh", dependencies=[Depends(agent_auth)])
def agent_we_refresh():
    """البرنامج عايز الرصيد والجيجات دلوقتي (من جلسة السيرفر)"""
    r = we_check()
    st = _we_state()
    return {"ok": bool(r.get("ok")), "balance": st.get("balance"),
            "remaining_gb": (st.get("quota") or {}).get("remaining_gb"), "error": r.get("error")}


class AgentCaptchaIn(BaseModel):
    image: str                         # data:image/...;base64,...
    wrong: Optional[bool] = False      # الكود اللي فات كان غلط


@app.post("/api/agent/captcha", dependencies=[Depends(agent_auth)])
def agent_captcha(body: AgentCaptchaIn):
    if not body.image.startswith("data:image/") or len(body.image) > 2_000_000:
        raise HTTPException(400, "صورة غير صالحة")
    st = _ag_state()
    cid = _secrets.token_hex(4)
    st["captcha"] = {"id": cid, "msgs": {}, "answer": None, "status": "waiting", "at": now()}
    _ag_save(st)

    def send():   # تيليجرام في الخلفية — الكمبيوتر مايستناش
        if body.wrong:
            _tg_broadcast_text("❌ الكود غلط — دي صورة جديدة")
        def got(chat, mid):   # كل شات أول ما الصورة توصله (من غير مايستنى باقي الجروبات)
            with _ag_rw:
                s2 = _ag_state()
                c = s2.get("captcha") or {}
                if c.get("id") == cid:
                    c.setdefault("msgs", {})[str(chat)] = mid
                    s2["captcha"] = c
                    _ag_save(s2)
        msgs = _tg_broadcast_photo(body.image, _CAP_CAPTION, got)
        if not msgs:
            log.warning("agent captcha: telegram send failed")
    threading.Thread(target=send, daemon=True).start()
    return {"id": cid, "sent_to": len(_tg_targets())}


@app.get("/api/agent/captcha/{cid}", dependencies=[Depends(agent_auth)])
def agent_captcha_answer(cid: str, wait: int = 25):
    deadline = time.time() + max(1, min(wait, 50))
    while True:
        c = (_ag_state().get("captcha") or {})
        if c.get("id") != cid:
            return {"status": "gone"}
        if c.get("answer"):
            return {"status": "answered", "code": c["answer"], "by": c.get("by")}
        if time.time() >= deadline:
            return {"status": "waiting"}
        time.sleep(1)


class AgentCaptchaResultIn(BaseModel):
    ok: bool


@app.post("/api/agent/captcha/{cid}/result", dependencies=[Depends(agent_auth)])
def agent_captcha_result(cid: str, body: AgentCaptchaResultIn):
    st = _ag_state()
    c = st.get("captcha") or {}
    if c.get("id") == cid:
        if body.ok:
            _tg_broadcast_text("✓ اتحلت" + (f" (رد {c.get('by')})" if c.get("by") else ""))
            st.pop("captcha", None)
        else:
            c["status"] = "wrong"
            st["captcha"] = c
        _ag_save(st)
    return {"ok": True}


# ---------------------------------------------------------------- سجل تشخيص الشحن (من موبايل الشحن)
# كل طلب لـ WE/البنك في الطريقة المباشرة + خطوات المتصفح: المسار، الحالة، retCode، المدة، أسماء الحقول بس.
# الموبايل بيشيل أي قيمة سرية قبل ما يبعت (باسورد، CVV، OTP، توكن، كوكيز، كود الكابتشا). والسيرفر بيتأكد تاني.
# بيخبّي القيمة بس (لحد أول " أو , أو ; أو مسافة) — مايبلعش باقي السطر (كان بيقص طلب الموقع كله)
_DIAG_SECRET = re.compile(r"(?i)(password|cvv|otp|imgcode|csrftoken|token|cookie|authorization)(\W{0,3}[:=]\W{0,3})[^\"',;&\s}]+")


class AgentDiagIn(BaseModel):
    job_id: Optional[str] = None
    mode: Optional[str] = None
    ok: Optional[bool] = None
    entries: list = []


@app.post("/api/agent/diag", dependencies=[Depends(agent_auth)])
def agent_diag(body: AgentDiagIn):
    ents = []
    for e in (body.entries or [])[:400]:
        if isinstance(e, dict):
            ents.append({k: _DIAG_SECRET.sub(r"\1\2***", str(v))[:1600] for k, v in list(e.items())[:12]})
    q("INSERT INTO charge_diag(at, job_id, mode, ok, data) VALUES(?,?,?,?,?)",
      (now(), (body.job_id or "")[:40], (body.mode or "")[:20], 1 if body.ok else 0, _json.dumps(ents, ensure_ascii=False)),
      commit=True)
    q("DELETE FROM charge_diag WHERE id NOT IN (SELECT id FROM charge_diag ORDER BY id DESC LIMIT 300)", commit=True)
    return {"ok": True}


@app.get("/api/manager/agent/diag", dependencies=[Depends(manager_auth)])
def manager_agent_diag(limit: int = 10):
    rows = q("SELECT * FROM charge_diag ORDER BY id DESC LIMIT ?", (max(1, min(limit, 300)),))
    out = []
    for r in rows:
        try:
            r["entries"] = _json.loads(r.pop("data") or "[]")
        except ValueError:
            r["entries"] = []
        r["at_text"] = fmt(r["at"])
        out.append(r)
    return {"runs": out}


class AgentReportIn(BaseModel):
    job_id: str
    ok: bool
    test: Optional[bool] = False
    method: Optional[str] = None          # balance | card1 | ...
    steps: Optional[list] = None          # [{method, ok, reason}]
    card_topups: Optional[list] = None    # [{slot, amount}]
    screenshot: Optional[str] = None      # data:image/...;base64
    error: Optional[str] = None
    log: Optional[str] = None             # آخر سطور سجل موبايل الشحن (من غير بيانات سرية)
    maybe: Optional[bool] = None          # داس Confirm والنتيجة مش واضحة — السيرفر يتأكد من الجيجات
    mode: Optional[str] = None            # direct | browser | auto→browser


def _ag_send_log(body):
    t = (body.log or "").strip()
    if t and (not body.ok or body.test):
        _tg_send("🧾 سجل موبايل الشحن (آخر الخطوات):\n" + t[-3500:])


@app.post("/api/agent/report", dependencies=[Depends(agent_auth)])
def agent_report(body: AgentReportIn):
    st = _ag_state()
    j = st.get("job") or {}
    if j.get("id") != body.job_id:
        raise HTTPException(404, "الأمر ده مش موجود")
    steps = [s for s in (body.steps or []) if isinstance(s, dict)][:10]
    topups = [{"slot": str(c.get("slot") or "")[:10], "amount": float(c.get("amount") or 0)}
              for c in (body.card_topups or []) if isinstance(c, dict)][:10]
    j.update(status="done" if body.ok else "failed", finished_at=now(), method=body.method, steps=steps,
             error=(body.error or "")[:300])
    st["job"] = j
    plist = st.get("purchases") or []
    plist.insert(0, {"at": now(), "ok": body.ok, "test": bool(body.test or j.get("test")), "method": body.method,
                     "job": j["id"], "kind": j.get("kind"), "card_topups": topups, "error": (body.error or "")[:200],
                     "mode": (body.mode or "")[:20]})
    st["purchases"] = plist[:200]
    _ag_save(st)
    cfg = _ag_cfg()
    names = {"balance": "رصيد الخط"}
    names.update({f"card{i}": f"كارت {i}" for i in range(1, 10)})
    for c in st.get("cards") or []:
        names[c.get("slot")] = c.get("label") or c.get("slot")
    lines = "\n".join(("✓ " if s.get("ok") else "✗ ") + names.get(s.get("method"), s.get("method") or "")
                      + (f": {s.get('reason')}" if s.get("reason") else "") for s in steps)
    mode_txt = {"direct": "مباشر", "browser": "بالمتصفح", "auto→browser": "المباشر فشل فكمّل بالمتصفح"}.get(body.mode or "")
    if mode_txt:
        lines = (lines + "\n" if lines else "") + "🔧 الطريقة: " + mode_txt
    _ag_send_log(body)
    if j.get("kind") == "topup":
        _tg_send(("✅ اتشحن رصيد WE من موبايل الشحن" if body.ok else "✗ شحن رصيد WE من موبايل الشحن مانجحش")
                 + ("\n" + lines if lines else "") + (("\n" + body.error) if body.error and not body.ok else ""))
        return {"ok": True}
    if j.get("stop") and not body.ok:
        _tg_send("⏹️ الشحن اتوقف بأمر المدير" + ("\n" + lines if lines else ""))
        return {"ok": True}
    if body.test or j.get("test"):
        cap = "🧪 تجربة الشحن الآلي " + ("نجحت ✓ (وقف قبل Confirm)" if body.ok else "فشلت ✗") + ("\n" + lines if lines else "")
        if body.error:
            cap += "\n" + body.error
        if body.screenshot:
            _tg_send_photo(body.screenshot, cap[:1000])
        else:
            _tg_send(cap)
        return {"ok": True}
    if body.ok:
        _ag_clear_alert(("كل طرق الشحن فشلت",))
        cap = f"✅ اتشحنت {cfg['ag_offer_name']} عن طريق {names.get(body.method, body.method or '')}" + \
              ("\n" + lines if lines else "")
        if body.screenshot:
            _tg_send_photo(body.screenshot, cap[:1000])
        else:
            _tg_send(cap)
        before = (st.get("last_quota") or {}).get("rem")
        threading.Thread(target=_ag_verify, args=(j["id"], before), daemon=True).start()
    elif body.maybe:
        _tg_send("⚠️ موبايل الشحن داس Confirm بس الموقع ماوضّحش النتيجة — بتأكد من حساب WE دلوقتي"
                 + ("\n" + lines if lines else ""))
        before = (st.get("last_quota") or {}).get("rem")
        threading.Thread(target=_ag_verify, args=(j["id"], before), daemon=True).start()
    else:
        _ag_alert("critical", "كل طرق الشحن فشلت",
                  (lines + "\n" if lines else "") + (body.error or "") +
                  "\nاشحن بإيدك: https://my.te.eg/echannel/#/tomoreaddon")
        if body.screenshot:
            _tg_send_photo(body.screenshot, "صورة الشاشة وقت الفشل")
    return {"ok": True}


def _ag_verify(job_id, before):
    """السيرفر يتأكد بنفسه إن الجيجات زادت فعلًا من حساب WE."""
    for wait in (60, 180, 600):
        time.sleep(wait)
        try:
            r = we_check()
            rem = r.get("remaining_gb")
            if rem is not None and (before is None or rem > float(before) + 100):
                _tg_send(f"✓ اتأكدت من حساب WE: الجيجات المتبقية دلوقتي {rem:g}")
                _ag_clear_alert(("كل طرق الشحن فشلت",))
                st = _ag_state()
                for p in st.get("purchases") or []:
                    if p.get("job") == job_id:
                        p["verified"] = True
                _ag_save(st)
                return
        except Exception as e:  # noqa
            log.warning("agent verify: %s", e)
    _ag_alert("warn", "الشحن مش باين في حساب WE",
              "برنامج الشحن قال إن العملية نجحت، بس الجيجات في حساب WE مازادتش بعد 14 دقيقة. راجع الحساب.", 0)


# ---------------------------------------------------------------- إعدادات من برنامج المدير
def _ag_view():
    cfg = _ag_cfg()
    st = _ag_state()
    d, m, spend = _ag_counts(st)
    return {
        "settings": {
            "enabled": cfg["ag_enabled"] == "1", "paused": cfg["ag_paused"] == "1", "test": cfg["ag_test"] == "1",
            "at_gb": _ag_int(cfg, "ag_at_gb"), "day_max": _ag_int(cfg, "ag_day_max"),
            "month_max": _ag_int(cfg, "ag_month_max"), "offer_name": cfg["ag_offer_name"],
            "offer_price": float(cfg["ag_offer_price"] or 0), "pay_order": _ag_jget(cfg, "ag_pay_order", []),
            "card_month_max": _ag_jget(cfg, "ag_card_month_max", {}), "ai": cfg["ag_ai"] == "1",
            "pay_mode": "browser", "hidden": cfg.get("ag_charge_hidden") == "1",
            "paired": bool(cfg.get("ag_key_hash")), "cap_groups": _ag_jget(cfg, "tg_cap_groups", []),
        },
        "agent": {"online": _ag_online(st), "last_seen": st.get("last_seen"), "version": st.get("version"),
                  "machine": st.get("machine"), "cards": st.get("cards") or []},
        "job": st.get("job"), "purchases": (st.get("purchases") or [])[:20], "alert": st.get("alert"),
        "today": d, "month": m, "card_spend": spend, "last_quota": st.get("last_quota"), "server_time": now(),
    }


@app.get("/api/manager/agent", dependencies=[Depends(manager_auth)])
def manager_agent():
    return _ag_view()


class AgentSettingsIn(BaseModel):
    enabled: Optional[bool] = None
    paused: Optional[bool] = None
    test: Optional[bool] = None
    at_gb: Optional[int] = None
    day_max: Optional[int] = None
    month_max: Optional[int] = None
    offer_name: Optional[str] = None
    offer_price: Optional[float] = None
    pay_order: Optional[list] = None
    card_month_max: Optional[dict] = None
    ai: Optional[bool] = None
    cap_groups: Optional[list] = None
    pay_mode: Optional[str] = None
    hidden: Optional[bool] = None


@app.put("/api/manager/agent/settings", dependencies=[Depends(manager_auth)])
def manager_agent_settings(body: AgentSettingsIn):
    kv = {}
    for k, attr in (("ag_enabled", "enabled"), ("ag_paused", "paused"), ("ag_test", "test"), ("ag_ai", "ai")):
        v = getattr(body, attr)
        if v is not None:
            kv[k] = "1" if v else "0"
    if body.at_gb is not None:
        if body.at_gb < 0:
            raise HTTPException(400, "الحد لازم يكون رقم موجب")
        kv["ag_at_gb"] = str(body.at_gb)
    for k, attr in (("ag_day_max", "day_max"), ("ag_month_max", "month_max")):
        v = getattr(body, attr)
        if v is not None:
            if v < 0 or v > 100:
                raise HTTPException(400, "عدد المرات لازم يكون من 0 لـ 100")
            kv[k] = str(v)
    if body.offer_name is not None:
        if not body.offer_name.strip():
            raise HTTPException(400, "اكتب اسم الباقة زي ما هو في موقع WE")
        kv["ag_offer_name"] = body.offer_name.strip()[:60]
    if body.offer_price is not None:
        if body.offer_price <= 0:
            raise HTTPException(400, "سعر الباقة غلط")
        kv["ag_offer_price"] = "%g" % body.offer_price
    if body.pay_mode is not None:
        if body.pay_mode not in ("auto", "direct", "browser"):
            raise HTTPException(400, "طريقة الشحن: auto أو direct أو browser")
        kv["ag_pay_mode"] = body.pay_mode
    if body.hidden is not None:
        kv["ag_charge_hidden"] = "1" if body.hidden else "0"
    if body.pay_order is not None:
        order = []
        for x in body.pay_order:
            x = str(x)
            if (x == "balance" or re.match(r"^card[1-9]$", x)) and x not in order:
                order.append(x)
        if not order:
            raise HTTPException(400, "رتّب طرق الدفع (رصيد / كروت)")
        kv["ag_pay_order"] = _json.dumps(order)
    if body.card_month_max is not None:
        lim = {}
        for k, v in body.card_month_max.items():
            if re.match(r"^card[1-9]$", str(k)):
                try:
                    lim[str(k)] = max(0.0, float(v or 0))
                except (TypeError, ValueError):
                    raise HTTPException(400, "حد الكارت لازم يكون رقم")
        kv["ag_card_month_max"] = _json.dumps(lim)
    if body.cap_groups is not None:
        groups = []
        for g in body.cap_groups[:20]:
            if not isinstance(g, dict):
                continue
            raw = str(g.get("id") or "")
            # الرقم بيتنسخ من تيليجرام ومعاه مسافات/علامات مخفية أو أرقام عربي — ناخد الأرقام والسالب بس
            raw = raw.translate(str.maketrans("٠١٢٣٤٥٦٧٨٩−–—", "0123456789---"))
            gid = ("-" if raw.strip().lstrip("\u200e\u200f\u202a\u202b\u202c\u2066\u2067\u2068\u2069 ").startswith("-")
                   else "") + "".join(ch for ch in raw if ch in "0123456789")
            if not re.match(r"^-?\d{5,20}$", gid):
                raise HTTPException(400, f"رقم الجروب غلط: {gid or 'فاضي'}")
            users = [str(u).strip() for u in (g.get("users") or []) if re.match(r"^\d{3,20}$", str(u).strip())]
            groups.append({"id": gid, "name": str(g.get("name") or "")[:40], "on": g.get("on", True) is not False,
                           "users": users[:30]})
        kv["tg_cap_groups"] = _json.dumps(groups, ensure_ascii=False)
    if kv:
        _we_set(**kv)
    return _ag_view()


@app.post("/api/manager/agent/pair", dependencies=[Depends(manager_auth)])
def manager_agent_pair():
    """مفتاح ربط جديد — بيظهر مرة واحدة بس (السيرفر بيحفظ بصمته)، والقديم بيبطل."""
    key = "AG-" + _secrets.token_urlsafe(24)
    _we_set(ag_key_hash=_hashlib.sha256(key.encode()).hexdigest())
    return {"key": key}


class AgentRunIn(BaseModel):
    test: Optional[bool] = False
    force: Optional[bool] = False


@app.post("/api/manager/agent/run", dependencies=[Depends(manager_auth)])
def manager_agent_run(body: AgentRunIn):
    ok, msg = _ag_manual(test=bool(body.test), force=bool(body.force), by="برنامج المدير")
    if not ok:
        raise HTTPException(409, msg)
    return {"ok": True, "message": msg, **_ag_view()}


@app.post("/api/manager/agent/cancel", dependencies=[Depends(manager_auth)])
def manager_agent_cancel(force: bool = False):
    _ag_stop("force" if force else "برنامج المدير")
    return _ag_view()


def _ag_stop(by):
    """وقف الشحن: الأمر المستني يتلغي، والشغال يوقف عند أول نقطة قبل أي دفع"""
    with _ag_rw:
        st = _ag_state()
        j = st.get("job") or {}
        if j.get("status") == "pending":
            j.update(status="failed", error=f"اتلغى ({by})")
        elif j.get("status") == "running":
            age = now() - (j.get("created_at") or 0)
            # أول مرة: نطلب من الموبايل يقف عند أول نقطة آمنة. لو الأمر مبعوت من قبل ولسه شغال،
            # أو عدّى وقت طويل → نقفلها بالعافية عشان المدير يقدر يبدأ شحنة جديدة.
            if j.get("stop") and (age > 90 or by == "force") or age > 600:
                j.update(status="failed", error=f"اتقفلت بالعافية ({by})")
            else:
                j["stop"] = True
        else:
            return False
        st["job"] = j
        _ag_save(st)
    with _ag_cond:
        _ag_cond.notify_all()
    return True


def _ag_manual(test=False, force=False, by="تيليجرام"):
    cfg = _ag_cfg()
    st = _ag_state()
    if not cfg.get("ag_key_hash"):
        return False, "موبايل الشحن لسه مااتربطش"
    if not _ag_online(st):
        return False, f"موبايل الشحن مش متصل (آخر اتصال من {_ago_ar(st.get('last_seen'))})"
    if not test and cfg["ag_test"] != "1" and not force:
        d, m, _ = _ag_counts(st)
        if d >= _ag_int(cfg, "ag_day_max") or m >= _ag_int(cfg, "ag_month_max"):
            return False, (f"وصلت للحد: {d} مرة النهارده و{m} مرة الشهر ده — "
                           "لو عايز تشحن برضه استخدم /charge force")
    job, err = _ag_new_job("test" if test else "manual", force=force, by=by)
    if not job:
        return False, err
    return True, ("🧪 بعت أمر تجربة" if job["test"] else "⏳ بعت أمر الشحن") + " لموبايل الشحن"


def _ag_status_text():
    v = _ag_view()
    s, a = v["settings"], v["agent"]
    lq = v.get("last_quota") or {}
    j = v.get("job") or {}
    jt = {"pending": "مستني الموبايل يستلمه", "running": "شغال دلوقتي", "done": "نجح", "failed": "فشل"}
    lines = [
        "📊 حالة الشحن الآلي",
        "موبايل الشحن: " + ("متصل ✓" if a["online"] else f"مش متصل ✗ (آخر اتصال من {_ago_ar(a.get('last_seen'))})"),
        "الشحن الآلي: " + ("موقوف بـ /stop" if s["paused"] else ("شغال" if s["enabled"] else "مقفول")) +
        (" — وضع تجربة" if s["test"] else ""),
        f"الجيجات المتبقية: {lq.get('rem', '—')}  •  الرصيد: {lq.get('bal', '—')} جنيه",
        f"يشحن تحت: {s['at_gb']} جيجا  •  النهارده {v['today']}/{s['day_max']}  •  الشهر {v['month']}/{s['month_max']}",
    ]
    if j:
        lines.append(f"آخر أمر: {jt.get(j.get('status'), j.get('status'))}" + (f" — {j.get('error')}" if j.get("error") else ""))
    return "\n".join(lines)


def _tg_handle_owner(text):
    """أوامر الشحن من شات المدير بس. بيرجّع True لو الرسالة كانت أمر واتعامل معاها."""
    t = text.strip()
    low = t.lower()
    st = _ag_state()
    if low in ("/charge", "/charge force"):
        cfg = _ag_cfg()
        lq = st.get("last_quota") or {}
        names = {"balance": "رصيد"}
        names.update({f"card{i}": f"كارت {i}" for i in range(1, 10)})
        for c in st.get("cards") or []:
            names[c.get("slot")] = c.get("label") or c.get("slot")
        order = " ← ".join(names.get(x, x) for x in _ag_jget(cfg, "ag_pay_order", []))
        st["confirm"] = {"force": low.endswith("force"), "until": now() + 120}
        _ag_save(st)
        _tg_send(f"هشحن {cfg['ag_offer_name']} ({cfg['ag_offer_price']} جنيه)"
                 + (" — وضع تجربة (مش هيدوس Confirm)" if cfg["ag_test"] == "1" else "")
                 + f"\nالجيجات المتبقية دلوقتي: {lq.get('rem', '—')}\nترتيب الدفع: {order}\n"
                 "ابعت «تأكيد» خلال دقيقتين.")
        return True
    if t in ("تأكيد", "تاكيد", "/confirm"):
        c = st.get("confirm") or {}
        if not c or now() > int(c.get("until") or 0):
            _tg_send("مفيش أمر شحن مستني تأكيد — ابعت /charge الأول")
            return True
        st.pop("confirm", None)
        _ag_save(st)
        ok, msg = _ag_manual(force=bool(c.get("force")))
        _tg_send(("" if ok else "❌ ") + msg)
        return True
    if low == "/status":
        _tg_send(_ag_status_text())
        return True
    if low == "/stop":
        _we_set(ag_paused="1")
        running = _ag_stop("تيليجرام")
        _tg_send("⏸️ الشحن الآلي وقف" + (" — والشحن اللي كان شغال هيقف قبل أي دفع" if running else "")
                 + " — ابعت /start عشان يرجع")
        return True
    if low == "/start":
        _we_set(ag_paused="0")
        _tg_send("▶️ الشحن الآلي رجع يشتغل")
        return True
    return False


def _tg_captcha_answer(code, chat, reply_to, who):
    """رد على كابتشا (من المدير أو من جروب). بيرجّع True لو اتاخد."""
    with _ag_rw:
        st = _ag_state()
        c = st.get("captcha") or {}
        if c.get("id") and not c.get("answer") and c.get("status") in ("waiting", "wrong"):
            msgs = {str(k): v for k, v in (c.get("msgs") or {}).items()}
            # الشات لازم يكون المدير أو جروب كابتشا — لو الصورة لسه مااتسجلتش (النت بطيء) بنقبل الرد برضه
            known = str(chat) in msgs or str(chat) in _tg_targets()
            match = reply_to is None or str(chat) not in msgs or str(msgs.get(str(chat))) == str(reply_to)
            if known and match:
                c.update(answer=code, by=who, status="answered")
                st["captcha"] = c
                _ag_save(st)
                return "agent"
    log.info("tg captcha answer ignored: chat=%s reply_to=%s", chat, reply_to)
    return None


def _ag_pending():
    a = _ag_state().get("alert") or {}
    if not a.get("title"):
        return {"ag": 0, "ag_sig": ""}
    return {"ag": 1, "ag_sig": f"{a['title']}|{a.get('at', 0)}", "ag_title": a["title"], "ag_text": a.get("text", ""),
            "ag_level": a.get("level", "warn")}


@app.get("/api/agent/cards", dependencies=[Depends(agent_auth)])
def agent_cards():
    """الكروت المسجلة على حساب WE (رقم الكارت مخفي + آخر 4 أرقام بس) — عشان البرنامج يعرف رقم الكارت عند WE"""
    cfg = _we_get()
    we = WE(cfg["we_number"], cfg.get("we_password") or "")
    try:
        with _we_lock:
            if not we.restore(_json.loads(cfg.get("we_session") or "{}")):
                raise HTTPException(503, "جلسة WE على السيرفر خلصت — سجّل الدخول تاني")
            cards = we.cards()
    except WEError as e:
        raise HTTPException(502, str(e))
    # بيانات العرض بس (الرقم متخفي من WE نفسها) — مفيش CVV ولا رقم كامل
    return {"cards": [{"id": c["id"], "last4": c["last4"], "expired": c["expired"], "masked": c.get("masked"),
                       "brand": c.get("brand"), "holder": c.get("holder"), "month": c.get("month"),
                       "year": c.get("year")} for c in cards]}


# ===================================================================== OTP البنك (من رسالة SMS على تليفون المدير)
# رسالة بنك مصر (شكلها من الرسالة الحقيقية):
#   «... الكود OTP: 12345 الصالح لمره واحدة لإتمام معاملة الدفع بمبلغ EGP 3,000.00 من WE-FBB-PRE بطاقة رقم xxxx-xxxx-xxxx-6073 ...»
# الكود بيتقبل بس لو موبايل الشحن مستني OTP دلوقتي، والمبلغ وآخر 4 أرقام والتاجر (WE-FBB) مطابقين.
# الكود في الذاكرة بس: مابيتكتبش في الداتابيز ولا اللوج ولا تيليجرام، وبيتمسح أول ما يتسلّم.
_OTP_RE = re.compile(r"OTP\s*[:：]?\s*(\d{4,8})", re.I)
_OTP_AMT_RE = re.compile(r"EGP\s*([\d,]+(?:\.\d+)?)", re.I)
_OTP_CARD_RE = re.compile(r"x{4}[-\s]?x{4}[-\s]?x{4}[-\s]?(\d{4})", re.I)
_OTP_MEM = {"code": None, "at": 0.0}
_OTP_EARLY = []   # رسايل OTP وصلت قبل ما موبايل الشحن يقول إنه مستني (البنك بيبعت أول ما صفحته تفتح) — ذاكرة بس، 3 دقايق
_otp_cond = threading.Condition()


def _otp_parse(text):
    t = (text or "").translate(_AR_DIG)
    m = _OTP_RE.search(t)
    if not m:
        return None
    a = _OTP_AMT_RE.search(t)
    c = _OTP_CARD_RE.search(t)
    try:
        amt = float(a.group(1).replace(",", "")) if a else None
    except ValueError:
        amt = None
    return {"code": m.group(1), "amount": amt, "last4": c.group(1) if c else None, "we": "WE-FBB" in t.upper()}


class OtpWaitIn(BaseModel):
    amount: float
    last4: Optional[str] = None


@app.post("/api/agent/otp-wait", dependencies=[Depends(agent_auth)])
def agent_otp_wait(body: OtpWaitIn):
    """موبايل الشحن: البنك طلب OTP لدفع بالمبلغ ده — استنى رسالته (5 دقايق)"""
    _ag_seen()
    with _otp_cond:
        _OTP_MEM.update(code=None, at=0.0)
    with _ag_rw:
        st = _ag_state()
        w = {"job": (st.get("job") or {}).get("id"), "amount": round(body.amount, 2),
             "last4": (body.last4 or "")[-4:], "since": time.time()}
        st["otp_wait"] = w
        _ag_save(st)
    # رسالة وصلت قبل الطلب بشوية؟ (آخر واحدة مطابقة في آخر 3 دقايق)
    with _otp_cond:
        tnow = time.time()
        _OTP_EARLY[:] = [e for e in _OTP_EARLY if tnow - e["at"] < 180]
        for e in reversed(_OTP_EARLY):
            if _otp_match(e, w):
                _OTP_MEM.update(code=e["code"], at=tnow)
                _OTP_EARLY.remove(e)
                _otp_cond.notify_all()
                break
    return {"ok": True}


def _otp_match(p, w):
    if p.get("amount") is None or abs(p["amount"] - float(w.get("amount") or 0)) > 0.01:
        return False
    return not (w.get("last4") and p.get("last4") and p["last4"] != w["last4"])


@app.get("/api/agent/otp", dependencies=[Depends(agent_auth)])
def agent_otp(wait: int = 25):
    _ag_seen()
    end = time.time() + max(0, min(wait, 30))
    with _otp_cond:
        while not _OTP_MEM["code"]:
            left = end - time.time()
            if left <= 0:
                return {"code": None}
            _otp_cond.wait(timeout=left)
        code = _OTP_MEM["code"]
        _OTP_MEM.update(code=None, at=0.0)
    with _ag_rw:
        st = _ag_state()
        st.pop("otp_wait", None)
        _ag_save(st)
    return {"code": code}


class OtpSmsIn(BaseModel):
    text: str


@app.post("/api/manager/otp", dependencies=[Depends(manager_auth)])
def manager_otp(body: OtpSmsIn):
    """تليفون المدير (فيه الشريحة): نص رسالة OTP من البنك — بيتقبل بس لو فيه شحن مستني"""
    p = _otp_parse(body.text)
    if not p:
        return {"ok": False, "reason": "مش لاقي كود OTP في الرسالة"}
    if not p["we"]:
        return {"ok": False, "reason": "الرسالة مش لدفع WE"}
    w = _ag_state().get("otp_wait") or {}
    if not w or time.time() - float(w.get("since") or 0) > 330:
        job = _ag_state().get("job") or {}
        if job.get("status") == "running":        # الشحن شغال والموبايل لسه مابلّغش إنه مستني — نحتفظ بيها 3 دقايق
            with _otp_cond:
                _OTP_EARLY.append({"code": p["code"], "amount": p["amount"], "last4": p["last4"], "at": time.time()})
                del _OTP_EARLY[:-5]
            log.info("otp sms early: amount=%s last4=%s", p["amount"], p["last4"])
            return {"ok": True, "early": True}
        return {"ok": False, "reason": "مفيش شحن مستني OTP دلوقتي"}
    log.info("otp sms: amount=%s last4=%s wait=%s/%s", p["amount"], p["last4"], w.get("amount"), w.get("last4"))
    if p["amount"] is None or abs(p["amount"] - float(w.get("amount") or 0)) > 0.01:
        _tg_send(f"⚠️ رسالة OTP وصلت بمبلغ {p['amount']} بس الشحن مستني {w.get('amount')} — الكود ماتستخدمش")
        return {"ok": False, "reason": "المبلغ مش مطابق"}
    if w.get("last4") and p["last4"] and p["last4"] != w["last4"]:
        return {"ok": False, "reason": "الكارت مش مطابق"}
    with _otp_cond:
        _OTP_MEM.update(code=p["code"], at=time.time())
        _otp_cond.notify_all()
    return {"ok": True}



class AgentTopupIn(BaseModel):
    amount: float
    slot: str


@app.post("/api/manager/agent/topup", dependencies=[Depends(manager_auth)])
def manager_agent_topup(body: AgentTopupIn):
    """زرار «اشحن الرصيد بالفيزا»: موبايل الشحن يدفع المبلغ ده من الكارت ده ويكمّل OTP البنك"""
    st = _ag_state()
    if not _ag_online(st):
        raise HTTPException(400, "موبايل الشحن مش متصل")
    if not (0 < body.amount <= 20000):
        raise HTTPException(400, "المبلغ لازم يكون بين 1 و 20000 جنيه")
    if body.slot not in {c.get("slot") for c in st.get("cards") or []}:
        raise HTTPException(400, "الكارت ده مش متسجل على موبايل الشحن")
    job, err = _ag_new_job("topup", by="manager", extra={"amount": round(body.amount, 2), "slot": body.slot})
    if not job:
        raise HTTPException(409, err)
    return _ag_view()


# ================================================================ واتساب: إشعارات العملاء
# خدمة Baileys محلية (wa-gateway) على نفس السيرفر. رسائل خدمة فقط: شحن / باقة / قرب انتهاء.
# مكتبة غير رسمية — التأخير وحد الساعة وقائمة الإيقاف داخل الخدمة. الرقم والتفعيل من إعدادات المدير.
import wa_client

q("CREATE TABLE IF NOT EXISTS wa_log (id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER, level TEXT, text TEXT)",
  commit=True)


def _wa_get():
    d = {r["key"]: r["value"] for r in q("SELECT key, value FROM settings WHERE key IN (%s)" %
                                         ",".join("?" * len(wa_client.WA_KEYS)), wa_client.WA_KEYS)}
    for k, v in wa_client.DEFAULTS.items():
        d.setdefault(k, v)
    return d


def _wa_set(**kv):
    for k, v in kv.items():
        q("INSERT OR REPLACE INTO settings(key, value, updated_at) VALUES(?, ?, ?)",
          (k, "" if v is None else str(v), now()), commit=True)


# ترحيل لمرة واحدة: لو الإعداد لسه مأشّر على بورت لوحة SAS القديم (3001)، رجّعه لخدمتنا (8099)
try:
    _wa_u = {r["key"]: r["value"] for r in q("SELECT key, value FROM settings WHERE key='wa_url'")}
    if str(_wa_u.get("wa_url", "")).strip().endswith(":3001"):
        _wa_set(wa_url=wa_client.DEFAULTS["wa_url"], wa_key="")
except Exception as _e:  # noqa: BLE001
    pass


def _wa_log(level, text):
    q("INSERT INTO wa_log(at, level, text) VALUES(?, ?, ?)", (now(), level, text), commit=True)
    q("DELETE FROM wa_log WHERE id < (SELECT MAX(id) - 500 FROM wa_log)", commit=True)


def _wa_state():
    try:
        return _json.loads(_wa_get().get("wa_state") or "{}")
    except ValueError:
        return {}


def _wa_save(st):
    _wa_set(wa_state=_json.dumps(st, ensure_ascii=False))


def _wa_fire(number, text):
    """بيبعت في ثريد عشان ميعطّلش أي عملية (شحن/باقة). بيسجّل في wa_log."""
    cfg = _wa_get()

    def run():
        ok, err = wa_client.send(cfg, number, text)
        _wa_log("ok" if ok else "err", (u"اتبعت لـ %s" % number) if ok else (u"فشل لـ %s: %s" % (number, err)))

    threading.Thread(target=run, daemon=True).start()


def _wa_notify_deposit(username, sas_user_id, amount):
    cfg = _wa_get()
    if not wa_client.enabled(cfg) or str(cfg.get("wa_on_deposit") or "1") not in ("1", "true", "True"):
        return
    try:
        info = sas_admin.get_user(sas_user_id) if sas_user_id else {}
    except Exception as e:  # noqa: BLE001 — الإشعار ماينفعش يكسر الشحن
        _wa_log("err", u"تعذر قراءة بيانات %s: %s" % (username, e))
        info = {}
    phone = _first(info, "phone", "mobile")
    if not phone:
        _wa_log("err", u"مفيش رقم للعميل %s — اتلغى الإشعار" % username)
        return
    amt = _num(amount)
    bal = _num(_first(info, "balance", "credit"))
    text = wa_client.render(cfg.get("wa_tpl_deposit"),
                            name=_first(info, "name", "firstname") or username,
                            amount=("%g" % amt) if amt is not None else amount,
                            balance=("%g" % bal) if bal is not None else "",
                            cur=CURRENCY, company=cfg.get("wa_company"))
    _wa_fire(phone, text)


def _wa_notify_addon(info, addon):
    cfg = _wa_get()
    if not wa_client.enabled(cfg) or str(cfg.get("wa_on_addon") or "1") not in ("1", "true", "True"):
        return
    phone = _first(info or {}, "phone", "mobile")
    if not phone:
        return
    text = wa_client.render(cfg.get("wa_tpl_addon"),
                            addon=(addon or {}).get("name") or "",
                            expiry=_first(info or {}, "expiration") or "",
                            company=cfg.get("wa_company"))
    _wa_fire(phone, text)


def _wa_notify_renew(info):
    """تجديد الباقة الأساسية — بيتحكم فيه نفس زرار «عند تفعيل باقة إضافية» (wa_on_addon)."""
    cfg = _wa_get()
    if not wa_client.enabled(cfg) or str(cfg.get("wa_on_addon") or "1") not in ("1", "true", "True"):
        return
    phone = _first(info or {}, "phone", "mobile")
    if not phone:
        return
    text = wa_client.render(cfg.get("wa_tpl_renew"),
                            name=_first(info or {}, "name", "firstname") or "",
                            expiry=_first(info or {}, "expiration") or "",
                            company=cfg.get("wa_company"))
    _wa_fire(phone, text)


def _wa_on(cfg, key):
    return wa_client.enabled(cfg) and str(cfg.get(key) or "1") in ("1", "true", "True")


def _wa_scan(cfg):
    """فحص دوري واحد لكل المشتركين: تنبيه قرب الانتهاء (مرة في اليوم) + تحذير الكوتة 80٪/100٪ (مرة لكل دورة باقة).
    بيستخدم نفس حساب النسبة بتاع التطبيق: available_traffic (المتبقي بالبايت) ÷ حد الباقة (_profile_limit_bytes)."""
    import datetime
    do_exp = _wa_on(cfg, "wa_on_expiry")
    do_quota = _wa_on(cfg, "wa_on_quota")
    do_debt = _wa_on(cfg, "wa_on_debt")
    if not (do_exp or do_quota or do_debt):
        return
    nowc = datetime.datetime.now()
    today = nowc.strftime("%Y-%m-%d")
    exp_days = int(float(cfg.get("wa_expiry_days") or 3))
    exp_hour = int(float(cfg.get("wa_expiry_hour") or 11))
    exp_due = do_exp and nowc.hour >= exp_hour  # تنبيه الانتهاء مرة واحدة في اليوم بعد الساعة
    debt_hour = int(float(cfg.get("wa_debt_hour") or 11))
    debt_due = do_debt and nowc.hour >= debt_hour   # تذكير السداد مرة واحدة في اليوم بعد الساعة
    st = _wa_state()
    exp_sent = st.get("exp_sent") or {}
    if st.get("exp_day") != today:
        exp_sent, st["exp_day"] = {}, today
    exp0_sent = st.get("exp0_sent") or {}   # «خلصت الباقة»: مرة واحدة لكل دورة باقة (مش بيتصفّر يوميًا)
    debt_sent = st.get("debt_sent") or {}
    if st.get("debt_day") != today:          # تذكير السداد بيتكرر كل يوم → بنصفّر القائمة يوميًا
        debt_sent, st["debt_day"] = {}, today
    q_sent = st.get("quota_sent") or {}      # مفتاح: username|cycle|80 / |100  (بيتصفّر مع تجديد الباقة لأن الدورة بتتغير)
    try:
        users = sas_admin.list_users()
    except Exception as e:  # noqa: BLE001
        _wa_log("err", u"تعذر قراءة المشتركين: %s" % e)
        return
    delay = float(cfg.get("wa_min_delay") or 4)
    plim = {}  # كاش حد كل باقة بالبايت

    def limit_of(pid):
        if pid in (None, ""):
            return 0
        if pid not in plim:
            try:
                plim[pid] = _profile_limit_bytes(pid) or 0
            except Exception:  # noqa: BLE001
                plim[pid] = 0
        return plim[pid]

    ne, nq, nd = 0, 0, 0
    for u in users:
        if str(_first(u, "enabled")) in ("0", "False", "false"):
            continue
        uname = _first(u, "username")
        if not uname:
            continue
        phone = _first(u, "phone", "mobile")
        if not phone:
            continue
        name = _first(u, "name", "firstname") or uname
        cycle = str(_first(u, "expiration") or "")[:16]
        # --- قرب انتهاء المدة / انتهاء الباقة
        if exp_due:
            try:
                rd = int(float(_first(u, "remaining_days")))
            except (TypeError, ValueError):
                rd = None
            if rd is not None and 1 <= rd <= exp_days and uname not in exp_sent:
                # قرب الانتهاء (لسه فاضل أيام) — تذكير يومي بالعدّ التنازلي
                _wa_fire(phone, wa_client.render(cfg.get("wa_tpl_expiry"), name=name, days=rd,
                                                 company=cfg.get("wa_company")))
                exp_sent[uname] = today
                ne += 1
                time.sleep(delay)
            elif rd is not None and rd <= 0:
                # خلصت أيام الباقة — رسالة واحدة بس لكل دورة باقة (مش كل يوم). المفتاح بتاريخ
                # الانتهاء، فلو جدّد واتغيّر الانتهاء يقدر ياخد رسالة تانية لو خلص تاني.
                ekey = "%s|%s" % (uname, str(_first(u, "expiration") or "")[:16])
                if ekey not in exp0_sent:
                    _wa_fire(phone, wa_client.render(cfg.get("wa_tpl_expired"), name=name, days=0,
                                                     company=cfg.get("wa_company")))
                    exp0_sent[ekey] = today
                    ne += 1
                    time.sleep(delay)
        # --- تحذير الكوتة 80٪ / 100٪
        if do_quota:
            limit = limit_of(_first(u, "profile_id"))
            rem = _num(_first(u, "available_traffic"))
            if limit and rem is not None:   # الباقات غير المحدودة limit=0 → بتتخطى
                total = max(limit, rem)
                pct = max(0.0, min(100.0, (1 - rem / total) * 100)) if total else 0
                thr = 100 if pct >= 100 else (80 if pct >= 80 else 0)
                if thr:
                    key = "%s|%s|%d" % (uname, cycle, thr)
                    if key not in q_sent:
                        tpl = cfg.get("wa_tpl_q100") if thr == 100 else cfg.get("wa_tpl_q80")
                        _wa_fire(phone, wa_client.render(tpl, name=name, percent=int(pct),
                                                         remaining=_fmt_gb(max(rem, 0)), company=cfg.get("wa_company")))
                        q_sent[key] = today
                        nq += 1
                        time.sleep(delay)
        # --- تذكير السداد (رصيد سالب و/أو مديونية) — مرة واحدة في اليوم، بيتكرر يوميًا لحد ما يسدّد
        if debt_due and uname not in debt_sent:
            bal = _num(_first(u, "balance"))
            neg_bal = -bal if (bal is not None and bal < 0) else 0.0       # الرصيد السالب (لِيدجر 1)
            debt_amt = 0.0                                                  # الدين المسجّل (لِيدجر 2، منفصل)
            try:
                dd = int(float(_first(u, "debt_days")))
            except (TypeError, ValueError):
                dd = 0
            if dd > 0:   # بنجيب قيمة الدين من SAS للعملاء اللي عليهم دين بس (مش كل العملاء)
                try:
                    stt, jd = sas_admin.request("GET", "user/debt/%s" % _first(u, "id"))
                    if stt < 400:
                        d = _data(jd)
                        dv = _first(d, "total", "debt") if isinstance(d, dict) else d
                        debt_amt = abs(_num(dv) or 0)
                except Exception:  # noqa: BLE001
                    debt_amt = 0.0
            due = round(neg_bal + debt_amt, 2)
            if due > 0.005:   # أي رصيد سالب أو أي مديونية مهما كان المبلغ (مفيش حد أدنى)
                _wa_fire(phone, wa_client.render(
                    cfg.get("wa_tpl_debt"), name=name,
                    due="%g" % due, debt="%g" % debt_amt, balance="%g" % (bal if bal is not None else 0),
                    cur=CURRENCY, days=dd, company=cfg.get("wa_company")))
                debt_sent[uname] = today
                nd += 1
                time.sleep(delay)
    # تقليم المفاتيح القديمة
    if len(q_sent) > 8000:
        for k in list(q_sent)[:len(q_sent) - 6000]:
            q_sent.pop(k, None)
    if len(exp0_sent) > 8000:
        for k in list(exp0_sent)[:len(exp0_sent) - 6000]:
            exp0_sent.pop(k, None)
    st["exp_sent"], st["quota_sent"], st["debt_sent"], st["exp0_sent"] = exp_sent, q_sent, debt_sent, exp0_sent
    _wa_save(st)
    if ne or nq or nd:
        _wa_log("ok", u"تنبيهات: قرب انتهاء %d، كوتة %d، تذكير سداد %d" % (ne, nq, nd))


def _wa_loop():
    while True:
        try:
            cfg = _wa_get()
            if wa_client.enabled(cfg):
                _wa_scan(cfg)
        except Exception as e:  # noqa: BLE001
            log.error("wa loop: %s", e)
        time.sleep(1800)


threading.Thread(target=_wa_loop, daemon=True, name="wa-scan").start()


def _wa_view():
    cfg = _wa_get()
    rows = q("SELECT at, level, text FROM wa_log ORDER BY id DESC LIMIT 60")
    return {
        "settings": {
            "enabled": wa_client.enabled(cfg),
            "company": cfg.get("wa_company") or "",
            "number": cfg.get("wa_number") or "",
            "country": cfg.get("wa_country") or "20",
            "has_key": bool(cfg.get("wa_key")),
            "url": cfg.get("wa_url") or "",
            "on_deposit": str(cfg.get("wa_on_deposit") or "1") in ("1", "true", "True"),
            "on_addon": str(cfg.get("wa_on_addon") or "1") in ("1", "true", "True"),
            "on_expiry": str(cfg.get("wa_on_expiry") or "1") in ("1", "true", "True"),
            "on_quota": str(cfg.get("wa_on_quota") or "1") in ("1", "true", "True"),
            "on_debt": str(cfg.get("wa_on_debt") or "0") in ("1", "true", "True"),
            "expiry_days": int(float(cfg.get("wa_expiry_days") or 3)),
            "expiry_hour": int(float(cfg.get("wa_expiry_hour") or 11)),
            "debt_hour": int(float(cfg.get("wa_debt_hour") or 11)),
            "tpl_deposit": cfg.get("wa_tpl_deposit") or "",
            "tpl_addon": cfg.get("wa_tpl_addon") or "",
            "tpl_renew": cfg.get("wa_tpl_renew") or "",
            "tpl_expiry": cfg.get("wa_tpl_expiry") or "",
            "tpl_expired": cfg.get("wa_tpl_expired") or "",
            "tpl_q80": cfg.get("wa_tpl_q80") or "",
            "tpl_q100": cfg.get("wa_tpl_q100") or "",
            "tpl_debt": cfg.get("wa_tpl_debt") or "",
        },
        "status": wa_client.status(cfg),
        "log": [{"at": fmt(r["at"]), "level": r["level"], "text": r["text"]} for r in rows],
    }


class WASettingsIn(BaseModel):
    enabled: Optional[bool] = None
    company: Optional[str] = None
    number: Optional[str] = None
    country: Optional[str] = None
    key: Optional[str] = None
    url: Optional[str] = None
    on_deposit: Optional[bool] = None
    on_addon: Optional[bool] = None
    on_expiry: Optional[bool] = None
    on_quota: Optional[bool] = None
    on_debt: Optional[bool] = None
    expiry_days: Optional[int] = None
    expiry_hour: Optional[int] = None
    debt_hour: Optional[int] = None
    tpl_deposit: Optional[str] = None
    tpl_addon: Optional[str] = None
    tpl_renew: Optional[str] = None
    tpl_expiry: Optional[str] = None
    tpl_expired: Optional[str] = None
    tpl_q80: Optional[str] = None
    tpl_q100: Optional[str] = None
    tpl_debt: Optional[str] = None


@app.get("/api/manager/wa", dependencies=[Depends(manager_auth)])
def manager_wa():
    return _wa_view()


@app.put("/api/manager/wa", dependencies=[Depends(manager_auth)])
def manager_wa_set(body: WASettingsIn):
    m = {}
    if body.enabled is not None:
        m["wa_enabled"] = "1" if body.enabled else "0"
    if body.company is not None:
        m["wa_company"] = body.company
    if body.number is not None:
        m["wa_number"] = re.sub(r"\D", "", body.number)
    if body.country is not None:
        m["wa_country"] = re.sub(r"\D", "", body.country) or "20"
    if body.key is not None:
        m["wa_key"] = body.key
    if body.url is not None:
        m["wa_url"] = body.url.strip()
    if body.on_deposit is not None:
        m["wa_on_deposit"] = "1" if body.on_deposit else "0"
    if body.on_addon is not None:
        m["wa_on_addon"] = "1" if body.on_addon else "0"
    if body.on_expiry is not None:
        m["wa_on_expiry"] = "1" if body.on_expiry else "0"
    if body.on_quota is not None:
        m["wa_on_quota"] = "1" if body.on_quota else "0"
    if body.on_debt is not None:
        m["wa_on_debt"] = "1" if body.on_debt else "0"
    if body.expiry_days is not None:
        m["wa_expiry_days"] = str(max(1, min(30, body.expiry_days)))
    if body.expiry_hour is not None:
        m["wa_expiry_hour"] = str(max(0, min(23, body.expiry_hour)))
    if body.debt_hour is not None:
        m["wa_debt_hour"] = str(max(0, min(23, body.debt_hour)))
    if body.tpl_deposit is not None:
        m["wa_tpl_deposit"] = body.tpl_deposit
    if body.tpl_addon is not None:
        m["wa_tpl_addon"] = body.tpl_addon
    if body.tpl_renew is not None:
        m["wa_tpl_renew"] = body.tpl_renew
    if body.tpl_expiry is not None:
        m["wa_tpl_expiry"] = body.tpl_expiry
    if body.tpl_expired is not None:
        m["wa_tpl_expired"] = body.tpl_expired
    if body.tpl_q80 is not None:
        m["wa_tpl_q80"] = body.tpl_q80
    if body.tpl_q100 is not None:
        m["wa_tpl_q100"] = body.tpl_q100
    if body.tpl_debt is not None:
        m["wa_tpl_debt"] = body.tpl_debt
    if m:
        _wa_set(**m)
    return _wa_view()


class WATestIn(BaseModel):
    number: str
    text: Optional[str] = None


@app.post("/api/manager/wa/test", dependencies=[Depends(manager_auth)])
def manager_wa_test(body: WATestIn):
    cfg = _wa_get()
    if not wa_client.enabled(cfg):
        raise HTTPException(400, "فعّل الواتساب الأول")
    txt = body.text or (u"رسالة تجربة من %s ✅" % (cfg.get("wa_company") or "Master"))
    ok, err = wa_client.send(cfg, body.number, txt)
    _wa_log("ok" if ok else "err", (u"تجربة لـ %s" % body.number) if ok else (u"تجربة فشلت لـ %s: %s" % (body.number, err)))
    if not ok:
        raise HTTPException(502, err or "فشل الإرسال")
    return {"ok": True}


class WAPairIn(BaseModel):
    number: str


@app.post("/api/manager/wa/pair", dependencies=[Depends(manager_auth)])
def manager_wa_pair(body: WAPairIn):
    """يطلب كود ربط للرقم ده من الخدمة. بيحفظ الرقم للمرة الجاية كمان."""
    num = re.sub(r"\D", "", body.number or "")
    if not num:
        raise HTTPException(400, "اكتب رقم الواتساب")
    cfg = _wa_get()
    _wa_set(wa_number=num)
    res, err = wa_client.pair(cfg, num)
    if res is None:
        raise HTTPException(502, err or "الخدمة مش شغّالة على السيرفر")
    if res.get("connected"):
        return {"connected": True}
    return {"code": res.get("code"), "pending": res.get("pending", not res.get("code"))}


@app.post("/api/manager/wa/logout", dependencies=[Depends(manager_auth)])
def manager_wa_logout():
    ok = wa_client.logout(_wa_get())
    if not ok:
        raise HTTPException(502, "تعذّر فصل الواتساب")
    return {"ok": True}
