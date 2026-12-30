// خدمة واتساب محلية لإشعارات عملاء Master/SAS4 (مكتبة غير رسمية Baileys).
// رسائل خدمة فقط (شحن / باقة / قرب انتهاء). بتشتغل على 127.0.0.1 بس وبينده عليها app.py محليًا.
// تسجيل الدخول مرة واحدة بـ QR (بيظهر في الـ console/journalctl) ويتحفظ في ./auth فيفضل داخل بعد الريستارت.
//
// تقليل خطر الحظر مبني جوه الخدمة: تأخير عشوائي بين الرسايل، حد أقصى في الساعة، قائمة إيقاف (opt-out)،
// وبيبعت لعملائك اللي عارفينك بس. برضه: استخدم رقم مخصص للبيزنس وسخّنه الأول.

const fs = require('fs');
const path = require('path');
const express = require('express');
const pino = require('pino');
const QR = require('qrcode');
const qrTerminal = require('qrcode-terminal');
const {
  default: makeWASocket,
  useMultiFileAuthState,
  fetchLatestBaileysVersion,
  fetchLatestWaWebVersion,
  DisconnectReason,
} = require('@whiskeysockets/baileys');

const PORT = parseInt(process.env.WA_PORT || '8099', 10);
const HOST = process.env.WA_HOST || '127.0.0.1';
const KEY = process.env.WA_KEY || '';                 // لو متحطّت، لازم تتبعت في كل طلب
const DIR = __dirname;
const AUTH_DIR = path.join(DIR, 'auth');
const OPTOUT_FILE = path.join(DIR, 'optout.json');

const logger = pino({ level: process.env.WA_LOG || 'warn' });

// ------------------------------------------------------------------ opt-out
let optout = {};
try { optout = JSON.parse(fs.readFileSync(OPTOUT_FILE, 'utf8') || '{}'); } catch (e) { optout = {}; }
function saveOptout() { try { fs.writeFileSync(OPTOUT_FILE, JSON.stringify(optout)); } catch (e) {} }
const STOP_WORDS = ['الغاء', 'إلغاء', 'الغاء الاشتراك', 'ايقاف', 'إيقاف', 'stop', 'unsubscribe', 'cancel'];

// ------------------------------------------------------------------ state
let sock = null;
let lastQR = null;          // آخر QR كنص (للـ /qr)
let connected = false;
let starting = false;
let pairNumber = null;      // رقم الربط بالكود (لو المستخدم طلب ربط من برنامج المدير)
let lastPair = null;        // { code, at }

// ------------------------------------------------------------------ طابور الإرسال مع تأخير وحد أقصى
const MIN_DELAY = parseFloat(process.env.WA_MIN_DELAY || '4');   // ثواني بين الرسالة والتانية (أقل حد)
const MAX_DELAY = parseFloat(process.env.WA_MAX_DELAY || '9');
const MAX_PER_HOUR = parseInt(process.env.WA_MAX_PER_HOUR || '250', 10);
const queue = [];
let sending = false;
let hourStart = Date.now();
let sentThisHour = 0;

function rnd(a, b) { return a + Math.random() * (b - a); }
function sleep(ms) { return new Promise((r) => setTimeout(r, ms)); }

async function pump() {
  if (sending) return;
  sending = true;
  while (queue.length) {
    if (!connected) { await sleep(3000); continue; }
    // حد الساعة
    if (Date.now() - hourStart > 3600 * 1000) { hourStart = Date.now(); sentThisHour = 0; }
    if (sentThisHour >= MAX_PER_HOUR) { await sleep(60 * 1000); continue; }

    const job = queue.shift();
    const num = String(job.to || '').replace(/\D/g, '');
    if (!num) { job.done({ ok: false, err: 'bad number' }); continue; }
    if (optout[num]) { job.done({ ok: false, err: 'opted out' }); continue; }
    const jid = num + '@s.whatsapp.net';
    // فحص اختياري: لو الاستعلام اشتغل وقال صراحةً مفيش واتساب نوقف؛ لو الاستعلام نفسه فشل نكمّل الإرسال عادي
    try {
      const r = await sock.onWhatsApp(jid);
      if (r && r[0] && r[0].exists === false) { job.done({ ok: false, err: 'no whatsapp' }); continue; }
    } catch (e) { /* الاستعلام فشل — نكمّل */ }
    let okSent = false, lastErr = '';
    for (let attempt = 1; attempt <= 3; attempt++) {
      try {
        await sock.sendMessage(jid, { text: String(job.text || '') });
        sentThisHour += 1;
        job.done({ ok: true });
        okSent = true;
        break;
      } catch (e) {
        lastErr = String((e && e.message) || e);
        console.log('فشل إرسال لـ ' + num + ' (محاولة ' + attempt + '): ' + lastErr);
        if (attempt < 3) await sleep(3000);
      }
    }
    if (!okSent) job.done({ ok: false, err: lastErr || 'send failed' });
    await sleep(rnd(MIN_DELAY, MAX_DELAY) * 1000);
  }
  sending = false;
}

function enqueue(to, text) {
  return new Promise((resolve) => {
    queue.push({ to, text, done: resolve });
    pump();
  });
}

// ------------------------------------------------------------------ كود الربط (بدل الـ QR — عشان الربط من برنامج المدير على نفس الموبايل)
async function tryPair() {
  if (connected || !sock || !pairNumber) return;
  try {
    if (sock.authState && sock.authState.creds && sock.authState.creds.registered) return;
    const num = String(pairNumber).replace(/\D/g, '');
    if (!num) return;
    const code = await sock.requestPairingCode(num);
    lastPair = { code, at: Date.now() };
    console.log('كود الربط: ' + code + '  (اكتبه في واتساب ← الأجهزة المرتبطة ← ربط برقم الهاتف)');
  } catch (e) {
    // الحالة لسه مش جاهزة — هيتعاد مع أول حدث qr
  }
}

// ------------------------------------------------------------------ Baileys
async function start() {
  if (starting) return;
  starting = true;
  try {
    const { state, saveCreds } = await useMultiFileAuthState(AUTH_DIR);
    let version;
    try {
      const w = await fetchLatestWaWebVersion({});          // من web.whatsapp.com مباشرة (مسموح في الفايروول)
      version = w.version;
      console.log('نسخة واتساب ويب (من الموقع): ' + version.join('.') + (w.isLatest ? ' (أحدث)' : ''));
    } catch (e) {
      try {
        const b = await fetchLatestBaileysVersion();        // احتياطي (من GitHub)
        version = b.version;
        console.log('نسخة واتساب (Baileys): ' + version.join('.'));
      } catch (e2) {
        console.log('تعذّر جلب نسخة واتساب — هيستخدم الافتراضية (' + ((e && e.message) || '') + ')');
      }
    }
    sock = makeWASocket({
      version, auth: state, logger,
      printQRInTerminal: false,
      browser: ['Windows', 'Chrome', '10'],   // نفس توقيع اللوحة الشغّالة
      syncFullHistory: false,
      markOnlineOnConnect: false,
      defaultQueryTimeoutMs: 60000,
      connectTimeoutMs: 60000,
      keepAliveIntervalMs: 20000,
      getMessage: async () => undefined,
    });

    sock.ev.on('creds.update', saveCreds);

    sock.ev.on('connection.update', (u) => {
      const { connection, lastDisconnect, qr } = u;
      if (qr) {
        lastQR = qr;
        if (pairNumber) {
          // المستخدم طالب ربط بالكود من برنامج المدير — نطلع كود بدل ما نعرض QR
          if (!lastPair || Date.now() - lastPair.at > 60000) tryPair();
        } else {
          console.log('\n==== امسح الـ QR ده من واتساب الرقم المخصص: الأجهزة المرتبطة ← ربط جهاز ====\n');
          qrTerminal.generate(qr, { small: true });
          console.log('\n(أو افتح http://127.0.0.1:' + PORT + '/qr من على السيرفر)\n');
        }
      }
      if (connection === 'open') {
        connected = true; lastQR = null; pairNumber = null; lastPair = null;
        console.log('واتساب متصل ✓');
        pump();
      }
      if (connection === 'close') {
        connected = false;
        const code = lastDisconnect && lastDisconnect.error && lastDisconnect.error.output
          && lastDisconnect.error.output.statusCode;
        const loggedOut = code === DisconnectReason.loggedOut;
        console.log('واتساب قطع (' + code + ')' + (loggedOut ? ' — تسجيل خروج، محتاج QR تاني' : ' — بيعيد المحاولة'));
        starting = false;
        if (!loggedOut) setTimeout(start, 3000);
        else { try { fs.rmSync(AUTH_DIR, { recursive: true, force: true }); } catch (e) {} setTimeout(start, 1500); }
      }
    });

    // استقبال الردود: لو العميل بعت كلمة إيقاف، نضيفه لقائمة الإيقاف
    sock.ev.on('messages.upsert', (m) => {
      try {
        for (const msg of (m.messages || [])) {
          if (!msg.message || msg.key.fromMe) continue;
          const from = String(msg.key.remoteJid || '').replace(/@.*/, '').replace(/\D/g, '');
          const body = (msg.message.conversation
            || (msg.message.extendedTextMessage && msg.message.extendedTextMessage.text) || '').trim().toLowerCase();
          if (from && STOP_WORDS.some((w) => body === w || body.includes(w))) {
            optout[from] = Date.now(); saveOptout();
            console.log('عميل طلب إيقاف الرسايل: ' + from);
          }
        }
      } catch (e) {}
    });
  } finally {
    starting = false;
  }
}

// ------------------------------------------------------------------ HTTP (محلي فقط)
const app = express();
app.use(express.json({ limit: '256kb' }));

app.use((req, res, next) => {
  if (KEY && req.get('X-WA-Key') !== KEY) return res.status(401).json({ ok: false, err: 'bad key' });
  next();
});

app.get('/status', (req, res) => {
  res.json({
    ok: true, connected, hasQR: !!lastQR, queue: queue.length, optout: Object.keys(optout).length,
    pairCode: (!connected && lastPair) ? lastPair.code : null,
  });
});

// طلب كود ربط (8 حروف) — يتكتب في واتساب: الأجهزة المرتبطة ← ربط برقم الهاتف
app.post('/pair', async (req, res) => {
  if (connected) return res.json({ ok: true, connected: true });
  const num = String((req.body && req.body.number) || '').replace(/\D/g, '');
  if (!num) return res.status(400).json({ ok: false, err: 'number required' });
  pairNumber = num;
  lastPair = null;
  await tryPair();
  res.json({ ok: true, code: lastPair ? lastPair.code : null, pending: !lastPair });
});

app.get('/qr', async (req, res) => {
  if (connected) return res.status(409).send('already connected');
  if (!lastQR) return res.status(404).send('no qr yet, wait a moment');
  try {
    const png = await QR.toBuffer(lastQR, { width: 320, margin: 1 });
    res.type('png').send(png);
  } catch (e) { res.status(500).send('qr error'); }
});

app.post('/send', async (req, res) => {
  const to = (req.body && req.body.to) || '';
  const text = (req.body && req.body.text) || '';
  if (!to || !text) return res.status(400).json({ ok: false, err: 'to & text required' });
  if (!connected) return res.status(503).json({ ok: false, err: 'not connected' });
  const r = await enqueue(to, text);
  res.status(r.ok ? 200 : 502).json(r);
});

app.post('/optout', (req, res) => {
  const n = String((req.body && req.body.number) || '').replace(/\D/g, '');
  const on = (req.body && req.body.on) !== false;
  if (!n) return res.status(400).json({ ok: false });
  if (on) optout[n] = Date.now(); else delete optout[n];
  saveOptout();
  res.json({ ok: true });
});

app.post('/logout', async (req, res) => {
  try { if (sock) await sock.logout(); } catch (e) {}
  try { fs.rmSync(AUTH_DIR, { recursive: true, force: true }); } catch (e) {}
  connected = false; lastQR = null; starting = false;
  setTimeout(start, 1000);
  res.json({ ok: true });
});

app.listen(PORT, HOST, () => {
  console.log('WA gateway شغّال على http://' + HOST + ':' + PORT + (KEY ? ' (بمفتاح)' : ''));
  start();
});
