"""شاشة الإعداد — بتظهر مرة واحدة بعد التسطيب (وتقدر تفتحها تاني من قايمة ابدأ: «إعدادات الشحن الآلي»).
الحاجات الحساسة بتتحفظ متشفرة على الجهاز بس (DPAPI). الخانات السرية فاضية = سيب المحفوظ."""
import getpass
import threading
import tkinter as tk
from tkinter import messagebox, ttk

import requests

import config
import secure

MAX_CARDS = 5


def run():
    cfg = config.load()
    root = tk.Tk()
    root.title("إعدادات الشحن الآلي لـ WE")
    root.geometry("620x760")
    frm = ttk.Frame(root, padding=12)
    frm.pack(fill="both", expand=True)
    row = [0]
    vars_ = {}

    def label(text, bold=False):
        ttk.Label(frm, text=text, anchor="e", justify="right",
                  font=("Segoe UI", 10, "bold" if bold else "normal")).grid(row=row[0], column=0, columnspan=4, sticky="e", pady=(8, 2))
        row[0] += 1

    def field(key, title, secret=False, default=""):
        ttk.Label(frm, text=title, anchor="e").grid(row=row[0], column=3, sticky="e", padx=4, pady=2)
        v = tk.StringVar(value="" if secret else str(cfg.get(key) or default))
        e = ttk.Entry(frm, textvariable=v, width=48, show="•" if secret else "")
        e.grid(row=row[0], column=0, columnspan=3, sticky="we", pady=2)
        if secret and cfg.get(key):
            ttk.Label(frm, text="(محفوظ — سيبه فاضي)", foreground="gray").grid(row=row[0] + 1, column=0, columnspan=3, sticky="w")
            row[0] += 1
        vars_[key] = v
        row[0] += 1

    label("الربط بالسيرفر", True)
    field("server", "عنوان السيرفر", default="http://")
    field("agent_key", "مفتاح الربط (من برنامج المدير)", secret=True)
    label("حساب WE", True)
    field("we_number", "رقم الخط (زي ما بتدخل بيه الموقع)")
    field("we_password", "باسورد حساب WE", secret=True)
    label("الذكاء الاصطناعي (اختياري — لو الصفحة اتغيرت)", True)
    field("claude_key", "مفتاح Claude API", secret=True)

    label("الكروت المسجلة على WE (بالترتيب: كارت 1، كارت 2 …) — الـ CVV بيتحفظ على الجهاز ده بس", True)
    hdr = ["الاسم", "آخر 4 أرقام", "CVV"]
    for i, h in enumerate(hdr):
        ttk.Label(frm, text=h).grid(row=row[0], column=2 - i, sticky="e")
    row[0] += 1
    old_cards = {c.get("slot"): c for c in cfg.get("cards") or []}
    card_vars = []
    for n in range(1, MAX_CARDS + 1):
        slot = f"card{n}"
        oc = old_cards.get(slot) or {}
        nv = tk.StringVar(value=oc.get("label") or "")
        lv = tk.StringVar(value=oc.get("last4") or "")
        cv = tk.StringVar(value="")
        ttk.Label(frm, text=f"كارت {n}").grid(row=row[0], column=3, sticky="e")
        ttk.Entry(frm, textvariable=nv, width=16).grid(row=row[0], column=2, sticky="we", padx=2)
        ttk.Entry(frm, textvariable=lv, width=8).grid(row=row[0], column=1, sticky="we", padx=2)
        ttk.Entry(frm, textvariable=cv, width=6, show="•").grid(row=row[0], column=0, sticky="we", padx=2)
        card_vars.append((slot, nv, lv, cv, oc))
        row[0] += 1

    label("الدخول الأوتوماتيك للويندوز (عشان البرنامج يشتغل بعد أي إعادة تشغيل)", True)
    auto_v = tk.BooleanVar(value=True)
    ttk.Checkbutton(frm, text=f"ادخل أوتوماتيك بيوزر «{getpass.getuser()}»", variable=auto_v).grid(
        row=row[0], column=0, columnspan=4, sticky="e")
    row[0] += 1
    winpass = tk.StringVar()
    ttk.Label(frm, text="باسورد يوزر الويندوز").grid(row=row[0], column=3, sticky="e")
    ttk.Entry(frm, textvariable=winpass, width=48, show="•").grid(row=row[0], column=0, columnspan=3, sticky="we")
    row[0] += 1

    status = tk.StringVar(value="")
    ttk.Label(frm, textvariable=status, foreground="#0a7", wraplength=560, justify="right").grid(
        row=row[0], column=0, columnspan=4, sticky="e", pady=8)
    row[0] += 1

    def collect():
        new = dict(cfg)
        new["server"] = vars_["server"].get().strip().rstrip("/")
        new["we_number"] = vars_["we_number"].get().strip()
        for k in config.SECRET_FIELDS:
            v = vars_[k].get().strip()
            if v:
                new[k] = secure.protect(v)
        cards = []
        for slot, nv, lv, cv, oc in card_vars:
            last4 = "".join(ch for ch in lv.get() if ch.isdigit())[-4:]
            if not last4:
                continue
            if len(last4) != 4:
                raise ValueError(f"آخر 4 أرقام في {slot.replace('card', 'كارت ')} لازم 4 أرقام")
            cvv = cv.get().strip()
            if cvv and (not cvv.isdigit() or len(cvv) not in (3, 4)):
                raise ValueError(f"الـ CVV في {slot.replace('card', 'كارت ')} لازم 3 أو 4 أرقام")
            enc = secure.protect(cvv) if cvv else oc.get("cvv")
            if not enc:
                raise ValueError(f"اكتب الـ CVV لـ {slot.replace('card', 'كارت ')}")
            cards.append({"slot": slot, "label": nv.get().strip() or f"كارت {slot[4:]}", "last4": last4, "cvv": enc})
        new["cards"] = cards
        if not new["server"].startswith(("http://", "https://")):
            raise ValueError("عنوان السيرفر لازم يبدأ بـ http:// أو https://")
        for k, name in (("agent_key", "مفتاح الربط"), ("we_password", "باسورد WE")):
            if not new.get(k):
                raise ValueError(f"اكتب {name}")
        if not new["we_number"]:
            raise ValueError("اكتب رقم خط WE")
        return new

    def test():
        try:
            new = collect()
        except ValueError as e:
            messagebox.showerror("الإعداد", str(e))
            return
        try:
            r = requests.post(new["server"] + "/api/agent/hello", timeout=15,
                              headers={"X-Agent-Key": secure.unprotect(new["agent_key"])},
                              json={"version": "setup", "cards": config.public_cards(new), "machine": "setup"})
            if r.status_code == 401:
                status.set("✗ مفتاح الربط غلط")
            elif r.ok:
                status.set("✓ الاتصال بالسيرفر تمام")
            else:
                status.set(f"✗ السيرفر رد بخطأ ({r.status_code})")
        except requests.RequestException as e:
            status.set(f"✗ مقدرتش أوصل للسيرفر: {e}")

    def save():
        try:
            new = collect()
        except ValueError as e:
            messagebox.showerror("الإعداد", str(e))
            return
        config.save(new)
        msg = "✓ اتحفظ."
        if auto_v.get() and winpass.get():
            try:
                import system_setup
                system_setup.autologon(getpass.getuser(), winpass.get())
                msg += " والدخول الأوتوماتيك اتظبط."
            except Exception as e:  # noqa
                msg += f" بس الدخول الأوتوماتيك مااتظبطش: {e}"
        status.set(msg + " اتأكد إنك سجلت دخول WE في كروم البرنامج (الزرار التاني).")

    def open_browser():
        status.set("كروم هيفتح — سجّل دخول حسابك على WE، وبعدين اقفل كروم.")

        def go():
            import we_flow
            br = we_flow.WeBrowser(lambda m: None)
            try:
                br.start()
                br.page.goto(we_flow.HOME)
                br.page.wait_for_event("close", timeout=0)
            except Exception:  # noqa
                pass
            finally:
                try:
                    br.stop()
                except Exception:  # noqa
                    pass
        threading.Thread(target=go, daemon=True).start()

    btns = ttk.Frame(frm)
    btns.grid(row=row[0], column=0, columnspan=4, sticky="e", pady=6)
    ttk.Button(btns, text="حفظ", command=save).pack(side="right", padx=4)
    ttk.Button(btns, text="اختبر الاتصال بالسيرفر", command=test).pack(side="right", padx=4)
    ttk.Button(btns, text="افتح كروم لتسجيل دخول WE", command=open_browser).pack(side="right", padx=4)
    frm.columnconfigure(0, weight=1)
    root.mainloop()
