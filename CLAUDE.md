# CLAUDE.md — Project handoff: Master / SAS4 ISP system

> Read this whole file before touching anything. It is the context a new assistant (Claude Code,
> another AI, or a developer) needs to continue the work exactly where it stopped.
> Generic AI tools: give them this file first, then point them at the code.

## 1. Who / how to work with the owner
- Owner: an Egyptian ISP owner. **Always reply in Egyptian Arabic.** Short, practical answers; give ready-to-paste commands.
- **"انا مش عايز تخمن" — never guess payloads/fields.** Every SAS4 or WE request in this repo was taken from a real
  source (panel JS, decrypted payloads, DB schema, or a request captured from the official website while the owner
  was logged in). If a field is unknown: capture it from the real site/panel first (browser DevTools / extension),
  don't invent it. Comments in the code say where each payload came from — keep that habit.
- After any UI change, send a preview image of the screen (owner's standing preference).
- The owner deploys himself. Give him: which GitHub Actions run to use, which artifact, and the exact commands.

## 2. Repo layout
```
server/        FastAPI top-up/management server (Python 3.11 venv) — the hub between the apps, SAS4 and WE
  app.py         everything server-side (~3.3k lines): API, matching engine, WE monitor, alerts
  sas_client.py  SAS4 Admin API client (CryptoJS-AES {"payload": ...} requests)
  we_client.py   Telecom Egypt "WE" (my.te.eg) client — login/quota/balance/add-ons/cards/pay
  sms_parser.py, notif_ai.py   parse wallet SMS / app notifications (Vodafone Cash, InstaPay…)
  portal/        built Flutter web portal (iPhone clients) — CI commits it "[skip ci]"
  install.sh, install-offline.sh, migrate-export.sh, migrate-import.sh, master-https.sh, master-portal.sh
master_app/    «Master» subscriber app (Flutter, Android + web portal)
manager_app/   «المدير» manager app (Flutter, Android) + native Kotlin in manager_app/native/
.github/workflows/build.yml   CI: builds both APKs, web portal, and the Offline-Update bundle
```
Not in git (by design): `.env`, `*.db`, `server/proofs/`, `server/releases/`, signing keystore. Never commit them.

## 3. Production environment
- Server: Ubuntu, service `master-topup`, code in `/opt/master-topup`, venv `/opt/master-topup/venv` (Python 3.11 —
  system python3 on these boxes is old: 3.6 on the SAS box, so **all server code must parse under Python 3.8**:
  check with `ast.parse(src, feature_version=(3,8))`; no walrus/match, `typing.List/Optional`).
- Port 8090 = API for the apps; 8443 = HTTPS browser portal (owner's own cert). External DDNS host is set in the apps.
- SAS4 runs on the same LAN. SAS DB: MySQL `sas4` (creds in `/opt/sas4/site/*/backend/.env`).
- Deploy = owner downloads `Offline-Update` artifact (master-update.zip: server + portal + both APKs +
  `install-offline.sh`) and runs it; it compile-checks with the venv python, backs up, copies, restarts, rolls back on failure.
- Publish APKs to clients: `POST /api/manager/app/upload` with header `X-Manager-Key`, `app=client|manager`.
- Full offline migration to a new box: `migrate-export.sh` / `migrate-import.sh` (bundles standalone Python, wheels,
  data, .env, DB, certs, services).

## 4. CI (GitHub Actions)
- Repo is **public** (to get free minutes). Workflow builds only when `master_app/**`, `manager_app/**` or
  `.github/workflows/**` change. **Server-only changes don't trigger a build** → run it manually
  (`gh workflow run build.yml --ref main`) so a fresh Offline-Update artifact exists.
- Jobs: build matrix (Master, Manager) → web → offline (artifact `Offline-Update`); smoke (emulator) only on demand
  (`workflow_dispatch smoke=true` or `[smoke]` in the commit message).
- CI pushes "web portal build [skip ci]" commits → always `git fetch` + rebase before pushing.
- Occasional Gradle/Maven network flakes → just rerun failed jobs.

## 5. SAS4 facts (verified)
- Admin API base `/admin/api/index.php/api/`, body `{"payload": CryptoJS.AES(json)}` (see sas_client.py, decrypt_payload.py).
- Profile fields (from `sas_profiles`): `daily_traffic_limit`, `daily_next_profile_id`, `quota_next_profile_id`,
  `expired_next_profile_id`, `carry_over`, `reset_expiration_on_activation`, `available_ucp` (visible to client),
  `extension_allowed_profiles`, `limit_traffic`, `traffic_amount` (MB). Daily limit = upload+download.
- User list extra columns: `available_traffic`, `debt_days`. Unlimited profiles (`limit_traffic` false) must never be
  counted as "traffic expired".
- Subscriber portal renew: `POST user/activate {uuid: <uuid4>, current_password}` (from the portal's main JS).
- Past incident: subscribers kicked = MikroTik CHR wrong clock → stale `radacct` sessions → `exceeded_max_sessions`.
  Fixed clock + closed stale sessions. A later periodic Disconnect-Request came from a non-official licence emulator on
  the SAS box — **we do not help install/repair licence bypasses**; recommended a real licence.

## 6. Top-up flow (core business)
1. Client transfers via Vodafone Cash / InstaPay, opens «شحن رصيد بالتحويل», enters sender number + amount.
2. Manager app's NotificationListener (Kotlin, `native/NotifListener.kt`) forwards wallet notifications to
   `POST /api/manager/notification`; server parses & matches amount/phone within a time window → deposits in SAS.
   Listener splits grouped notifications (MessagingStyle/InboxStyle/BigText), dedups per message, and every 30 s
   re-scans `activeNotifications` (Android drops callbacks when many arrive). Server dedups by package+body+minute.
3. No notification in time → client uploads proof image → shows in manager «قيد المراجعة».
   Auto-proof: if a proof image exists and the manager hasn't reviewed within N min (default 1, setting
   `auto_proof_minutes`) the server credits automatically; manager later marks ok/suspect (suspect can withdraw/disable).
   A late notification confirms an auto-credited request.
4. Max amount per method (default 20000) editable from manager settings.
5. **Match by SENDER PHONE, credit the ACTUAL transferred amount (2026-12-31).** Clients often type the wrong amount
   (say 50, send 60; say 20, send 10). So both match paths now match on the sender's phone (`sender_matches`, within the
   time window) **without** an amount gate, and `complete_request` credits the amount parsed from the SMS/notification
   (`amount=n/s amount`), not what the client typed. When they differ, the request note records it
   (`auto… | العميل كتب X والمحوَّل فعلاً Y`). Instapay (no sender phone) still matches by amount. Low parse-confidence →
   review as before.
6. **Dismiss the notification after reading (2026-12-31).** `NotifListener.handle` calls `dismiss(sbn)` (cancelNotification)
   once a wallet notification is forwarded (and on a later dup hit in the 30s re-scan), so processed notifications are
   cleared from the tray and can't re-conflict. Gated by `flutter.notif_dismiss` (default on), toggle in Settings
   («مسح الإشعارات بعد قراءتها»). Only clearable notifications are cancelled.
   **SMS-safe (owner report 2026-12-31): `dismiss` NEVER cancels the SMS/Messages app's notification nor any
   `FLAG_GROUP_SUMMARY`.** When a wallet transfer arrives as SMS, the Messages app shows ONE consolidated notification;
   cancelling it wiped ALL the owner's SMS (bank OTP, personal) → "the whole phone goes silent / all notifications gone".
   `NotifListener.isSmsApp()` (default-SMS package via `Telephony.Sms.getDefaultSmsPackage` + a known-SMS-package set)
   is skipped, as are group summaries — so only a dedicated wallet-APP's own notification (Vodafone Cash / InstaPay app)
   is cleared. The app never touches the phone's ringer/DND/volume. The manager app's OWN alert sound is a separate,
   already-scoped toggle: `flutter.alerts_sound` → `Alerts.chan()` posts to `CHANNEL_SILENT` (IMPORTANCE_LOW, setSound null)
   instead of `CHANNEL`, affecting only the manager app's notifications.
7. **Shape-learning confidence rises GRADUALLY (owner asked 2026-12-31).** `notif_shapes` keeps a `hits` counter per
   notification shape. Learning now also fires on a **successful auto-credit with a strong match** (sender-phone match or
   instapay + confidence ≥ `AUTO_CONFIDENCE`), not only on manual approve — `_match_notifications` calls `_learn_from`
   right after `complete_request` in the auto-credit branch. `notif_ai.analyze` no longer jumps a learned shape to 1.0;
   for a learned **incoming** shape it keeps using the stored `amount_index` and returns
   `confidence = min(1.0, base + LEARN_STEP*hits)` (`LEARN_STEP=0.05`, base = the heuristic conf, floor 0.7 if the
   keywords alone don't read as incoming). So a wallet shape climbs 0.85 → 0.90 → 0.95 → 1.00 over ~4 confirmed
   transfers, instead of 100% from the first. Why wallet starts ~0.85 while instapay is ~1.0: the wallet/bank SMS also
   contains the **balance** ("رصيدك الحالي 3,037.79"), a second money-shaped number that competes with the transfer
   amount and narrows the best-vs-second gap; the instapay message has only one money number (counterparty is an
   `@instapay` handle, not a number). Server-only change → **no CI auto-build; run `gh workflow run build.yml --ref main`**.

8. **Data retention — auto-delete old completed-transfer proofs/records (owner asked 2027-01-02, to shrink data).**
   Two settings keys: `proof_keep_days` (delete the proof IMAGE of a `status='completed'` request older than N days, keep
   the row → `proof_path=NULL`) and `tx_keep_days` (delete the completed request ROW + its image). Age from `updated_at`
   (completion time). **0 = off** (keep forever), both default off. Only `status='completed'` rows are touched — pending /
   review / awaiting are never deleted. `retention_cleanup()` runs in `_retention_loop` (every 6 h) and **immediately on
   PUT** (the save returns how many were cleaned). Endpoints `GET/PUT /api/manager/retention` (GET also returns
   `proof_count` = files in PROOF_DIR, `completed_count`). Manager settings page «تخفيف حجم البيانات» card: two dropdowns
   (متقفول / أسبوع … سنة) + a permanent-delete warning. Deletion is irreversible (`_delete_request` removes file + row).

## 7. WE (Telecom Egypt) line monitor — `we_client.py` + WE section of `app.py`
All requests captured from https://my.te.eg (Angular app → `https://api-my.te.eg/echannel/service/besapp/base/rest/busiservice`).
Headers: `channelId: 702`, `isSelfcare: true`, `csrftoken: <token from login>`, Origin/Referer `https://my.te.eg`.
- **Login** = captcha first: `POST https://captcha.te.eg/api/Captcha/GenerateCaptcha
  {merchantName:"E-Care", serviceName:"Login", identifier:<number>}` → `{status, token, requireInteraction, captcha}`.
  `captcha` is a `data:image/jpeg;base64,…`. If `requireInteraction=false` (captcha null) login with `imgCode:""`.
  `status:"Blocked"` = too many attempts, wait. Then `POST /v1/auth/userAuthenticate
  {acctId:"FBB"+number-without-0, password, appLocale:"en-US", isSelfcare:"Y", isMobile:"N", imgCacheKey:<token>,
  imgCode, isConvergent:"0"}`. Captcha can't be solved automatically → manager app shows the image, owner types it.
  Session (cookies+token) is saved in settings `we_session` and kept alive every 4 min.
- **Units (verified against the site):** balance `cbs/ar/queryBalance{acctId}.totalAmount / 10000` = EGP;
  offering prices `/ 10000` (Elite plan 35000000 = 3500 EGP; Giga tank 2000 GB = 20000000 = 2000 EGP);
  card payment `amount` = EGP × 10000 (WE deducts VAT from it).
- Quota: `cz/cbs/bb/queryFreeUnit`. Optional manager setting «الكمية الكلية» (`we_total_gb`): percent = remaining / total.
- Subscribed offerings: `cz/v1/auth/getSubscribedOfferings {msisdn, numberServiceType, groupId}` → main plan is the item
  with `main:true, addOn:false` (`renewalDate` ms, `remainingDaysForRenewal`, `price`).
- Available add-ons to buy: `cz/v1/offering/queryChangeAddonList {accessNumber:"FBB…", numberServiceType:"FBB",
  groupId:"", currentMainId:"", locale:"en-US", paidType:"", channelId:"WEB_APP", businessCode:""}` →
  `availableAddOnOfferingsList[].childGroups[].availableAddOnOfferingList[] {offerId, offerEnName, price, subType}`
  ("WE Top UP / One time" holds the 2000 GB tank).
- Buy add-on (paid from account balance): `cz/v1/business/orderCommitForSupplementaryOffer
  {businessCode:"ChangeOffering", subscriberId, ownerType:"S", orderInfo:null, subsProductBeanList:[{subscriberId,
  offeringId:<offerId>, prodName:"", operType:"1", effectType:"2", quantity:1, primaryFlag:"N"}], locale:"en-US"}`.
  Insufficient balance → `body.retCode == "60107472035"`.
- Saved cards: `cz/v1/pay/getCustomerTokens {acctId, isFmc:false}` → `[{customerTokenId, number(masked), brand, month,
  year, cardHolderName}]`. Pay: `cz/v1/pay/paymentWithSavedCard {serviceNumber:<number without 0>, customerTokenId,
  numberServiceType:"FBB", amount, cvv, payOrRechargeTo:"currentNumber"}` → `{transactionId, needValidateFlag}`.
- Behaviour: auto-buys the selected add-on once per dip below threshold (from balance only); alerts (manager app via
  pending-count, Telegram, e-mail) for low quota, insufficient balance (critical, repeats), low balance early warning
  (< N add-on prices), captcha needed, and **main-plan renewal reminder** (X days before; required balance = plan price
  + reserved add-on price; daily; on/off switch). **Main plan is never renewed automatically.**

## 8. Hard rules / decisions already made (don't reopen without the owner)
- **CVV is never stored, logged or automated.** Card top-up is manual only: owner picks the card + types CVV each time
  in the manager app; server forwards it to WE in the same request and drops it. No scheduled card charging.
- WE password, Telegram bot token, mail app-password live server-side only; API never returns them.
- Settings/admin credentials never exposed to client apps. Don't commit `.env`, DB, keystore, proofs.
- Don't set GitHub secrets via tooling — the owner adds them.
- No help with SAS licence bypass/emulator.

## 9. Manager app map (manager_app/lib/pages)
users (filters: debt / expired days / expired traffic / negative balance), user_detail, profiles + profile_edit
(visibility, allowed extensions, FUP next-profiles, daily limit, MB/GB/TB units), requests (auto-credited badge,
ok/suspect), sms, messages, tickets, cards (voucher series/designs), journal, settings (card shading 0–90 % with off
switch, auto-proof minutes, max amounts, notification-app picker + diagnostics), sstp_page (multiple SSTP accounts to
MikroTik, Open SSTP Client MIT code in native/osc), we_page (WE monitor, captcha login, add-on picker, main plan card,
pay-by-saved-card dialog, Telegram/e-mail settings). `api.dart`: note PUT/PATCH must use http.put/patch (a past bug sent them as GET).

## 10. Open items / ideas not done yet
- **Next update (owner asked, 2026-12-22): daily SAS4 DB backup at 04:00 Cairo, keep last 7.** Context: a power cut on
  2026-12-22 06:00 corrupted MySQL 5.7's redo log (missing MLOG_CHECKPOINT); recovered via innodb_force_recovery=6 →
  mysqldump --all-databases → fresh `mysqld --initialize-insecure` → import. Old datadir kept at /var/lib/mysql.broken-20261222.
- **Next update (owner asked, 2026-12-22): central error log on the server.** Every Manager-app error — balance top-up
  failures, add-on purchase failures, charging-phone job errors, and any other error the app shows — is sent to the server
  and stored there (no CVV/passwords/OTP in it), so the owner can review it later or ask for it (manager page + Telegram command).
- **Next update (owner asked, 2026-12-24): captcha photo on Telegram is cropped on the left** in the chat preview
  (owner must open it to read it all). Cause: the captcha image is very wide, and Telegram crops extreme aspect ratios in
  the preview. Fix plan: before `_tg_broadcast_photo`, pad the image (white margins, no scaling of the text) to a ratio
  Telegram shows whole (≈ 2:1 or less), and scale it up so it is readable. Check that Pillow is in the venv/wheels first.
- **With the next change the owner asks for:** remove the one-shot "no-CVV payment test" (button «تجربة: دفع 5 ج من غير CVV»
  in we_page.dart `_noCvvTest`, endpoint `POST /api/manager/we/pay-test-no-cvv`, `WE.pay_card_no_cvv_test`).
  Result of the test: WE **rejected** payment without CVV → card auto-charge is not possible; keep balance-based auto add-on.
- Verify on the real line: captcha-less login path, plan reminder texts, first real auto add-on purchase.
- **Direct-mode add-on purchase — resolved by design (2026-12-26).** The site's real `orderCommitForSupplementaryOffer`
  (captured, charge diag `site-order`) carries request-signing headers made by the site's own JS: `deviceId`,
  `x-client-time`, `x-init-time`, `whiteReqHeaderSign`, `whiteReqBodySign`, `reqHeaderSign`, `reqBodySign`. Without them WE
  returns HTTP 500 in ~20 ms. **We do not reproduce these signatures outside the site** (that would be evading WE's
  protection). So «مباشر» mode = direct login / cards / card payment (no signing needed, verified working, incl. 20 EGP
  payment without OTP) + offer/price check, then the purchase itself is done on the real site page in the WebView.
- AirOS reboot (captured 2026-12-27): POST /reboot.cgi  body reboot=yes  + X-CSRF-ID. Manager signal page ⋮ → reboot.
- MikroTik multi-router management (WinBox-like via RouterOS API) — requested once, never scoped.
- SAS NAS hygiene: an unregistered NAS was sending to SAS; all NAS share a weak secret — advised to change.

## 12. WhatsApp client notifications (built 2026-12-30)
- **Unofficial** library (owner chose it over official Cloud API, warned about ban risk). Separate Node service
  `wa-gateway/` (Baileys) runs on the server at `127.0.0.1:8099` (systemd `master-wa`, code in `/opt/master-wa`).
  QR login once (shown in `journalctl -u master-wa -f` or `GET /qr`), auth persisted in `/opt/master-wa/auth`.
  Built-in ban mitigation: random 4-9s delay, hourly cap (250), opt-out on reply «الغاء/stop», `onWhatsApp` check.
  Endpoints (localhost, optional `X-WA-Key`): `/send {to,text}`, `/status`, `/qr`, `/pair {number}`, `/optout`, `/logout`.
  Default install uses **no key** (localhost-only) → nothing to type in the app. Runs on the glibc-217 Node 20 build
  (`/opt/node-v20*-linux-x64-glibc-217`) because Ubuntu 18.04/glibc 2.27 can't run official Node 20; install.sh handles this.
- **Baileys MUST be 7.x (currently 7.3.1), NOT 6.7.x.** WhatsApp migrated accounts to LID addressing; on a migrated
  account 6.7.x connects but returns `bad-request` on EVERY send (symptom: `error in handling message` on a peer `@lid`
  pkmsg, `fetchProps`/init-queries time out). v7.3.1 handles LID and sends fine — verified on this box (2026-12-30).
  The separate SAS panel `/var/www/html/app/panel/whats` (PM2 `whatsapp-service`, Baileys 6.7.21) is broken by the same
  LID issue; it's PM2-stopped so it won't fight our gateway over the shared number. Don't run two Baileys companions on
  one number (→ 401-logout loops). For a scannable QR the gateway can be temporarily bound to 0.0.0.0 (WA_HOST), revert
  to 127.0.0.1 after linking.
- Server: `server/wa_client.py` (sender + Egypt number format `0..→20..` + template render + status).
  `app.py` WA section: settings (`wa_*` keys), hooks on **deposit** (`complete_request`) and **add-on buy** (`buy_addon`),
  and one periodic `_wa_scan` (every 30 min, single `list_users`) doing:
  - near-expiry reminder (once/day after `wa_expiry_hour`, within `wa_expiry_days`) — **only while `1 ≤ remaining_days ≤
    wa_expiry_days`** (countdown, template `wa_tpl_expiry`). **Expired (`remaining_days ≤ 0`)** now sends a SEPARATE
    message `wa_tpl_expired` **ONCE per package cycle** (owner 2027-01-01: expired clients were getting the reminder every
    day). Persistent dedup `exp0_sent` keyed `username|expiration[:16]` (NOT reset daily, unlike `exp_sent`) → fires once,
    and again only if they renew (expiration changes) and expire later. Manager wa_page has both templates.
  - quota warning **80% & 100%**, dedup once per package cycle (expiration[:16]),
  - **debt/payment reminder (owner asked 2027-01-01)** — `wa_on_debt` (default **off**), once/day after `wa_debt_hour`
    (dedup `debt_sent`, reset daily → repeats every day until paid). Covers **two separate ledgers**: negative balance
    (`balance < 0`, from the list) **and** recorded debt (`debt_days > 0` → fetch `user/debt/{uid}` **only for those
    users**, not all). `due = abs(neg balance) + debt amount`; sends when **`due > 0`** — i.e. ANY negative balance or
    ANY debt, **no minimum** (owner 2027-01-01: reminded even a -0.5 balance; a small *positive* balance under 1 EGP with
    no debt is NOT reminded). Template `wa_tpl_debt` (vars add `{due}` and `{debt}`). Stops automatically once
    balance/debt clear. Manager app wa_page: toggle «تذكير السداد» + hour + editable template (min-amount field removed).
  Quota % reuses the app's own math: `available_traffic` (remaining bytes from the user list) ÷ `_profile_limit_bytes`
  (unlimited profiles limit=0 → skipped). No guessing — same fields the client app uses in `/api/my/usage-alerts`.
  Manager API: `GET/PUT /api/manager/wa`, `POST /api/manager/wa/test`.
- Manager app: Settings → «واتساب العملاء» (`wa_page.dart`): enable, company, per-event toggles (deposit/addon/expiry/quota),
  expiry days+hour, editable templates (vars `{name}{amount}{balance}{cur}{company}{addon}{expiry}{days}{remaining}{percent}`),
  test button, live gateway status + log.
- Deploy: server part via normal Offline-Update. Gateway is NOT in the bundle — install on the server from the repo:
  `git clone/pull` then `cd wa-gateway && bash install.sh` (needs Node 18/20). Then QR login, then enable from manager settings.

## 11. How to continue in a new tool
1. Clone `https://github.com/wakwakbatbat-stack/MASTER-SAS4-APP` (public).
2. Give the assistant this file first. Claude Code reads `CLAUDE.md` automatically when opened in the repo.
3. For anything touching SAS4/WE: capture the real request first (section 1), then code, then mock-test, then push,
   then tell the owner which Actions run/artifact to deploy.

## 13. DD-WRT access points in the signal group (captured 2026-12-31 from a real device)
Device: TP-Link Archer C7 v2 running **DD-WRT v3.0 r52894 std**, at http://11.11.11.250 (LAN), AP on wlan1 (5GHz, QCA988x 802.11ac).
Owner wants DD-WRT APs added to the Master manager **signal group** (`signal_page.dart` / `/api/manager/signal/*`, today UBNT/AirOS-only via `ubnt_client.py`) to: see live stats like the LiteBeam Gen2, change the channel, and reboot. All requests below were captured live from the device (DevTools/JS on the real panel) — do not guess.
- **Auth:** HTTP Basic Auth (DD-WRT), over **http** (not https). Send `Authorization: Basic base64(user:pass)`. (UBNT devices use https+login cookie; DD-WRT is http+basic — keep a `kind`/`scheme` per device.)
- **Live status (GET):** `GET /Status_Wireless.live.asp` → DD-WRT text format: a run of `{var::value}` blocks. Key var `active_wireless` = one flat **single-quoted CSV**, **15 fields per client, in order**:
  `[mac, name, iface, uptime, txrate(e.g. 234M), rxrate, info(e.g. VHT80SGI), signal_dBm(-62), noise_dBm(-95), snr_dB(33), quality_x10(760→76%), chain1_dBm(-63), chain2_dBm(-70), chain3(0), chain4(0)]`.
  (`Status_Wireless.asp` rendered also shows AP-level: SSID, Channel string e.g. "64 + 58 (5320 MHz VHT80)", Channel Quality %, TX Power 24 dBm, Rate, Encryption WPA2-PSK, Connected Clients, Wireless Packet RX/TX ok/err %. Prefer live.asp for polling.)
- **Change channel (live apply) (POST):** GET `Wireless_Basic.asp`, collect ALL fields of `form name="wireless"`, override `wlan1_channel` (5GHz radio), then POST to `apply.cgi`.
  - `wlan1_channel` VALUE = **center freq in MHz**, not the channel number: `0`=Auto, `5180`=ch36 … `5320`=ch64 … `5805`=ch161 (25 options captured). Current 5320.
  - optional `wlan1_channelbw`: `20`|`2040`(dynamic 20/40)|`40`|`80`(VHT80)|`10`|`5`. Current `80`.
  - control fields for a **live** apply: `submit_button=Wireless_Basic`, `action=ApplyTake`, `submit_type=save`, `change_action=gozila_cgi` (Save-only, applies on reboot = `action=Apply`). The "Apply Settings" button runs `to_apply`→`applytake()` which sets `action=ApplyTake` and submits the whole form.
  - NB: 2.4GHz radio would be `wlan0_channel`; this unit's AP is wlan1.
- **Reboot (POST):** `POST /apply.cgi` with `submit_button=Management` and `action=Reboot` (from the Administration→Management "Reboot Router" button → `to_reboot(form)` → action=Reboot; form name "setup" posts to apply.cgi).
- Plan: add `kind` (+`scheme`) column to `sig_devices`; new `server/ddwrt_client.py` (status/summarize/set_channel/reboot); branch the poll loop, `/signal/devices/test`, `/reboot`, `/radio` by kind; `signal_page.dart` add-device dialog gets a type picker (LiteBeam-AirOS vs DD-WRT); DD-WRT card shows AP + clients list + channel dropdown + reboot. An AP is multi-client (list of stations), unlike the point-to-point LiteBeam (local+remote) — show per-client signal/noise/snr/rates.

### §13 update — validated LIVE on the real devices (2026-12-31)
Two DD-WRT units form a point-to-point link: **.250 ABEED (build 52894) = AP/إرسال on wlan1 5GHz VHT80**; **.249 KT-MA7TA-RECIVED (build 50551) = Client/استقبال (wlan1 in client mode)**. Findings from capturing + a controlled live test (changed .250's channel 64→36→64, link recovered fully):
- **Mode (AP vs Client) is NOT reliably readable over raw HTTP** — the wireless-basic `<select>` options/selected and labels are built by the page JS (i18n like `wl_basic.client`), and `live.asp` has no mode var. So **do not auto-detect**: the manager app now asks the owner to pick إرسال/استقبال per DD-WRT device (role ap/sta), and channel-change is offered only for role=ap.
- **Channel select options ARE in raw HTML on build 52894 (25 opts, wlan1_channel)** but on build 50551 they are JS-built (raw parse = 0). A client radio has no settable channel anyway. `_pick_radio` picks the radio with the most channel options (prefers the connected client's iface).
- **Channel VALUE = centre MHz** (0=Auto, 5180=ch36 … 5805=ch161).
- **nctrlsb (secondary-channel code) MUST match the target channel** or the radio comes up "Unknown" (link dies). The device computes it via JS `setChannelProperties`. Captured the full **VHT80** table live (now in `ddwrt_client._NCTRLSB_VHT80`): pattern repeats every 4 channels = ulu, ull, luu, lul. Only VHT80 captured → set_channel refuses non-VHT80 (reads current bw from `live.asp` wl_channel string "…VHT80").
- **Channel change that WORKS (validated live, client reconnected, SSID/security preserved, NO reboot needed):** a *minimal* POST to `apply.cgi`: `submit_button=Wireless_Basic & action=ApplyTake & submit_type=save & change_action=gozila_cgi & wlanX_net_mode=mixed & wlanX_channelbw=80 & wlanX_channel=<mhz> & wlanX_nctrlsb=<table> (+ wlN_nctrlsb=<table>)`. Do **NOT** replay the whole form from raw HTML — the select current-values aren't in it (you'd send net_mode="" → disabled, etc. and kill the radio). The owner suggested Save→Apply→Restart, but with the correct nctrlsb a single ApplyTake already activates it and the client follows (reboot not required). net_mode=mixed is assumed (both their APs are mixed/VHT80).
- **Reboot (confirmed on both builds):** `POST apply.cgi submit_button=Management & action=Reboot`. The device drops the connection while rebooting, so `ddwrt_client.reboot()` treats any post-send connection error (not 401) as success — that was why it looked like "no response".

### §13 fixes (validated live 2026-12-31 PM)
- **Channel option LABELS are JS-built** in raw HTML (`<option value="5180">36 - 5180 "+wl_basic.mhz+"</option>`, Auto = `"+share.auto+"`). The VALUES (mhz) are clean. So `channel_options()` now builds the label from the mhz via `_MHZ_TO_CH` ("قناة 64 — 5320 MHz" / "تلقائي"), ignoring the raw text, and skips options with no numeric value.
- **Current channel**: `live.asp wl_channel` is a string like `"64 + 58 (5320 MHz VHT80)"` → `summarize()` extracts the freq from `(\d+)\s*MHz` (5320) so `channel_mhz`/`channel_ch` are right (was None before → dropdown showed Auto as current).
- **Channel sheet button** now enables as soon as a channel is picked (`_sel != null`), not only when it differs from a (possibly mis-read) current.
- **Reboot needs `commit=1`.** The real "Reboot Router" POST is `submit_button=Management & action=Reboot & submit_type= & change_action= & commit=1` (47 fields total, no token). Without `commit=1` apply.cgi does nothing → that was the "no response". `reboot()` now sends commit=1 (+ empty submit_type/change_action). **Verified live**: POST → .250 went DOWN → back UP on ch64 in ~40s, client reconnected.

### §13 fixes round 2 (root causes found live 2026-12-31 PM)
- **apply.cgi needs a `Referer` header (CSRF) — this was the real reboot/channel blocker.** A POST with no Referer returns **HTTP 400** (device ignores it) — that's why reboot/channel "did nothing" from the server (urllib sends no Referer; the browser does). `ddwrt_client._req` now sends `Referer: http://<host>/` + `Origin` + a browser `User-Agent` on every POST (the root URL as Referer is accepted — verified: the first successful live reboot had the root as its referer). GET (status/live) needs none.
- **Channel option VALUES are also JS-built now** (sometimes `<option>` has no `value=` at all — set from a `rel='{...}'` blob by JS; earlier in the day they had values). So parsing Wireless_Basic.asp server-side is unreliable. `channel_options()` now **builds the list from the captured `_NCTRLSB_VHT80` table** (Auto + 24 VHT80 channels) — no page parse — so the dropdown always populates. Radio for set_channel comes from the connected client's iface (status), not the page.
- **LAN/Ethernet port speed is NOT exposed by DD-WRT's web API** in a parseable live endpoint (checked Status_Router/Lan.live.asp and Info.htm — only "viewport"/CSS matched). ~~So the signal card hides the «كارت الشبكة» line for DD-WRT.~~ **Superseded below — now fetched via the Command Shell.**

### §13 LAN/Ethernet port speed via Command Shell (captured + validated live 2026-12-31 PM, no SSH)
The owner asked to "enable SSH" to read the Ethernet port speed (10/100 vs gigabit). **No SSHd needed** — DD-WRT's built-in **Command Shell** (Administration → Commands, on `Diagnostics.asp`) runs shell commands over plain HTTP, reusing the same Basic-auth + Referer we already have. Captured the whole mechanism live on .250:
- **Run a command:** POST `apply.cgi` with `submit_button=Ping & action=ApplyTake & submit_type=start & change_action=gozila_cgi & ping_ip=<command>` (+ the §13 `Referer` header, same CSRF rule). The command field is `ping_ip` (DD-WRT reuses the "ping" form as its shell). **The output comes back in the POST response body**, wrapped as `var table = new Array("\tline1","line2",…);` — NOT in a later GET of Diagnostics.asp, NOT in `Statusinfo.live.asp` (that's only the uptime/ipinfo status bar), NOT in `ping.cgi`. A plain GET shows nothing because the page injects the response into a `<script>` node. So: POST → parse the response body. (Couldn't reproduce the POST from injected browser JS — the page's CSP blocks scripted fetch/XHR to apply.cgi but allows the page's own prototype.js Ajax; urllib on the server has no such restriction, same as reboot/channel which are verified live.)
- **Command used (read-only, fixed — NOT a general command runner):** `{ swconfig dev switch0 show; swconfig dev eth0 show; swconfig dev eth1 show; } 2>/dev/null | grep -i 'link:'`. Real output format (captured live on .250, Archer C7 QCA8337):
  ```
  link: port:0 link:up speed:1000baseT full-duplex txflow rxflow        ← CPU internal port (no "auto")
  link: port:1 link:down
  link: port:2 link:up speed:1000baseT full-duplex txflow rxflow auto    ← PHYSICAL port (autonegotiated)
  link: port:3/4/5 link:down
  link: port:6 link:up speed:1000baseT full-duplex txflow rxflow         ← CPU internal port (no "auto")
  ```
- **Physical vs CPU ports (no guessing):** a real physical port that autonegotiated ends with **`auto`**; the internal CPU/GMAC ports (always forced 1000) don't. `ddwrt_client.lan_speed()` parses `link: port:N link:(up|down) … speed:(\d+)baseT … (full|half)-duplex … [auto]`, takes the up ports **with `auto`** as the physical card (falls back to all up ports with `physical:false` if none carry `auto`), and reports `{speed_mbps, gigabit, duplex, label, physical, ports}`. Result **cached 120 s per host** (`_LAN_CACHE`, module-level) so the signal poll doesn't run a shell command every cycle. `summarize()` now fills `lan` from it (best-effort, `{}` on any error).
- **Manager app:** `signal_page.dart` now **shows** the «كارت الشبكة» line for DD-WRT (`_lanLineDdwrt`, green = gigabit/1000, yellow = 100/10, "(تقريبي)" when `physical:false`); the line is hidden only when the device returns no speed (no empty "—"). Also added to the add-device test result.
- NB: `swconfig show` reports the **negotiated link speed**, not raw card capability — a gigabit card on a 100M cable/peer shows 100. That's the useful value anyway (spots a port stuck at 100). On the .249 client (build 50551) the switch dev name may differ — the command tries switch0/eth0/eth1 and the line just hides if none match (verify on .249 when convenient).
