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
    "Origin": "https://api-my.te.eg",
    "Referer": "https://api-my.te.eg/echannel/",
}
INSUFFICIENT = "60107472035"   # كود WE لـ «الرصيد مش كفاية»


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

    def login(self):
        self._post(P + "/v1/common/querySysParams", {}, token=False)
        cands = [self.number, self.number[1:]] if self.mobile else [self.msisdn]
        eps = [P + "/v1/auth/userAuthenticate", P + "/cz/v1/auth/userAuthenticate"]
        if self.mobile:
            eps.reverse()
        for c in cands:
            for ep in eps:
                try:
                    j = self._post(ep, {"acctId": c, "appLocale": "en-US", "password": self.password,
                                        "isSelfcare": "Y", "isMobile": "N"}, token=False)
                except WEError:
                    continue
                if (j.get("header") or {}).get("retCode") == "0":
                    self.body = j.get("body") or {}
                    self.token = self.body.get("token")
                    return self.body
        raise WEError("بيانات الدخول لحساب WE غلط")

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
                div = 10000 if (self.mobile or str(sub.get("paymentType")) == "0") else 100
                bal = float(info["totalAmount"]) / div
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
                # نفس قسمة الـ panel لأسعار الأرضي (FBB)
                "price": round(float(price) / 60000, 2) if price else None,
                "renewal": o.get("renewalDate"),
                "_raw": o,
            })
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
    def renew(self, inst_id):
        offs = self.offerings()
        t = next((o for o in offs if o["instId"] == str(inst_id)), None)
        if not t:
            raise WEError("الباقة الإضافية المختارة مش موجودة في الحساب")
        raw = t["_raw"]
        if not self.mobile:
            oid = str(raw.get("offerId") or raw.get("offeringId") or raw.get("mainOfferingId"))
            payload = {"businessCode": "ChangeOffering", "subscriberId": self.sub_id, "ownerType": "S", "orderInfo": None,
                       "subsProductBeanList": [
                           {"subscriberId": self.sub_id, "offeringId": oid, "operType": "1", "effectType": "2",
                            "quantity": 1, "primaryFlag": "N"},
                           {"subscriberId": self.sub_id, "offeringId": oid, "offeringInstId": str(raw.get("offeringInstId")),
                            "operType": "3", "effectType": "2", "quantity": 1, "primaryFlag": "N"}]}
            j = self._post(P + "/cz/v1/business/orderCommitForSupplementaryOffer", payload)
        else:
            j = self._post(P + "/cz/v1/auth/renewOffering",
                           {"mainMsisdn": self.msisdn, "numberServiceType": "mobile",
                            "offeringInstId": raw.get("offeringInstId"),
                            "offeringId": raw.get("mainOfferingId") or raw.get("offeringId")})
        h = j.get("header") or {}
        if h.get("retCode") == "0":
            code = (j.get("body") or {}).get("retCode")
            if code in (None, "0"):
                return {"ok": True, "name": t["name"], "price": t["price"]}
            if code == INSUFFICIENT:
                return {"ok": False, "insufficient": True, "name": t["name"], "price": t["price"],
                        "error": "رصيد حساب WE مش كفاية"}
            return {"ok": False, "name": t["name"], "error": (j.get("body") or {}).get("retMsg") or f"خطأ من WE ({code})"}
        return {"ok": False, "name": t["name"],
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
