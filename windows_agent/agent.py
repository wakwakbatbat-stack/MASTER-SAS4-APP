"""برنامج الشحن الآلي لباقة WE — بيشتغل في الخلفية على كمبيوتر ويندوز.

مابيعملش أي حاجة لوحده: بيستنى أمر من السيرفر (long-poll)، يشحن بالترتيب اللي المدير محدده
(رصيد ← كارت 1 ← كارت 2 …)، ويبلّغ السيرفر بالنتيجة. كل الرسايل بالعربي.

  MasterWE.exe            ← التشغيل العادي (مع دخول الويندوز)
  MasterWE.exe --setup    ← شاشة الإعداد
  MasterWE.exe --install  ← ظبط الجهاز (سليب/دخول أوتوماتيك/تشغيل مع الويندوز) — بيتنده من ملف التسطيب
"""
import math
import os
import platform
import sys
import threading
import time
import traceback

import requests

import config
import we_flow

from version import VERSION  # noqa: E402
_log_lock = threading.Lock()


def log(msg):
    line = time.strftime("%Y-%m-%d %H:%M:%S ") + str(msg)
    with _log_lock:
        try:
            os.makedirs(config.APP_DIR, exist_ok=True)
            if os.path.exists(config.LOG_PATH) and os.path.getsize(config.LOG_PATH) > 2 * 1024 * 1024:
                os.replace(config.LOG_PATH, config.LOG_PATH + ".1")
            with open(config.LOG_PATH, "a", encoding="utf-8") as f:
                f.write(line + "\n")
        except OSError:
            pass
    print(line, flush=True)


class Server:
    def __init__(self, cfg):
        self.base = (cfg.get("server") or "").rstrip("/")
        self.key = config.secret(cfg, "agent_key")
        self.s = requests.Session()
        self.s.headers.update({"X-Agent-Key": self.key})

    def call(self, method, path, timeout=30, **kw):
        r = self.s.request(method, self.base + path, timeout=timeout, **kw)
        if r.status_code == 401:
            raise RuntimeError("مفتاح الربط غلط — اعمل مفتاح جديد من برنامج المدير واكتبه في شاشة الإعداد")
        r.raise_for_status()
        return r.json() if r.content else {}


def ask_captcha_factory(srv):
    def ask(image, wrong):
        if ask.last_id and wrong:
            try:
                srv.call("POST", f"/api/agent/captcha/{ask.last_id}/result", json={"ok": False}, timeout=60)
            except Exception:  # noqa
                pass
        c = srv.call("POST", "/api/agent/captcha", json={"image": image, "wrong": bool(wrong)}, timeout=90)
        cid = c.get("id")
        log(f"الكابتشا اتبعتت على تيليجرام ({c.get('sent_to')} شات) — مستني الرد")
        deadline = time.time() + 30 * 60
        while time.time() < deadline:
            a = srv.call("GET", f"/api/agent/captcha/{cid}", params={"wait": 25}, timeout=40)
            if a.get("status") == "answered":
                ask.last_id = cid
                return a.get("code")
            if a.get("status") == "gone":
                return None
        return None
    ask.last_id = None
    return ask


def arabic_error(e):
    """أخطاء المتصفح بالعربي (والأصل صغير بين قوسين عشان التشخيص)"""
    t = str(e)
    low = t.lower()
    if "has been closed" in low or "target closed" in low:
        msg = "كروم اتقفل أثناء الشحن — اتأكد إن نافذة كروم اللي فتحتها من شاشة الإعداد مقفولة"
    elif "timeout" in low:
        msg = "صفحة WE ماحمّلتش أو العنصر ماظهرش في الوقت — النت بطيء أو الموقع واقع"
    elif "net::err" in low:
        msg = "مقدرتش أفتح موقع WE — اتأكد من النت على الكمبيوتر"
    elif "executable doesn't exist" in low or "browsertype.launch" in low:
        msg = "المتصفح مش متسطب — شغّل ملف التسطيب تاني"
    else:
        msg = "حصل خطأ في برنامج الشحن"
    first = t.strip().splitlines()[0][:120] if t.strip() else ""
    return f"{msg} ({first})" if first else msg


def run_job(cfg, srv, job):
    """الشحن بالترتيب — بيرجّع التقرير اللي بيتبعت للسيرفر"""
    steps, topups = [], []
    test = bool(job.get("test"))
    name, price = job["offer_name"], float(job["offer_price"])
    cards = {c["slot"]: c for c in cfg.get("cards") or [] if c.get("slot")}
    br = we_flow.WeBrowser(log, config.secret(cfg, "claude_key") if job.get("ai") else "")
    shot = None
    try:
        ask = ask_captcha_factory(srv)
        for attempt in range(3):   # لو كروم اتقفل في النص (أو فيه نسخة تانية فاتحة نفس الملف) يتفتح تاني
            try:
                br.start()
                br.login(cfg["we_number"], config.secret(cfg, "we_password"), ask)
                break
            except Exception as e:  # noqa
                if "closed" not in str(e).lower() or attempt == 2:
                    raise
                log(f"كروم اتقفل ({e}) — بفتحه تاني")
                try:
                    br.stop()
                except Exception:  # noqa
                    pass
                time.sleep(5)
        if ask.last_id:
            srv.call("POST", f"/api/agent/captcha/{ask.last_id}/result", json={"ok": True})
        for method in job.get("pay_order") or ["balance"]:
            try:
                info = srv.call("POST", "/api/agent/we-refresh", timeout=90)
                bal = float(info.get("balance") or 0)
                if method == "balance":
                    if bal < price and not test:
                        raise we_flow.FlowError(f"الرصيد غير كافي ({bal:g} جنيه والباقة بـ {price:g})")
                    ok, msg, shot = br.buy_addon(name, price, test)
                    steps.append({"method": "balance", "ok": True, "reason": msg or "اتشحنت من الرصيد"})
                    return {"ok": True, "method": "balance", "steps": steps, "card_topups": topups, "screenshot": shot}
                # كارت: نشحن الرصيد بالفرق (WE بتخصم الضريبة من المبلغ، فبنزوّد 14%) وبعدين نشتري من الرصيد
                card = cards.get(method)
                if not card:
                    raise we_flow.FlowError("الكارت ده مش متسجل على كمبيوتر الشحن")
                need = max(0.0, price - bal)
                gross = float(math.ceil(need * 1.14) + 1) if need > 0 else 0.0
                allow = (job.get("card_allow") or {}).get(method)
                if allow is not None and gross > float(allow):
                    raise we_flow.FlowError(f"المبلغ المطلوب {gross:g} جنيه أكبر من المسموح للكارت ده الشهر ده ({float(allow):g})")
                if gross > 0:
                    lst = srv.call("GET", "/api/agent/cards", timeout=60).get("cards") or []
                    tok = next((x for x in lst if x.get("last4") == str(card.get("last4")) and not x.get("expired")), None)
                    if not tok:
                        raise we_flow.FlowError(f"مش لاقي كارت ينتهي بـ {card.get('last4')} في الكروت المسجلة على WE")
                    if test:
                        steps.append({"method": method, "ok": True,
                                      "reason": f"تجربة: كان هيشحن {gross:g} جنيه من الكارت ده (مادفعش)"})
                        ok, msg, shot = br.buy_addon(name, price, True)
                        return {"ok": True, "method": method, "steps": steps, "card_topups": [], "screenshot": shot}
                    tx = br.card_topup(cfg["we_number"], tok["id"], gross, config.card_cvv(card))
                    topups.append({"slot": method, "amount": gross})
                    log(f"اتشحن الرصيد {gross:g} جنيه من {card.get('label') or method} (عملية {tx})")
                    for _ in range(12):           # مستنيين الرصيد يوصل
                        time.sleep(15)
                        info = srv.call("POST", "/api/agent/we-refresh", timeout=90)
                        if float(info.get("balance") or 0) >= price:
                            break
                    else:
                        raise we_flow.FlowError("الكارت اتخصم منه بس الرصيد ماوصلش لسعر الباقة خلال 3 دقايق")
                ok, msg, shot = br.buy_addon(name, price, False)
                steps.append({"method": method, "ok": True, "reason": f"اتشحن الرصيد {gross:g} جنيه واتشحنت الباقة"})
                return {"ok": True, "method": method, "steps": steps, "card_topups": topups, "screenshot": shot}
            except we_flow.FlowError as e:
                log(f"{method}: {e}")
                steps.append({"method": method, "ok": False, "reason": str(e)})
                try:
                    shot = br.shot()
                except Exception:  # noqa
                    pass
        return {"ok": False, "steps": steps, "card_topups": topups, "screenshot": shot,
                "error": "كل طرق الدفع فشلت"}
    except Exception as e:  # noqa
        tb = traceback.format_exc()
        # من غير «Call log» بتاع Playwright (آلاف السطور) — أول السطور بس
        log("خطأ: " + "\n".join(l for l in tb.splitlines() if not l.startswith("  -"))[:2500])
        try:
            shot = br.shot()
        except Exception:  # noqa
            pass
        return {"ok": False, "steps": steps, "card_topups": topups, "screenshot": shot,
                "error": arabic_error(e)}
    finally:
        try:
            br.stop()
        except Exception:  # noqa
            pass


def main_loop():
    cfg = config.load()
    if not cfg.get("server") or not cfg.get("agent_key"):
        log("البرنامج لسه مااتظبطش — افتح شاشة الإعداد")
        import setup_ui
        setup_ui.run()
        cfg = config.load()
        if not cfg.get("server"):
            return
    srv = Server(cfg)
    hello_at = 0
    while True:
        try:
            if time.time() - hello_at > 3600:
                srv.call("POST", "/api/agent/hello", json={"version": VERSION, "cards": config.public_cards(cfg),
                                                             "machine": platform.node()})
                hello_at = time.time()
                log("متصل بالسيرفر ✓")
            r = srv.call("GET", "/api/agent/poll", params={"wait": 25}, timeout=40)
            job = r.get("job")
            if not job:
                continue
            log(f"أمر شحن جديد ({'تجربة' if job.get('test') else job.get('kind')})")
            busy = threading.Event()

            def beat():   # «أنا موجود» للسيرفر كل 45 ثانية وأنا شغال في الأمر
                while not busy.wait(45):
                    try:
                        srv.call("POST", "/api/agent/ping", json={"job_id": job["id"]}, timeout=20)
                    except Exception:  # noqa
                        pass
            threading.Thread(target=beat, daemon=True).start()
            try:
                rep = run_job(cfg, srv, job)
            finally:
                busy.set()
            rep["job_id"] = job["id"]
            rep["test"] = bool(job.get("test"))
            rep["method"] = rep.get("method")
            for _ in range(5):
                try:
                    srv.call("POST", "/api/agent/report", json=rep, timeout=60)
                    break
                except Exception as e:  # noqa
                    log(f"مقدرتش أبلّغ السيرفر بالنتيجة: {e}")
                    time.sleep(20)
            log("خلص: " + ("نجح ✓" if rep.get("ok") else "فشل ✗"))
            cfg = config.load()
        except Exception as e:  # noqa
            log(f"مشكلة في الاتصال بالسيرفر: {e}")
            time.sleep(20)


def single_instance():
    import ctypes
    ctypes.windll.kernel32.CreateMutexW(None, False, "Global\\MasterWEAgent")
    return ctypes.windll.kernel32.GetLastError() != 183   # ERROR_ALREADY_EXISTS


if __name__ == "__main__":
    if "--install" in sys.argv:
        import system_setup
        system_setup.run(sys.argv)
    elif "--setup" in sys.argv:
        import setup_ui
        setup_ui.run()
    else:
        if sys.platform == "win32" and not single_instance():
            sys.exit(0)
        while True:   # لو وقع يرجع يشتغل
            try:
                main_loop()
            except Exception:  # noqa
                log("البرنامج وقع وهيرجع: " + traceback.format_exc())
            time.sleep(15)
