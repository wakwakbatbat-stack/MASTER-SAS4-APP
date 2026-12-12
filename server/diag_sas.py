#!/usr/bin/env python3
"""تشخيص سريع: بيقرا ملفات لوحة SAS4 نفسها ويطلع الحقول اللي اللوحة بتبعتها لكل عملية،
وكمان الرد الخام من SAS لمشترك واحد. الناتج: /tmp/sas_diag.txt

الاستخدام:  python3 /opt/master-src/server/diag_sas.py [user_id]
"""
import glob
import json
import os
import re
import sys
import urllib.request
import urllib.parse

OUT = "/tmp/sas_diag.txt"
KEYS = ["addTraffic", "user/activate", "activate(", "user/extend", "extend(", "user/withdraw", "user/deposit",
        "changeProfile", "payDebt", "extensionData", "allowedExtensions", "activationData", "user/overview",
        "traffic_type", "user_balance", 'post("profile"', 'put("profile/', 'delete("profile/', '"profile/"+']
lines = []


def out(s=""):
    lines.append(str(s))


# لوحة الإدارة + بوابة المشترك (user portal)
files = sorted({f for pat in ("/opt/sas4/site/admin/frontend/*.js", "/opt/sas4/site/admin/frontend/assets/**/*.json",
                               "/opt/sas4/site/user/*.js", "/opt/sas4/site/user/**/*.js")
                for f in glob.glob(pat, recursive=True) if os.path.getsize(f) < 30_000_000})
PROBES = []
APIS = []
FORMS = []
if len(sys.argv) > 2:
    # "probe:index/xxx" = جرّب جدول قراءة بس من SAS (أول 3 صفوف)، والباقي كلمات بندوّر عليها في ملفات اللوحة
    PROBES = [a[6:] for a in sys.argv[2:] if a.startswith("probe:")]
    APIS = [a[4:] for a in sys.argv[2:] if a.startswith("api:")]   # api:/api/manager/... = رد سيرفر الشحن نفسه
    FORMS = [n for a in sys.argv[2:] if a.startswith("forms:") for n in a[6:].split(",") if n]  # تعريف فورمات اللوحة
    KEYS = [a for a in sys.argv[2:] if not a.startswith(("probe:", "api:", "forms:"))]
print("بيقرا ملفات لوحة SAS...", flush=True)
out("===== files =====")
for f in files:
    out(f"{f}  {os.path.getsize(f)}")

for f in files:
    try:
        src = open(f, encoding="utf-8", errors="replace").read()
    except OSError:
        continue
    # بندوّر في كل ملفات اللوحة (فيه صفحات بتتحمّل من ملفات جانبية زي 159 و 816) ما عدا المكتبات
    if re.search(r"/(vendor|polyfills|runtime|scripts)\.", f):
        continue
    out(f"\n######## {f}")
    for raw in KEYS:
        # "كلمة@5000" = هات 5000 حرف بعد الكلمة (للدوال الطويلة)
        key, after = raw, 1200
        if "@" in raw and raw.rsplit("@", 1)[1].isdigit():
            key, after = raw.rsplit("@", 1)[0], min(int(raw.rsplit("@", 1)[1]), 20000)
        idx = [m.start() for m in re.finditer(re.escape(key), src)][:6 if after <= 1200 else 2]
        if not idx:
            continue
        out(f"\n===== {raw}  ({len(idx)}) =====")
        print(f"  {key}: {len(idx)}", flush=True)
        for i in idx:
            out("…" + src[max(0, i - 1200): i + after].replace("\n", " ") + "…")
            out("-----")

# الرد الخام من SAS عن طريق سيرفر الشحن (كلمات السر بتتشال)
out("\n===== raw SAS responses =====")
key = ""
try:
    for ln in open("/opt/master-topup/.env", encoding="utf-8"):
        if ln.startswith("MANAGER_KEY="):
            key = ln.split("=", 1)[1].strip().strip("'\"")
except OSError:
    pass


def get(path):
    req = urllib.request.Request("http://127.0.0.1:8090" + path, headers={"X-Manager-Key": key})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read().decode())


try:
    uid = sys.argv[1] if len(sys.argv) > 1 else None
    if not uid:
        users = get("/api/manager/users")["data"]
        uid = next((u["id"] for u in users if u.get("profile_id")), users[0]["id"] if users else None)
    out(f"user id: {uid}")
    out(json.dumps(get(f"/api/manager/users/{uid}/raw"), ensure_ascii=False, indent=1))
    profiles = get("/api/manager/profiles")["data"][:3]
    out("\n===== profiles (first 3) =====")
    out(json.dumps(profiles, ensure_ascii=False, indent=1))
except Exception as e:
    out(f"raw error: {e}")

if FORMS:
    out("\n===== forms =====")
    try:
        body = get("/api/manager/probe?path=resources/forms").get("body") or {}
        allf = body.get("data") if isinstance(body, dict) else body
        out("available: " + ", ".join(str(f.get("name")) for f in (allf or []) if isinstance(f, dict)))
        for f in allf or []:
            if isinstance(f, dict) and f.get("name") in FORMS:
                out(f"\n----- {f.get('name')} -----")
                out(json.dumps(f.get("form"), ensure_ascii=False, indent=1))
    except Exception as e:
        out(f"forms error: {e}")

for pth in APIS:
    out(f"\n===== api {pth} =====")
    try:
        out(json.dumps(get(pth), ensure_ascii=False, indent=1)[:8000])
    except Exception as e:
        out(f"api error: {e}")

for pth in PROBES:
    out(f"\n===== probe {pth} =====")
    try:
        out(json.dumps(get("/api/manager/probe?path=" + urllib.parse.quote(pth)), ensure_ascii=False, indent=1)[:6000])
    except Exception as e:
        out(f"probe error: {e}")

open(OUT, "w", encoding="utf-8").write("\n".join(lines))
print(f"\nتم — الملف: {OUT}  ({os.path.getsize(OUT)} بايت)")
