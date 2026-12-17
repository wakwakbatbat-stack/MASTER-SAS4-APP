"""
عميل حساب WE (my.te.eg) — نفس الطلبات اللي موقع WE نفسه بيبعتها (api-my.te.eg/echannel).
مأخوذ من الـ we-scraper الشغال في لوحة الـ panel بتاعة المستخدم (auth / quota / balance / renew)،
من غير تخمين: نفس المسارات والهيدرز والـ payloads.
"""
import logging
import time

import requests
import urllib3

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)
log = logging.getLogger("we")

BASE = "https://api-my.te.eg"
P = "/echannel/service/besapp/base/rest/busiservice"
HEADERS = {
    "Accept": "application/json, text/plain, */*",
    "Content-Type": "application/json",
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) "
                  "Chrome/125.0.0.0 Safari/537.36",
    "channelId": "702",
    "isCoporate": "false",
    "isMobile": "false",
    "isSelfcare": "true",
    "languageCode": "en-US",
    "Origin": "https://my.te.eg",
    "Referer": "https://my.te.eg/",
}
INSUFFICIENT = "60107472035"   # كود WE لـ «الرصيد مش كفاية»
CAPTCHA_URL = "https://captcha.te.eg/api/Captcha/GenerateCaptcha"


class NeedCaptcha(Exception):
    """WE طالب كابتشا لتسجيل الدخول — لازم إنسان يكتبها (بتظهر في برنامج المدير)."""
    def __init__(self, key, image_b64):
        super().__init__("WE محتاج كود الصورة عشان تسجيل الدخول")
        self.key, self.image = key, image_b64


class WEError(Exception):
    pass


class WE:
    def __init__(self, number, password):
        self.number = number.strip()
        self.password = password
        self.mobile = self.number.startswith("01")
        self.s = requests.Session()
        self.s.headers.update(HEADERS)
        self.s.verify = False
        self.token = None
        self.body = {}

    # ------------------------------------------------------------------ أساسيات
    def _post(self, path, data, token=True, retries=3):
        hdr = {"csrftoken": self.token} if (token and self.token) else {}
        delay = 2.0
        for i in range(retries + 1):
            try:
                r = self.s.post(BASE + path, json=data, headers=hdr, timeout=30)
                time.sleep(0.5)
                try:
                    return r.json()
                except ValueError:
                    raise WEError(f"رد غير مفهوم من WE ({r.status_code})")
            except (requests.ConnectionError, requests.Timeout) as e:
                if i == retries:
                    raise WEError(f"مش قادر أوصل لـ WE: {e}")
                time.sleep(delay)
                delay *= 1.5

    @property
    def msisdn(self):
        n = self.number
        if self.mobile:
            return n
        if n.startswith("FBB"):
            return n
        return "FBB" + (n[1:] if n.startswith("0") else n)

    # ------------------------------------------------------------------ تسجيل الدخول (زي موقع my.te.eg بالظبط)
    # الموقع: GenerateCaptcha {merchantName:"E-Care", serviceName:"Login", identifier:<الرقم>}
    #   → {status, token, requireInteraction, captcha:<صورة base64>}
    # وبعدين userAuthenticate {acctId, password, appLocale, isSelfcare:"Y", isMobile:"N",
    #                          imgCacheKey:<token>, imgCode:<الكود اللي في الصورة>, isConvergent:"0"}
    def captcha(self):
        # نفس الهيدرز اللي المتصفح بيبعتها من صفحة my.te.eg (من غير هيدرز api-my الخاصة)
        hdr = {"Accept": "application/json, text/plain, */*", "Content-Type": "application/json",
               "User-Agent": HEADERS["User-Agent"], "Origin": "https://my.te.eg",
               "Referer": "https://my.te.eg/"}
        try:
            r = requests.post(CAPTCHA_URL, json={"merchantName": "E-Care", "serviceName": "Login",
                                                 "identifier": self.number}, headers=hdr, timeout=30, verify=False)
        except Exception as e:  # noqa
            raise WEError(f"مش قادر أوصل لسيرفر كود الصورة بتاع WE: {e}")
        try:
            j = r.json()
        except ValueError:
            j = {}
        if str(j.get("status") or "").lower() == "blocked":
            raise WEError("WE حاظر تسجيل الدخول مؤقتًا بسبب محاولات كتير — استنى شوية وجرّب تاني")
        if r.status_code != 200 or not j.get("token"):
            log.warning("WE captcha HTTP %s: %s", r.status_code, r.text[:300])
            raise WEError(f"WE رفض طلب كود الصورة (HTTP {r.status_code}) {str(j.get('message') or j.get('status') or r.text[:120])}")
        return j

    def login(self, img_key=None, img_code=None):
        self._post(P + "/v1/common/querySysParams", {}, token=False)
        if img_key is None:
            c = self.captcha()
            img_key = c.get("token") or ""
            # الموقع: لو requireInteraction=false (captcha=null) بيدخل بالـ token و imgCode فاضي
            if c.get("requireInteraction") and img_code is None:
                raise NeedCaptcha(img_key, c.get("captcha") or "")
        j = self._post(P + "/v1/auth/userAuthenticate",
                       {"acctId": self.number if self.mobile else self.msisdn, "password": self.password,
                        "appLocale": "en-US", "isSelfcare": "Y", "isMobile": "N",
                        "imgCacheKey": img_key, "imgCode": img_code or "", "isConvergent": "0"}, token=False)
        h = j.get("header") or {}
        if h.get("retCode") == "0":
            self.body = j.get("body") or {}
            self.token = self.body.get("token")
            return self.body
        raise WEError(h.get("retMsg") or h.get("errorMsg") or "تسجيل الدخول لحساب WE اترفض (الرقم أو الباسورد أو كود الصورة)")

    # ------------------------------------------------------------------ حفظ الجلسة (عشان ما نطلبش كابتشا كل مرة)
    def export(self):
        return {"cookies": self.s.cookies.get_dict(), "token": self.token, "body": self.body}

    def restore(self, saved):
        for k, v in (saved.get("cookies") or {}).items():
            self.s.cookies.set(k, v)
        self.token = saved.get("token")
        self.body = saved.get("body") or {}
        return bool(self.token)

    def alive(self):
        """طلب خفيف بيتأكد إن الجلسة لسه شغالة (وبيطوّل عمرها)."""
        if not self.token:
            return False
        try:
            j = self._post(P + "/v1/common/querySysParams", {"paramsList": ["pay.recharge.other.landline.enable"]}, retries=1)
        except WEError:
            return False
        acct = (self.body.get("account") or {}).get("acctId") or (self.body.get("subscriber") or {}).get("accountId")
        try:
            j = self._post(P + "/cbs/ar/queryBalance", {"acctId": acct}, retries=1)
        except WEError:
            return False
        return (j.get("header") or {}).get("retCode") == "0"

    @property
    def sub_id(self):
        return (self.body.get("subscriber") or {}).get("subscriberId")

    def group_id(self):
        g = (self.body.get("subscriber") or {}).get("groupId") or ""
        if g:
            return g
        try:
            j = self._post(P + "/cz/v1/customer/getGroupSubscribers", {"memberSubsId": self.sub_id, "isSignIn": True})
            lst = (j.get("body") or {}).get("subscriberList") or []
            return (lst[0] or {}).get("groupId") or "" if lst else ""
        except WEError:
            return ""

    # ------------------------------------------------------------------ الرصيد
    def balance(self):
        sub = self.body.get("subscriber") or {}
        acct = (self.body.get("account") or {}).get("acctId") or sub.get("accountId")
        bal = float((self.body.get("account") or {}).get("balance") or sub.get("balance") or 0) / 100
        try:
            j = self._post(P + "/cbs/ar/queryBalance", {"acctId": acct})
            info = ((j.get("body") or {}).get("balanceInfo") or [{}])[0]
            if info.get("totalAmount") is not None:
                # متأكد من الموقع: 40754424 = «Current Balance 4075.45 EGP»
                bal = float(info["totalAmount"]) / 10000
        except (WEError, IndexError, TypeError, ValueError):
            pass
        return round(bal, 2)

    # ------------------------------------------------------------------ الباقات المشترك فيها
    def offerings(self):
        j = self._post(P + "/cz/v1/auth/getSubscribedOfferings",
                       {"msisdn": self.msisdn, "numberServiceType": "mobile" if self.mobile else "fbb",
                        "groupId": self.group_id() or ""})
        if (j.get("header") or {}).get("retCode") != "0":
            raise WEError((j.get("header") or {}).get("retMsg") or "WE رفض طلب الباقات")
        out = []
        for o in (j.get("body") or {}).get("offeringList") or []:
            price = o.get("price")
            out.append({
                "offeringId": str(o.get("mainOfferingId") or o.get("offeringId") or o.get("offerId") or ""),
                "offerId": str(o.get("offerId") or ""),
                "instId": str(o.get("offeringInstId") or ""),
                "name": o.get("offerEnName") or o.get("offeringEnName") or o.get("offeringName") or "",
                "main": o.get("primary") is True or o.get("main") is True or str(o.get("primary")) == "true",
                # متأكد من الموقع: Elite 3TB = 35000000 = 3500 ج، جيجا تانك 2000 = 20000000 = 2000 ج
                "price": round(float(price) / 10000, 2) if price else None,
                "renewal": o.get("renewalDate"),
                "_raw": o,
            })
        return out

    def plan(self):
        """الباقة الأساسية (main=true في getSubscribedOfferings): الاسم والسعر وميعاد التجديد."""
        for o in self.offerings():
            r = o["_raw"]
            if r.get("main") is True and r.get("addOn") is not True:
                ren = r.get("renewalDate")
                return {"name": o["name"], "price": o["price"],
                        "renewal_at": int(int(ren) / 1000) if ren else None,
                        "days_left": r.get("remainingDaysForRenewal"),
                        "renewable": r.get("renewable") is True}
        return None

    # ------------------------------------------------------------------ الكروت المسجلة والشحن بيها
    # من صفحة Recharge & Payment في الموقع:
    #   cz/v1/pay/getCustomerTokens {acctId, isFmc:false}
    #   cz/v1/pay/paymentWithSavedCard {serviceNumber:<الرقم من غير 0>, customerTokenId, numberServiceType:"FBB",
    #                                   amount:<جنيه×10000>, cvv, payOrRechargeTo:"currentNumber"}
    #   → body {transactionId, needValidateFlag}
    @property
    def acct_id(self):
        return (self.body.get("account") or {}).get("acctId") or (self.body.get("subscriber") or {}).get("accountId")

    def cards(self):
        j = self._post(P + "/cz/v1/pay/getCustomerTokens", {"acctId": self.acct_id, "isFmc": False})
        if (j.get("header") or {}).get("retCode") != "0":
            raise WEError((j.get("header") or {}).get("retMsg") or "WE رفض طلب الكروت")
        out = []
        for c in (j.get("body") or []):
            num = str(c.get("number") or "")
            out.append({"id": str(c.get("customerTokenId") or ""), "last4": num[-4:], "masked": num,
                        "brand": c.get("brand") or "", "holder": c.get("cardHolderName") or "",
                        "month": c.get("month") or "", "year": c.get("year") or "",
                        "expired": str(c.get("isCardExpired")).lower() == "true"})
        return out

    def pay_card_no_cvv_test(self, token_id, amount):
        """تجربة بطلب من المدير: نفس طلب paymentWithSavedCard بالظبط بس cvv فاضي — عشان نعرف WE بيقبل ولا لأ.
        بيرجّع رد WE زي ما هو (من غير تفسير)."""
        n = self.number[1:] if self.number.startswith("0") else self.number
        j = self._post(P + "/cz/v1/pay/paymentWithSavedCard",
                       {"serviceNumber": n, "customerTokenId": str(token_id), "numberServiceType": "FBB",
                        "amount": str(int(round(float(amount) * 10000))), "cvv": "",
                        "payOrRechargeTo": "currentNumber"}, retries=0)
        h = j.get("header") or {}
        b = j.get("body") or {}
        return {"accepted": h.get("retCode") == "0" and not b.get("needValidateFlag"),
                "retCode": h.get("retCode"), "errorNo": h.get("errorNo"), "retMsg": h.get("retMsg") or h.get("errorMsg"),
                "transaction": b.get("transactionId") if isinstance(b, dict) else None,
                "needValidate": b.get("needValidateFlag") if isinstance(b, dict) else None}

    def pay_card(self, token_id, amount, cvv):
        """شحن رصيد الخط بكارت مسجل. الـ CVV بيتبعت لـ WE بس — مش بيتحفظ ولا بيتسجل."""
        if self.mobile:
            raise WEError("الشحن بالكارت متجرّب على خطوط الأرضي (FBB) بس")
        n = self.number[1:] if self.number.startswith("0") else self.number
        if n.startswith("FBB"):
            n = n[3:]
        j = self._post(P + "/cz/v1/pay/paymentWithSavedCard",
                       {"serviceNumber": n, "customerTokenId": str(token_id), "numberServiceType": "FBB",
                        "amount": str(int(round(float(amount) * 10000))), "cvv": str(cvv),
                        "payOrRechargeTo": "currentNumber"}, retries=0)
        h = j.get("header") or {}
        if h.get("retCode") != "0":
            msg = h.get("retMsg") or ""
            raise WEError(f"WE رفض الدفع{(': ' + msg) if msg and not msg.isdigit() else ''} — اتأكد من الـ CVV والكارت"
                          f" (كود {h.get('errorNo') or h.get('retCode')})")
        b = j.get("body") or {}
        if b.get("needValidateFlag"):
            return {"ok": False, "need_validate": True, "transaction": b.get("transactionId"),
                    "error": "WE طالب تأكيد إضافي (OTP) — كمّل الشحنة دي من موقع أو برنامج WE"}
        return {"ok": True, "transaction": b.get("transactionId")}

    # ------------------------------------------------------------------ الباقات الإضافية المتاحة للشراء
    # زي صفحة «Add-ons» (#/tomoreaddon) في my.te.eg بالظبط: cz/v1/offering/queryChangeAddonList
    # الأسعار جاية بالمليم×10 (2000 جيجا = 20000000 → 2000 ج)
    def addons(self):
        j = self._post(P + "/cz/v1/offering/queryChangeAddonList",
                       {"accessNumber": self.msisdn, "numberServiceType": "mobile" if self.mobile else "FBB",
                        "groupId": "", "currentMainId": "", "locale": "en-US", "paidType": "",
                        "channelId": "WEB_APP", "businessCode": ""})
        if (j.get("header") or {}).get("retCode") != "0":
            raise WEError((j.get("header") or {}).get("retMsg") or "WE رفض طلب الباقات الإضافية")
        out = []

        def take(group_path, offers):
            for o in offers or []:
                try:
                    price = round(float(o.get("price")) / 10000, 2)
                except (TypeError, ValueError):
                    price = None
                out.append({"offerId": str(o.get("offerId") or ""), "name": o.get("offerEnName") or "",
                            "name_ar": o.get("offerArName") or "", "price": price, "group": group_path,
                            "subType": o.get("subType"), "renewable": o.get("renewable") is True,
                            "subscribed": o.get("alreadySubscribed") is True, "_raw": o})

        for g in (j.get("body") or {}).get("availableAddOnOfferingsList") or []:
            gname = g.get("groupEnName") or ""
            take(gname, g.get("availableAddOnOfferingList"))
            for c in g.get("childGroups") or []:
                take(f"{gname} / {c.get('groupEnName') or ''}", c.get("availableAddOnOfferingList"))
        return out

    # ------------------------------------------------------------------ الكمية
    def quota(self):
        """إجمالي الداتا المتبقية/الكلية بالجيجا + تفاصيل كل باقة."""
        gid = self.group_id()
        offer_id = (self.body.get("subscriber") or {}).get("primaryOfferingId")
        try:
            for o in self.offerings():
                if o["main"]:
                    offer_id = o["offeringId"] or offer_id
                    break
        except WEError:
            pass
        eps = [(P + "/cz/cbs/bb/queryFreeUnit", {"groupId": gid, "mainOfferId": str(offer_id or "")}),
               (P + "/cz/cbs/bb/queryFreeUnit", {"subscriberId": self.sub_id, "groupId": gid}),
               (P + "/cbs/bb/queryFreeUnit", {"subscriberId": self.sub_id, "needQueryPoint": not self.mobile})]
        found, seen = [], set()
        for path, data in eps:
            if not gid and "mainOfferId" in data:
                continue
            try:
                j = self._post(path, data)
            except WEError:
                continue
            if (j.get("header") or {}).get("retCode") == "0" and j.get("body"):
                _collect(j["body"], found, seen)
            if found:
                break
        if not found:
            raise WEError("WE ما رجّعش أي باقات")
        buckets = []
        for b in found:
            unit = str(b.get("measureUnit") or "")
            if unit in ("1004", "1101") or unit.startswith("LP"):
                continue   # دقايق / رسايل / نقاط
            rem = float(b.get("remain", b.get("currentAmount", 0)) or 0)
            tot = float(b.get("total", b.get("initialAmount", rem)) or 0)
            k = 1.0 if unit == "1109" else 1 / 1024.0      # 1109 = جيجا، غير كده ميجا
            title = b.get("freeUnitTypeName") or b.get("offeringName") or b.get("offerName") or b.get("originType") or ""
            buckets.append({"title": str(title), "remaining_gb": round(rem * k, 2), "total_gb": round(tot * k, 2),
                            "expire": b.get("expireTime")})
        rem = sum(x["remaining_gb"] for x in buckets)
        tot = sum(x["total_gb"] for x in buckets)
        return {"remaining_gb": round(rem, 2), "total_gb": round(tot, 2),
                "percent": round(rem / tot * 100, 1) if tot > 0 else None, "buckets": buckets}

    # ------------------------------------------------------------------ شحن / تجديد باقة إضافية
    def renew(self, offer_id):
        """شراء باقة إضافية — نفس طلب زرار الاشتراك في صفحة Add-ons بالظبط (اتسجل من الموقع):
        orderCommitForSupplementaryOffer مع offeringId واحد operType 1 (إضافة)، والدفع من رصيد الحساب."""
        t = None
        try:
            t = next((o for o in self.addons() if o["offerId"] == str(offer_id)), None)
        except WEError:
            pass
        name = (t or {}).get("name") or str(offer_id)
        price = (t or {}).get("price")
        if self.mobile:
            return {"ok": False, "name": name, "error": "الشحن التلقائي متجرّب على خطوط الأرضي (FBB) بس"}
        payload = {"businessCode": "ChangeOffering", "subscriberId": self.sub_id, "ownerType": "S", "orderInfo": None,
                   "subsProductBeanList": [
                       {"subscriberId": self.sub_id, "offeringId": str(offer_id), "prodName": "",
                        "operType": "1", "effectType": "2", "quantity": 1, "primaryFlag": "N"}],
                   "locale": "en-US"}
        j = self._post(P + "/cz/v1/business/orderCommitForSupplementaryOffer", payload, retries=0)
        h = j.get("header") or {}
        if h.get("retCode") == "0":
            code = (j.get("body") or {}).get("retCode")
            if code in (None, "0"):
                return {"ok": True, "name": name, "price": price}
            if code == INSUFFICIENT:
                return {"ok": False, "insufficient": True, "name": name, "price": price,
                        "error": "رصيد حساب WE مش كفاية"}
            return {"ok": False, "name": name, "error": (j.get("body") or {}).get("retMsg") or f"خطأ من WE ({code})"}
        return {"ok": False, "name": name,
                "error": h.get("errorMsg") or h.get("retMsg") or f"WE رفض الشحن ({h.get('errorNo', '')})"}


def _collect(obj, out, seen):
    if isinstance(obj, list):
        for v in obj:
            _collect(v, out, seen)
        return
    if not isinstance(obj, dict):
        return
    is_b = lambda b: isinstance(b, dict) and ("remain" in b or "currentAmount" in b)   # noqa
    subs = obj.get("freeUnitBeanDetailList")
    has_sub = isinstance(subs, list) and any(is_b(d) for d in subs)
    if is_b(obj) and not has_sub:
        title = str(obj.get("freeUnitTypeName") or obj.get("originType") or obj.get("offerName") or "").lower()
        if any(w in title for w in ("edu", "gov", "education")):
            return
        key = (obj.get("total") or obj.get("initialAmount"), obj.get("measureUnit"), obj.get("expireTime"),
               obj.get("offeringInstId"))
        if key not in seen:
            seen.add(key)
            out.append(obj)
        return
    if isinstance(subs, list):
        for d in subs:
            _collect(d, out, seen)
    else:
        for v in obj.values():
            if isinstance(v, (dict, list)):
                _collect(v, out, seen)
