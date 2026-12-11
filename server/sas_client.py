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
        now = time.time()
        with self._lock:
            c = self._cache.get(token)
            if c and c[2] > now:
                return c[0], c[1]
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
            username = d.get("username") or (d.get("user") or {}).get("username") if isinstance(d, dict) else None
            if username:
                uid = d.get("id") or d.get("user_id") or (d.get("user") or {}).get("id")
                with self._lock:
                    self._cache[token] = (uid, username, now + 300)
                return uid, username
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
