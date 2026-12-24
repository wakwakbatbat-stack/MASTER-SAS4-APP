package com.master.manager

import android.content.Context
import android.os.SystemClock
import android.util.Base64
import android.webkit.WebSettings
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * سجل تشخيص الشحن: كل طلب لـ WE + كل قرار (مباشر/متصفح) — بيتبعت للسيرفر في آخر كل أمر.
 * بيتسجل: الخطوة، المسار، الحالة، retCode/retMsg، المدة، أسماء الحقول. مابيتسجلش أي قيمة سرية
 * (باسورد، CVV، OTP، كود الكابتشا، التوكن، الكوكيز، رقم الكارت).
 */
class ChargeDiag {
    val entries = JSONArray()
    private val t0 = SystemClock.elapsedRealtime()

    fun add(step: String, vararg kv: Pair<String, Any?>) {
        if (entries.length() >= 400) return
        val o = JSONObject().put("t", (SystemClock.elapsedRealtime() - t0) / 1000.0).put("step", step)
        kv.forEach { (k, v) -> if (v != null) o.put(k, v.toString().take(1500)) }
        entries.put(o)
    }

    fun flush(ctx: Context, jobId: String, mode: String, ok: Boolean) {
        try {
            ChargeApi.call(ctx, "POST", "/api/agent/diag", JSONObject().put("job_id", jobId).put("mode", mode)
                .put("ok", ok).put("entries", entries), 30000)
        } catch (e: Exception) { }
    }
}

/** فشل في الطريقة المباشرة **قبل** أي دفع أو شراء — ينفع نكمّل بالمتصفح من غير أي خطر */
class DirectPre(msg: String) : Exception(msg)

/**
 * الشحن المباشر: نفس طلبات موقع my.te.eg بالظبط من غير ما نفتح الموقع.
 * كل الطلبات متسجلة من الموقع الحقيقي (CLAUDE.md §7 و server/we_client.py) — مفيش أي حقل متخمّن.
 * صفحة البنك (OTP) بس هي اللي بتفتح في المتصفح (bankOtp في ChargeActivity).
 */
class WeDirect(
    private val ctx: Context,
    private val diag: ChargeDiag,
    private val log: (String) -> Unit,
    private val checkStop: () -> Unit,
) {
    companion object {
        const val BASE = "https://api-my.te.eg/echannel/service/besapp/base/rest/busiservice"
        const val CAPTCHA_URL = "https://captcha.te.eg/api/Captcha/GenerateCaptcha"
        const val INSUFFICIENT = "60107472035"
        private val SECRET_KEYS = setOf("password", "cvv", "imgcode", "token", "imgcachekey", "otp", "captcha")
    }

    private val cookies = LinkedHashMap<String, String>()
    private var token: String? = null
    var body = JSONObject(); private set
    private val ua: String = try { WebSettings.getDefaultUserAgent(ctx) } catch (e: Exception) { "Mozilla/5.0 (Linux; Android)" }

    val acctId: String get() = body.optJSONObject("account")?.optString("acctId").orEmpty()
        .ifEmpty { body.optJSONObject("subscriber")?.optString("accountId").orEmpty() }
    val subscriberId: String get() = body.optJSONObject("subscriber")?.optString("subscriberId").orEmpty()

    private fun keysOf(o: JSONObject?): String = o?.keys()?.asSequence()?.joinToString(",")?.take(200) ?: "-"

    /** طلب POST بـ JSON. once=true: من غير أي إعادة (طلبات الفلوس). بيرجّع (status, JSON أو null) */
    private fun post(url: String, data: JSONObject, step: String, withToken: Boolean = true, once: Boolean = false,
                     wePage: Boolean = true): Pair<Int, JSONObject?> {
        var lastErr: String? = null
        val tries = if (once) 1 else 3
        for (i in 0 until tries) {
            checkStop()
            val t = SystemClock.elapsedRealtime()
            var st = 0
            try {
                val c = URL(url).openConnection() as HttpURLConnection
                c.requestMethod = "POST"; c.doOutput = true
                c.connectTimeout = 20000; c.readTimeout = if (once) 90000 else 40000
                c.instanceFollowRedirects = false
                c.setRequestProperty("Accept", "application/json, text/plain, */*")
                c.setRequestProperty("Content-Type", "application/json")
                c.setRequestProperty("User-Agent", ua)
                c.setRequestProperty("Origin", "https://my.te.eg")
                c.setRequestProperty("Referer", "https://my.te.eg/")
                if (wePage) {
                    // هيدرز موقع my.te.eg الثابتة (متسجلة من الموقع — we_client.HEADERS)
                    c.setRequestProperty("channelId", "702"); c.setRequestProperty("isCoporate", "false")
                    c.setRequestProperty("isMobile", "false"); c.setRequestProperty("isSelfcare", "true")
                    c.setRequestProperty("languageCode", "en-US")
                    if (withToken) token?.let { c.setRequestProperty("csrftoken", it) }
                    if (cookies.isNotEmpty()) c.setRequestProperty("Cookie", cookies.entries.joinToString("; ") { "${it.key}=${it.value}" })
                }
                c.outputStream.use { it.write(data.toString().toByteArray()) }
                st = c.responseCode
                if (wePage) c.headerFields?.get("Set-Cookie")?.forEach { h ->
                    val kv = h.substringBefore(';'); val k = kv.substringBefore('=').trim()
                    if (k.isNotEmpty()) cookies[k] = kv.substringAfter('=', "")
                }
                val txt = (if (st in 200..399) c.inputStream else c.errorStream)?.bufferedReader()?.use { it.readText() } ?: ""
                c.disconnect()
                val j = try { JSONObject(txt) } catch (e: Exception) { null }
                val h = j?.optJSONObject("header")
                val msg = h?.optString("retMsg").orEmpty()
                diag.add(step, "path" to url.substringAfter(".eg").takeLast(70), "status" to st,
                    "ms" to (SystemClock.elapsedRealtime() - t), "ret" to (h?.optString("retCode") ?: j?.optString("status")),
                    "msg" to (if (msg.isNotEmpty() && !msg.all { it.isDigit() }) msg.take(120) else null),
                    "keys" to (keysOf(j?.optJSONObject("body") ?: j)), "json" to (j != null), "try" to (i + 1))
                if (j != null || once) return Pair(st, j)
                lastErr = "رد مش JSON (HTTP $st، ${txt.length} حرف)"
            } catch (e: StopFlow) { throw e } catch (e: Exception) {
                lastErr = "${e.javaClass.simpleName}: ${e.message}".take(160)
                diag.add(step, "path" to url.substringAfter(".eg").takeLast(70), "status" to st,
                    "ms" to (SystemClock.elapsedRealtime() - t), "err" to lastErr, "try" to (i + 1))
                if (once) return Pair(-1, null)
            }
            Thread.sleep(2000L * (i + 1))
        }
        throw DirectPre("مش قادر أوصل لـ WE مباشرة ($step: $lastErr)")
    }

    private fun msisdn(number: String): String {
        if (number.startsWith("01") || number.startsWith("FBB")) return number
        return "FBB" + (if (number.startsWith("0")) number.substring(1) else number)
    }

    // ------------------------------------------------------------------ تسجيل الدخول (CLAUDE.md §7: كابتشا ثم userAuthenticate)
    fun login(number: String, pass: String, ask: (ByteArray, Boolean) -> String) {
        post("$BASE/v1/common/querySysParams", JSONObject(), "querySysParams", withToken = false)
        var wrong = false
        for (attempt in 1..4) {
            val (cst, cj) = post(CAPTCHA_URL, JSONObject().put("merchantName", "E-Care").put("serviceName", "Login")
                .put("identifier", number), "GenerateCaptcha", withToken = false, wePage = false)
            if (cj == null) throw DirectPre("سيرفر الكابتشا بتاع WE مارجعش رد مفهوم (HTTP $cst)")
            if (cj.optString("status").equals("blocked", true)) throw FlowError("WE حاظر تسجيل الدخول مؤقتًا (محاولات كتير) — استنى شوية")
            val key = cj.optString("token")
            if (key.isEmpty()) throw DirectPre("سيرفر الكابتشا مارجعش token (HTTP $cst)")
            val need = cj.optBoolean("requireInteraction")
            diag.add("captcha", "required" to need, "attempt" to attempt)
            var code = ""
            if (need) {
                val img = cj.optString("captcha").substringAfter("base64,", "")
                val bytes = try { Base64.decode(img, Base64.DEFAULT) } catch (e: Exception) { null }
                if (bytes == null || bytes.isEmpty()) throw DirectPre("WE طلب كابتشا بس الصورة مش موجودة في الرد")
                code = ask(bytes, wrong)
            }
            val (st, j) = post("$BASE/v1/auth/userAuthenticate", JSONObject()
                .put("acctId", msisdn(number)).put("password", pass).put("appLocale", "en-US").put("isSelfcare", "Y")
                .put("isMobile", "N").put("imgCacheKey", key).put("imgCode", code).put("isConvergent", "0"),
                "userAuthenticate", withToken = false)
            val h = j?.optJSONObject("header")
            if (h?.optString("retCode") == "0") {
                body = j!!.optJSONObject("body") ?: JSONObject()
                token = body.optString("token").ifEmpty { null }
                if (token == null) throw DirectPre("الدخول نجح بس WE مارجعش token")
                diag.add("login-ok", "body_keys" to keysOf(body), "has_acct" to acctId.isNotEmpty(), "has_sub" to subscriberId.isNotEmpty())
                log("اتسجل الدخول على WE مباشرة ✓")
                return
            }
            val msg = h?.optString("retMsg").orEmpty()
            log("الدخول المباشر اترفض: ${msg.ifEmpty { "HTTP $st" }}")
            if (!need) throw FlowError("WE رفض الدخول: ${msg.ifEmpty { "HTTP $st" }} — راجع رقم الخط والباسورد")
            wrong = true   // الكود اللي اتكتب غالبًا غلط — صورة جديدة
        }
        throw FlowError("الدخول على WE فشل بعد كذا كود كابتشا")
    }

    // ------------------------------------------------------------------ الرصيد / الكروت / الباقات (قراية بس)
    fun cards(): JSONArray {
        val (st, j) = post("$BASE/cz/v1/pay/getCustomerTokens", JSONObject().put("acctId", acctId).put("isFmc", false), "getCustomerTokens")
        if (j?.optJSONObject("header")?.optString("retCode") != "0") throw DirectPre("قايمة الكروت ماجاتش (HTTP $st)")
        val b = j!!.opt("body")
        return when (b) {
            is JSONArray -> b
            is JSONObject -> b.optJSONArray("customerTokens") ?: b.optJSONArray("tokens") ?: b.optJSONArray("list") ?: JSONArray()
            else -> JSONArray()
        }
    }

    /** customerTokenId للكارت اللي آخره last4 — أو null */
    fun tokenFor(last4: String): String? {
        val lst = cards()
        diag.add("cards", "count" to lst.length(), "fields" to keysOf(lst.optJSONObject(0)))
        for (i in 0 until lst.length()) {
            val c = lst.optJSONObject(i) ?: continue
            if (c.optString("isCardExpired").equals("true", true)) continue
            if (c.optString("number").takeLast(4) == last4) return c.optString("customerTokenId")
        }
        return null
    }

    // ------------------------------------------------------------------ الدفع بكارت محفوظ (مرة واحدة — من غير إعادة)
    /** بيرجّع body الرد (فيه needValidateFlag/validateUrl لو البنك طلب OTP). مفيش رد واضح = Uncertain */
    fun pay(number: String, tokenId: String, amount: Double, cvv: String): JSONObject {
        var n = if (number.startsWith("0")) number.substring(1) else number
        if (n.startsWith("FBB")) n = n.substring(3)
        val (st, j) = post("$BASE/cz/v1/pay/paymentWithSavedCard", JSONObject().put("serviceNumber", n)
            .put("customerTokenId", tokenId).put("numberServiceType", "FBB")
            .put("amount", Math.round(amount * 10000).toString()).put("cvv", cvv).put("payOrRechargeTo", "currentNumber"),
            "paymentWithSavedCard", once = true)
        val h = j?.optJSONObject("header")
            ?: throw WeFlow.Uncertain("طلب الدفع المباشر مارجعش رد واضح (status $st) — مش متأكد اتخصم ولا لأ")
        if (h.optString("retCode") != "0") {
            val msg = h.optString("retMsg")
            throw FlowError("الكارت اترفض" + (if (msg.isNotEmpty() && !msg.all { it.isDigit() }) ": $msg" else "") +
                " (كود ${h.optString("errorNo").ifEmpty { h.optString("retCode") }})")
        }
        val b = j!!.optJSONObject("body") ?: JSONObject()
        // شكل الرد (أسماء الحقول + المواقع بس) عشان نفهم خطوة البنك لو حصل فيها مشكلة
        val parts = mutableListOf<String>()
        b.keys().forEach { k ->
            val v = b.opt(k)
            parts.add(when {
                v is String && Regex("^https?://").containsMatchIn(v) -> "$k=url(${android.net.Uri.parse(v).host}${android.net.Uri.parse(v).path?.take(40)})"
                v is String && v.contains("<form", true) -> "$k=html(${v.length})"
                v is String -> "$k=str(${v.length})"
                else -> "$k=${v?.javaClass?.simpleName}"
            })
        }
        diag.add("pay-body", "shape" to parts.joinToString(" "))
        return b
    }

    // ------------------------------------------------------------------ شراء الباقة من الرصيد
    /** يدوّر على الباقة بالاسم في queryChangeAddonList ويتأكد من السعر → (offerId, السعر بالجنيه) */
    fun findOffer(number: String, name: String): Pair<String, Double> {
        val (st, j) = post("$BASE/cz/v1/offering/queryChangeAddonList", JSONObject().put("accessNumber", msisdn(number))
            .put("numberServiceType", "FBB").put("groupId", "").put("currentMainId", "").put("locale", "en-US")
            .put("paidType", "").put("channelId", "WEB_APP").put("businessCode", ""), "queryChangeAddonList")
        if (j?.optJSONObject("header")?.optString("retCode") != "0") throw DirectPre("قايمة الباقات ماجاتش (HTTP $st)")
        // كل عنصر فيه offerId في أي مكان في الرد: العروض بتيجي على مستوى الجروب نفسه
        // (availableAddOnOfferingList) أو جوه childGroups — زي parser السيرفر القديم (we_client.addons)
        val found = mutableListOf<JSONObject>()
        val shape = mutableListOf<String>()
        fun walk(v: Any?, depth: Int, path: String) {
            if (depth > 8) return
            when (v) {
                is JSONArray -> for (i in 0 until v.length()) walk(v.opt(i), depth + 1, path)
                is JSONObject -> {
                    if (v.has("offerId")) { found.add(v); return }
                    if (shape.size < 25) shape.add("$path{${keysOf(v).take(120)}}")
                    v.keys().forEach { k -> val x = v.opt(k); if (x is JSONObject || x is JSONArray) walk(x, depth + 1, "$path/$k") }
                }
            }
        }
        walk(j!!.opt("body"), 0, "")
        val seen = found.map { it.optString("offerEnName") }
        diag.add("offers", "count" to found.size, "names" to seen.joinToString(" | ").take(400),
            "offer_fields" to keysOf(found.firstOrNull()), "shape" to shape.joinToString(" ").take(450))
        // نفس طريقة المتصفح: الاسم المتسجل جزء من اسم الباقة عند WE
        // («Giga tank 2000 GB» ↔ «Giga tank 2000 GB - 30 days»). لازم باقة واحدة بس تطابق، والسعر بيتراجع بعدها.
        val want = name.trim().lowercase()
        val exact = found.filter { it.optString("offerEnName").trim().lowercase() == want }
        val match = exact.ifEmpty { found.filter { it.optString("offerEnName").trim().lowercase().startsWith(want) } }
        if (match.size > 1) throw DirectPre("فيه ${match.size} باقات اسمها بيبدأ بـ «$name» — اكتب الاسم كامل في الإعدادات")
        match.firstOrNull()?.let { off ->
            diag.add("offer-pick", "name" to off.optString("offerEnName"), "price" to off.optDouble("price", 0.0) / 10000.0)
            return Pair(off.optString("offerId"), off.optDouble("price", 0.0) / 10000.0)
        }
        throw DirectPre("مش لاقي باقة «$name» في قايمة الباقات")
    }

    /** طلب الشراء من الرصيد (مرة واحدة). رفض واضح = FlowError، مفيش رد واضح = Uncertain */
    fun buy(offerId: String) {
        if (subscriberId.isEmpty()) throw DirectPre("subscriberId مش موجود في رد تسجيل الدخول")
        val bean = JSONObject().put("subscriberId", subscriberId).put("offeringId", offerId).put("prodName", "")
            .put("operType", "1").put("effectType", "2").put("quantity", 1).put("primaryFlag", "N")
        val (st, j) = post("$BASE/cz/v1/business/orderCommitForSupplementaryOffer", JSONObject()
            .put("businessCode", "ChangeOffering").put("subscriberId", subscriberId).put("ownerType", "S")
            .put("orderInfo", JSONObject.NULL).put("subsProductBeanList", JSONArray().put(bean)).put("locale", "en-US"),
            "orderCommitForSupplementaryOffer", once = true)
        val h = j?.optJSONObject("header")
        val bret = j?.optJSONObject("body")?.optString("retCode").orEmpty()
        if (bret == INSUFFICIENT) throw FlowError("WE قال الرصيد مش كفاية")
        if (h == null) {
            diag.add("order-error", "status" to st, "error" to j?.optString("error"), "path" to j?.optString("path"),
                "message" to j?.optString("message")?.take(200), "sent" to JSONObject().put("businessCode", "ChangeOffering")
                    .put("ownerType", "S").put("orderInfo", "null").put("bean", bean.toString().replace(subscriberId, "<sub>")).toString())
            throw WeFlow.Uncertain("طلب شراء الباقة مارجعش رد واضح (status $st) — غالبًا اشترى. السيرفر هيتأكد من الجيجات")
        }
        if (h.optString("retCode") != "0") {
            val msg = h.optString("retMsg")
            throw FlowError("WE رفض شراء الباقة" + (if (msg.isNotEmpty() && !msg.all { it.isDigit() }) ": $msg" else "") + " (كود ${h.optString("retCode")})")
        }
        if (bret.isNotEmpty() && bret != "0") throw WeFlow.Uncertain("WE رد على الشراء بكود $bret — مش واضح اشترى ولا لأ")
    }
}
