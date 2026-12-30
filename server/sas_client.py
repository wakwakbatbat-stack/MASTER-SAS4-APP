"""الاتصال بسيرفر SAS4: التحقق من توكن المشترك، وإضافة الرصيد بحساب الأدمن."""
import base64
import hashlib
import json
import os
import threading
import time
import uuid

import requests
from Crypto.Cipher import AES

PASSPHRASE = b"abcdefghijuklmno0123456789012345"


def _evp(salt: bytes):
    d, prev = b"", b""
    while len(d) < 48:
        prev = hashlib.md5(prev + PASSPHRASE + salt).digest()
        d += prev
    return d[:32], d[32:48]


def encrypt(obj) -> str:
    salt = os.urandom(8)
    key, iv = _evp(salt)
    data = json.dumps(obj).encode()
    pad = 16 - len(data) % 16
    data += bytes([pad]) * pad
    ct = AES.new(key, AES.MODE_CBC, iv).encrypt(data)
    return base64.b64encode(b"Salted__" + salt + ct).decode()


def decrypt(b64: str) -> str:
    raw = base64.b64decode(b64)
    key, iv = _evp(raw[8:16])
    pt = AES.new(key, AES.MODE_CBC, iv).decrypt(raw[16:])
    return pt[: -pt[-1]].decode()


def _json(r):
    try:
        j = r.json()
    except ValueError:
        return None
    if isinstance(j, dict) and isinstance(j.get("payload"), str):
        try:
            return json.loads(decrypt(j["payload"]))
        except Exception:
            pass
    return j


class SasError(Exception):
    pass


class SasUserVerifier:
    """يتأكد من توكن المشترك عن طريق SAS نفسه ويرجّع (id, username)."""

    def __init__(self, host: str, timeout=10):
        self.base = host.rstrip("/") + "/user/api/index.php/api/"
        self.timeout = timeout
        self._cache = {}
        self._lock = threading.Lock()

    def verify(self, token: str):
        """يرجّع dict فيه id, username, name, phone — أو None لو التوكن مش صالح."""
        now = time.time()
        with self._lock:
            c = self._cache.get(token)
            if c and c[1] > now:
                return c[0]
        for ep in ("auth/me", "user", "dashboard"):
            try:
                r = requests.get(self.base + ep, headers={"Authorization": f"Bearer {token}", "Accept": "application/json"},
                                 timeout=self.timeout)
            except requests.RequestException as e:
                raise SasError(f"تعذر الاتصال بسيرفر SAS: {e}")
            if r.status_code == 401:
                return None
            j = _json(r)
            if not isinstance(j, dict):
                continue
            d = j.get("data") if isinstance(j.get("data"), dict) else j
            if not isinstance(d, dict):
                continue
            inner = d.get("user") if isinstance(d.get("user"), dict) else {}
            username = d.get("username") or inner.get("username")
            if username:
                name = " ".join(x for x in [d.get("firstname") or inner.get("firstname") or "",
                                             d.get("lastname") or inner.get("lastname") or ""] if x).strip()
                u = {
                    "id": d.get("id") or d.get("user_id") or inner.get("id"),
                    "username": username,
                    "name": name,
                    "phone": d.get("phone") or d.get("mobile") or inner.get("phone") or "",
                }
                with self._lock:
                    self._cache[token] = (u, now + 300)
                return u
        return None


class SasAdmin:
    def __init__(self, host, username, password, deposit_endpoint="user/deposit", timeout=15):
        self.base = host.rstrip("/") + "/admin/api/index.php/api/"
        self.username, self.password = username, password
        self.deposit_endpoint = deposit_endpoint
        self.timeout = timeout
        self.token = None
        self._lock = threading.Lock()

    def _post(self, path, payload, auth=True, retry=True):
        headers = {"Accept": "application/json"}
        if auth:
            if not self.token:
                self.login()
            headers["Authorization"] = f"Bearer {self.token}"
        try:
            r = requests.post(self.base + path, json={"payload": encrypt(payload)}, headers=headers, timeout=self.timeout)
        except requests.RequestException as e:
            raise SasError(f"تعذر الاتصال بسيرفر SAS: {e}")
        if r.status_code == 401 and auth and retry:
            self.login()
            return self._post(path, payload, auth, retry=False)
        return r.status_code, _json(r)

    def login(self):
        with self._lock:
            status, j = self._post("login", {"username": self.username, "password": self.password}, auth=False)
            token = j.get("token") if isinstance(j, dict) else None
            if status >= 400 or not token:
                raise SasError("فشل دخول الأدمن على SAS — راجع SAS_ADMIN_USER و SAS_ADMIN_PASS")
            self.token = token

    def request(self, method, path, payload=None, retry=True):
        """أي طلب أدمن (GET/POST/PUT/DELETE) بنفس التشفير."""
        if not self.token:
            self.login()
        headers = {"Accept": "application/json", "Authorization": f"Bearer {self.token}"}
        kw = {"headers": headers, "timeout": self.timeout}
        if payload is not None:
            kw["json"] = {"payload": encrypt(payload)}
        try:
            r = requests.request(method, self.base + path, **kw)
        except requests.RequestException as e:
            raise SasError(f"تعذر الاتصال بسيرفر SAS: {e}")
        if r.status_code == 401 and retry:
            self.login()
            return self.request(method, path, payload, retry=False)
        return r.status_code, _json(r)

    def call(self, method, path, payload=None, what="العملية"):
        status, j = self.request(method, path, payload)
        return self._ok(status, j, what)

    def _get(self, path, retry=True):
        if not self.token:
            self.login()
        try:
            r = requests.get(self.base + path, headers={"Accept": "application/json", "Authorization": f"Bearer {self.token}"},
                             timeout=self.timeout)
        except requests.RequestException as e:
            raise SasError(f"تعذر الاتصال بسيرفر SAS: {e}")
        if r.status_code == 401 and retry:
            self.login()
            return self._get(path, retry=False)
        return r.status_code, _json(r)

    @staticmethod
    def _rows(j):
        if isinstance(j, list):
            return j
        if isinstance(j, dict):
            d = j.get("data")
            if isinstance(d, list):
                return d
            if isinstance(d, dict) and isinstance(d.get("data"), list):
                return d["data"]
        return []

    @staticmethod
    def _total(j):
        if isinstance(j, dict):
            for k in ("total", "recordsTotal"):
                if isinstance(j.get(k), (int, str)) and str(j[k]).isdigit():
                    return int(j[k])
            if isinstance(j.get("data"), dict):
                return SasAdmin._total(j["data"])
        return None

    def list_users(self, max_users=20000, page_size=500):
        """كل المشتركين (index/user) صفحة صفحة."""
        users, page = [], 1
        while len(users) < max_users:
            status, j = self._post("index/user", {
                "page": page, "count": page_size, "sortBy": "username", "direction": "asc", "search": "",
                "columns": ["id", "username", "firstname", "lastname", "expiration", "parent_username", "name",
                            "profile_id", "balance", "phone", "enabled", "online_status", "remaining_days",
                            "static_ip", "mac", "created_at", "notes",
                            # أعمدة جدول المشتركين في لوحة SAS نفسها (dataKey): المتبقي بالبايت وأيام المديونية
                            "available_traffic", "debt_days"],
            })
            if status >= 400:
                raise SasError(f"SAS رفض طلب قائمة المشتركين ({status})")
            rows = self._rows(j)
            users.extend(rows)
            total = self._total(j)
            if not rows or len(rows) < page_size or (total is not None and len(users) >= total):
                break
            page += 1
        return users

    def list_profiles(self):
        """كل البروفيلات (list/profile/{id})."""
        last = None
        for path in ("list/profile/0", "list/profile/1", "list/profile/-1"):
            status, j = self._get(path)
            rows = self._rows(j)
            if status < 400 and rows:
                return rows
            last = status
        # بعض الإصدارات بتعرضها كجدول
        status, j = self._post("index/profile", {"page": 1, "count": 1000, "sortBy": "name", "direction": "asc", "search": ""})
        rows = self._rows(j)
        if status < 400 and rows:
            return rows
        raise SasError(f"تعذر قراءة البروفيلات من SAS ({last or status})")

    def list_profiles_table(self):
        """جدول كل الباقات زي صفحة Profiles في لوحة SAS (فيه باقات الـ extended اللي مش بتظهر في list/profile)."""
        out, page = [], 1
        while page < 20:
            status, j = self._post("index/profile", {
                "page": page, "count": 500, "sortBy": "name", "direction": "asc", "search": "",
                "columns": ["id", "name", "price", "type", "enabled", "traffic_amount", "users_count"],
            })
            if status >= 400:
                raise SasError(f"SAS رفض طلب جدول الباقات ({status})")
            rows = self._rows(j)
            out.extend(rows)
            total = self._total(j)
            if not rows or len(rows) < 500 or (total is not None and len(out) >= total):
                break
            page += 1
        return out

    def list_addons(self):
        """الباقات الإضافية (Addons) المتعرّفة في SAS."""
        last = None
        for kind, path in (("get", "Addon"), ("get", "addon"), ("post", "index/addon"), ("get", "list/addon/0")):
            if kind == "get":
                status, j = self._get(path)
            else:
                status, j = self._post(path, {"page": 1, "count": 500, "sortBy": "name", "direction": "asc", "search": ""})
            rows = self._rows(j)
            if status < 400 and rows:
                return rows
            last = status
        raise SasError(f"تعذر قراءة الباقات الإضافية من SAS ({last})")

    def get_user(self, user_id):
        status, j = self._get(f"user/{user_id}")
        if status >= 400:
            raise SasError(f"تعذر قراءة بيانات المشترك ({status})")
        return j.get("data") if isinstance(j, dict) and isinstance(j.get("data"), dict) else (j if isinstance(j, dict) else {})

    def user_online(self, username):
        """حالة الاتصال من نفس مصدر قائمة المشتركين (index/user عمود online_status).
        بنستخدمها في صفحة التفاصيل عشان تطابق القائمة (user/{id} مفيهاش العمود ده)."""
        if not username:
            return None
        status, j = self._post("index/user", {
            "page": 1, "count": 10, "sortBy": "username", "direction": "asc", "search": str(username),
            "columns": ["id", "username", "online_status"],
        })
        if status >= 400:
            return None
        for row in (self._rows(j) or []):
            if str(row.get("username", "")).lower() == str(username).lower():
                return row.get("online_status")
        return None

    def _ok(self, status, j, what):
        bad = isinstance(j, dict) and (j.get("status") in (-1, False) or (isinstance(j.get("status"), int) and j["status"] < 0))
        if status >= 400 or bad:
            msg = j.get("message") if isinstance(j, dict) else None
            raise SasError(f"SAS رفض {what} ({status}) {msg or ''}".strip())
        return j

    def add_addon(self, user_id, addon_id, comment, endpoint="user/addon"):
        status, j = self._post(endpoint.replace("{id}", str(user_id)),
                               {"user_id": int(user_id), "addon_id": int(addon_id), "comment": comment})
        return self._ok(status, j, "إضافة الباقة")

    def withdraw(self, user_id, amount, comment):
        status, j = self._post("user/withdraw", {"user_id": int(user_id), "amount": amount, "comment": comment,
                                                "transaction_id": uuid.uuid4().hex})
        return self._ok(status, j, "خصم الرصيد")

    def find_user_id(self, username):
        status, j = self._post("index/user", {
            "page": 1, "count": 10, "sortBy": "username", "direction": "asc",
            "search": username, "columns": ["id", "username"],
        })
        rows = []
        if isinstance(j, dict):
            rows = j.get("data") if isinstance(j.get("data"), list) else (j.get("data") or {}).get("data", [])
        for row in rows or []:
            if str(row.get("username", "")).lower() == username.lower():
                return row.get("id")
        raise SasError(f"المشترك {username} مش موجود في SAS")

    def deposit(self, username, user_id, amount, comment):
        uid = user_id or self.find_user_id(username)
        payload = {
            "user_id": int(uid),
            "amount": amount,
            "comment": comment,
            "transaction_id": uuid.uuid4().hex,
        }
        path = self.deposit_endpoint.replace("{id}", str(uid))
        status, j = self._post(path, payload)
        bad = isinstance(j, dict) and (j.get("status") in (-1, False) or (isinstance(j.get("status"), int) and j["status"] < 0))
        if status >= 400 or bad:
            msg = j.get("message") if isinstance(j, dict) else None
            raise SasError(f"SAS رفض إضافة الرصيد ({status}) {msg or ''}".strip())
        return j
