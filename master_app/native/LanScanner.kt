package __PACKAGE__

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.Socket
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * فحص شبكة الواي فاي (زي Fing): مين متصل على نفس الراوتر.
 * - وجود الجهاز: ping + محاولة اتصال TCP على بورتات شائعة (رفض الاتصال = الجهاز موجود)
 * - الاسم/النوع: اسم DNS من الراوتر، mDNS (آيفون/ماك/طابعات)، NetBIOS (ويندوز)، UPnP/SSDP (شاشات/راوترات: الشركة والموديل)
 * - مفيش MAC: أندرويد 10+ بيمنع البرامج تقراه
 * كله جوه الشبكة المحلية بس — مفيش أي حاجة بتتبعت برة الموبايل.
 */
object LanScanner {
    class Dev(val ip: String) {
        @Volatile var name = ""
        @Volatile var vendor = ""
        @Volatile var model = ""
        @Volatile var type = ""
        val ports = ConcurrentHashMap.newKeySet<Int>()
        val via = ConcurrentHashMap.newKeySet<String>()
        fun json() = JSONObject().put("ip", ip).put("name", name).put("vendor", vendor).put("model", model)
            .put("type", type).put("ports", JSONArray(ports.sorted())).put("via", JSONArray(via.sorted()))
    }

    @Volatile private var running = false
    @Volatile private var total = 0
    private val scanned = AtomicInteger(0)
    private val devs = ConcurrentHashMap<String, Dev>()
    @Volatile private var info = JSONObject()
    @Volatile private var error = ""

    private val PORTS = intArrayOf(80, 443, 53, 22, 445, 139, 62078, 8008, 8009, 8080, 554, 9100, 631)

    fun status(): JSONObject {
        val arr = JSONArray()
        devs.values.sortedBy { ipNum(it.ip) }.forEach { arr.put(it.json()) }
        return JSONObject().put("running", running).put("scanned", scanned.get()).put("total", total)
            .put("devices", arr).put("info", info).put("error", error)
    }

    /** بيانات الشبكة (من غير فحص) */
    fun netInfo(ctx: Context): JSONObject {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val n = cm.activeNetwork ?: return JSONObject().put("wifi", false)
        val caps = cm.getNetworkCapabilities(n)
        val wifi = caps != null && (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
        val lp = cm.getLinkProperties(n) ?: return JSONObject().put("wifi", false)
        var ip = ""; var prefix = 24
        for (la in lp.linkAddresses) if (la.address is Inet4Address) { ip = la.address.hostAddress ?: ""; prefix = la.prefixLength }
        var gw = ""
        for (r in lp.routes) if (r.isDefaultRoute && r.gateway is Inet4Address) gw = r.gateway?.hostAddress ?: ""
        return JSONObject().put("wifi", wifi && ip.isNotEmpty()).put("ip", ip).put("prefix", prefix).put("gateway", gw)
            .put("model", (Build.MANUFACTURER.replaceFirstChar { it.uppercase() } + " " + Build.MODEL).trim())
    }

    fun start(ctx: Context): Boolean {
        if (running) return true
        val ni = netInfo(ctx)
        info = ni
        devs.clear(); scanned.set(0); error = ""
        if (!ni.optBoolean("wifi")) { error = "nowifi"; return false }
        running = true
        Thread({ run(ctx.applicationContext, ni) }, "lan-scan").start()
        return true
    }

    private fun ipNum(ip: String): Long = ip.split(".").fold(0L) { a, p -> a * 256 + (p.toLongOrNull() ?: 0) }
    private fun numIp(n: Long) = "${(n shr 24) and 255}.${(n shr 16) and 255}.${(n shr 8) and 255}.${n and 255}"

    private fun run(ctx: Context, ni: JSONObject) {
        val wm = ctx.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        val lock = try { wm?.createMulticastLock("lan-scan")?.apply { setReferenceCounted(false); acquire() } } catch (e: Exception) { null }
        try {
            val me = ni.optString("ip"); val gw = ni.optString("gateway")
            // /24 حوالين عنواني (الشبكات الأكبر بتاخد وقت طويل جدًا)
            val pre = maxOf(ni.optInt("prefix", 24), 24)
            val mask = (0xFFFFFFFFL shl (32 - pre)) and 0xFFFFFFFFL
            val base = ipNum(me) and mask
            val hosts = (1L until (1L shl (32 - pre)) - 1).map { numIp(base + it) }
            total = hosts.size
            devs[me] = Dev(me).apply { name = ni.optString("model"); type = "me"; via.add("this") }
            if (gw.isNotEmpty()) devs.getOrPut(gw) { Dev(gw) }.apply { type = "router" }
            // SSDP و mDNS بيشتغلوا مع الفحص
            val side = Executors.newFixedThreadPool(2)
            side.execute { ssdp() }
            val pool = Executors.newFixedThreadPool(48)
            for (h in hosts) pool.execute {
                try { if (h != me && alive(h)) devs.getOrPut(h) { Dev(h) } } catch (e: Exception) { }
                scanned.incrementAndGet()
            }
            pool.shutdown(); pool.awaitTermination(60, TimeUnit.SECONDS)
            // الأسماء لكل جهاز اتلاقى
            val names = Executors.newFixedThreadPool(16)
            for (d in devs.values.toList()) if (d.ip != me) names.execute { identify(d) }
            names.shutdown(); names.awaitTermination(25, TimeUnit.SECONDS)
            side.shutdown(); side.awaitTermination(8, TimeUnit.SECONDS)
            for (d in devs.values) if (d.type.isEmpty() || d.type == "router") classify(d, gw)
        } catch (e: Exception) {
            error = e.javaClass.simpleName
        } finally {
            try { lock?.release() } catch (e: Exception) { }
            running = false
        }
    }

    // ------------------------------------------------------------------ وجود الجهاز
    private fun alive(ip: String): Boolean {
        val d = Dev(ip)
        var ok = false
        try { if (InetAddress.getByName(ip).isReachable(350)) ok = true } catch (e: Exception) { }
        for (p in PORTS) {
            try {
                Socket().use { s -> s.connect(InetSocketAddress(ip, p), 220); d.ports.add(p); ok = true }
            } catch (e: java.net.ConnectException) {
                if ((e.message ?: "").contains("ECONNREFUSED") || (e.message ?: "").contains("refused", true)) ok = true
            } catch (e: Exception) { }
        }
        if (ok) devs.getOrPut(ip) { Dev(ip) }.ports.addAll(d.ports)
        return ok
    }

    // ------------------------------------------------------------------ الاسم والنوع
    private fun identify(d: Dev) {
        // 1) اسم DNS من الراوتر (DHCP)
        try {
            val t = Thread {
                try {
                    val h = InetAddress.getByName(d.ip).canonicalHostName
                    if (h != null && h != d.ip && !h.matches(Regex("[0-9.]+"))) { if (d.name.isEmpty()) d.name = h.removeSuffix(".lan").removeSuffix(".home").removeSuffix(".local"); d.via.add("DNS") }
                } catch (e: Exception) { }
            }
            t.start(); t.join(2500)
        } catch (e: Exception) { }
        // 2) mDNS (آيفون/ماك/أندرويد تي في/طابعات)
        mdnsName(d.ip)?.let { if (it.isNotEmpty()) { d.name = it; d.via.add("mDNS") } }
        // 3) NetBIOS (ويندوز)
        if (139 in d.ports || 445 in d.ports || d.name.isEmpty()) netbios(d.ip)?.let { if (it.isNotEmpty()) { if (d.name.isEmpty()) d.name = it; d.vendor = d.vendor.ifEmpty { "Windows" }; d.via.add("NetBIOS") } }
    }

    private fun classify(d: Dev, gw: String) {
        val n = (d.name + " " + d.vendor + " " + d.model).lowercase()
        d.type = when {
            d.ip == gw -> "router"
            Regex("iphone|android|galaxy|redmi|xiaomi|oppo|vivo|realme|huawei-|honor|infinix|tecno|pixel|phone|mobile|sm-").containsMatchIn(n) -> "phone"
            Regex("ipad|tab").containsMatchIn(n) -> "tablet"
            Regex("tv|bravia|chromecast|roku|fire|shield|webos|tizen|receiver|android tv").containsMatchIn(n) || 8008 in d.ports || 8009 in d.ports -> "tv"
            Regex("print|epson|canon|hp |brother|laserjet").containsMatchIn(n) || 9100 in d.ports || 631 in d.ports -> "printer"
            Regex("cam|dvr|nvr|hikvision|dahua|ezviz|imou").containsMatchIn(n) || 554 in d.ports -> "camera"
            Regex("macbook|imac|desktop|laptop|pc|windows|win-").containsMatchIn(n) || 445 in d.ports || 139 in d.ports -> "computer"
            Regex("router|gateway|access point|tp-link|tenda|zte|huawei|mikrotik|ubiquiti|mercusys|d-link").containsMatchIn(n) -> "router2"
            62078 in d.ports -> "phone"
            else -> ""
        }
        if (d.vendor.isEmpty()) d.vendor = when {
            n.contains("iphone") || n.contains("ipad") || n.contains("mac") || 62078 in d.ports -> "Apple"
            n.contains("galaxy") || n.contains("samsung") || n.contains("sm-") -> "Samsung"
            n.contains("redmi") || n.contains("xiaomi") -> "Xiaomi"
            else -> ""
        }
    }

    // ------------------------------------------------------------------ UPnP / SSDP
    private fun ssdp() {
        try {
            DatagramSocket().use { s ->
                s.soTimeout = 1500
                val msg = ("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\n\r\n").toByteArray()
                val grp = InetAddress.getByName("239.255.255.250")
                repeat(2) { s.send(DatagramPacket(msg, msg.size, grp, 1900)) }
                val seen = HashSet<String>()
                val end = System.currentTimeMillis() + 5000
                val buf = ByteArray(2048)
                while (System.currentTimeMillis() < end) {
                    try {
                        val p = DatagramPacket(buf, buf.size)
                        s.receive(p)
                        val ip = p.address.hostAddress ?: continue
                        val txt = String(p.data, 0, p.length)
                        val loc = Regex("(?im)^location:\\s*(\\S+)").find(txt)?.groupValues?.get(1) ?: continue
                        if (!seen.add(loc)) continue
                        val d = devs.getOrPut(ip) { Dev(ip) }
                        d.ports.add(1900)
                        Thread { upnpDesc(d, loc) }.start()
                    } catch (e: java.net.SocketTimeoutException) { }
                }
            }
        } catch (e: Exception) { }
    }

    private fun upnpDesc(d: Dev, loc: String) {
        try {
            val u = URL(loc)
            if (u.host != d.ip) return     // الوصف لازم يكون من نفس الجهاز
            val c = u.openConnection() as HttpURLConnection
            c.connectTimeout = 1500; c.readTimeout = 2000
            val x = c.inputStream.use { it.readBytes().take(65536).toByteArray() }.toString(Charsets.UTF_8)
            fun tag(t: String) = Regex("<$t>([^<]{1,80})</$t>").find(x)?.groupValues?.get(1)?.trim() ?: ""
            val fn = tag("friendlyName"); val mf = tag("manufacturer"); val md = tag("modelName").ifEmpty { tag("modelNumber") }
            val dt = tag("deviceType").lowercase()
            if (fn.isNotEmpty()) d.name = fn
            if (mf.isNotEmpty()) d.vendor = mf
            if (md.isNotEmpty()) d.model = md
            if (dt.contains("internetgatewaydevice") || dt.contains("wlanaccesspoint")) { if (d.type != "router") d.type = "router2" }
            else if (dt.contains("mediarenderer") && d.type.isEmpty()) d.type = "tv"
            else if (dt.contains("printer") && d.type.isEmpty()) d.type = "printer"
            d.via.add("UPnP")
        } catch (e: Exception) { }
    }

    // ------------------------------------------------------------------ mDNS: اسم الجهاز من عنوانه (PTR x.x.x.x.in-addr.arpa)
    private fun mdnsName(ip: String): String? {
        val q = ip.split(".").reversed().joinToString(".") + ".in-addr.arpa"
        val pkt = dnsQuery(q, 12, unicast = true)
        for (target in listOf(ip, "224.0.0.251")) {
            try {
                DatagramSocket().use { s ->
                    s.soTimeout = 900
                    s.send(DatagramPacket(pkt, pkt.size, InetAddress.getByName(target), 5353))
                    val buf = ByteArray(1500)
                    val end = System.currentTimeMillis() + 1200
                    while (System.currentTimeMillis() < end) {
                        val p = DatagramPacket(buf, buf.size)
                        try { s.receive(p) } catch (e: java.net.SocketTimeoutException) { break }
                        val name = parsePtr(buf, p.length) ?: continue
                        return name.removeSuffix(".local").removeSuffix(".")
                    }
                }
            } catch (e: Exception) { }
        }
        return null
    }

    private fun dnsQuery(name: String, type: Int, unicast: Boolean): ByteArray {
        val o = ByteArrayOutputStream()
        o.write(byteArrayOf(0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0))
        for (l in name.split(".")) { o.write(l.length); o.write(l.toByteArray()) }
        o.write(0); o.write(0); o.write(type); o.write(if (unicast) 0x80 else 0); o.write(1)
        return o.toByteArray()
    }

    private fun readName(b: ByteArray, len: Int, start: Int): Pair<String, Int> {
        val parts = mutableListOf<String>()
        var i = start; var end = -1; var guard = 0
        while (i < len && guard++ < 64) {
            val l = b[i].toInt() and 0xff
            if (l == 0) { i++; break }
            if (l and 0xC0 == 0xC0) {
                if (i + 1 >= len) break
                if (end < 0) end = i + 2
                i = ((l and 0x3f) shl 8) or (b[i + 1].toInt() and 0xff)
                continue
            }
            if (i + 1 + l > len) break
            parts.add(String(b, i + 1, l, Charsets.UTF_8)); i += 1 + l
        }
        return Pair(parts.joinToString("."), if (end >= 0) end else i)
    }

    private fun parsePtr(b: ByteArray, len: Int): String? {
        if (len < 12) return null
        val qd = ((b[4].toInt() and 0xff) shl 8) or (b[5].toInt() and 0xff)
        val an = ((b[6].toInt() and 0xff) shl 8) or (b[7].toInt() and 0xff)
        if (an == 0) return null
        var i = 12
        repeat(qd) { i = readName(b, len, i).second + 4 }
        repeat(an) {
            val (_, after) = readName(b, len, i)
            if (after + 10 > len) return null
            val type = ((b[after].toInt() and 0xff) shl 8) or (b[after + 1].toInt() and 0xff)
            val rdl = ((b[after + 8].toInt() and 0xff) shl 8) or (b[after + 9].toInt() and 0xff)
            if (type == 12) return readName(b, len, after + 10).first
            i = after + 10 + rdl
        }
        return null
    }

    // ------------------------------------------------------------------ NetBIOS: اسم كمبيوتر ويندوز
    private fun netbios(ip: String): String? {
        try {
            DatagramSocket().use { s ->
                s.soTimeout = 900
                val o = ByteArrayOutputStream()
                o.write(byteArrayOf(0x13, 0x37, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0x20))
                // "*" مشفر بطريقة NetBIOS: CK + AA×15
                o.write("CK".toByteArray()); repeat(15) { o.write("AA".toByteArray()) }
                o.write(0); o.write(byteArrayOf(0, 0x21, 0, 1))
                val pkt = o.toByteArray()
                s.send(DatagramPacket(pkt, pkt.size, InetAddress.getByName(ip), 137))
                val buf = ByteArray(1024)
                val p = DatagramPacket(buf, buf.size)
                s.receive(p)
                if (p.length < 57) return null
                val n = buf[56].toInt() and 0xff
                for (k in 0 until n) {
                    val off = 57 + k * 18
                    if (off + 18 > p.length) break
                    val nm = String(buf, off, 15, Charsets.US_ASCII).trim()
                    val flags = buf[off + 16].toInt() and 0xff
                    if (nm.isNotEmpty() && (flags and 0x80) == 0 && buf[off + 15].toInt() == 0) return nm
                }
            }
        } catch (e: Exception) { }
        return null
    }
}
