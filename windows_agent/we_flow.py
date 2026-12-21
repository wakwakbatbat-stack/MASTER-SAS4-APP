"""خطوات الشحن على موقع WE من كروم الحقيقي (Playwright) — نفس الضغطات اللي المدير بيعملها.

المعروف من الموقع الحقيقي (اتسجل وقت ما المدير كان فاتح الموقع):
  - صفحة الدخول: #login_loginid_input_01 ، نوع الخدمة #login_input_type_01 (Internet) ، الباسورد #login_password_input_01 ،
    زرار الدخول #login-withecare ، وفيه صورة كابتشا ساعات.
  - صفحة الإضافات: https://my.te.eg/echannel/#/tomoreaddon — كارت فيه اسم الباقة («Giga tank 2000 GB - 30 days»)
    وزرار Subscribe ← نافذة فيها Cancel / Confirm.
  - الشحن بكارت مسجل: cz/v1/pay/paymentWithSavedCard (الطلب الحقيقي من الموقع) — بيتبعت من جوه الصفحة بجلسة الموقع نفسه.
لو حاجة من دول اتغيرت: البرنامج بيستعين بالـ AI يحدد المكان، ويتأكد بنفسه من النص قبل أي ضغطة.
"""
import base64
import json
import re
import time
from urllib.parse import urlparse

import ai
import config

HOME = "https://my.te.eg/echannel/#/home"
ADDONS = "https://my.te.eg/echannel/#/tomoreaddon"
API = "https://api-my.te.eg/echannel/service/besapp/base/rest/busiservice"
ALLOWED = ("te.eg",)   # الصفحات الرئيسية مسموحة على مواقع WE بس


class FlowError(Exception):
    pass


def _host_ok(url):
    h = (urlparse(url).hostname or "").lower()
    return any(h == d or h.endswith("." + d) for d in ALLOWED)


class WeBrowser:
    def __init__(self, log, ai_key=""):
        self.log = log
        self.ai_key = ai_key
        self.pw = None
        self.ctx = None
        self.page = None
        self.api_headers = {}
        self.offsite = False
        self.pending = {}          # الطلبات اللي لسه مارجعتش (تشخيص التحميل اللي مابيخلصش)

    # ------------------------------------------------------------------ تشغيل كروم
    def start(self):
        from playwright.sync_api import sync_playwright
        self.pw = sync_playwright().start()
        opts = dict(user_data_dir=config.CHROME_DIR, headless=False, viewport={"width": 1280, "height": 900},
                    locale="en-US")
        try:
            self.ctx = self.pw.chromium.launch_persistent_context(channel="chrome", **opts)
        except Exception as e:  # كروم مش متسطب → كروميوم الرسمي بتاع Playwright
            self.log(f"كروم مش موجود ({e}) — بستخدم Chromium")
            self.ctx = self.pw.chromium.launch_persistent_context(**opts)
        # من غير اعتراض للطلبات (route) — الاعتراض ممكن يعطّل الموقع. التأمين بيتم بعد التنقل نفسه.
        self.ctx.on("request", self._sniff)
        self.ctx.on("requestfailed", self._net_fail)
        self.ctx.on("requestfinished", lambda r: self.pending.pop(id(r), None))
        self.ctx.on("response", self._net_resp)
        self.page = self.ctx.pages[0] if self.ctx.pages else self.ctx.new_page()
        self.page.set_default_timeout(30000)
        self.page.on("framenavigated", self._nav_guard)

    def stop(self):
        try:
            if self.ctx:
                self.ctx.close()
        finally:
            if self.pw:
                self.pw.stop()
            self.ctx = self.pw = self.page = None

    def _nav_guard(self, frame):
        """لو الصفحة الرئيسية راحت لموقع برة WE → نرجعها (مانكملش أي خطوة هناك)"""
        try:
            if frame == self.page.main_frame and not _host_ok(frame.url) \
                    and not frame.url.startswith(("about:", "data:", "chrome")):
                self.log(f"الصفحة راحت لموقع برة WE ({urlparse(frame.url).hostname}) — برجّعها")
                self.offsite = True
        except Exception:  # noqa
            pass

    @staticmethod
    def _short(url):
        u = urlparse(url)
        return (u.hostname or "") + u.path[:80]

    def _net_fail(self, req):
        """تشخيص: أي طلب لمواقع WE فشل (من غير أي بيانات أو هيدرز)"""
        self.pending.pop(id(req), None)
        if "te.eg" in (urlparse(req.url).hostname or ""):
            self.log(f"طلب فشل: {req.method} {self._short(req.url)} — {req.failure}")

    def _net_resp(self, res):
        try:
            if "te.eg" in (urlparse(res.url).hostname or "") and res.status >= 400:
                self.log(f"WE رد بخطأ {res.status}: {res.request.method} {self._short(res.url)}")
        except Exception:  # noqa
            pass

    def pending_report(self, older=20):
        """الطلبات لمواقع WE اللي بقالها أكتر من older ثانية من غير رد"""
        t = time.time()
        out = []
        for _k, (at, method, url) in list(self.pending.items()):
            if t - at > older:
                out.append(f"{method} {self._short(url)} ({int(t - at)} ث)")
        return out

    def _sniff(self, req):
        if "te.eg" in (urlparse(req.url).hostname or ""):
            self.pending[id(req)] = (time.time(), req.method, req.url)
            if len(self.pending) > 300:
                self.pending.pop(next(iter(self.pending)))
        self._sniff_headers(req)

    def _sniff_headers(self, req):
        """الهيدرز اللي موقع WE نفسه بيبعتها لـ api-my (فيها csrftoken الجلسة) — عشان طلب الشحن بالكارت"""
        if "api-my.te.eg" in req.url:
            h = {k.lower(): v for k, v in req.headers.items()}
            if h.get("csrftoken"):
                self.api_headers = {k: v for k, v in h.items()
                                    if k in ("csrftoken", "channelid", "isselfcare", "iscoporate", "ismobile",
                                             "languagecode", "content-type", "accept")}

    def settle(self, extra=2.0):
        """يستنى الصفحة تحمّل كاملة: load + مفيش طلبات شغالة + موقع WE (Angular) يخلّص رسم الصفحة"""
        p = self.page
        for state, t in (("domcontentloaded", 60000), ("load", 60000), ("networkidle", 45000)):
            try:
                p.wait_for_load_state(state, timeout=t)
            except Exception:  # noqa
                pass
        try:   # علامة التحميل بتاعة الموقع (spinner) تختفي
            p.wait_for_function("""() => !Array.from(document.querySelectorAll(
                '.spinner, .loader, .loading, mat-spinner, mat-progress-spinner, .ngx-spinner-overlay, [class*=spinner],' +
                ' .loading-pulse, .adm-toast-mask, .adm-toast-main, .adm-mask, [class*=loading]'))
                .some(e => { const r = e.getBoundingClientRect(); const s = getComputedStyle(e);
                             return r.width > 0 && r.height > 0 && s.display !== 'none' && s.visibility !== 'hidden'; })""",
                                timeout=60000)
        except Exception:  # noqa
            hang = self.pending_report()
            self.log("شاشة التحميل بتاعة الموقع فضلت ظاهرة أكتر من دقيقة"
                     + (" — طلبات معلّقة من غير رد: " + " | ".join(hang[:6]) if hang else " — ومفيش طلب معلّق"))
        time.sleep(extra)

    def goto(self, url):
        self.page.goto(url, wait_until="domcontentloaded", timeout=90000)
        self.settle()

    def ready(self, loc, timeout=60000):
        """العنصر ظاهر وجاهز، ومفيش شاشة تحميل فوقه، قبل ما نتعامل معاه"""
        self.settle(0.5)
        if self.offsite or not _host_ok(self.page.url):
            raise FlowError("الصفحة مش على موقع WE — مش هكمّل")
        loc.wait_for(state="visible", timeout=timeout)
        try:
            loc.scroll_into_view_if_needed(timeout=5000)
        except Exception:  # noqa
            pass
        return loc

    def shot(self):
        return "data:image/jpeg;base64," + base64.b64encode(self.page.screenshot(type="jpeg", quality=70)).decode()

    # ------------------------------------------------------------------ مساعدات
    def _learned(self, goal):
        return (config.learned() or {}).get(goal)

    def _learn(self, goal, text):
        d = config.learned()
        d[goal] = text
        config.save_learned(d)

    def _ai(self, goal, must_contain=None):
        if not self.ai_key:
            raise FlowError("الصفحة اتغيرت ومش لاقي " + goal + " — والـ AI مقفول أو مفيش مفتاح")
        self.log(f"بستعين بالـ AI عشان أحدد: {goal}")
        try:
            return ai.locate(self.page, goal, self.ai_key, must_contain)
        except ai.AIError as e:
            raise FlowError(f"الصفحة اتغيرت ومش لاقي {goal} ({e})")

    # ------------------------------------------------------------------ تسجيل الدخول
    def logged_in(self):
        self.goto(ADDONS)
        login = self.page.locator("#login_loginid_input_01")
        try:
            login.wait_for(state="visible", timeout=15000)
            return False
        except Exception:  # noqa
            return True

    def login(self, number, password, ask_captcha):
        """ask_captcha(image_data_url, wrong) → الكود اللي الإنسان كتبه (من تيليجرام).
        موقع WE: بعد Sign In بتظهر نافذة «Verification» فيها صورة الكود + «Enter Code» + زرار Ok."""
        if self.logged_in():
            return
        p = self.page
        # فرصة كاملة لصفحة الدخول تفتح (لحد دقيقتين)
        self.ready(p.locator("#login_loginid_input_01"), timeout=120000)
        self.settle(3)
        for attempt in range(3):
            self.ready(p.locator("#login_loginid_input_01")).fill(number)
            t = self.ready(p.locator("#login_input_type_01"))
            try:
                if t.evaluate("e => e.tagName") == "SELECT":
                    t.select_option(label="Internet")
                else:
                    t.click()
                    time.sleep(1)
                    p.get_by_text("Internet", exact=True).last.click()
            except Exception as e:  # noqa
                self.log(f"نوع الخدمة: {str(e).splitlines()[0][:150]}")
            time.sleep(1)
            self.ready(p.locator("#login_password_input_01")).fill(password)
            time.sleep(1)
            self.ready(p.locator("#login-withecare")).click()
            if self._after_signin(ask_captcha):
                self.settle(3)
                self.log("اتسجل الدخول ✓")
                return
            self.log("الدخول مانجحش — بحاول تاني")
            self.goto(ADDONS)
        raise FlowError("مقدرتش أسجل الدخول على WE بعد كذا محاولة")

    def _verify_dialog(self):
        return self.page.locator(".ant-modal-content, .ant-modal, [role=dialog]").filter(
            has_text=re.compile(r"verification|enter code|ادخل الكود|التحقق", re.I)).last

    def _after_signin(self, ask_captcha):
        """بعد Sign In: يا إما الدخول نجح، يا إما نافذة الكابتشا ظهرت (نبعتها تيليجرام ونكتب الرد)"""
        p = self.page
        wrong = False
        for round_ in range(6):
            deadline = time.time() + 90
            dialog = None
            while time.time() < deadline:
                try:
                    if not p.locator("#login_loginid_input_01").is_visible():
                        return True
                except Exception:  # noqa
                    pass
                d = self._verify_dialog()
                try:
                    if d.is_visible():
                        dialog = d
                        break
                except Exception:  # noqa
                    pass
                time.sleep(1)
            if dialog is None:
                return False
            img = dialog.locator("img, canvas").first
            try:
                img.wait_for(state="visible", timeout=30000)
                time.sleep(1.5)            # الصورة تكمل تحميل
            except Exception:  # noqa
                raise FlowError("نافذة الكابتشا ظهرت بس الصورة ماحمّلتش")
            # الصورة كاملة بهامش حواليها (عشان أول وآخر حرف مايتقصوش)
            try:
                bb = img.bounding_box()
                clip = {"x": max(0, bb["x"] - 12), "y": max(0, bb["y"] - 8),
                        "width": bb["width"] + 24, "height": bb["height"] + 16}
                raw = p.screenshot(clip=clip)
            except Exception:  # noqa
                raw = img.screenshot()
            data = "data:image/png;base64," + base64.b64encode(raw).decode()
            self.log("الكابتشا ظهرت — بعتها على تيليجرام" + (" (الكود اللي فات كان غلط)" if wrong else ""))
            code = ask_captcha(data, wrong)
            if not code:
                raise FlowError("محدش رد على الكابتشا")
            self.log(f"وصل كود الكابتشا ({len(code)} حروف) — بكتبه")
            dialog = self._verify_dialog()
            # خانة «Enter Code»: الخانة الظاهرة اللي بيتكتب فيها جوه النافذة (مش مخفية)
            box = dialog.locator("input:visible:not([type=hidden]):not([readonly])").last
            try:
                box.wait_for(state="visible", timeout=15000)
            except Exception:  # noqa
                box = self._captcha_input()
            box.click()
            box.fill("")
            box.type(code, delay=80)          # زي الكتابة العادية حرف حرف
            time.sleep(0.8)
            if (box.input_value() or "").strip() != code:
                self.log("الكود ماتكتبش صح في الخانة — بحاول تاني")
                box.fill(code)
            okb = dialog.get_by_role("button", name=re.compile(r"^\s*(ok|موافق|تأكيد)\s*$", re.I)).last
            try:
                okb.wait_for(state="visible", timeout=10000)
                okb.click(timeout=10000)
                self.log("دست Ok")
            except Exception:  # noqa
                box.press("Enter")
                self.log("دست Enter")
            # الكود صح = النافذة تقفل والدخول يكمّل. غلط = النافذة تفضل (أو صورة جديدة)
            ok_deadline = time.time() + 60
            while time.time() < ok_deadline:
                try:
                    if not p.locator("#login_loginid_input_01").is_visible():
                        return True
                except Exception:  # noqa
                    pass
                try:
                    if not self._verify_dialog().is_visible():
                        break      # النافذة قفلت — نستنى الدخول في اللفة الجاية
                except Exception:  # noqa
                    break
                time.sleep(1)
            try:
                still = self._verify_dialog().is_visible()
            except Exception:  # noqa
                still = False
            if still:
                wrong = True
                try:    # صورة جديدة من زرار التحديث جنب الصورة لو الموقع ماغيّرهاش
                    self._verify_dialog().locator("button, [class*=reload], [class*=refresh], svg").nth(0).click(timeout=3000)
                    time.sleep(2)
                except Exception:  # noqa
                    pass
        return False

    def _captcha_input(self):
        p = self.page
        for sel in ("input[id*=captcha i]", "input[name*=captcha i]", "input[placeholder*=captcha i]",
                    "input[id*=imgcode i]", "input[placeholder*=code i]"):
            loc = p.locator(sel).first
            try:
                if loc.is_visible(timeout=500):
                    return loc
            except Exception:  # noqa
                continue
        return self._ai("the text box where the user types the code shown in the captcha image")

    # ------------------------------------------------------------------ شراء الباقة الإضافية من الرصيد
    def buy_addon(self, name, price, test):
        """بيرجّع (ok, رسالة). في وضع التجربة بيوقف قبل Confirm ويدوس Cancel."""
        p = self.page
        self.goto(ADDONS)
        try:
            p.get_by_text(name, exact=False).first.wait_for(timeout=60000)
            self.settle(1)
        except Exception:  # noqa
            raise FlowError(f"مش لاقي باقة «{name}» في صفحة الإضافات")
        card = self._offer_card(name)
        text = card.inner_text() if card else ""
        if card and not self._price_ok(text, price):
            raise FlowError(f"سعر الباقة في الصفحة مش {price:g} جنيه — مش هشتري (اللي مكتوب: {text[:120]})")
        btn = None
        if card:
            btn = card.get_by_role("button", name=re.compile(r"subscribe|اشترك", re.I)).first
            try:
                btn.wait_for(state="visible", timeout=5000)
            except Exception:  # noqa
                btn = None
        if btn is None:
            btn = self._ai(f"the Subscribe button of the add-on offer named '{name}'", must_contain=[name])
        self.ready(btn).click()
        confirm = p.get_by_role("button", name=re.compile(r"^\s*(confirm|تأكيد)\s*$", re.I)).last
        try:
            confirm.wait_for(state="visible", timeout=30000)
            time.sleep(1.5)
        except Exception:  # noqa
            confirm = self._ai("the Confirm button of the subscription confirmation dialog")
            if not re.search(r"confirm|تأكيد|yes|نعم", confirm.inner_text() or "", re.I):
                raise FlowError("الزرار اللي الـ AI لقاه مش زرار تأكيد — مش هدوس")
        dialog_text = ""
        try:
            dialog_text = p.locator("[role=dialog], mat-dialog-container, .modal, .cdk-overlay-pane").last.inner_text(
                timeout=3000)
        except Exception:  # noqa
            pass
        if dialog_text and name.split(" - ")[0].lower() not in dialog_text.lower() and not self._price_ok(dialog_text, price):
            raise FlowError("نافذة التأكيد مش بتاعة الباقة المطلوبة — مش هدوس Confirm")
        if test:
            shot = self.shot()
            try:
                p.get_by_role("button", name=re.compile(r"^\s*(cancel|إلغاء)\s*$", re.I)).last.click(timeout=5000)
            except Exception:  # noqa
                p.keyboard.press("Escape")
            return True, "تجربة: وصلت لزرار Confirm ومادستش", shot
        confirm.click()
        return self._result(), "", self.shot()

    def _offer_card(self, name):
        """أصغر عنصر فيه اسم الباقة وزرار Subscribe"""
        p = self.page
        cands = p.locator("div, mat-card, li, section, article").filter(has_text=name).filter(
            has=p.get_by_role("button", name=re.compile(r"subscribe|اشترك", re.I)))
        best, best_len = None, 10 ** 9
        for i in range(min(cands.count(), 40)):
            el = cands.nth(i)
            try:
                n = len(el.inner_text(timeout=1000))
            except Exception:  # noqa
                continue
            if n < best_len:
                best, best_len = el, n
        return best

    @staticmethod
    def _price_ok(text, price):
        """السعر لازم يكون مكتوب جنب عملة (عشان «2000 GB» مايتحسبش سعر)"""
        p = f"{price:g}"
        num = r"(?:%s|%s)(?:\.0+)?" % (re.escape(p), re.escape(f"{int(price):,}") if price == int(price) else re.escape(p))
        cur = r"(?:EGP|LE|L\.E|جنيه|ج\.م|ج)"
        return bool(re.search(num + r"\s*" + cur, text, re.I) or re.search(cur + r"\s*" + num, text, re.I))

    def _result(self):
        p = self.page
        deadline = time.time() + 40
        while time.time() < deadline:
            try:
                body = p.locator("body").inner_text(timeout=3000)
            except Exception:  # noqa
                body = ""
            low = body.lower()
            if re.search(r"insufficient|not enough|رصيد.{0,15}(غير كاف|لا يكفي)", low):
                raise FlowError("WE قال الرصيد مش كفاية")
            if re.search(r"success|successfully|تم.{0,20}(بنجاح|الاشتراك)|نجاح", low):
                return True
            time.sleep(2)
        raise FlowError("دست Confirm ومظهرش لا نجاح ولا فشل خلال 40 ثانية — السيرفر هيتأكد من الجيجات")

    # ------------------------------------------------------------------ شحن الرصيد بكارت مسجل
    def card_topup(self, number, token_id, amount, cvv):
        """الطلب الحقيقي بتاع الموقع (paymentWithSavedCard) من جوه الصفحة بجلسة الموقع.
        الـ CVV بيروح لـ WE بس — مش بيتسجل ولا بيتبعت لأي حتة تانية."""
        if not self.api_headers.get("csrftoken"):
            self.goto(HOME)
        if not self.api_headers.get("csrftoken"):
            raise FlowError("مش لاقي جلسة الموقع (csrftoken) — سجّل الدخول تاني")
        n = number[1:] if number.startswith("0") else number
        body = {"serviceNumber": n, "customerTokenId": str(token_id), "numberServiceType": "FBB",
                "amount": str(int(round(float(amount) * 10000))), "cvv": str(cvv), "payOrRechargeTo": "currentNumber"}
        res = self.page.evaluate(
            """async ([url, headers, body]) => {
                 const r = await fetch(url, {method: 'POST', credentials: 'include', headers, body: JSON.stringify(body)});
                 let j = null; try { j = await r.json(); } catch (e) {}
                 return {status: r.status, j};
               }""",
            [API + "/cz/v1/pay/paymentWithSavedCard", dict(self.api_headers, **{"content-type": "application/json"}), body])
        j = res.get("j") or {}
        h = j.get("header") or {}
        if h.get("retCode") != "0":
            msg = h.get("retMsg") or ""
            raise FlowError("الكارت اترفض" + (f": {msg}" if msg and not str(msg).isdigit() else "")
                            + f" (كود {h.get('errorNo') or h.get('retCode') or res.get('status')})")
        b = j.get("body") or {}
        if b.get("needValidateFlag"):
            raise FlowError("WE طلب تأكيد إضافي (OTP) للكارت ده")
        return b.get("transactionId")

    def page_json(self, path, body):
        """طلب قراية بس من جوه الصفحة (زي قايمة الكروت)"""
        return self.page.evaluate(
            """async ([url, headers, body]) => {
                 const r = await fetch(url, {method: 'POST', credentials: 'include', headers, body: JSON.stringify(body)});
                 try { return await r.json(); } catch (e) { return null; } }""",
            [API + path, dict(self.api_headers, **{"content-type": "application/json"}), body]) or {}


def dumps(x):
    return json.dumps(x, ensure_ascii=False)
