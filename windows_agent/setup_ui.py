"""شاشة الإعداد — بتظهر مرة واحدة بعد التسطيب (وتقدر تفتحها تاني من قايمة ابدأ: «إعدادات الشحن الآلي»).
الحاجات الحساسة بتتحفظ متشفرة على الجهاز بس (DPAPI). الخانات السرية فاضية = سيب المحفوظ."""
import getpass
import threading
import tkinter as tk
from tkinter import messagebox, ttk

import requests

import config
import secure



def _start_agent():
    """بعد الحفظ: لو البرنامج الأساسي مش شغال يتشغّل (في الخلفية)"""
    import os
    import subprocess
    import sys
    if getattr(sys, "frozen", False):
        try:
            subprocess.Popen([sys.executable], cwd=os.path.dirname(sys.executable), creationflags=0x00000008)
        except OSError:
            pass


def run():
    cfg = config.load()
    root = tk.Tk()
    from version import VERSION
    root.title(f"إعدادات الشحن الآلي لـ WE — نسخة {VERSION}")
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

    label("الكروت المسجلة في حساب WE — البرنامج بيجيبها من حسابك، وإنت تكتب الـ CVV بس (بيتحفظ على الجهاز ده بس)", True)
    cards_box = ttk.Frame(frm)
    cards_box.grid(row=row[0], column=0, columnspan=4, sticky="we")
    row[0] += 1
    old_cards = {c.get("last4"): c for c in cfg.get("cards") or [] if c.get("last4")}
    card_rows = []   # [(info, use_var, cvv_var)]

    def draw_cards(lst):
        for w in cards_box.winfo_children():
            w.destroy()
        card_rows.clear()
        if not lst:
            ttk.Label(cards_box, text="دوس «هات الكروت من حساب WE»").grid(row=0, column=0, sticky="e")
            return
        for i, c in enumerate(lst):
            oc = old_cards.get(c.get("last4")) or {}
            use = tk.BooleanVar(value=bool(oc) or not card_rows)
            cvv = tk.StringVar(value="")
            exp = f"{c.get('month') or ''}/{str(c.get('year') or '')[-2:]}" if c.get("month") else ""
            text = f"{c.get('brand') or 'كارت'} •••• {c.get('last4')}  {exp}  {c.get('holder') or ''}".strip()
            if c.get("expired"):
                text += "  (منتهي)"
            ttk.Checkbutton(cards_box, text=text, variable=use).grid(row=i, column=2, sticky="e", pady=2)
            ttk.Label(cards_box, text="CVV" + (" (محفوظ)" if oc.get("cvv") else "")).grid(row=i, column=1, padx=4)
            ttk.Entry(cards_box, textvariable=cvv, width=6, show="•").grid(row=i, column=0)
            card_rows.append((c, use, cvv))

    def fetch_cards():
        server = vars_["server"].get().strip().rstrip("/")
        key = vars_["agent_key"].get().strip() or (config.secret(cfg, "agent_key") if cfg.get("agent_key") else "")
        if not server or not key:
            messagebox.showerror("الكروت", "اكتب عنوان السيرفر ومفتاح الربط الأول")
            return
        status.set("بجيب الكروت من حساب WE...")
        try:
            r = requests.get(server + "/api/agent/cards", headers={"X-Agent-Key": key}, timeout=60)
            if r.status_code == 401:
                status.set("✗ مفتاح الربط غلط")
                return
            if not r.ok:
                try:
                    msg = r.json().get("detail")
                except ValueError:
                    msg = None
                status.set(f"✗ {msg or 'السيرفر رد بخطأ'} ({r.status_code})")
                return
            lst = r.json().get("cards") or []
        except requests.RequestException as e:
            status.set(f"✗ مقدرتش أوصل للسيرفر: {e}")
            return
        draw_cards(lst)
        status.set(f"✓ لقيت {len(lst)} كارت في حساب WE — علّم اللي عايزه واكتب الـ CVV بتاعه" if lst
                   else "مفيش كروت مسجلة في حساب WE — سجّل كارت من موقع WE الأول")

    ttk.Button(frm, text="هات الكروت من حساب WE", command=fetch_cards).grid(row=row[0], column=0, columnspan=4, sticky="e")
    row[0] += 1
    draw_cards([{"last4": c.get("last4"), "brand": (c.get("label") or "").split(" ••••")[0], "month": "", "year": ""}
                for c in cfg.get("cards") or [] if c.get("last4")])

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
        n = 0
        for c, use, cv in card_rows:
            if not use.get():
                continue
            last4 = str(c.get("last4") or "")
            oc = old_cards.get(last4) or {}
            cvv = cv.get().strip()
            if cvv and (not cvv.isdigit() or len(cvv) not in (3, 4)):
                raise ValueError(f"الـ CVV للكارت •••• {last4} لازم 3 أو 4 أرقام")
            enc = secure.protect(cvv) if cvv else oc.get("cvv")
            if not enc:
                raise ValueError(f"اكتب الـ CVV للكارت •••• {last4} (أو شيل العلامة من عليه)")
            n += 1
            # الترتيب (كارت 1، كارت 2 …) بيتحدد من برنامج المدير — هنا بس بنحفظ الكروت اللي ليها CVV
            slot = oc.get("slot") if oc.get("slot") and oc.get("slot") not in [x["slot"] for x in cards] else None
            cards.append({"slot": slot or "", "label": oc.get("label") or f"{c.get('brand') or 'كارت'} •••• {last4}",
                          "last4": last4, "cvv": enc})
        used = {x["slot"] for x in cards if x["slot"]}
        free = (f"card{i}" for i in range(1, 10) if f"card{i}" not in used)
        for x in cards:
            if not x["slot"]:
                x["slot"] = next(free)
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
        status.set(msg + " اتأكد إنك سجلت دخول WE في كروم البرنامج، وبعدين اقفل الشاشة دي — "
                   "البرنامج هيشتغل في الخلفية لوحده.")
        _start_agent()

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
