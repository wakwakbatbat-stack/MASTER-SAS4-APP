package com.master.manager

import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.util.Base64
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.View
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * شاشة الشحن: موقع WE الحقيقي جوه البرنامج، بتظهر فوق شاشة القفل (من غير فتح الموبايل)،
 * وبتمشي نفس خطوات المدير: دخول ← (كابتشا) ← صفحة الإضافات ← Subscribe ← Confirm.
 * فيها زرار «وقف الشحن» على طول، وخانة كود الكابتشا لما تظهر.
 */
class ChargeActivity : Activity() {
    lateinit var web: WebView
    private lateinit var status: TextView
    private lateinit var capPanel: LinearLayout
    private lateinit var capImg: ImageView
    private lateinit var capInput: EditText
    val ui = Handler(Looper.getMainLooper())
    val localCode = LinkedBlockingQueue<String>()
    @Volatile var csrfHeaders: Map<String, String> = emptyMap()
    @Volatile var offsite = false
    @Volatile var otpMode = false   // وقت خطوة OTP بس: مسموح بصفحة تأكيد البنك (https)
    private var flowThread: Thread? = null
    @Volatile var hidden = false

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // خفي: المتصفح يشتغل من غير ما يظهر على الشاشة ولا ينوّر الموبايل (طلب المدير 2026-12-26).
        // بنخلي نافذة صغيرة شفافة في الركن — الـ WebView يفضل شغّال (الأكتفيتي resumed) من غير ما الصفحة تبان.
        hidden = ChargeJob.job?.optBoolean("hidden") == true
        if (hidden) {
            // الكابتشا محتاجة الشاشة تظهر — لو جت، بنطلّع النافذة مؤقتًا (showForCaptcha)
            window.setFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE, WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE)
            applyHidden(true)
        } else {
            // فوق شاشة القفل + الشاشة منورة طول الشحن
            if (Build.VERSION.SDK_INT >= 27) {
                setShowWhenLocked(true)
                setTurnScreenOn(true)
            } else {
                @Suppress("DEPRECATION")
                window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
            }
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            try { (getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).let { if (!it.isKeyguardSecure && Build.VERSION.SDK_INT >= 26) it.requestDismissKeyguard(this, null) } } catch (e: Exception) { }
        }

        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setBackgroundColor(Color.WHITE) }
        val bar = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(16, 16, 16, 8); gravity = Gravity.CENTER_VERTICAL }
        status = TextView(this).apply { text = "بجهّز الشحن…"; textSize = 13f; maxLines = 3 }
        val stopBtn = Button(this).apply {
            text = "وقف الشحن"
            setOnClickListener { askStop() }
        }
        bar.addView(status, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        bar.addView(stopBtn)
        root.addView(bar)

        capPanel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(16, 8, 16, 8); visibility = View.GONE
            setBackgroundColor(Color.parseColor("#FFF3E0"))
        }
        capPanel.addView(TextView(this).apply { text = "من فضلك ادخل بيانات الصورة التى امامك بدقة"; textSize = 14f })
        capImg = ImageView(this).apply { adjustViewBounds = true; minimumHeight = 120 }
        capPanel.addView(capImg)
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        capInput = EditText(this).apply { hint = "الكود"; inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS; isSingleLine = true }
        val send = Button(this).apply {
            text = "إرسال"
            setOnClickListener {
                val c = capInput.text.toString().trim()
                if (c.isNotEmpty()) { localCode.offer(c); capInput.setText(""); capPanel.visibility = View.GONE }
            }
        }
        row.addView(capInput, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(send)
        capPanel.addView(row)
        root.addView(capPanel)

        web = WebView(this)
        root.addView(web, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        if (Build.VERSION.SDK_INT >= 26) {
            root.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            window.decorView.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        }
        setContentView(root)

        // من غير «Google Password Manager» والاقتراحات — بتغطي الصفحة وتبلع اللمسات
        if (Build.VERSION.SDK_INT >= 26) web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        @Suppress("DEPRECATION")
        web.settings.saveFormData = false
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true
        @Suppress("DEPRECATION")
        web.settings.databaseEnabled = true
        web.settings.loadWithOverviewMode = true
        web.settings.useWideViewPort = true
        // «عرض الكمبيوتر» زي Desktop site في كروم: نفس شكل الموقع اللي خطوات الشحن اتاخدت منه
        web.settings.userAgentString = android.webkit.WebSettings.getDefaultUserAgent(this)
            .replace(Regex("\\(Linux; Android[^)]*\\)"), "(X11; Linux x86_64)").replace(" Mobile", "")
        web.settings.builtInZoomControls = true
        web.settings.displayZoomControls = false
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, true)
        // هيدرز جلسة الموقع: WebView مابيورّيش هيدرز طلبات fetch/XHR، فبنسجّلها من جوه الصفحة وقت ما الموقع نفسه
        // بيبعتها لـ api-my (من غير ما نغيّر أي طلب)
        try {
            if (androidx.webkit.WebViewFeature.isFeatureSupported(androidx.webkit.WebViewFeature.DOCUMENT_START_SCRIPT))
                androidx.webkit.WebViewCompat.addDocumentStartJavaScript(web, HEADER_HOOK, setOf("https://my.te.eg"))
        } catch (e: Exception) { }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (!request.isForMainFrame) return false
                if (WeFlow.hostOk(request.url.host)) return false
                if (otpMode && request.url.scheme == "https") { log("صفحة تأكيد البنك: ${request.url.host}"); return false }
                offsite = true
                log("الصفحة كانت رايحة لموقع برة WE (${request.url.host}) — منعتها")
                return true
            }

            override fun onPageFinished(view: WebView, url: String?) {
                view.evaluateJavascript(HEADER_HOOK, null)   // احتياطي لو الإضافة من أول الصفحة مش مدعومة
                desktopViewport(view)
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                desktopViewport(view)   // الموقع بيغيّر الصفحة من غير تحميل (#/...)
            }

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                // مابنعدّلش أي طلب — بس بناخد هيدرز جلسة الموقع (csrftoken) اللي الموقع نفسه بيبعتها لـ api-my
                if ((request.url.host ?: "") == "api-my.te.eg") {
                    val h = request.requestHeaders.mapKeys { it.key.lowercase() }
                    if (!h["csrftoken"].isNullOrEmpty()) {
                        csrfHeaders = h.filterKeys { it in setOf("csrftoken", "channelid", "isselfcare", "iscoporate", "ismobile", "languagecode", "accept") }
                    }
                }
                return null
            }
        }

        ChargeJob.started.countDown()
        try { (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).cancel(ChargeService.RUN_ID) } catch (e: Exception) { }
        ChargeStore.onLog = { line -> ui.post { status.text = line.substringAfter(' ').substringAfter(' ') } }
        val job = ChargeJob.job
        if (job == null || ChargeJob.finished()) { finish(); return }
        flowThread = Thread({
            val rep = try { WeFlow(this, job).run() } catch (e: Throwable) {
                JSONObject().put("ok", false).put("steps", JSONArray()).put("error", "حصل خطأ في شاشة الشحن (${e.javaClass.simpleName})")
            }
            ChargeJob.finish(rep)
            ui.postDelayed({ finish() }, 4000)
        }, "charge-flow").also { it.start() }
    }

    /** عرض الصفحة بعرض كمبيوتر (1280) — بيتصغّر على قد الشاشة */
    fun desktopViewport(v: WebView) {
        v.evaluateJavascript("""(function(){ var m = document.querySelector('meta[name=viewport]');
            if (!m) { m = document.createElement('meta'); m.name = 'viewport'; (document.head || document.documentElement).appendChild(m); }
            if (m.content !== 'width=1280') m.content = 'width=1280'; })()""", null)
    }

    private fun askStop() {
        android.app.AlertDialog.Builder(this).setTitle("وقف الشحن؟")
            .setMessage("الشحن هيقف قبل أي دفع. لو كان دفع خلاص، العملية دي مش هتتلغي.")
            .setPositiveButton("وقف") { _, _ ->
                ChargeJob.stop("المدير وقف الشحن من الموبايل")
                localCode.offer("")
                Thread {   // السيرفر كمان يعرف (عشان مايبعتش تنبيه فشل)
                    try {
                        Forwarder.send(applicationContext, getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE),
                            "/api/manager/agent/cancel", JSONObject())
                    } catch (e: Exception) { }
                }.start()
            }.setNegativeButton("لأ", null).show()
    }

    fun log(msg: String) = ChargeStore.log(applicationContext, msg)

    /** الوضع الخفي: نافذة 1×1 شفافة في الركن — الصفحة شغّالة من غير ما تبان ولا تنوّر الموبايل */
    fun applyHidden(on: Boolean) {
        ui.post {
            val lp = window.attributes
            if (on) {
                lp.width = 1; lp.height = 1; lp.x = 0; lp.y = 0
                lp.gravity = android.view.Gravity.TOP or android.view.Gravity.START
                lp.alpha = 0f; lp.dimAmount = 0f
                lp.flags = lp.flags or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
            } else {
                lp.width = WindowManager.LayoutParams.MATCH_PARENT; lp.height = WindowManager.LayoutParams.MATCH_PARENT
                lp.alpha = 1f
                if (Build.VERSION.SDK_INT >= 27) { setShowWhenLocked(true); setTurnScreenOn(true) }
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                window.clearFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE)
                try { (getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).let { if (!it.isKeyguardSecure && Build.VERSION.SDK_INT >= 26) it.requestDismissKeyguard(this, null) } } catch (e: Exception) { }
            }
            window.attributes = lp
        }
    }

    fun showCaptcha(png: ByteArray?) {
        ui.post {
            if (png == null) { capPanel.visibility = View.GONE; if (hidden) applyHidden(true); return@post }
            if (hidden) applyHidden(false)   // الكابتشا محتاجة المدير يشوفها ويكتبها
            capImg.setImageBitmap(BitmapFactory.decodeByteArray(png, 0, png.size))
            capPanel.visibility = View.VISIBLE
            capInput.requestFocus()
        }
    }

    override fun onBackPressed() { askStop() }

    override fun onDestroy() {
        ChargeStore.onLog = null
        if (!ChargeJob.finished()) ChargeJob.stop("شاشة الشحن اتقفلت")
        try { web.destroy() } catch (e: Exception) { }
        super.onDestroy()
    }
}

const val HEADER_HOOK = """(function(){ if (window.__wehook) return; window.__wehook = 1; window.__wel = window.__wel || [];
  var keep = ['csrftoken','channelid','isselfcare','iscoporate','ismobile','languagecode','accept'];
  function seen(url, h) { try { var u = new URL(String(url), location.href).href;
    if (!/busiservice|\/rest\//.test(u) || !/te\.eg$/.test(new URL(u).hostname)) return;
    var i = u.indexOf('/busiservice'); if (i > 0) window.__web = u.slice(0, i + 12);
    var x = new URL(u); window.__wel.push(x.hostname + x.pathname.slice(-60) + ' [' + Object.keys(h || {}).join(',') + ']');
    if (window.__wel.length > 12) window.__wel.shift(); var o = {};
    Object.keys(h || {}).forEach(function(k){ var l = k.toLowerCase(); if (keep.indexOf(l) >= 0) o[l] = String(h[k]); });
    if (o.csrftoken) window.__weh = o; } catch (e) {} }
  function tok(url, j) { try { if (String(url).indexOf('userAuthenticate') >= 0 && j && j.body && j.body.token) { window.__wet = String(j.body.token); var ac = (j.body.account && j.body.account.acctId) || (j.body.subscriber && j.body.subscriber.accountId) || '';
    try { sessionStorage.setItem('__wet', window.__wet); sessionStorage.setItem('__wea', String(ac)); } catch (e) {} } } catch (e) {} }
  // تشخيص: طلب شراء الباقة زي ما الموقع نفسه بيبعته (الهيدرز + الـ body — فيه أرقام المشترك والباقة بس)
  function cap(url, h, body, method) { try { if (String(url).indexOf('orderCommitForSupplementaryOffer') < 0) return;
    var o = {}; Object.keys(h || {}).forEach(function(k){ o[k] = /csrf|token|cookie|auth/i.test(k) ? '***' : String(h[k]).slice(0, 80); });
    window.__woc = JSON.stringify({m: method || 'POST', u: String(url).slice(0, 200), h: o, b: (typeof body === 'string' ? body.slice(0, 1500) : String(body).slice(0, 300)).replace(/("subscriberId"\s*:\s*")[^"]*/g, '$1<sub>')}); } catch (e) {} }
  // تشخيص: كل رد من WE (المسار + الحالة + retCode + retMsg) — من غير أي بيانات
  window.__wapi = window.__wapi || [];
  function api(url, st, txt) { try { if (!/busiservice|Captcha|pay/i.test(String(url))) return; var j = null; try { j = JSON.parse(txt); } catch (e) {}
    var h = (j && j.header) || {}, b = (j && j.body) || {};
    window.__wapi.push({t: Date.now(), p: String(url).split('?')[0].slice(-70), s: st, r: h.retCode || (j && j.status) || '',
      br: (b && typeof b === 'object' && !Array.isArray(b)) ? (b.retCode || '') : '', m: String(h.retMsg || b.retMsg || '').slice(0, 80)});
    if (window.__wapi.length > 120) window.__wapi.shift(); } catch (e) {} }
  var op = XMLHttpRequest.prototype.open, sh = XMLHttpRequest.prototype.setRequestHeader, sd = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function(m, u) { this.__u = u; this.__h = {}; return op.apply(this, arguments); };
  XMLHttpRequest.prototype.setRequestHeader = function(k, v) { try { this.__h[k] = v; } catch (e) {} return sh.apply(this, arguments); };
  XMLHttpRequest.prototype.send = function(b) { var x = this; seen(x.__u, x.__h); cap(x.__u, x.__h, b, 'XHR');
    if (String(x.__u).indexOf('orderCommitForSupplementaryOffer') >= 0) try { x.addEventListener('load', function(){ window.__wocr = x.status + ' ' + String(x.responseText || '').slice(0, 300); }); } catch (e) {}
    try { x.addEventListener('load', function(){ try { api(x.__u, x.status, x.responseType === 'json' ? JSON.stringify(x.response) : x.responseText); } catch (e) {}
      try { tok(x.__u, x.responseType === 'json' ? x.response : JSON.parse(x.responseText)); } catch (e) {} }); } catch (e) {}
    return sd.apply(this, arguments); };
  if (window.fetch) { var f = window.fetch; window.fetch = function(u, o) { var url = typeof u === 'string' ? u : (u && u.url);
    try { var h = (o && o.headers) || {}; if (h instanceof Headers) { var x = {}; h.forEach(function(v, k){ x[k] = v; }); h = x; } seen(url, h); cap(url, h, o && o.body, 'fetch'); } catch (e) {}
    var p = f.apply(this, arguments);
    try { p.then(function(r){ r.clone().text().then(function(t){ api(url, r.status, t); }).catch(function(){});
      if (String(url).indexOf('userAuthenticate') >= 0) r.clone().json().then(function(j){ tok(url, j); }).catch(function(){}); }).catch(function(){}); } catch (e) {}
    return p; }; }
})();"""

class FlowError(msg: String) : Exception(msg)
class StopFlow(msg: String) : Exception(msg)

/** خطوات الشحن على موقع WE — بتشتغل في thread لوحدها وبتكلم الصفحة على الـ UI thread */
class WeFlow(private val a: ChargeActivity, private val job: JSONObject) {
    private val ctx = a.applicationContext
    private val test = job.optBoolean("test")

    companion object {
        const val HOME = "https://my.te.eg/echannel/#/home"
        const val ADDONS = "https://my.te.eg/echannel/#/tomoreaddon"
        const val API = "https://api-my.te.eg/echannel/service/besapp/base/rest/busiservice"
        fun hostOk(h: String?): Boolean { val x = (h ?: "").lowercase(); return x == "te.eg" || x.endsWith(".te.eg") }

        // مساعدات جوه الصفحة (بتتحط مرة في كل صفحة)
        private const val HELPERS = """(function(){ if (window.__M) return; const M = {};
M.vis = e => { if (!e) return false; const r = e.getBoundingClientRect(); const s = getComputedStyle(e);
  return r.width > 0 && r.height > 0 && s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0'; };
M.loading = () => Array.from(document.querySelectorAll('.spinner,.loader,.loading,[class*=spinner],.loading-pulse,.adm-toast-mask,.adm-toast-main,.adm-mask,[class*=loading]')).some(M.vis);
M.q = s => { const e = document.querySelector(s); return M.vis(e) ? e : null; };
M.dialog = () => { const d = Array.from(document.querySelectorAll('.ant-modal-content,.ant-modal,[role=dialog],.adm-modal,.adm-center-popup-body'))
  .filter(x => M.vis(x) && /verification|enter code|ادخل الكود|التحقق/i.test(x.innerText || '')); return d[d.length - 1] || null; };
M.anyDialog = () => { const d = Array.from(document.querySelectorAll('[role=dialog],.ant-modal-content,.adm-modal,.adm-center-popup-body,.modal')).filter(M.vis); return d[d.length - 1] || null; };
M.covers = el => { if (!el) return null; const r = el.getBoundingClientRect(); const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
  if (!top || top === el || el.contains(top) || top.contains(el)) return null;
  // أعلى عنصر عند مكان الحقل مش الحقل ولا جواه → فيه حاجة مغطياه
  let n = top, depth = 0; while (n && depth < 6) { const s = getComputedStyle(n);
    if ((s.position === 'fixed' || s.position === 'absolute') && +s.zIndex >= 1) return n; n = n.parentElement; depth++; } return top; };
// بيقفل إعلانات/نوافذ منبثقة بزرار القفل بتاعها بس (مش بيوافق على أي حاجة)
M.closeAds = () => { let n = 0;
  const sels = ['.ant-modal-close','.adm-popup-close-icon','.adm-image-viewer-footer .adm-button',
    '[aria-label=Close]','[aria-label=close]','.popup-close','.close-btn','.ant-drawer-close','.ad-close','.close-icon'];
  for (const sel of sels) for (const b of document.querySelectorAll(sel)) if (M.vis(b)) { b.click(); n++; }
  // زراير نصها قفل/تخطي/لاحقًا بس (من غير «موافق» ولا «نعم» عشان مانوافقش على شروط)
  for (const b of document.querySelectorAll('button,[role=button],.ant-btn,a,span,i'))
    if (M.vis(b) && /^(close|skip|dismiss|no thanks|not now|later|×|✕|✖|x|إغلاق|اغلاق|تخطّي|تخطي|تخطى|لاحقًا|لاحقا|مش دلوقتي|لا شكرا)$/i.test((b.innerText || b.getAttribute('aria-label') || '').trim())) { b.click(); n++; }
  return n; };
M.btn = (root, re) => { const b = Array.from((root || document).querySelectorAll('button,[role=button],.ant-btn,.adm-button'))
  .filter(x => M.vis(x) && re.test((x.innerText || x.value || '').trim())); return b[b.length - 1] || null; };
M.offer = name => { let best = null, bl = 1e9; for (const el of document.querySelectorAll('div,li,section,article')) {
  const t = el.innerText || ''; if (t.length >= bl || t.indexOf(name) < 0) continue; if (!M.btn(el, /subscribe|اشترك/i)) continue; best = el; bl = t.length; } return best; };
M.setq = (el, v) => { const p = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(p, 'value').set.call(el, v); el.dispatchEvent(new Event('input', {bubbles: true}));
  el.dispatchEvent(new Event('change', {bubbles: true})); el.dispatchEvent(new Event('blur', {bubbles: true})); return el.value === v; };
M.set = (el, v) => { el.focus(); const p = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(p, 'value').set.call(el, v); el.dispatchEvent(new Event('input', {bubbles: true}));
  el.dispatchEvent(new Event('change', {bubbles: true})); return el.value === v; };
// كتابة حرف حرف بالأوامر (من غير كيبورد ولا إحداثيات) — صفحات البنك بتفعّل زرار التأكيد مع كل حرف keydown/input
M.typeInto = (el, text) => { if (!el) return false; el.scrollIntoView({block:'center'}); el.focus();
  const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  const setv = Object.getOwnPropertyDescriptor(proto, 'value').set;
  setv.call(el, ''); el.dispatchEvent(new Event('input', {bubbles:true}));
  for (const ch of String(text)) { const kc = 'Digit' + ch, key = ch;
    el.dispatchEvent(new KeyboardEvent('keydown', {bubbles:true, key:key, code:kc}));
    el.dispatchEvent(new KeyboardEvent('keypress', {bubbles:true, key:key, code:kc}));
    setv.call(el, el.value + ch); el.dispatchEvent(new Event('input', {bubbles:true}));
    el.dispatchEvent(new KeyboardEvent('keyup', {bubbles:true, key:key, code:kc})); }
  el.dispatchEvent(new Event('change', {bubbles:true})); el.dispatchEvent(new Event('blur', {bubbles:true}));
  return el.value === String(text); };
M.rect = el => { if (!el) return null; el.scrollIntoView({block: 'center', inline: 'center'}); const r = el.getBoundingClientRect();
  const vv = window.visualViewport; const vw = vv ? vv.width : window.innerWidth; const vh = vv ? vv.height : window.innerHeight;
  const cx = r.left + r.width / 2; let cy = r.top + r.height / 2;
  // لو مركز العنصر تحت الكيبورد (بره الشاشة المرئية) نجرب نقطة جواه لسه ظاهرة
  const off = cy > vh - 2 || cy < 0 || r.bottom <= 0 || r.top >= vh;
  if (cy > vh - 2) cy = Math.max(r.top + 2, vh - 3);
  const top = document.elementFromPoint(cx, cy);
  return {x: cx, y: cy, l: r.left, t: r.top, w: r.width, h: r.height, iw: window.innerWidth, vw: vw, vh: vh, off: off,
          hit: !!top && (el === top || el.contains(top) || top.contains(el)),
          dis: !!(el.disabled || el.getAttribute('aria-disabled') === 'true' || /disabled/.test(el.className || ''))}; };
M.typeSel = () => { const i = document.querySelector('#login_input_type_01'); if (!i) return null;
  const s = i.closest('.ant-select'); return (s && (s.querySelector('.ant-select-selector') || s)) || i; };
// فتح/اختيار عنصر من غير إحداثيات (للقوائم المنسدلة اللي بتبقى تحت الكيبورد): بنبعت أحداث الماوس زي اللمسة
M.fire = el => { if (!el) return false; el.scrollIntoView({block:'center'});
  const r = el.getBoundingClientRect(); const x = r.left + r.width/2, y = r.top + r.height/2;
  for (const t of ['pointerdown','mousedown','pointerup','mouseup','click']) {
    el.dispatchEvent(new MouseEvent(t, {bubbles:true, cancelable:true, view:window, clientX:x, clientY:y})); }
  return true; };
M.pickType = () => { const sel = M.typeSel(); if (!sel) return 'no-select'; M.fire(sel);
  return 'opened'; };
M.pickOpt = txt => { const o = Array.from(document.querySelectorAll('.ant-select-item-option,.ant-select-item,[role=option]'))
  .filter(e => M.vis(e) && (e.innerText||'').trim() === txt).pop(); if (!o) return 'no-option'; M.fire(o); return 'picked'; };
window.__M = M; })();"""
    }

    private fun log(m: String) { a.log(m); try { diag.add("log", "msg" to m) } catch (e: Exception) { } }

    // ------------------------------------------------------------------ الطريقتين: مباشر (طلبات WE) أو المتصفح
    val diag = ChargeDiag()
    // طلب المدير 2026-12-26: الشحن بالمتصفح بس (الطريقة المباشرة اتشالت من الاختيارات)
    private val payMode = "browser"
    private var direct: WeDirect? = null
    private var browserReady = false
    private var weNumber = ""
    private var wePass = ""
    private var cap: Captcha? = null
    var modeUsed = "browser"; private set

    private fun browserLogin() {
        if (browserReady) return
        login(weNumber, wePass, cap!!)
        cap!!.done(true)
        browserReady = true
    }

    /** نفّذ بالطريقة المباشرة؛ لو فشلت **قبل أي دفع/شراء** وطريقة الشحن «تلقائي» → نفس الخطوة بالمتصفح */
    private fun <T> viaMode(what: String, directOp: (WeDirect) -> T, browserOp: () -> T): T {
        val d = direct ?: return browserOp()
        try { return directOp(d) } catch (e: DirectPre) {
            diag.add("fallback", "at" to what, "why" to e.message)
            if (payMode != "auto") throw FlowError("الطريقة المباشرة: ${e.message} — مادفعتش حاجة")
            log("المباشر وقف عند «$what»: ${e.message} — هكمّل بالمتصفح (مادفعتش حاجة)")
            direct = null; modeUsed = "auto→browser"
            browserLogin()
            return browserOp()
        }
    }

    // ------------------------------------------------------------------ أدوات
    private fun checkStop() { ChargeJob.stopReason?.let { throw StopFlow(it) } }

    private fun pause(ms: Long) {
        var left = ms
        while (left > 0) { checkStop(); Thread.sleep(minOf(left, 500L)); left -= 500 }
    }

    /** JS على الـ UI thread — بيرجّع النتيجة كـ JSON نصي */
    private fun js(code: String, timeoutMs: Long = 15000): String? {
        val out = AtomicReference<String?>(null)
        val latch = CountDownLatch(1)
        a.ui.post {
            try {
                a.web.evaluateJavascript("$HELPERS\n(function(){ try { return ($code); } catch (e) { return null; } })()") { v ->
                    out.set(v); latch.countDown()
                }
            } catch (e: Exception) { latch.countDown() }
        }
        latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        val v = out.get()
        return if (v == null || v == "null") null else v
    }

    private fun jsBool(code: String) = js("!!($code)") == "true"

    private fun jsStr(code: String): String {
        val v = js("String($code)") ?: return ""
        return try { JSONArray("[$v]").getString(0) } catch (e: Exception) { "" }
    }

    private fun q(s: String) = JSONObject.quote(s)

    private fun waitFor(timeoutMs: Long, cond: () -> Boolean): Boolean {
        val end = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < end) {
            checkStop()
            if (cond()) return true
            Thread.sleep(700)
        }
        return false
    }

    private fun load(url: String) {
        if (a.offsite) a.offsite = false
        log("بفتح ${url.substringAfter("://").take(80)}")
        a.ui.post { a.web.loadUrl(url) }
        pause(1500)
        settle()
    }

    /** تحميل كامل: الصفحة خلصت + علامة التحميل بتاعة الموقع اختفت */
    private fun settle(extra: Long = 2000) {
        waitFor(60000) { jsStr("document.readyState") == "complete" }
        if (!waitFor(60000) { js("__M.loading()") == "false" }) log("شاشة التحميل بتاعة الموقع فضلت ظاهرة أكتر من دقيقة")
        pause(extra)
        val host = jsStr("location.hostname")
        if (a.offsite || (host.isNotEmpty() && !hostOk(host))) throw FlowError("الصفحة مش على موقع WE — مش هكمّل")
    }

    /** يقفل الإعلانات/النوافذ المنبثقة اللي بتغطي الصفحة (بزرار القفل بس) — موقع WE بيطلّع إعلان على الدخول */
    private fun dismissPopups(): Boolean {
        var closed = false
        for (i in 0 until 3) {
            val n = try { (jsStr("__M.closeAds()")).toIntOrNull() ?: 0 } catch (e: Exception) { 0 }
            if (n <= 0) break
            closed = true
            log("قفلت $n نافذة/إعلان على الصفحة")
            pause(1200)
        }
        return closed
    }

    /** لمسة حقيقية على العنصر (زي صباع المدير) */
    private fun tap(el: String, what: String, jsFallback: Boolean = false) {
        checkStop()
        if (!waitFor(30000) { jsBool("__M.vis($el)") }) throw FlowError("مش لاقي $what في الصفحة")
        hideKeyboard()
        blurActive()
        var o = JSONObject()
        var tries = 0
        while (true) {
            js("JSON.stringify(__M.rect($el))")
            pause(600)
            o = JSONObject(js("__M.rect($el)") ?: throw FlowError("مش لاقي $what في الصفحة"))
            if (o.optBoolean("hit")) break
            if (++tries >= 5) {
                if (o.optBoolean("off")) {
                    if (jsFallback) { log("$what تحت الكيبورد — بدوس عليه بالأوامر"); jsStr("__M.fire($el)"); return }
                    throw FlowError("$what تحت الكيبورد ومش ظاهر — جرّبت أقفله ومانفعش")
                }
                throw FlowError("فيه حاجة مغطية $what — مش هدوس على حاجة غلط")
            }
            // مش ظاهر: غالبًا الكيبورد مفتوح أو لسه مش في مكانه → نقفل الكيبورد ونعمل blur وننزّله في النص
            hideKeyboard(); blurActive()
            js("(function(){var e=$el; if(e){e.scrollIntoView({block:'center'});}})()")
            if (tries == 2 || tries == 3) dismissPopups()   // لو كان فعلًا إعلان
            pause(1500)
        }
        val done = CountDownLatch(1)
        a.ui.post {
            try {
                val scale = a.web.width.toFloat() / o.optDouble("iw", 1.0).toFloat().coerceAtLeast(1f)
                val x = o.optDouble("x").toFloat() * scale
                val y = o.optDouble("y").toFloat() * scale
                val t = SystemClock.uptimeMillis()
                val down = MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, x, y, 0)
                val up = MotionEvent.obtain(t, t + 90, MotionEvent.ACTION_UP, x, y, 0)
                a.web.dispatchTouchEvent(down)
                a.web.dispatchTouchEvent(up)
                down.recycle(); up.recycle()
            } finally { done.countDown() }
        }
        done.await(5, TimeUnit.SECONDS)
        pause(700)
        log("دست $what ← ${here()}")
    }

    /** مكان الصفحة دلوقتي (من غير query) — للسجل */
    private fun here(): String = jsStr("location.hostname + location.pathname + location.hash").take(90)

    /** يشيل التركيز من أي خانة مكتوبة — عشان الكيبورد ينزل والعنصر يظهر */
    private fun blurActive() {
        js("(function(){var a=document.activeElement; if(a && a.blur) a.blur();})()")
        pause(300)
    }

    private fun hideKeyboard() {
        val l = CountDownLatch(1)
        a.ui.post {
            try {
                (a.getSystemService(Context.INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager)
                    .hideSoftInputFromWindow(a.web.windowToken, 0)
                a.web.clearFocus()
            } catch (e: Exception) { }
            l.countDown()
        }
        l.await(3, TimeUnit.SECONDS)
        pause(500)
    }

    /** كتابة حقيقية حرف حرف (زي الكيبورد) — صفحات البنك بتفعّل زرار التأكيد مع كل حرف */
    private fun typeKeys(el: String, text: String) {
        tap(el, "خانة كود البنك")
        js("(function(e){ if (e) { e.focus(); e.value = ''; } return 1; })($el)")
        for (ch in text) {
            val kc = if (ch in '0'..'9') KeyEvent.KEYCODE_0 + (ch - '0') else continue
            val l = CountDownLatch(1)
            a.ui.post {
                a.web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, kc))
                a.web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, kc))
                l.countDown()
            }
            l.await(2, TimeUnit.SECONDS)
            Thread.sleep(150)
        }
        pause(600)
        hideKeyboard()
    }

    /** كتابة من غير لمس الخانة — اقتراحات الباسوردات المحفوظة بتطلع مع اللمسة/التركيز */
    private fun fill(el: String, value: String, what: String) {
        checkStop()
        if (!waitFor(30000) { jsBool("__M.vis($el)") }) throw FlowError("مش لاقي $what في الصفحة")
        if (js("__M.setq($el, ${q(value)})") != "true") { pause(500); js("__M.setq($el, ${q(value)})") }
        pause(500)
        if (jsStr("($el || {}).value || ''") != value) { log("$what: الكتابة من غير لمس ماتسجلتش — بكتب باللمس"); type(el, value, what) }
        else log("كتبت $what ← ${here()}")
    }

    private fun type(el: String, value: String, what: String) {
        tap(el, what)
        if (js("__M.set($el, ${q(value)})") != "true") {
            pause(500)
            js("__M.set($el, ${q(value)})")
        }
        pause(500)
    }

    /** صورة جزء من الشاشة (إحداثيات الصفحة) أو الصفحة كلها */
    private fun capture(rect: JSONObject?, margin: Int = 0, maxW: Int = 0): ByteArray? {
        val latch = CountDownLatch(1)
        val out = AtomicReference<ByteArray?>(null)
        a.ui.post {
            try {
                val loc = IntArray(2); a.web.getLocationInWindow(loc)
                val src = if (rect == null) Rect(loc[0], loc[1], loc[0] + a.web.width, loc[1] + a.web.height) else {
                    val s = a.web.width.toFloat() / rect.optDouble("iw", 1.0).toFloat().coerceAtLeast(1f)
                    Rect((loc[0] + rect.optDouble("l") * s - margin).toInt().coerceAtLeast(loc[0]),
                        (loc[1] + rect.optDouble("t") * s - margin).toInt().coerceAtLeast(loc[1]),
                        (loc[0] + (rect.optDouble("l") + rect.optDouble("w")) * s + margin).toInt().coerceAtMost(loc[0] + a.web.width),
                        (loc[1] + (rect.optDouble("t") + rect.optDouble("h")) * s + margin).toInt().coerceAtMost(loc[1] + a.web.height))
                }
                if (src.width() <= 0 || src.height() <= 0) { latch.countDown(); return@post }
                val bmp = Bitmap.createBitmap(src.width(), src.height(), Bitmap.Config.ARGB_8888)
                val done = { b: Bitmap ->
                    var bb = b
                    if (maxW > 0 && bb.width > maxW) bb = Bitmap.createScaledBitmap(bb, maxW, bb.height * maxW / bb.width, true)
                    val os = ByteArrayOutputStream()
                    if (rect == null) bb.compress(Bitmap.CompressFormat.JPEG, 70, os) else bb.compress(Bitmap.CompressFormat.PNG, 100, os)
                    out.set(os.toByteArray())
                    latch.countDown()
                }
                if (Build.VERSION.SDK_INT >= 26) {
                    PixelCopy.request(a.window, src, bmp, { res ->
                        if (res == PixelCopy.SUCCESS) done(bmp) else latch.countDown()
                    }, a.ui)
                } else {
                    val full = Bitmap.createBitmap(a.web.width, a.web.height, Bitmap.Config.ARGB_8888)
                    a.web.draw(android.graphics.Canvas(full))
                    done(Bitmap.createBitmap(full, src.left - loc[0], src.top - loc[1], src.width(), src.height()))
                }
            } catch (e: Exception) { latch.countDown() }
        }
        latch.await(10, TimeUnit.SECONDS)
        return out.get()
    }

    private fun shot(): String? = capture(null, 0, 720)?.let { "data:image/jpeg;base64," + Base64.encodeToString(it, Base64.NO_WRAP) }

    // ------------------------------------------------------------------ الشحن بالترتيب
    fun run(): JSONObject {
        diag.add("start", "mode" to payMode, "kind" to job.optString("kind"), "test" to test, "app" to (try {
            ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName } catch (e: Exception) { "?" }))
        var res: JSONObject? = null
        try {
            res = runInner()
            res.put("mode", modeUsed)
            return res
        } finally {
            if (browserReady) try {
                val arr = JSONArray(jsStr("JSON.stringify(window.__wapi || [])").ifEmpty { "[]" })
                for (i in 0 until arr.length()) { val o = arr.getJSONObject(i)
                    diag.add("site-api", "path" to o.optString("p"), "status" to o.optString("s"), "ret" to o.optString("r"),
                        "body_ret" to o.optString("br").ifEmpty { null }, "msg" to o.optString("m").ifEmpty { null }) }
            } catch (e: Exception) { }
            diag.add("end", "ok" to res?.optBoolean("ok"), "used" to modeUsed, "error" to res?.optString("error")?.take(200))
            diag.flush(ctx, job.optString("id"), modeUsed, res?.optBoolean("ok") == true)
        }
    }

    private fun runInner(): JSONObject {
        val steps = JSONArray()
        val topups = JSONArray()
        var shotData: String? = null
        val name = job.optString("offer_name")
        val price = job.optDouble("offer_price", 0.0)
        val number = job.optString("we_number")
        try {
            if (job.optBoolean("stop")) throw StopFlow("المدير وقف الشحن")
            if (number.isEmpty()) throw FlowError("رقم خط WE مش متسجل على السيرفر")
            val pass = ChargeStore.wePassword(ctx)
            if (pass.isEmpty()) throw FlowError("باسورد حساب WE مش متسجل على موبايل الشحن")
            val cap = Captcha()
            this.cap = cap; weNumber = number; wePass = pass
            if (payMode == "direct" || payMode == "auto") {
                val d = WeDirect(ctx, diag, { log(it) }, { checkStop() })
                try {
                    d.login(number, pass) { png, wrong -> cap.ask(png, wrong) }
                    cap.done(true)
                    direct = d; modeUsed = "direct"
                } catch (e: DirectPre) {
                    diag.add("fallback", "at" to "login", "why" to e.message)
                    if (payMode == "direct") throw FlowError("الدخول المباشر على WE فشل: ${e.message}")
                    log("الدخول المباشر فشل: ${e.message} — هدخل بالمتصفح"); modeUsed = "auto→browser"
                }
            }
            if (direct == null) browserLogin()
            job.optJSONObject("topup")?.let { return runTopup(number, it, steps) }
            val order = job.optJSONArray("pay_order") ?: JSONArray().put("balance")
            for (i in 0 until order.length()) {
                val method = order.optString(i)
                try {
                    checkStop()
                    val info = ChargeApi.call(ctx, "POST", "/api/agent/we-refresh", null, 90000)
                    var bal = info.optDouble("balance", 0.0)
                    log("الرصيد الحالي على حساب WE: ${fmt(bal)} جنيه (الباقة بـ ${fmt(price)})")
                    if (bal >= price) {
                        // الرصيد بقى كفاية (يمكن من خصم كارت اتأخر) → نشتري على طول من غير أي دفع
                        if (method != "balance") log("الرصيد بقى كفاية — مش محتاج أدفع بالكارت، هشتري الباقة على طول")
                        val (msg, s) = doBuy(name, price, test)
                        shotData = s
                        steps.put(JSONObject().put("method", "balance").put("ok", true).put("reason", msg))
                        return JSONObject().put("ok", true).put("method", "balance").put("steps", steps).put("card_topups", topups).put("screenshot", shotData)
                    }
                    if (method == "balance")
                        throw FlowError("الرصيد غير كافي (${fmt(bal)} جنيه والباقة بـ ${fmt(price)})")
                    val card = ChargeStore.card(ctx, method) ?: throw FlowError("الكارت ده مش متسجل على موبايل الشحن")
                    val need = maxOf(0.0, price - bal)
                    val gross = if (need > 0) Math.ceil(need * 1.14) + 1 else 0.0
                    val allow = job.optJSONObject("card_allow")?.let { if (it.has(method) && !it.isNull(method)) it.optDouble(method) else null }
                    if (allow != null && gross > allow) throw FlowError("المبلغ المطلوب ${fmt(gross)} جنيه أكبر من المسموح للكارت ده الشهر ده (${fmt(allow)})")
                    if (gross > 0) {
                        val tokId = findToken(card.optString("last4"))
                            ?: throw FlowError("مش لاقي كارت ينتهي بـ ${card.optString("last4")} في الكروت المسجلة على WE")
                        if (test) {
                            // التجربة كمان بتتأكد إن جلسة الدفع جاهزة (من غير ما تدفع)
                            // المباشر: قايمة الكروت اتقرت فعلًا في findToken فوق — مفيش لازمة نقراها تاني
                            if (direct == null) checkPayPath()
                            log("تجربة: جلسة الدفع جاهزة ✓ (اختبار قايمة الكروت نجح)")
                            steps.put(JSONObject().put("method", method).put("ok", true).put("reason", "تجربة: كان هيشحن ${fmt(gross)} جنيه من الكارت ده (مادفعش)"))
                            val (_, s) = doBuy(name, price, true)
                            return JSONObject().put("ok", true).put("method", method).put("steps", steps).put("card_topups", JSONArray()).put("screenshot", s)
                        }
                        val cvv = ChargeStore.cvv(ctx, method)
                        if (cvv.isEmpty()) throw FlowError("الـ CVV بتاع الكارت ده مش متسجل على الموبايل")
                        checkStop()
                        // محاولة واحدة بس للكارت ده — وبعدها (نجحت أو فشلت) نتأكد من الرصيد على حساب WE نفسه
                        var payErr: String? = null
                        var clearReject = false
                        try {
                            val tx = doPay(number, tokId, gross, cvv, card.optString("last4"))
                            log("اتبعت طلب دفع ${fmt(gross)} جنيه من ${card.optString("label").ifEmpty { method }} (عملية $tx) — بتأكد من الرصيد")
                        } catch (e: Uncertain) {
                            payErr = e.message; log("$method: ${e.message}")
                        } catch (e: FlowError) {
                            payErr = e.message; clearReject = true; log("$method: ${e.message}")
                        }
                        val polls = if (clearReject) 2 else 12          // رفض واضح: 30 ثانية — غير كده: 3 دقايق
                        var now = bal
                        for (w in 0 until polls) {
                            pause(15000)
                            now = weBalanceRetry(bal)
                            if (now > bal + 0.5 && (now >= price || payErr != null)) break
                        }
                        if (now <= bal + 0.5) {
                            // الرصيد ماتغيرش = الكارت ده ماخصمش → الكارت اللي بعده في الترتيب
                            throw FlowError((payErr ?: "الدفع اتقبل بس الرصيد مازادش خلال 3 دقايق") + " — الرصيد ماتغيرش (${fmt(now)}) فهجرب الكارت اللي بعده")
                        }
                        topups.put(JSONObject().put("slot", method).put("amount", gross))
                        log("الرصيد زاد من ${fmt(bal)} لـ ${fmt(now)} ✓")
                        if (now < price) {
                            // اتخصم بس الرصيد لسه ناقص — الكارت اللي بعده يكمّل الفرق بس
                            throw FlowError("الكارت اتخصم والرصيد بقى ${fmt(now)} — لسه ناقص ${fmt(price - now)}، هكمّل من الكارت اللي بعده")
                        }
                    }
                    val s = try { doBuy(name, price, false).second } catch (e: FlowError) {
                        // مفيش شحن رصيد حصل في الأمر ده (الرصيد كان كفاية من الأول) → فشل عادي، مش «مش متأكد»
                        if (topups.length() == 0) throw e
                        // الرصيد بقى كفاية — مفيش لازمة لأي كارت تاني؛ نوقف ونبلّغ
                        throw Uncertain("الرصيد بقى كفاية بس شراء الباقة ماكملش: ${e.message}")
                    }
                    shotData = s
                    steps.put(JSONObject().put("method", method).put("ok", true).put("reason", "اتشحن الرصيد ${fmt(gross)} جنيه واتشحنت الباقة"))
                    return JSONObject().put("ok", true).put("method", method).put("steps", steps).put("card_topups", topups).put("screenshot", shotData)
                } catch (e: Uncertain) {
                    log("$method: ${e.message}")
                    steps.put(JSONObject().put("method", method).put("ok", false).put("reason", e.message))
                    return JSONObject().put("ok", false).put("steps", steps).put("card_topups", topups).put("screenshot", shot())
                        .put("error", "⚠️ " + e.message + " — وقفت ومجربتش أي كارت تاني")
                        .put("maybe", (e.message ?: "").contains("Confirm")).put("method", method)
                } catch (e: FlowError) {
                    log("$method: ${e.message}")
                    steps.put(JSONObject().put("method", method).put("ok", false).put("reason", e.message))
                    shotData = shot()
                }
            }
            return JSONObject().put("ok", false).put("steps", steps).put("card_topups", topups).put("screenshot", shotData).put("error", "كل طرق الدفع فشلت")
        } catch (e: StopFlow) {
            log("اتوقف: ${e.message}")
            return JSONObject().put("ok", false).put("steps", steps).put("card_topups", topups).put("error", "اتوقف: ${e.message}")
        } catch (e: Exception) {
            log("خطأ: ${e.message ?: e.javaClass.simpleName}")
            return JSONObject().put("ok", false).put("steps", steps).put("card_topups", topups).put("screenshot", shot())
                .put("error", if (e is FlowError) e.message else "حصل خطأ في الشحن على الموبايل (${e.message ?: e.javaClass.simpleName})")
        }
    }

    /** «اشحن الرصيد بالفيزا» من برنامج المدير: مبلغ محدد من كارت محدد — والنتيجة من رصيد WE نفسه */
    private fun runTopup(number: String, t: JSONObject, steps: JSONArray): JSONObject {
        val amount = t.optDouble("amount", 0.0)
        val slot = t.optString("slot")
        val card = ChargeStore.card(ctx, slot) ?: throw FlowError("الكارت ده مش متسجل على موبايل الشحن")
        val label = card.optString("label").ifEmpty { slot }
        val tokId = findToken(card.optString("last4")) ?: throw FlowError("مش لاقي كارت ينتهي بـ ${card.optString("last4")} في كروت WE")
        val cvv = ChargeStore.cvv(ctx, slot)
        if (cvv.isEmpty()) throw FlowError("الـ CVV بتاع الكارت ده مش متسجل على الموبايل")
        val bal = ChargeApi.call(ctx, "POST", "/api/agent/we-refresh", null, 90000).optDouble("balance", 0.0)
        log("شحن رصيد ${fmt(amount)} جنيه من $label (الرصيد دلوقتي ${fmt(bal)})")
        var payErr: String? = null
        try { doPay(number, tokId, amount, cvv, card.optString("last4")) }
        catch (e: Uncertain) { payErr = e.message } catch (e: FlowError) { payErr = e.message }
        var now = bal
        for (w in 0 until 12) {
            pause(15000)
            now = ChargeApi.call(ctx, "POST", "/api/agent/we-refresh", null, 90000).optDouble("balance", bal)
            if (now > bal + 0.5) break
        }
        if (now > bal + 0.5) {
            steps.put(JSONObject().put("method", slot).put("ok", true).put("reason", "الرصيد زاد من ${fmt(bal)} لـ ${fmt(now)}"))
            return JSONObject().put("ok", true).put("method", slot).put("steps", steps)
                .put("card_topups", JSONArray().put(JSONObject().put("slot", slot).put("amount", amount)))
        }
        steps.put(JSONObject().put("method", slot).put("ok", false).put("reason", (payErr ?: "الدفع اتبعت") + " — الرصيد ماتغيرش (${fmt(now)})"))
        return JSONObject().put("ok", false).put("steps", steps).put("card_topups", JSONArray()).put("screenshot", shot())
            .put("error", "الرصيد ماتغيرش — مفيش خصم غالبًا")
    }

    // ------------------------------------------------------------------ عمليات بالطريقتين
    private fun findToken(last4: String): String? = viaMode("قايمة الكروت", { it.tokenFor(last4) }, {
        val lst = ChargeApi.call(ctx, "GET", "/api/agent/cards", null, 60000).optJSONArray("cards") ?: JSONArray()
        var tok: String? = null
        for (k in 0 until lst.length()) {
            val c = lst.getJSONObject(k)
            if (c.optString("last4") == last4 && !c.optBoolean("expired")) { tok = c.optString("id"); break }
        }
        tok
    })

    /** الدفع: المباشر بيبعت الطلب مرة واحدة؛ لو البنك طلب OTP صفحة البنك بتفتح في المتصفح (نفس bankOtp) */
    private fun doPay(number: String, tokenId: String, amount: Double, cvv: String, last4: String): String {
        val d = direct ?: return cardTopup(number, tokenId, amount, cvv, last4)
        checkStop()
        val b = d.pay(number, tokenId, amount, cvv)      // من هنا مفيش رجوع للمتصفح (الطلب اتبعت)
        if (b.optBoolean("needValidateFlag")) {
            diag.add("bank", "via" to "webview")
            bankOtp(b, amount, last4)
            return b.optString("transactionId").ifEmpty { "OTP" }
        }
        return b.optString("transactionId")
    }

    /** شراء الباقة: المباشر يدوّر عليها بالاسم ويتأكد من السعر قبل ما يشتري */
    private fun doBuy(name: String, price: Double, test: Boolean): Pair<String, String?> {
        if (direct == null) return buyAddon(name, price, test)
        val found = viaMode("قايمة الباقات", { Pair(it.findOffer(weNumber, name), true) }, { Pair(Pair("", 0.0), false) })
        if (!found.second) return buyAddon(name, price, test)       // رجعنا للمتصفح
        val (offerId, p) = found.first
        if (Math.abs(p - price) > 0.01) throw FlowError("سعر «$name» عند WE ${fmt(p)} جنيه مش ${fmt(price)} — مش هشتري")
        log("الباقة «$name» موجودة بـ ${fmt(p)} جنيه ✓")
        if (test) return Pair("تجربة (مباشر): الباقة والسعر اتأكدوا — مااشتريتش", null)
        // الشراء نفسه بالمتصفح دايمًا: طلب الموقع الحقيقي (site-order 2026-12-26) بيتبعت معاه هيدرز توقيع
        // (deviceId, x-client-time, reqHeaderSign, reqBodySign, whiteReq*Sign) بيعملها كود الموقع نفسه.
        // من غيرها WE بيرد 500. مش هنقلّد التوقيع ده من برة الموقع — ده التفاف على حماية WE — فالشراء بيتعمل
        // من صفحة الموقع نفسها، والطريقة المباشرة بتفضل للدخول والكروت والدفع (دول شغالين من غير توقيع).
        checkStop()
        log("الشراء هيتعمل من صفحة الموقع (WE بيطلب توقيع الموقع على طلب الشراء)")
        diag.add("buy-via", "how" to "browser", "why" to "orderCommit needs site-signed headers")
        browserLogin()
        return buyAddon(name, price, false)
    }

    private fun fmt(d: Double) = if (d == Math.floor(d)) d.toLong().toString() else String.format(java.util.Locale.US, "%.2f", d)

    // ------------------------------------------------------------------ الكابتشا: الشاشة + تيليجرام (أول رد)
    inner class Captcha {
        private var lastId: String? = null

        fun ask(png: ByteArray, wrong: Boolean): String {
            lastId?.let { if (wrong) try { ChargeApi.call(ctx, "POST", "/api/agent/captcha/$it/result", JSONObject().put("ok", false), 60000) } catch (e: Exception) { } }
            a.showCaptcha(png)
            a.localCode.clear()
            val data = "data:image/jpeg;base64," + Base64.encodeToString(forTelegram(png), Base64.NO_WRAP)
            val cid = try {
                ChargeApi.call(ctx, "POST", "/api/agent/captcha", JSONObject().put("image", data).put("wrong", wrong), 90000).optString("id")
            } catch (e: Exception) { log("مقدرتش أبعت الكابتشا على تيليجرام: ${e.message} — اكتبها على الشاشة"); "" }
            lastId = cid.ifEmpty { null }
            log("الكابتشا ظهرت — اكتب الكود على الشاشة أو رد على تيليجرام")
            val poller = if (cid.isEmpty()) null else Thread {
                while (!Thread.currentThread().isInterrupted) {
                    try {
                        val r = ChargeApi.call(ctx, "GET", "/api/agent/captcha/$cid?wait=25", null, 40000)
                        when (r.optString("status")) {
                            "answered" -> { a.localCode.offer(r.optString("code")); return@Thread }
                            "gone" -> return@Thread
                        }
                    } catch (e: Exception) { try { Thread.sleep(10000) } catch (x: InterruptedException) { return@Thread } }
                }
            }.also { it.start() }
            try {
                val end = SystemClock.elapsedRealtime() + 30 * 60_000L
                while (SystemClock.elapsedRealtime() < end) {
                    checkStop()
                    val c = a.localCode.poll(1, TimeUnit.SECONDS) ?: continue
                    if (c.isNotBlank()) { a.showCaptcha(null); return c.trim() }
                }
                throw FlowError("محدش كتب كود الكابتشا خلال 30 دقيقة")
            } finally {
                poller?.interrupt()
            }
        }

        /** تيليجرام بيقص الصور العريضة جدًا في المعاينة (الكابتشا كانت بتتقص من الشمال):
         *  نكبّر الصورة ×2 ونحطها في نص خلفية بيضا بنسبة 4:3 تقريبًا — من غير ما نغيّر الصورة نفسها. */
        private fun forTelegram(src: ByteArray): ByteArray = try {
            val b = android.graphics.BitmapFactory.decodeByteArray(src, 0, src.size) ?: throw Exception("decode")
            val sc = if (b.width < 500) 2f else 1f
            val w = (b.width * sc).toInt(); val h = (b.height * sc).toInt()
            val cw = w + 80; val ch = maxOf(h + 80, (cw * 0.75f).toInt())
            val out = android.graphics.Bitmap.createBitmap(cw, ch, android.graphics.Bitmap.Config.ARGB_8888)
            val c = android.graphics.Canvas(out)
            c.drawColor(android.graphics.Color.WHITE)
            val dst = android.graphics.Rect((cw - w) / 2, (ch - h) / 2, (cw - w) / 2 + w, (ch - h) / 2 + h)
            c.drawBitmap(b, null, dst, android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG))
            val bo = java.io.ByteArrayOutputStream()
            out.compress(android.graphics.Bitmap.CompressFormat.JPEG, 92, bo)
            bo.toByteArray()
        } catch (e: Exception) { src }

        fun done(ok: Boolean) {
            lastId?.let { try { ChargeApi.call(ctx, "POST", "/api/agent/captcha/$it/result", JSONObject().put("ok", ok), 60000) } catch (e: Exception) { } }
            lastId = null
        }
    }

    // ------------------------------------------------------------------ تسجيل الدخول
    private val LOGIN = "__M.q('#login_loginid_input_01')"

    /** اختيار «Internet» في نوع الخدمة من غير إحداثيات (الخانة بتبقى تحت الكيبورد على شاشات صغيرة) */
    private fun selectServiceType() {
        if (!waitFor(15000) { jsBool("__M.typeSel()") }) throw FlowError("مش لاقي خانة نوع الخدمة")
        for (i in 0 until 4) {
            checkStop(); blurActive(); hideKeyboard()
            jsStr("__M.pickType()")
            pause(900)
            val r = jsStr("__M.pickOpt('Internet')")
            diag.add("svc-pick", "try" to i, "r" to r)
            if (r == "picked") {
                pause(800)
                // اتأكد إن القيمة اتحطّت فعلًا
                val v = jsStr("(__M.q('#login_input_type_01') || {}).value || __M.typeSel() && __M.typeSel().innerText || ''")
                if (v.contains("Internet", true)) { log("اخترت نوع الخدمة: Internet ✓"); return }
            }
            pause(1200)
        }
        throw FlowError("مقدرتش أختار نوع الخدمة Internet")
    }

    private fun login(number: String, pass: String, cap: Captcha) {
        // كل أمر يبدأ من صفحة فاضية (مش آخر صفحة كانت مفتوحة)
        a.ui.post { a.web.loadUrl("about:blank") }
        pause(800)
        load(HOME)
        if (!waitFor(15000) { jsBool(LOGIN) }) { log("الجلسة لسه شغالة ✓"); return }
        waitFor(120000) { jsBool(LOGIN) }
        settle(3000)
        dismissPopups()
        for (attempt in 0 until 3) {
            fill(LOGIN, number, "خانة الرقم")
            blurActive(); hideKeyboard()
            try {
                pause(1500)   // خانة نوع الخدمة بتظهر بعد كتابة الرقم
                dismissPopups()
                selectServiceType()
            } catch (e: FlowError) {
                diag.add("svc-covered", "by" to e.message?.take(80))
                log("نوع الخدمة: ${e.message}")
            }
            fill("__M.q('#login_password_input_01')", pass, "خانة الباسورد")
            val loginBtn = "(__M.q('#login-withecare') || __M.btn(null, /^\\s*(login|sign in|تسجيل الدخول|دخول)\\s*$/i))"
            if (!waitFor(15000) { jsBool("$loginBtn && !__M.rect($loginBtn).dis") }) {
                log("زرار الدخول لسه مقفول — نوع الخدمة غالبًا مااتختارش")
                load(HOME); continue
            }
            if (Regex("register|sign ?up|تسجيل جديد", RegexOption.IGNORE_CASE).containsMatchIn(jsStr("($loginBtn).innerText || ''")))
                throw FlowError("الزرار اللي لقيته مش زرار الدخول — مش هدوس")
            blurActive(); hideKeyboard()
            tap(loginBtn, "زرار الدخول", jsFallback = true)
            if (jsStr("location.href").lowercase().contains("signup")) {
                log("الصفحة راحت لصفحة التسجيل بالغلط — برجع")
                load(HOME); continue
            }
            if (afterSignin(cap)) { settle(3000); log("اتسجل الدخول ✓"); return }
            log("الدخول مانجحش — بحاول تاني")
            load(HOME)
        }
        throw FlowError("مقدرتش أسجل الدخول على WE بعد كذا محاولة")
    }

    private fun afterSignin(cap: Captcha): Boolean {
        var wrong = false
        for (round in 0 until 6) {
            var dialog = false
            val got = waitFor(90000) {
                if (!jsBool(LOGIN)) true else { dialog = jsBool("__M.dialog()"); dialog }
            }
            if (!got) return false
            if (!dialog) return true
            val img = "(__M.dialog() && Array.from(__M.dialog().querySelectorAll('img,canvas')).filter(__M.vis)[0])"
            if (!waitFor(30000) { jsBool(img) }) throw FlowError("نافذة الكابتشا ظهرت بس الصورة ماحمّلتش")
            pause(1500)
            val rect = js("__M.rect($img)")?.let { JSONObject(it) } ?: throw FlowError("مش لاقي صورة الكابتشا")
            pause(300)
            val png = capture(rect, 14) ?: throw FlowError("مقدرتش آخد صورة الكابتشا")
            val code = cap.ask(png, wrong)
            log("وصل كود الكابتشا (${code.length} حروف) — بكتبه")
            val box = "(__M.dialog() && Array.from(__M.dialog().querySelectorAll('input:not([type=hidden]):not([readonly])')).filter(__M.vis).pop())"
            type(box, code, "خانة الكود")
            if (jsStr("($box || {}).value || ''").trim() != code) { log("الكود ماتكتبش صح — بكتبه تاني"); type(box, code, "خانة الكود") }
            val ok = "__M.btn(__M.dialog(), /^\\s*(ok|موافق|تأكيد)\\s*$/i)"
            if (jsBool(ok)) tap(ok, "زرار Ok") else {
                a.ui.post { a.web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER)); a.web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER)) }
                pause(700)
            }
            waitFor(60000) { !jsBool(LOGIN) || !jsBool("__M.dialog()") }
            if (!jsBool(LOGIN)) return true
            if (jsBool("__M.dialog()")) {
                wrong = true
                val refresh = "(__M.dialog() && Array.from(__M.dialog().querySelectorAll('[class*=reload],[class*=refresh]')).filter(__M.vis)[0])"
                if (jsBool(refresh)) try { tap(refresh, "تحديث الصورة"); pause(2000) } catch (e: FlowError) { }
            }
        }
        return false
    }

    // ------------------------------------------------------------------ شراء الباقة من الرصيد
    private fun priceOk(text: String, price: Double): Boolean {
        val p = fmt(price)
        val alt = if (price == Math.floor(price)) String.format(java.util.Locale.US, "%,d", price.toLong()) else p
        val num = "(?:${Regex.escape(p)}|${Regex.escape(alt)})(?:\\.0+)?"
        val cur = "(?:EGP|LE|L\\.E|جنيه|ج\\.م|ج)"
        return Regex("$num\\s*$cur", RegexOption.IGNORE_CASE).containsMatchIn(text) ||
            Regex("$cur\\s*$num", RegexOption.IGNORE_CASE).containsMatchIn(text)
    }

    private fun buyAddon(name: String, price: Double, test: Boolean): Pair<String, String?> {
        load(ADDONS)
        if (!waitFor(60000) { jsBool("(document.body.innerText || '').indexOf(${q(name)}) >= 0") }) throw FlowError("مش لاقي باقة «$name» في صفحة الإضافات")
        settle(1000)
        val offer = "__M.offer(${q(name)})"
        val text = jsStr("($offer || {}).innerText || ''")
        if (text.isEmpty()) throw FlowError("مش لاقي كارت باقة «$name» وفيه زرار Subscribe")
        if (!priceOk(text, price)) throw FlowError("سعر الباقة في الصفحة مش ${fmt(price)} جنيه — مش هشتري (اللي مكتوب: ${text.take(120)})")
        log("كارت الباقة: " + text.replace("\n", " | ").take(160))
        log("زرار الاشتراك: " + jsStr("(function(b){ return b ? (b.tagName + ' «' + (b.innerText || '').trim().slice(0, 30) + '» ' + (b.getAttribute('href') || '')) : 'مش موجود'; })(__M.btn($offer, /subscribe|اشترك/i))"))
        tap("__M.btn($offer, /subscribe|اشترك/i)", "زرار Subscribe", jsFallback = true)
        if (Regex("404|could not be found", RegexOption.IGNORE_CASE).containsMatchIn(jsStr("(document.body.innerText || '').slice(0, 400)")))
            throw FlowError("بعد Subscribe الموقع فتح صفحة 404 (${here()}) — مادفعتش حاجة")
        val confirm = "__M.btn(null, /^\\s*(confirm|تأكيد)\\s*$/i)"
        if (!waitFor(30000) { jsBool(confirm) }) throw FlowError("نافذة التأكيد ماظهرتش بعد Subscribe")
        pause(1500)
        val dlg = jsStr("(__M.anyDialog() || {}).innerText || ''")
        if (dlg.isNotEmpty() && !dlg.lowercase().contains(name.split(" - ")[0].lowercase()) && !priceOk(dlg, price))
            throw FlowError("نافذة التأكيد مش بتاعة الباقة المطلوبة — مش هدوس Confirm")
        if (test) {
            val s = shot()
            val cancel = "__M.btn(null, /^\\s*(cancel|إلغاء)\\s*$/i)"
            try { tap(cancel, "زرار Cancel") } catch (e: FlowError) { }
            return Pair("تجربة: وصلت لزرار Confirm ومادستش", s)
        }
        checkStop()
        js("(window.__wocr = '', window.__woc = '', 1)")   // مانعتمدش على رد قديم
        tap(confirm, "زرار Confirm", jsFallback = true)
        try {
            pause(3000)
            diag.add("site-order", "req" to jsStr("window.__woc || 'مااتسجلش'"), "res" to jsStr("window.__wocr || ''").take(300))
        } catch (e: StopFlow) { throw e } catch (e: Exception) { }
        val end = SystemClock.elapsedRealtime() + 40000
        while (SystemClock.elapsedRealtime() < end) {
            // رد WE نفسه على طلب الشراء اللي الموقع بعته (أوضح من نص الصفحة) — متسجل في 2026-12-24:
            // 200 {"header":{"retCode":"0"},"body":{"retCode":"0","retMsg":"Success","orderId":...}}
            val wr = jsStr("window.__wocr || ''")
            if (wr.isNotEmpty()) {
                val code = wr.substringBefore(' ')
                val j = try { JSONObject(wr.substringAfter(' ')) } catch (e: Exception) { null }
                val hret = j?.optJSONObject("header")?.optString("retCode")
                val bret = j?.optJSONObject("body")?.optString("retCode")
                if (bret == WeDirect.INSUFFICIENT) throw FlowError("WE قال الرصيد مش كفاية")
                if (code == "200" && hret == "0" && (bret == null || bret == "" || bret == "0")) {
                    log("WE أكد الشراء (orderId ${j?.optJSONObject("body")?.optString("orderId")}) ✓")
                    return Pair("اتشحنت من الرصيد", shot())
                }
            }
            val body = jsStr("document.body.innerText || ''").lowercase()
            if (Regex("insufficient|not enough|رصيد.{0,15}(غير كاف|لا يكفي)").containsMatchIn(body)) throw FlowError("WE قال الرصيد مش كفاية")
            if (Regex("success|successfully|تم.{0,20}(بنجاح|الاشتراك)|نجاح").containsMatchIn(body)) return Pair("اتشحنت من الرصيد", shot())
            Thread.sleep(2000)
        }
        log("بعد Confirm الصفحة فيها: " + jsStr("((__M.anyDialog() || document.body).innerText || '').slice(0, 200)").replace("\n", " | "))
        // بعد Confirm: النتيجة مش واضحة = ممكن يكون اشترى — ممنوع نجرب أي طريقة تانية (ماندفعش مرتين)
        throw Uncertain("دست Confirm ومظهرش نجاح ولا فشل واضح خلال 40 ثانية — غالبًا اشترى. السيرفر هيتأكد من الجيجات")
    }

    // ------------------------------------------------------------------ شحن الرصيد بكارت مسجل
    /** هيدرز الجلسة اللي الموقع نفسه بيبعتها (من الصفحة، أو من الطلبات لو WebView ورّاها) */
    private fun sessionHeaders(): Map<String, String> {
        fun read(): Map<String, String> {
            val v = jsStr("JSON.stringify(window.__weh || {})")
            val o = try { JSONObject(v) } catch (e: Exception) { JSONObject() }
            val m = HashMap<String, String>()
            o.keys().forEach { m[it] = o.optString(it) }
            if (!m["csrftoken"].isNullOrEmpty()) return m
            if (!a.csrfHeaders["csrftoken"].isNullOrEmpty()) return a.csrfHeaders
            // التوكن من رد تسجيل الدخول نفسه (body.token) + هيدرز الموقع الثابتة (متسجلة من الموقع الحقيقي — we_client.py)
            val t = jsStr("window.__wet || sessionStorage.getItem('__wet') || ''")
            if (t.isNotEmpty()) return mapOf("csrftoken" to t, "channelid" to "702", "isselfcare" to "true", "iscoporate" to "false",
                "ismobile" to "false", "languagecode" to "en-US", "accept" to "application/json, text/plain, */*")
            return emptyMap()
        }
        var h = read()
        if (h["csrftoken"].isNullOrEmpty()) {
            // نخلّي الموقع يعمل طلباته العادية بعد ما التسجيل اشتغل (تنقّل جوه الموقع من غير تحميل)
            log("بستنى الموقع يبعت طلب لـ api-my عشان آخد الجلسة")
            js("(location.hash = '#/home', 1)")
            waitFor(30000) { read()["csrftoken"].isNullOrEmpty().not() }
            h = read()
            if (h["csrftoken"].isNullOrEmpty()) { load(ADDONS); waitFor(30000) { read()["csrftoken"].isNullOrEmpty().not() }; h = read() }        }
        if (h["csrftoken"].isNullOrEmpty()) {
            val ds = try { androidx.webkit.WebViewFeature.isFeatureSupported(androidx.webkit.WebViewFeature.DOCUMENT_START_SCRIPT) } catch (e: Exception) { false }
            log("تشخيص الجلسة: hook=${jsStr("window.__wehook ? 'ok' : 'no'")} start=$ds طلبات api-my: ${jsStr("(window.__wel || []).join(' | ')").take(600)}")
            log("مفاتيح التخزين: ${jsStr("Object.keys(sessionStorage).concat(Object.keys(localStorage)).join(',')").take(300)}")
        }
        return h
    }

    class Uncertain(msg: String) : Exception(msg)

    /** طلب من جوه الصفحة بجلسة الموقع — بيرجّع (status, نص الرد أو الخطأ) */
    private fun pageFetch(path: String, body: JSONObject, h: Map<String, String>, cred: String): Pair<Int, String> {
        val headers = JSONObject(); h.forEach { (k, v) -> headers.put(k, v) }; headers.put("content-type", "application/json")
        val id = "p" + System.nanoTime()
        js("""(function(){ window.__mr = window.__mr || {}; window.__mr['$id'] = null;
            fetch(${q(apiBase() + path)}, {method: 'POST', credentials: '$cred', headers: $headers, body: ${q(body.toString())}})
              .then(r => r.text().then(t => { window.__mr['$id'] = JSON.stringify({status: r.status, t: t}); }))
              .catch(e => { window.__mr['$id'] = JSON.stringify({status: 0, t: String(e)}); }); return 1; })()""")
        var res: JSONObject? = null
        waitFor(90000) {
            val v = jsStr("(window.__mr && window.__mr['$id']) || ''")
            if (v.isNotEmpty()) { res = JSONObject(v); true } else false
        }
        js("(window.__mr && delete window.__mr['$id'], 1)")
        val r = res ?: return Pair(-1, "مفيش رد خلال دقيقة ونص")
        return Pair(r.optInt("status"), r.optString("t"))
    }

    @Volatile private var credMode: String? = null

    /** البنك طلب OTP: نفتح صفحة التأكيد، نستنى الكود (من رسالة البنك على تليفون المدير أو يتكتب على الشاشة)، نكتبه ونأكد.
     *  النتيجة الحقيقية بتتحدد بعدها من رصيد WE (مش من الصفحة). الكود مابيتكتبش في السجل. */
    private fun bankOtp(b: JSONObject, amount: Double, last4: String) {
        var url: String? = null
        var html: String? = null
        b.keys().forEach { k ->
            val v = b.opt(k)
            if (v is String && url == null && Regex("^https://").containsMatchIn(v)) url = v
            if (v is String && html == null && v.contains("<form", true)) html = v
        }
        if (url == null && html == null) throw FlowError("البنك طلب OTP بس WE مارجعش صفحة التأكيد — مادفعتش")
        // نبلّغ السيرفر إننا مستنيين OTP قبل ما صفحة البنك تفتح (البنك بيبعت الرسالة أول ما صفحته تفتح)
        try { ChargeApi.call(ctx, "POST", "/api/agent/otp-wait", JSONObject().put("amount", amount).put("last4", last4), 30000) } catch (e: Exception) { }
        a.otpMode = true
        try {
            a.ui.post {
                if (html != null) a.web.loadDataWithBaseURL("https://my.te.eg/", html!!, "text/html", "utf-8", null)
                else a.web.loadUrl(url!!)
            }
            pause(4000)
            waitFor(60000) { jsStr("document.readyState") == "complete" }
            pause(2000)
            log("صفحة تأكيد البنك فتحت: ${here()}")
            val box = "Array.from(document.querySelectorAll('input:not([type=hidden]):not([readonly]):not([type=checkbox]):not([type=radio]):not([type=submit]):not([type=button])')).filter(__M.vis).pop()"
            if (!waitFor(60000) { jsBool(box) }) throw Uncertain("صفحة تأكيد البنك فتحت بس مش لاقي خانة الكود — مش متأكد الدفع حصل ولا لأ")
            // نستنى الكود: من السيرفر (رسالة البنك) أو من الشاشة
            log("مستني كود OTP من رسالة البنك (5 دقايق) — أو اكتبه على الشاشة")
            a.showCaptcha(capture(null, 0, 720))
            a.localCode.clear()
            val poller = Thread {
                while (!Thread.currentThread().isInterrupted) {
                    try {
                        val r = ChargeApi.call(ctx, "GET", "/api/agent/otp?wait=25", null, 40000)
                        val c = r.optString("code")
                        if (c.isNotEmpty() && r.opt("code") != JSONObject.NULL) { a.localCode.offer(c); return@Thread }
                    } catch (e: Exception) { try { Thread.sleep(5000) } catch (x: InterruptedException) { return@Thread } }
                }
            }.also { it.start() }
            var code: String? = null
            try {
                val end = SystemClock.elapsedRealtime() + 5 * 60_000L
                while (SystemClock.elapsedRealtime() < end && code == null) {
                    checkStop()
                    val c = a.localCode.poll(1, TimeUnit.SECONDS) ?: continue
                    if (c.isNotBlank()) code = c.trim()
                }
            } finally { poller.interrupt(); a.showCaptcha(null) }
            if (code == null) throw Uncertain("كود OTP ماوصلش خلال 5 دقايق")
            log("وصل كود OTP (${code!!.length} أرقام) — بكتبه")
            // شكل صفحة البنك (للسجل): الأزرار والخانات الظاهرة
            log("صفحة البنك فيها: " + jsStr("Array.from(document.querySelectorAll('button,input,a[role=button]')).filter(__M.vis).map(e => e.tagName + (e.type ? ':' + e.type : '') + '«' + ((e.innerText || e.value || e.placeholder || e.name || '') + '').trim().slice(0, 20) + '»').join(' ')").take(400))
            // الخانة بتبقى تحت الكيبورد على شاشات صغيرة → نكتب بالأوامر من غير لمس
            if (jsStr("__M.typeInto($box, ${q(code!!)})") != "true") {
                pause(500)
                if (jsStr("__M.typeInto($box, ${q(code!!)})") != "true") log("خانة كود البنك: الكتابة بالأوامر ماتسجلتش")
            }
            hideKeyboard()
            val btn = "(function(){ var bad = /resend|cancel|back|إلغاء|الغاء|إعادة|اعادة|رجوع/i;" +
                " var c = Array.from(document.querySelectorAll('input[type=submit],button,input[type=button],a[role=button]')).filter(e => __M.vis(e) && !bad.test((e.innerText || e.value || '') + ''));" +
                " return c.filter(e => /submit|confirm|continue|verify|pay|ok|authenticate|تأكيد|تاكيد|إرسال|ارسال|متابعة|دفع/i.test((e.innerText || e.value || '') + '')).pop()" +
                " || c.filter(e => e.type === 'submit').pop() || null; })()"
            log("هدوس: " + jsStr("(function(e){ return e ? e.tagName + '«' + ((e.innerText || e.value || '') + '').trim().slice(0, 25) + '»' : 'مفيش'; })($btn)"))
            if (jsBool(btn)) tap(btn, "زرار تأكيد البنك", jsFallback = true) else {
                a.ui.post { a.web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER)); a.web.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER)) }
                log("مالقيتش زرار تأكيد — دست Enter")
            }
            pause(8000)
            val bankTxt = jsStr("(document.body.innerText || '').replace(/\\s+/g, ' ').slice(0, 300)")
            log("صفحة البنك بعد التأكيد: $bankTxt")
            // لو صفحة البنك قالت رفض صريح (رصيد غير كافي/فشل) → مانعتبرش الدفع نجح، نروح للكارت اللي بعده
            val low = bankTxt.lowercase()
            if (Regex("failed|insufficient|declined|unsuccessful|not? +authori|rejected|do not honou?r|فشل|لم تتم|رفض|غير كاف").containsMatchIn(low)) {
                a.otpMode = false
                throw FlowError("البنك رفض الدفع: ${bankTxt.take(120)}")
            }
            // نستنى البنك يرجّعنا لموقع WE (أو يخلص) — النتيجة من الرصيد بعدها
            waitFor(90000) { hostOk(jsStr("location.hostname")) }
            log("بعد تأكيد البنك: ${here()}")
            if (!hostOk(jsStr("location.hostname"))) log("صفحة البنك لسه فيها: " + jsStr("(document.body.innerText || '').replace(/\\s+/g, ' ').slice(0, 250)"))
        } finally {
            a.otpMode = false
        }
    }

    /** يقرا الرصيد من السيرفر مع إعادة لو النت فصل لحظيًا (شوفنا SocketTimeout متقطّع) */
    private fun weBalanceRetry(fallback: Double): Double {
        for (i in 0 until 4) {
            try { return ChargeApi.call(ctx, "POST", "/api/agent/we-refresh", null, 90000).optDouble("balance", fallback) }
            catch (e: StopFlow) { throw e }
            catch (e: Exception) { log("مشكلة اتصال وأنا بتأكد من الرصيد — بعيد (${i + 1})"); pause(8000) }
        }
        return fallback
    }

    /** عنوان سيرفر WE اللي الموقع نفسه بيستخدمه (من طلباته) — غير كده العنوان المتسجل من الكمبيوتر */
    private fun apiBase(): String {
        val b = jsStr("window.__web || ''")
        if (b.isNotEmpty() && hostOk(android.net.Uri.parse(b).host)) { return b }
        return API
    }

    /** اختبار من غير دفع: قايمة الكروت (طلب قراية بس) بنفس طريقة طلب الدفع — بيحدد طريقة الجلسة اللي شغالة */
    private fun probe(h: Map<String, String>): String {
        credMode?.let { return it }
        val acct = jsStr("sessionStorage.getItem('__wea') || ''").ifEmpty { job.optString("we_acct") }
        if (acct.isEmpty()) log("رقم حساب WE (acctId) مش معروف — هجرب برضه")
        for (cred in listOf("include", "omit")) {
            val (st, t) = pageFetch("/cz/v1/pay/getCustomerTokens", JSONObject().put("acctId", acct).put("isFmc", false), h, cred)
            val ret = try { JSONObject(t).optJSONObject("header")?.optString("retCode") } catch (e: Exception) { null }
            log("اختبار جلسة الدفع ($cred) على ${android.net.Uri.parse(apiBase()).host}: status=$st retCode=${ret ?: "-"}" + if (st <= 0) " (${t.take(80)})" else "")
            if (st in 200..299 && ret == "0") { credMode = cred; return cred }
        }
        throw FlowError("طلبات الدفع من جوه الصفحة مش شغالة (اختبار قايمة الكروت فشل) — مادفعتش حاجة")
    }

    fun checkPayPath() {
        val h = sessionHeaders()
        if (h["csrftoken"].isNullOrEmpty()) throw FlowError("مش لاقي جلسة الموقع (csrftoken) — مادفعتش حاجة")
        probe(h)
    }

    /** نفس طلب الموقع (paymentWithSavedCard) من جوه الصفحة بجلسته. الـ CVV بيروح لـ WE بس.
     *  أي رد مش واضح (مفيش رد / مش JSON) = مش عارفين الدفع حصل ولا لأ → بنوقف كل الكروت التانية. */
    private fun cardTopup(number: String, tokenId: String, amount: Double, cvv: String, last4: String = ""): String {
        val h = sessionHeaders()
        if (h["csrftoken"].isNullOrEmpty()) throw FlowError("مش لاقي جلسة الموقع (csrftoken) — مادفعتش حاجة")
        val cred = probe(h)
        val n = if (number.startsWith("0")) number.substring(1) else number
        val body = JSONObject().put("serviceNumber", n).put("customerTokenId", tokenId).put("numberServiceType", "FBB")
            .put("amount", Math.round(amount * 10000).toString()).put("cvv", cvv).put("payOrRechargeTo", "currentNumber")
        checkStop()
        val (st, t) = pageFetch("/cz/v1/pay/paymentWithSavedCard", body, h, cred)
        val j = try { JSONObject(t) } catch (e: Exception) { null }
        val hd = j?.optJSONObject("header")
        if (st !in 200..299 || hd == null)
            throw Uncertain("طلب الدفع بالكارت مارجعش رد واضح (status $st) — مش متأكد اتخصم ولا لأ. راجع رسايل البنك ورصيد WE قبل أي محاولة تانية")
        if (hd.optString("retCode") != "0") {
            val msg = hd.optString("retMsg")
            throw FlowError("الكارت اترفض" + (if (msg.isNotEmpty() && !msg.all { it.isDigit() }) ": $msg" else "") +
                " (كود ${hd.optString("errorNo").ifEmpty { hd.optString("retCode") }})")
        }
        val b = j?.optJSONObject("body") ?: JSONObject()
        if (b.optBoolean("needValidateFlag")) {
            // تشخيص لشاشة OTP البنك (أسماء الحقول + عناوين المواقع بس — من غير أي قيم)
            val parts = mutableListOf<String>()
            b.keys().forEach { k ->
                val v = b.opt(k)
                parts.add(when {
                    v is String && Regex("^https?://").containsMatchIn(v) -> "$k=url(${android.net.Uri.parse(v).host}${android.net.Uri.parse(v).path?.take(40)})"
                    v is String && v.contains("<form", true) -> "$k=html(${v.length}, action=${Regex("action=[\"']?https?://([^/\"' ]+)", RegexOption.IGNORE_CASE).find(v)?.groupValues?.get(1) ?: "?"})"
                    v is String -> "$k=str(${v.length})"
                    v is JSONObject -> "$k={${v.keys().asSequence().joinToString(",")}}"
                    else -> "$k=${v?.javaClass?.simpleName}"
                })
            }
            log("رد WE وقت طلب OTP: " + parts.joinToString(" ").take(500))
            bankOtp(b, amount, last4)
            return b.optString("transactionId").ifEmpty { "OTP" }
        }
        return b.optString("transactionId")
    }
}
