"""ماكينة الباك أب للسيرفر: قاعدة البيانات (نسخة متسقة بـ sqlite backup) + ملف .env (+ صور التحويل لو مطلوب)
في ملف zip واحد، اختياري مشفّر AES-256-GCM بباسورد (PBKDF2-SHA256 200k)، يتحفظ محليًا ويتبعت على تيليجرام."""
import io
import json
import os
import sqlite3
import time
import zipfile

from Crypto.Cipher import AES
from Crypto.Protocol.KDF import PBKDF2
from Crypto.Hash import SHA256
from Crypto.Random import get_random_bytes

MAGIC = b"MBK1"          # ملف مشفّر: MAGIC + salt(16) + nonce(12) + tag(16) + data
TG_LIMIT = 49 * 1024 * 1024   # حد ملفات بوت تيليجرام 50 ميجا


class BackupError(Exception):
    pass


def _key(password, salt):
    return PBKDF2(password.encode("utf-8"), salt, dkLen=32, count=200000, hmac_hash_module=SHA256)


def encrypt(data, password):
    salt, nonce = get_random_bytes(16), get_random_bytes(12)
    c = AES.new(_key(password, salt), AES.MODE_GCM, nonce=nonce)
    ct, tag = c.encrypt_and_digest(data)
    return MAGIC + salt + nonce + tag + ct


def decrypt(blob, password):
    if not blob.startswith(MAGIC):
        return blob
    if not password:
        raise BackupError("الملف ده مشفّر — اكتب باسورد الباك أب")
    salt, nonce, tag, ct = blob[4:20], blob[20:32], blob[32:48], blob[48:]
    c = AES.new(_key(password, salt), AES.MODE_GCM, nonce=nonce)
    try:
        return c.decrypt_and_verify(ct, tag)
    except ValueError:
        raise BackupError("باسورد الباك أب غلط أو الملف بايظ")


# ---------------------------------------------------------------- قاعدة بيانات SAS4 (MySQL على نفس الجهاز)
SAS_ENV_GLOB = "/opt/sas4/site/*/backend/.env"
# جداول السجلات الكبيرة: لو «سجلات الاستهلاك» مقفولة بناخد شكل الجدول بس من غير بياناته
SAS_BIG_TABLES = ("radacct",)


def _sas_db_conf():
    import glob
    for path in sorted(glob.glob(SAS_ENV_GLOB)):
        conf = {}
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                for line in f:
                    line = line.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    k, v = line.split("=", 1)
                    conf[k.strip()] = v.strip().strip('"').strip("'")
        except OSError:
            continue
        if conf.get("DB_PASSWORD") is not None:
            return {"host": conf.get("DB_HOST") or "127.0.0.1", "port": conf.get("DB_PORT") or "3306",
                    "db": conf.get("DB_DATABASE") or "sas4", "user": conf.get("DB_USERNAME") or "sas",
                    "password": conf.get("DB_PASSWORD") or ""}
    raise BackupError("مش لاقي بيانات قاعدة SAS (" + SAS_ENV_GLOB + ")")


def sas_dump(out_path, with_acct):
    """mysqldump لقاعدة SAS4 في ملف. الباسورد بيتبعت في متغير بيئة (مش ظاهر في قايمة العمليات)."""
    import shutil
    import subprocess
    exe = shutil.which("mysqldump")
    if not exe:
        raise BackupError("mysqldump مش متسطب على الجهاز")
    c = _sas_db_conf()
    env = dict(os.environ, MYSQL_PWD=c["password"])
    base = [exe, "-h", c["host"], "-P", str(c["port"]), "-u", c["user"], "--single-transaction", "--quick",
            "--routines", "--triggers", "--default-character-set=utf8mb4", "--no-tablespaces"]
    with open(out_path, "wb") as f:
        args = base + ([] if with_acct else [f"--ignore-table={c['db']}.{t}" for t in SAS_BIG_TABLES]) + [c["db"]]
        p = subprocess.run(args, stdout=f, stderr=subprocess.PIPE, env=env, timeout=3600)
        if p.returncode != 0:
            raise BackupError("mysqldump فشل: " + p.stderr.decode("utf-8", "replace")[-300:])
        if not with_acct:
            # شكل جداول السجلات بس عشان الاسترجاع يرجّع قاعدة كاملة الشكل
            p = subprocess.run(base + ["--no-data", c["db"]] + list(SAS_BIG_TABLES), stdout=f,
                               stderr=subprocess.PIPE, env=env, timeout=600)
            if p.returncode != 0:
                raise BackupError("mysqldump (شكل الجداول) فشل: " + p.stderr.decode("utf-8", "replace")[-300:])
    return c["db"]


def make(live_db, env_path, proof_dir, with_proofs, password, version="", with_sas=False, sas_acct=False):
    """بيرجّع (bytes, info). live_db = اتصال sqlite الشغال (بيتعمل منه snapshot متسق)."""
    buf = io.BytesIO()
    snap = sqlite3.connect(":memory:")
    live_db.backup(snap)
    # نكتب الـ snapshot لملف مؤقت عشان نحطه في الـ zip
    import tempfile
    fd, tmp = tempfile.mkstemp(suffix=".db")
    os.close(fd)
    try:
        out = sqlite3.connect(tmp)
        snap.backup(out)
        out.close()
        snap.close()
        nproofs = 0
        with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
            z.write(tmp, "topup.db")
            if env_path and os.path.isfile(env_path):
                z.write(env_path, ".env")
            if with_proofs and proof_dir and os.path.isdir(proof_dir):
                for root, _, files in os.walk(proof_dir):
                    for f in files:
                        p = os.path.join(root, f)
                        z.write(p, os.path.join("proofs", os.path.relpath(p, proof_dir)))
                        nproofs += 1
            sas_db = None
            if with_sas:
                fd2, sq = tempfile.mkstemp(suffix=".sql")
                os.close(fd2)
                try:
                    sas_db = sas_dump(sq, sas_acct)
                    z.write(sq, "sas4.sql")
                finally:
                    os.remove(sq)
            info = {"created_at": int(time.time()), "version": version, "proofs": nproofs,
                    "sas": bool(sas_db), "sas_acct": bool(sas_db and sas_acct),
                    "env": bool(env_path and os.path.isfile(env_path)), "encrypted": bool(password)}
            z.writestr("manifest.json", json.dumps(info, ensure_ascii=False, indent=1))
    finally:
        if tmp and os.path.exists(tmp):
            os.remove(tmp)
    data = buf.getvalue()
    if password:
        data = encrypt(data, password)
    info["size"] = len(data)
    return data, info


def read(blob, password):
    """بيفك الملف ويرجّع (zipfile, manifest)."""
    data = decrypt(blob, password)
    try:
        z = zipfile.ZipFile(io.BytesIO(data))
    except zipfile.BadZipFile:
        raise BackupError("ده مش ملف باك أب صالح")
    names = z.namelist()
    if "topup.db" not in names:
        raise BackupError("الملف مفيهوش قاعدة بيانات")
    try:
        man = json.loads(z.read("manifest.json")) if "manifest.json" in names else {}
    except ValueError:
        man = {}
    return z, man


def restore(blob, password, live_db, env_path, proof_dir, restore_env, restore_proofs):
    """بيرجّع قاعدة البيانات جوه الاتصال الشغال نفسه (sqlite backup API) + .env والصور لو مطلوب."""
    import tempfile
    z, man = read(blob, password)
    fd, tmp = tempfile.mkstemp(suffix=".db")
    os.close(fd)
    try:
        with open(tmp, "wb") as f:
            f.write(z.read("topup.db"))
        src = sqlite3.connect(tmp)
        ok = src.execute("PRAGMA integrity_check").fetchone()[0]
        if ok != "ok":
            src.close()
            raise BackupError(f"قاعدة البيانات اللي في الباك أب بايظة ({ok})")
        src.backup(live_db)
        src.close()
    finally:
        os.remove(tmp)
    done = ["قاعدة البيانات"]
    if restore_env and ".env" in z.namelist() and env_path:
        with open(env_path, "wb") as f:
            f.write(z.read(".env"))
        os.chmod(env_path, 0o600)
        done.append(".env")
    if restore_proofs and proof_dir:
        n = 0
        for name in z.namelist():
            if name.startswith("proofs/") and not name.endswith("/"):
                rel = os.path.normpath(name[len("proofs/"):])
                if rel.startswith("..") or os.path.isabs(rel):
                    continue
                dst = os.path.join(proof_dir, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                with open(dst, "wb") as f:
                    f.write(z.read(name))
                n += 1
        if n:
            done.append(f"{n} صورة تحويل")
    return {"restored": done, "manifest": man}


def tg_send_file(token, chat, filename, data, caption):
    import requests
    if len(data) > TG_LIMIT:
        return False, f"الملف {len(data) // 1048576} ميجا — أكبر من حد تيليجرام (50 ميجا). اقفل «صور التحويل» في الباك أب"
    try:
        r = requests.post(f"https://api.telegram.org/bot{token}/sendDocument",
                          data={"chat_id": chat, "caption": caption[:1000]},
                          files={"document": (filename, data, "application/octet-stream")}, timeout=120)
        j = r.json() if r.content else {}
        return bool(r.ok and j.get("ok")), "" if j.get("ok") else j.get("description", f"HTTP {r.status_code}")
    except Exception as e:  # noqa
        return False, str(e)


if __name__ == "__main__":
    # فك ملف باك أب على السيرفر: python backup.py extract <الملف> <فولدر>
    import getpass
    import sys
    if len(sys.argv) != 4 or sys.argv[1] != "extract":
        print("الاستخدام: python backup.py extract <ملف الباك أب> <فولدر تفك فيه>")
        sys.exit(1)
    with open(sys.argv[2], "rb") as fh:
        blob = fh.read()
    pw = getpass.getpass("باسورد الباك أب (Enter لو مش مشفّر): ") if blob.startswith(MAGIC) else ""
    try:
        zf, man = read(blob, pw)
    except BackupError as e:
        print(e)
        sys.exit(1)
    os.makedirs(sys.argv[3], exist_ok=True)
    zf.extractall(sys.argv[3])
    print("اتفك في", sys.argv[3], "—", ", ".join(zf.namelist()[:6]))
