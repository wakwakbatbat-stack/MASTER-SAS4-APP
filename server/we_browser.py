"""شراء باقة WE الإضافية عن طريق متصفح حقيقي (Chromium headless) بيفتح موقع my.te.eg ويعمل نفس خطوات الإنسان.
كود الموقع نفسه هو اللي بيحسب توقيعات الطلبات — إحنا بس بندوس الأزرار.

خطوات الموقع (اتسجلت من صفحات my.te.eg الحقيقية):
  #/login: رقم الخط  #login_loginid_input_01  ← نوع الخدمة  #login_input_type_01 (WE OneHome / LandLine / Internet)
           الباسورد  #login_password_input_01  ← زرار  #login-withecare
  #/tomoreaddon: كارت الباقة (اسمها زي «Giga tank 2000 GB - 30 days») وفيه زرار «Subscribe»
           ← رسالة تأكيد فيها «Cancel» و «Confirm» ← الطلب cz/v1/business/orderCommitForSupplementaryOffer

كود الصورة (لو WE طلبه) مش بيتقري آليًا: الصورة بتطلع للسيرفر (سطر JSON) والسيرفر يبعتها لتيليجرام،
والمدير يرد بالكود، والسيرفر يكتبه هنا في stdin.

التشغيل:  python we_browser.py   (الإعدادات JSON في أول سطر على stdin)
الناتج:   سطور JSON على stdout: {"captcha": "data:image/..."} / {"log": "..."} / {"result": {...}}
"""
import json
import os
import sys
import time

SITE = "https://my.te.eg/echannel/#"


def out(**kw):
    sys.stdout.write(json.dumps(kw, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def main():
    cfg = json.loads(sys.stdin.readline())
    number, password = cfg["number"], cfg["password"]
    offer = cfg["offer_name"]                     # «Giga tank 2000 GB - 30 days»
    login_type = cfg.get("login_type") or "Internet"
    dry = bool(cfg.get("dry_run"))                # تجربة: يوصل لرسالة التأكيد ويدوس Cancel
    from playwright.sync_api import sync_playwright

    with sync_playwright() as pw:
        b = pw.chromium.launch(headless=True, args=["--no-sandbox", "--disable-dev-shm-usage"])
        ctx = b.new_context(locale="en-US", viewport={"width": 1366, "height": 900})
        page = ctx.new_page()
        page.set_default_timeout(45000)
        try:
            # ---------------------------------------------------------------- الدخول
            out(log="فتح صفحة الدخول")
            page.goto(SITE + "/login", wait_until="domcontentloaded")
            page.fill("#login_loginid_input_01", number)
            page.keyboard.press("Tab")
            # نوع الخدمة
            try:
                page.wait_for_selector("#login_input_type_01", timeout=10000)
                page.locator("#login_input_type_01").locator("xpath=ancestor::div[contains(@class,'ant-select-selector')]").click()
                page.locator(".ant-select-item-option", has_text=login_type).first.click()
            except Exception:  # noqa — مش دايمًا بيظهر
                pass
            page.fill("#login_password_input_01", password)

            for attempt in range(3):
                # كود الصورة: صورة data: ظاهرة + خانة كتابة جنبها
                img = page.locator("img[src^='data:image']").first
                if img.count() and img.is_visible():
                    src = img.get_attribute("src")
                    out(captcha=src)
                    code = sys.stdin.readline().strip()
                    if not code:
                        out(result={"ok": False, "error": "ماتكتبش كود الصورة في الوقت"})
                        return
                    box = page.locator("input[type='text']:visible").filter(has_not=page.locator("#login_loginid_input_01")).last
                    box.fill(code)
                with page.expect_response(lambda r: "userAuthenticate" in r.url, timeout=45000) as resp:
                    page.click("#login-withecare")
                j = resp.value.json()
                if (j.get("header") or {}).get("retCode") == "0":
                    break
                msg = (j.get("header") or {}).get("retMsg") or "رفض الدخول"
                out(log=f"الدخول اترفض: {msg}")
                if attempt == 2:
                    out(result={"ok": False, "error": f"WE رفض الدخول: {msg}"})
                    return
                time.sleep(2)
            page.wait_for_url("**/accountoverview**", timeout=60000)
            out(log="اتسجل الدخول ✓")

            # ---------------------------------------------------------------- الباقة
            page.goto(SITE + "/tomoreaddon", wait_until="domcontentloaded")
            name = page.get_by_text(offer, exact=False).first
            name.wait_for(timeout=60000)
            card = name.locator("xpath=ancestor::div[.//button[contains(normalize-space(.),'Subscribe')]][1]")
            out(log=f"لقيت الباقة: {offer}")
            card.locator("button", has_text="Subscribe").first.click()
            modal = page.locator(".ant-modal:visible")
            modal.locator("button", has_text="Confirm").wait_for(timeout=30000)
            if dry:
                modal.locator("button", has_text="Cancel").click()
                out(result={"ok": True, "dry_run": True, "note": "وصل لرسالة التأكيد ودوس Cancel"})
                return
            with page.expect_response(lambda r: "orderCommitForSupplementaryOffer" in r.url, timeout=60000) as resp:
                modal.locator("button", has_text="Confirm").click()
            j = resp.value.json()
            h, body = j.get("header") or {}, j.get("body") or {}
            if h.get("retCode") == "0" and str(body.get("retCode", "0")) == "0":
                out(result={"ok": True, "order": body.get("orderId"), "msg": body.get("retMsg")})
            elif str(body.get("retCode")) == "60107472035":
                out(result={"ok": False, "insufficient": True, "error": "رصيد حساب WE مش كفاية"})
            else:
                out(result={"ok": False, "error": body.get("retMsg") or h.get("retMsg") or json.dumps(j)[:200]})
        except Exception as e:  # noqa
            try:
                os.makedirs("/tmp/we-browser", exist_ok=True)
                page.screenshot(path="/tmp/we-browser/last-error.png", full_page=True)
            except Exception:  # noqa
                pass
            out(result={"ok": False, "error": f"المتصفح وقف: {type(e).__name__}: {str(e)[:200]}"})
        finally:
            b.close()


if __name__ == "__main__":
    main()
