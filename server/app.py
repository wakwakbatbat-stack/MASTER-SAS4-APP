"""سيرفر الشحن بالتحويل — الوسيط بين تطبيق العميل (Master) وتطبيق المدير.

العميل: يسجّل طلب (الطريقة + الرقم المحوَّل منه + المبلغ).
المدير: يبعت رسائل التحويل اللي بتوصل موبايله، والسيرفر يطابقها ويضيف الرصيد في SAS4.
"""
import base64
import hashlib
import logging
import os
import re
import sqlite3
import threading
import time
from datetime import datetime
from typing import Optional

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
MAX_AMOUNT = float(os.getenv("MAX_AMOUNT", "5000"))
ALLOWED_SENDERS = [s.strip().lower() for s in os.getenv("ALLOWED_SMS_SENDERS", "").split(",") if s.strip()]
TZ = ZoneInfo(os.getenv("TZ_NAME", "Africa/Cairo"))
CURRENCY = os.getenv("CURRENCY", "ج.م")

PAY_INFO = {
    "vodafone": os.getenv("PAY_VODAFONE_NUMBER", ""),
    "instapay": os.getenv("PAY_INSTAPAY_ADDRESS", ""),
    "note": os.getenv("PAY_NOTE", "حوّل المبلغ الأول، وبعدها سجّل الطلب بنفس الرقم اللي حوّلت منه."),
    "min": MIN_AMOUNT,
    "max": MAX_AMOUNT,
}

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("topup")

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
for col in ("customer_name TEXT", "customer_phone TEXT", "proof_path TEXT", "proof_at INTEGER"):
    try:
        _db.execute(f"ALTER TABLE requests ADD COLUMN {col}")
    except sqlite3.OperationalError:
        pass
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
        "proof_deadline": fmt(r["created_at"] + PROOF_HOURS * 3600) if r["status"] == "awaiting_proof" else None,
    }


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
    return True, None


def try_match():
    """يطابق الرسائل اللي لسه متطابقتش مع الطلبات المعلّقة."""
    with _match_lock:
        expire_old()
        # الرسالة لو اتأخرت ووصلت بعد المهلة أو بعد رفع الصورة، برضه بتأكد الطلب
        pending = q("SELECT * FROM requests WHERE status IN ('pending','awaiting_proof','review') ORDER BY created_at")
        if not pending:
            return
        smss = q("SELECT * FROM sms WHERE status='unmatched' AND received_at > ? ORDER BY received_at",
                 (now() - SMS_WINDOW_MIN * 60,))
        used = set()
        for s in smss:
            for r in pending:
                if r["id"] in used:
                    continue
                if s["method"] and s["method"] != r["method"]:
                    continue
                if s["amount"] is None or abs(float(s["amount"]) - float(r["amount"])) > 0.01:
                    continue
                if not sender_matches(r["sender"], r["method"], s["phone"] or "", s["body"] or ""):
                    continue
                # التحويل لازم يكون بعد (أو قبل بقليل) تسجيل الطلب
                if s["received_at"] < r["created_at"] - SMS_WINDOW_MIN * 60:
                    continue
                used.add(r["id"])
                q("UPDATE sms SET status='matched', request_id=? WHERE id=?", (r["id"], s["id"]), commit=True)
                complete_request(r, sms_id=s["id"])
                break


# ---------------------------------------------------------------- auth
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


PAY_KEYS = ("vodafone", "instapay", "note")


def current_pay_info():
    """بيانات التحويل: اللي المدير غيّرها من التطبيق، وإلا القيم اللي في .env"""
    info = dict(PAY_INFO)
    updated = None
    for row in q("SELECT * FROM settings WHERE key IN ('pay_vodafone','pay_instapay','pay_note')"):
        info[row["key"][4:]] = row["value"] or ""
        updated = max(updated or 0, row["updated_at"] or 0)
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
    if not (MIN_AMOUNT <= body.amount <= MAX_AMOUNT):
        raise HTTPException(400, f"المبلغ لازم يكون بين {MIN_AMOUNT:g} و {MAX_AMOUNT:g} {CURRENCY}")
    sender = body.sender.strip()
    pay = current_pay_info()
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
    q("UPDATE requests SET status='review', proof_path=?, proof_at=?, updated_at=? WHERE id=?",
      (path, now(), now(), rid), commit=True)
    log.info("proof uploaded for request %s", rid)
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
        rows = q("SELECT * FROM requests ORDER BY CASE status WHEN 'review' THEN 0 WHEN 'failed' THEN 1 WHEN 'pending' THEN 2 "
                 "WHEN 'awaiting_proof' THEN 3 ELSE 4 END, id DESC LIMIT 200")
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
    return present_request(q("SELECT * FROM requests WHERE id=?", (rid,), one=True))


@app.post("/api/manager/requests/{rid}/reject", dependencies=[Depends(manager_auth)])
def reject(rid: int, body: RejectIn):
    q("UPDATE requests SET status='rejected', note=?, updated_at=? WHERE id=? AND status IN ('pending','awaiting_proof','review','failed')",
      (body.note, now(), rid), commit=True)
    return present_request(q("SELECT * FROM requests WHERE id=?", (rid,), one=True))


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
    }


def load_profiles(refresh=False):
    return cached("profiles", 300, lambda: [norm_profile(p) for p in sas_admin.list_profiles()], refresh)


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


def _profile_limit_bytes(pid, pname):
    """حد الباقة بالبايت: من بيانات البروفايل في SAS، ولو مش موجود من اسمها (مثلاً «50 جيجا»)."""
    prof = None
    try:
        for p in load_profiles():
            if (pid is not None and str(p["id"]) == str(pid)) or (pname and p["name"] == pname):
                prof = p
                break
    except SasError:
        pass
    t = prof.get("traffic") if prof else None
    try:
        t = float(t) if t not in (None, "", 0, "0") else None
    except (TypeError, ValueError):
        t = None
    if t:
        if t >= 10 ** 7:
            return t                      # بايت
        if t >= 1024:
            return t * 1024 * 1024        # ميجا
        return t * 1024 ** 3              # جيجا
    name = (prof or {}).get("name") or pname or ""
    # «ميجا» في اسم الباقة غالبًا سرعة مش كمية، فبناخد الجيجا والتيرا بس
    m = re.search(r"(\d+(?:[.,]\d+)?)\s*(جيجا|جيجابايت|gb|تيرا|tb)", str(name), re.I)
    if not m:
        return None
    n, u = float(m.group(1).replace(",", ".")), m.group(2).lower()
    if u in ("تيرا", "tb"):
        return n * 1024 ** 4
    return n * 1024 ** 3


def _user_balance(uid):
    status, j = sas_or_502(sas_admin.request, "GET", f"user/{uid}")
    try:
        return float(_first(_data(j), "balance", "credit") or 0)
    except (TypeError, ValueError):
        return 0.0


def _activation_price(uid):
    """سعر تجديد الباقة الحالية للمشترك."""
    try:
        status, j = sas_admin.request("GET", f"user/activationData/{uid}")
        d = _data(j)
        v = _first(d, "price", "total", "amount", "unit_price", "profile_price", "user_price", "cost")
        if v not in (None, ""):
            return float(v)
    except (SasError, TypeError, ValueError):
        pass
    status, j = sas_or_502(sas_admin.request, "GET", f"user/{uid}")
    u = _data(j)
    pid = _first(u, "profile_id", "profile_details.id")
    v = _first(u, "profile_details.price")
    if v in (None, ""):
        for p in load_profiles():
            if str(p["id"]) == str(pid):
                v = p.get("price")
                break
    try:
        return float(v)
    except (TypeError, ValueError):
        raise HTTPException(400, "مش عارف سعر الباقة من SAS — فعّل من رصيد المدير")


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
                debt = _first(d, "debt", "amount", "total", "value") if isinstance(d, dict) else d
        except SasError:
            pass
        remaining = _first(info, "remaining_traffic", "remaining_rxtx", "traffic.remaining", "remaining.traffic")
        limit = _first(info, "traffic_limit", "profile_details.traffic", "profile.traffic_limit", "limits.rxtx_bytes")
        used = _first(info, "used_traffic", "consumed_traffic", "traffic.used", "rxtx")
        try:
            rem_f = float(remaining) if remaining is not None else None
            lim_f = float(limit) if limit not in (None, "", 0, "0") else None
            if rem_f is None and lim_f and used is not None:
                rem_f = max(0.0, lim_f - float(used))
        except (TypeError, ValueError):
            rem_f, lim_f = None, None
        if rem_f is not None and not lim_f:
            lim_f = _profile_limit_bytes(_first(info, "profile_id", "profile_details.id"),
                                         _first(info, "profile_name", "profile_details.name", "profile.name"))
        if rem_f is not None and not lim_f and used is not None:
            try:
                lim_f = rem_f + float(used) if float(used) > 0 else None
            except (TypeError, ValueError):
                pass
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
            "balance": _first(info, "balance", "credit"),
            "debt": debt,
            "online": _first(info, "online_status", "online"),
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
        sas_or_502(sas_admin.call, "POST", f"user/rename/{uid}", {"username": new_username, "new_username": new_username},
                   "تغيير اسم المستخدم")
        current["username"] = new_username
    if changes.get("password") in ("", None):
        changes.pop("password", None)
    if changes:
        merged = {k: v for k, v in current.items() if not isinstance(v, (dict, list))}
        merged.update(changes)
        if "password" in changes:
            merged["confirm_password"] = changes["password"]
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
    for path in (f"user/extensionData/{uid}", f"allowedExtensions/{uid}"):
        status, j = sas_or_502(sas_admin.request, "GET", path)
        rows = SasAdmin._rows(j)
        if not rows and isinstance(j, dict):
            d = _data(j)
            for k in ("extensions", "data", "items"):
                if isinstance(d.get(k), list):
                    rows = d[k]
                    break
        if status < 400 and rows:
            return {"data": [{"id": _first(r, "id", "extension_id"), "name": _first(r, "name") or "-",
                              "price": _first(r, "price", "cost"), "raw": r} for r in rows]}
    return {"data": []}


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
    comment: str = ""


@app.post("/api/manager/users/{uid}/action", dependencies=[Depends(manager_auth)])
def user_action(uid: int, a: UserActionIn):
    import uuid as _uuid
    tid = _uuid.uuid4().hex
    note = a.comment or "من تطبيق المدير"
    act = a.action
    if act == "activate":
        # من رصيد المدير: بيتسجل مدفوع على طول (مش دين).
        # من رصيد المشترك: لو رصيده مكفي بيتفعّل من رصيده، ولو مش مكفي بيتفعّل والفرق بيتخصم بالسالب من رصيده.
        if a.method == "user":
            price = _activation_price(uid)
            bal = _user_balance(uid)
            if bal >= price:
                payload = {"user_id": uid, "method": "user_balance", "activate_by_user_balance": 1,
                           "using_user_balance": 1, "activation_units": 1, "money_collected": 1,
                           "issue_invoice": 1, "comments": note, "transaction_id": tid}
                res = sas_or_502(sas_admin.call, "POST", "user/activate", payload, "التفعيل")
            else:
                payload = {"user_id": uid, "method": "credit", "activation_units": 1, "money_collected": 1,
                           "issue_invoice": 1, "comments": note + " (من رصيد المشترك)", "transaction_id": tid}
                res = sas_or_502(sas_admin.call, "POST", "user/activate", payload, "التفعيل")
                sas_or_502(sas_admin.call, "POST", "user/withdraw",
                           {"user_id": uid, "amount": price, "comment": "تجديد الباقة — الباقي بالسالب",
                            "transaction_id": _uuid.uuid4().hex}, "خصم سعر الباقة من رصيد المشترك")
        else:
            payload = {"user_id": uid, "method": "credit", "activation_units": 1, "money_collected": 1,
                       "issue_invoice": 1, "comments": note, "transaction_id": tid}
            res = sas_or_502(sas_admin.call, "POST", "user/activate", payload, "التفعيل")
    elif act == "change_profile":
        if not a.profile_id:
            raise HTTPException(400, "اختار الباقة")
        payload = {"user_id": uid, "profile_id": a.profile_id, "new_profile_id": a.profile_id,
                   "change_type": "immediate" if a.immediate else "schedule", "comments": note, "transaction_id": tid}
        res = sas_or_502(sas_admin.call, "POST", "user/changeProfile", payload, "تغيير الباقة")
    elif act in ("deposit", "withdraw"):
        if not a.amount or a.amount <= 0:
            raise HTTPException(400, "اكتب المبلغ")
        res = sas_or_502(sas_admin.call, "POST", f"user/{act}",
                         {"user_id": uid, "amount": a.amount, "comment": note, "transaction_id": tid},
                         "الإيداع" if act == "deposit" else "السحب")
    elif act == "add_traffic":
        if not a.amount:
            raise HTTPException(400, "اكتب الكمية")
        unit = (a.unit or "GB").upper()
        mb = a.amount * (1024 if unit == "GB" else 1)
        payload = {"user_id": uid, "amount": a.amount, "unit": unit, "traffic": mb, "traffic_mb": mb,
                   "bytes": int(mb * 1024 * 1024), "traffic_type": "rxtx", "comments": note, "transaction_id": tid}
        res = sas_or_502(sas_admin.call, "POST", "user/addTraffic", payload, "إضافة الرصيد")
    elif act == "extend":
        if not a.extension_id:
            raise HTTPException(400, "اختار الخدمة الإضافية")
        ext = next((e for e in user_extensions(uid)["data"] if str(e["id"]) == str(a.extension_id)), None)
        price = None
        try:
            price = float(ext["price"]) if ext and ext.get("price") not in (None, "") else None
        except (TypeError, ValueError):
            pass
        bal = _user_balance(uid)
        if price is not None and bal < price:
            raise HTTPException(400, f"رصيد المشترك {bal:g} {CURRENCY} مش كفاية — سعر الخدمة {price:g} {CURRENCY}")
        res = sas_or_502(sas_admin.call, "POST", "user/extend",
                         {"user_id": uid, "extension_id": a.extension_id, "extension": a.extension_id,
                          "id": a.extension_id, "method": "user_balance", "using_user_balance": 1,
                          "extend_using_user_balance": 1, "comments": note, "transaction_id": tid},
                         "الخدمة الإضافية")
    elif act == "pay_debt":
        payload = {"user_id": uid, "comment": note, "transaction_id": tid}
        if a.amount:
            payload["amount"] = a.amount
        res = sas_or_502(sas_admin.call, "POST", "user/payDebt", payload, "دفع الدين")
    elif act == "end":
        # إنهاء الباقة: الانتهاء = دلوقتي
        status, j = sas_or_502(sas_admin.request, "GET", f"user/{uid}")
        merged = {k: v for k, v in _data(j).items() if not isinstance(v, (dict, list))}
        merged["expiration"] = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        res = sas_or_502(sas_admin.call, "PUT", f"user/{uid}", merged, "إنهاء الباقة")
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
