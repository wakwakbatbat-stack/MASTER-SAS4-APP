import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// خطوط WE: الكمية والرصيد، الشحن التلقائي لباقة إضافية، والتنبيهات (برنامج المدير + تيليجرام)
class WePage extends StatefulWidget {
  const WePage({super.key});
  @override
  State<WePage> createState() => _WePageState();
}

class _WePageState extends State<WePage> {
  Map? _d;
  bool _loading = true;
  bool _busy = false;
  String? _err;
  String? _captcha; // صورة كود WE (base64)
  final _code = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/we') as Map;
      if (mounted) setState(() { _d = r; _err = null; _loading = false; });
    } on ApiError catch (e) {
      if (mounted) setState(() { _err = e.message; _loading = false; });
    }
  }

  Future<void> _post(String path, String done) async {
    setState(() => _busy = true);
    try {
      final r = await Api.req('POST', path) as Map;
      final res = r['result'] as Map?;
      setState(() => _d = r);
      if (!mounted) return;
      if (res != null && res['ok'] == false) {
        snack(context, '${res['error']}', error: true);
      } else if (res?['insufficient'] == true) {
        snack(context, 'رصيد حساب WE مش كفاية — اشحن بالفيزا من موقع WE', error: true);
      } else {
        snack(context, res?['renewed'] == true ? 'اتشحنت الباقة الإضافية ✓' : done);
      }
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _getCaptcha() async {
    setState(() => _busy = true);
    try {
      final r = await Api.req('GET', '/api/manager/we/captcha') as Map;
      if (r['logged_in'] == true) {
        if (mounted) snack(context, 'اتسجل الدخول لحساب WE ✓ (WE ما طلبش كود)');
        setState(() => _captcha = null);
        _load();
        return;
      }
      setState(() {
        _captcha = '${r['image'] ?? ''}';
        _code.clear();
      });
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _login() async {
    if (_code.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final r = await Api.req('POST', '/api/manager/we/login', {'code': _code.text.trim()}) as Map;
      setState(() {
        _d = r;
        _captcha = null;
      });
      if (mounted) snack(context, 'اتسجل الدخول لحساب WE ✓');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
      _getCaptcha();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _captchaCard() {
    Widget img = const SizedBox.shrink();
    final raw = (_captcha ?? '').split(',').last;
    if (raw.isNotEmpty) {
      try {
        img = Container(
          color: Colors.white,
          padding: const EdgeInsets.all(6),
          child: Image.memory(base64Decode(raw), height: 70, fit: BoxFit.contain, gaplessPlayback: true),
        );
      } catch (_) {}
    }
    return CardBox(
      borderColor: kStYellow.withValues(alpha: 0.8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('تسجيل الدخول لحساب WE', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text('WE بيطلب كود الصورة عند الدخول. اكتبه مرة، والسيرفر بيحافظ على الجلسة شغالة بعد كده.',
            style: TextStyle(color: kMuted, fontSize: 12)),
        const SizedBox(height: 10),
        if (_captcha == null)
          OutlinedButton.icon(
            onPressed: _busy ? null : _getCaptcha,
            icon: const Icon(Icons.image_outlined, size: 18),
            label: const Text('هات صورة الكود'),
          )
        else ...[
          Row(children: [
            Expanded(child: img),
            IconButton(tooltip: 'صورة تانية', onPressed: _busy ? null : _getCaptcha, icon: const Icon(Icons.refresh)),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: _code,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 20, letterSpacing: 4),
            decoration: const InputDecoration(labelText: 'الكود اللي في الصورة'),
            onSubmitted: (_) => _login(),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _busy ? null : _login,
            icon: const Icon(Icons.login, size: 18),
            label: const Text('دخول'),
          ),
        ],
      ]),
    );
  }

  Widget _planCard(Map p, Map s, Map st) {
    final ren = int.tryParse('${p['renewal_at'] ?? ''}');
    final d = ren == null ? null : DateTime.fromMillisecondsSinceEpoch(ren * 1000);
    final left = d == null ? null : d.difference(DateTime.now()).inHours / 24;
    final price = num.tryParse('${p['price'] ?? ''}') ?? 0;
    final bal = num.tryParse('${st['balance'] ?? ''}');
    final reserve = s['auto'] == true ? (num.tryParse('${st['addon_price'] ?? ''}') ?? 0) : 0;
    final need = price + reserve;
    final ok = bal != null && bal >= need;
    final pa = _d?['plan_alert'] as Map?;
    return CardBox(
      borderColor: pa != null ? (ok ? kAccent : kStYellow).withValues(alpha: 0.7) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.event_repeat, color: kAccent),
          const SizedBox(width: 8),
          Expanded(child: Text('الباقة الأساسية: ${p['name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.bold))),
          Text('${_n(price)} ج.م', style: const TextStyle(fontWeight: FontWeight.bold)),
        ]),
        const SizedBox(height: 8),
        if (d != null)
          Text('ميعاد التجديد: ${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}'
              '  (فاضل ${left!.ceil().clamp(0, 999)} يوم)', style: TextStyle(color: kMuted)),
        Text(
          reserve > 0
              ? 'الرصيد المطلوب: ${_n(need)} ج.م (${_n(price)} الأساسية + ${_n(reserve)} محجوزين للباقة الإضافية)'
              : 'الرصيد المطلوب: ${_n(need)} ج.م',
          style: TextStyle(color: kMuted, fontSize: 12),
        ),
        if (bal != null)
          Text(ok ? 'الرصيد كفاية ✓' : 'ناقص ${_n(need - bal)} ج.م',
              style: TextStyle(fontSize: 12, color: ok ? kStGreen : kStYellow, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Text('مش بيتجدد تلقائي من البرنامج', style: TextStyle(color: kMuted, fontSize: 11)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: s['plan_remind'] == true,
          onChanged: _busy
              ? null
              : (v) async {
                  setState(() => _busy = true);
                  try {
                    final r = await Api.req('PUT', '/api/manager/we/settings', {'plan_remind': v}) as Map;
                    setState(() => _d = {...?_d, ...r});
                  } on ApiError catch (e) {
                    if (mounted) snack(context, e.message, error: true);
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
          title: Text('نبّهني بميعاد التجديد (قبلها بـ ${_n(s['plan_days'] ?? 3)} يوم)', style: const TextStyle(fontSize: 13)),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _payDialog,
          icon: const Icon(Icons.credit_card, size: 18),
          label: const Text('اشحن الرصيد بالفيزا'),
        ),
        TextButton.icon(
          onPressed: _busy ? null : _noCvvTest,
          icon: const Icon(Icons.science_outlined, size: 18),
          label: const Text('تجربة: دفع 5 ج من غير CVV'),
        ),
      ]),
    );
  }

  Future<void> _noCvvTest() async {
    List<Map> cards;
    setState(() => _busy = true);
    try {
      final r = await Api.req('GET', '/api/manager/we/cards') as Map;
      cards = ((r['data'] as List?) ?? const []).whereType<Map>().where((c) => c['expired'] != true).toList();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || cards.isEmpty) return;
    String sel = '${cards.first['id']}';
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('تجربة دفع من غير CVV'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('هيتبعت لـ WE طلب دفع 5 ج من الكارت ده بـ CVV فاضي. لو WE قبله هيتخصم 5 ج فعلًا.',
                style: TextStyle(fontSize: 13)),
            for (final c in cards)
              RadioListTile<String>(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: '${c['id']}',
                groupValue: sel,
                onChanged: (v) => setD(() => sel = v ?? sel),
                title: Text('${c['brand']} •••• ${c['last4']}', textDirection: TextDirection.ltr),
              ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('جرّب')),
          ],
        ),
      ),
    );
    if (go != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await Api.req('POST', '/api/manager/we/pay-test-no-cvv', {'card_id': sel, 'amount': 5}) as Map;
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(r['accepted'] == true ? '⚠ WE قبل الدفع من غير CVV' : 'WE رفض الدفع من غير CVV'),
          content: Text('الكارت: ${r['card']}\n'
              'الرد: retCode ${r['retCode'] ?? '-'}  errorNo ${r['errorNo'] ?? '-'}\n'
              '${(r['retMsg'] ?? '').toString().isEmpty ? '' : 'الرسالة: ${r['retMsg']}\n'}'
              'needValidate: ${r['needValidate'] ?? '-'}\n'
              'الرصيد: ${r['before']} ← ${r['after']} ج.م'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('تمام'))],
        ),
      );
      _load();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _payDialog() async {
    List<Map> cards;
    setState(() => _busy = true);
    try {
      final r = await Api.req('GET', '/api/manager/we/cards') as Map;
      cards = ((r['data'] as List?) ?? const []).whereType<Map>().where((c) => c['expired'] != true).toList();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (cards.isEmpty) {
      snack(context, 'مفيش كروت مسجلة في حساب WE', error: true);
      return;
    }
    String sel = '${cards.first['id']}';
    final amount = TextEditingController();
    final cvv = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('شحن رصيد WE بالفيزا'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final c in cards)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: '${c['id']}',
                  groupValue: sel,
                  onChanged: (v) => setD(() => sel = v ?? sel),
                  title: Text('${c['brand']} •••• ${c['last4']}', textDirection: TextDirection.ltr),
                  subtitle: Text('${c['holder']}  ${c['month']}/${c['year']}'),
                ),
              TextField(
                controller: amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'المبلغ (ج.م)', helperText: 'WE بيخصم الضريبة من المبلغ ده'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: cvv,
                keyboardType: TextInputType.number,
                obscureText: true,
                maxLength: 4,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'CVV', helperText: 'مش بيتحفظ — بيتبعت لـ WE بس'),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('ادفع')),
          ],
        ),
      ),
    );
    final amt = double.tryParse(amount.text.trim());
    final code = cvv.text.trim();
    amount.dispose();
    cvv.dispose();
    if (go != true || !mounted) return;
    if (amt == null || amt <= 0) {
      snack(context, 'اكتب المبلغ', error: true);
      return;
    }
    final card = cards.firstWhere((c) => '${c['id']}' == sel);
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأكيد الدفع'),
        content: Text('هتدفع ${_n(amt)} ج.م من ${card['brand']} •••• ${card['last4']} لشحن رصيد خط WE. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لأ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('أيوه ادفع')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await Api.req('POST', '/api/manager/we/pay', {'card_id': sel, 'amount': amt, 'cvv': code}) as Map;
      if (mounted) {
        snack(context, r['after'] != null ? 'اتشحن ✓ — الرصيد بقى ${_n(r['after'])} ج.م' : 'اتشحن ✓ (عملية ${r['transaction']})');
      }
      _load();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _renew() async {
    final s = (_d?['settings'] as Map?) ?? {};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('شحن الباقة الإضافية'),
        content: Text('هيتشحن «${s['addon_name'] ?? ''}» دلوقتي من رصيد حساب WE. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لا')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('اشحن')),
        ],
      ),
    );
    if (ok == true) _post('/api/manager/we/renew', 'تم');
  }

  String _time(dynamic ts) {
    final n = int.tryParse('${ts ?? ''}');
    if (n == null || n == 0) return '—';
    final d = DateTime.fromMillisecondsSinceEpoch(n * 1000);
    String two(int x) => x.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  String _n(dynamic v) => _WeSettingsState._n(v);

  String _gb(dynamic v) {
    final n = num.tryParse('${v ?? ''}');
    if (n == null) return '—';
    return n >= 100 ? n.toStringAsFixed(0) : n.toStringAsFixed(1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('خطوط WE'), actions: [
        IconButton(
          tooltip: 'الإعدادات',
          icon: const Icon(Icons.tune),
          onPressed: () async {
            await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _WeSettings(data: _d ?? {})));
            _load();
          },
        ),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _err != null
              ? Center(child: Text(_err!, style: const TextStyle(color: kStRed)))
              : RefreshIndicator(onRefresh: _load, child: _body()),
    );
  }

  Widget _body() {
    final s = (_d?['settings'] as Map?) ?? {};
    final st = (_d?['state'] as Map?) ?? {};
    final q = (st['quota'] as Map?) ?? {};
    final pct = num.tryParse('${q['percent'] ?? ''}');
    final thr = num.tryParse('${s['threshold'] ?? 10}') ?? 10;
    final warn = num.tryParse('${s['warn'] ?? 20}') ?? 20;
    final color = pct == null ? kMuted : (pct <= thr ? kStRed : (pct <= warn ? kStYellow : kStGreen));
    final alert = st['alert'] as Map?;
    final logs = (_d?['log'] as List?) ?? const [];
    final configured = '${s['number'] ?? ''}'.isNotEmpty && s['has_password'] == true;
    final needLogin = configured && (_d?['need_captcha'] == true || _d?['session'] != true);

    return ListView(padding: const EdgeInsets.all(14), children: [
      if (!configured)
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('سجّل بيانات خط WE الأول', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text('رقم الخط وباسورد حساب my.te.eg — بيتحفظوا على السيرفر بس.', style: TextStyle(color: kMuted)),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () async {
                await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _WeSettings(data: _d ?? {})));
                _load();
              },
              child: const Text('الإعدادات'),
            ),
          ]),
        ),
      if (needLogin) _captchaCard(),
      if (alert != null)
        CardBox(
          borderColor: (alert['level'] == 'critical' ? kStRed : kStYellow).withValues(alpha: 0.8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(alert['level'] == 'critical' ? Icons.warning_amber_rounded : Icons.info_outline,
                color: alert['level'] == 'critical' ? kStRed : kStYellow),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${alert['title']}', style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text('${alert['text']}', style: const TextStyle(fontSize: 13)),
              ]),
            ),
          ]),
        ),
      if (configured)
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const Icon(Icons.router, color: kAccent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${s['number']}', textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.bold)),
                  if ((st['plan'] ?? '').toString().isNotEmpty)
                    Text('${st['plan']}', style: TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text('الرصيد', style: TextStyle(color: kMuted, fontSize: 11)),
                Text('${st['balance'] ?? '—'} ج.م', style: const TextStyle(fontWeight: FontWeight.bold)),
              ]),
            ]),
            const SizedBox(height: 14),
            Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(pct == null ? '—' : '${pct.toStringAsFixed(pct < 10 ? 1 : 0)}%',
                  style: TextStyle(fontSize: 34, fontWeight: FontWeight.bold, color: color)),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('فاضل ${_gb(q['remaining_gb'])} من ${_gb(q['total_gb'])} جيجا', style: TextStyle(color: kMuted)),
                ),
              ),
            ]),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: pct == null ? 0 : (pct / 100).clamp(0, 1).toDouble(),
                minHeight: 10,
                color: color,
                backgroundColor: Colors.white12,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              s['auto'] == true
                  ? 'شحن تلقائي عند ${_gb(thr)}%: ${(s['addon_name'] ?? '').toString().isEmpty ? '⚠ مفيش باقة مختارة' : s['addon_name']}'
                  : 'الشحن التلقائي مقفول',
              style: TextStyle(fontSize: 12, color: s['auto'] == true ? kMuted : kStYellow),
            ),
            Text('آخر قراية: ${_time(st['checked_at'])}', style: TextStyle(fontSize: 12, color: kMuted)),
            if ((st['last_error'] ?? '').toString().isNotEmpty)
              Text('آخر خطأ: ${st['last_error']}', style: const TextStyle(fontSize: 12, color: kStRed)),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _post('/api/manager/we/check', 'اتحدّثت البيانات'),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('تحديث'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy || (s['addon_inst'] ?? '').toString().isEmpty ? null : _renew,
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('اشحن دلوقتي'),
                ),
              ),
            ]),
          ]),
        ),
      if (configured && _d?['plan'] is Map) _planCard(_d!['plan'] as Map, s, st),
      if ((q['buckets'] as List?)?.isNotEmpty == true)
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('الباقات', style: TextStyle(fontWeight: FontWeight.bold)),
            for (final b in (q['buckets'] as List).whereType<Map>())
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  Expanded(child: Text('${b['title']}', style: const TextStyle(fontSize: 13))),
                  Text('${_gb(b['remaining_gb'])} / ${_gb(b['total_gb'])} جيجا', style: TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
          ]),
        ),
      if (logs.isNotEmpty)
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('السجل', style: TextStyle(fontWeight: FontWeight.bold)),
            for (final l in logs.whereType<Map>().take(20))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(
                    switch (l['level']) {
                      'critical' => Icons.error,
                      'warn' => Icons.warning_amber,
                      'error' => Icons.cloud_off,
                      _ => Icons.check_circle,
                    },
                    size: 16,
                    color: switch (l['level']) {
                      'critical' || 'error' => kStRed,
                      'warn' => kStYellow,
                      _ => kStGreen,
                    },
                  ),
                  const SizedBox(width: 6),
                  Expanded(child: Text('${l['text']}', style: const TextStyle(fontSize: 12))),
                  const SizedBox(width: 6),
                  Text(_time(l['at']), style: TextStyle(color: kMuted, fontSize: 11)),
                ]),
              ),
          ]),
        ),
    ]);
  }
}

/// إعدادات خط WE والشحن التلقائي وتيليجرام
class _WeSettings extends StatefulWidget {
  final Map data;
  const _WeSettings({required this.data});
  @override
  State<_WeSettings> createState() => _WeSettingsState();
}

class _WeSettingsState extends State<_WeSettings> {
  late final Map s = (widget.data['settings'] as Map?) ?? {};
  late final _number = TextEditingController(text: '${s['number'] ?? ''}');
  final _pass = TextEditingController();
  late final _thr = TextEditingController(text: _n(s['threshold'] ?? 10));
  late final _warn = TextEditingController(text: _n(s['warn'] ?? 20));
  late final _interval = TextEditingController(text: '${s['interval'] ?? 15}');
  late final _balPacks = TextEditingController(text: _n(s['bal_packs'] ?? 2));
  late final _total = TextEditingController(text: _n(s['total_gb'] ?? 0));
  late final _planDays = TextEditingController(text: _n(s['plan_days'] ?? 3));
  final _tgToken = TextEditingController();
  late final _tgChat = TextEditingController(text: '${s['tg_chat'] ?? ''}');
  late final _mailHost = TextEditingController(text: '${s['mail_host'] ?? ''}'.isEmpty ? 'smtp.gmail.com' : '${s['mail_host']}');
  late final _mailPort = TextEditingController(text: '${s['mail_port'] ?? 587}');
  late final _mailUser = TextEditingController(text: '${s['mail_user'] ?? ''}');
  final _mailPass = TextEditingController();
  late final _mailTo = TextEditingController(text: '${s['mail_to'] ?? ''}');
  late bool _auto = s['auto'] != false;
  late String _addonInst = '${s['addon_inst'] ?? ''}';
  late String _addonName = '${s['addon_name'] ?? ''}';
  List<Map> _offers = [];
  bool _loadingOffers = false;
  bool _saving = false;

  static String _n(dynamic v) {
    final n = num.tryParse('$v');
    return n == null ? '' : (n == n.roundToDouble() ? n.toInt().toString() : '$n');
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await Api.req('PUT', '/api/manager/we/settings', {
        'number': _number.text.trim(),
        if (_pass.text.isNotEmpty) 'password': _pass.text,
        'auto': _auto,
        if (double.tryParse(_thr.text.trim()) != null) 'threshold': double.parse(_thr.text.trim()),
        if (double.tryParse(_warn.text.trim()) != null) 'warn': double.parse(_warn.text.trim()),
        if (int.tryParse(_interval.text.trim()) != null) 'interval': int.parse(_interval.text.trim()),
        if (double.tryParse(_balPacks.text.trim()) != null) 'bal_packs': double.parse(_balPacks.text.trim()),
        'total_gb': double.tryParse(_total.text.trim()) ?? 0,
        if (double.tryParse(_planDays.text.trim()) != null) 'plan_days': double.parse(_planDays.text.trim()),
        'addon_inst': _addonInst,
        'addon_name': _addonName,
        if (_tgToken.text.trim().isNotEmpty) 'tg_token': _tgToken.text.trim(),
        'tg_chat': _tgChat.text.trim(),
        'mail_host': _mailHost.text.trim(),
        if (int.tryParse(_mailPort.text.trim()) != null) 'mail_port': int.parse(_mailPort.text.trim()),
        'mail_user': _mailUser.text.trim(),
        if (_mailPass.text.isNotEmpty) 'mail_pass': _mailPass.text,
        'mail_to': _mailTo.text.trim(),
      });
      if (mounted) {
        snack(context, 'اتحفظ ✓');
        Navigator.of(context).pop();
      }
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _loadOffers() async {
    setState(() => _loadingOffers = true);
    try {
      // نحفظ الرقم والباسورد الأول عشان السيرفر يقدر يدخل الحساب
      await Api.req('PUT', '/api/manager/we/settings', {
        'number': _number.text.trim(),
        if (_pass.text.isNotEmpty) 'password': _pass.text,
      });
      final r = await Api.req('GET', '/api/manager/we/offerings') as Map;
      setState(() => _offers = ((r['data'] as List?) ?? const []).whereType<Map>().toList());
      if (_offers.isEmpty && mounted) snack(context, 'WE ما رجعش باقات إضافية للخط ده', error: true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _loadingOffers = false);
    }
  }

  Future<void> _tgTest() async {
    try {
      await Api.req('PUT', '/api/manager/we/settings', {
        if (_tgToken.text.trim().isNotEmpty) 'tg_token': _tgToken.text.trim(),
        'tg_chat': _tgChat.text.trim(),
      });
      await Api.req('POST', '/api/manager/we/telegram-test');
      if (mounted) snack(context, 'وصلت رسالة تجربة على تيليجرام ✓');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _mailTest() async {
    try {
      await Api.req('PUT', '/api/manager/we/settings', {
        'mail_host': _mailHost.text.trim(),
        if (int.tryParse(_mailPort.text.trim()) != null) 'mail_port': int.parse(_mailPort.text.trim()),
        'mail_user': _mailUser.text.trim(),
        if (_mailPass.text.isNotEmpty) 'mail_pass': _mailPass.text,
        'mail_to': _mailTo.text.trim(),
      });
      await Api.req('POST', '/api/manager/we/mail-test');
      if (mounted) snack(context, 'اتبعت إيميل تجربة ✓ — شوف صندوق الوارد (أو Spam)');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Widget _field(TextEditingController c, String label, {String? hint, bool ltr = true, bool number = false, bool pass = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          obscureText: pass,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          textDirection: ltr ? TextDirection.ltr : null,
          decoration: InputDecoration(labelText: label, helperText: hint),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('إعدادات خط WE')),
        body: ListView(padding: const EdgeInsets.all(14), children: [
          const Text('حساب my.te.eg', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          _field(_number, 'رقم الخط', hint: 'رقم الأرضي (مثلاً 0224xxxxxx) أو الموبايل'),
          _field(_pass, 'باسورد الحساب',
              pass: true, hint: s['has_password'] == true ? 'محفوظ — سيبه فاضي عشان يفضل زي ما هو' : 'بيتحفظ على السيرفر بس'),
          const Divider(height: 28),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _auto,
            onChanged: (v) => setState(() => _auto = v),
            title: const Text('شحن تلقائي للباقة الإضافية'),
            subtitle: const Text('من رصيد حساب WE — لو الرصيد مش كفاية بيوصلك تنبيه شديد', style: TextStyle(fontSize: 12)),
          ),
          _field(_planDays, 'نبّهني بتجديد الباقة الأساسية قبلها بـ (يوم)', number: true,
              hint: 'تذكير بس — البرنامج مش بيجدد الباقة الأساسية تلقائي'),
          _field(_total, 'الكمية الكلية (جيجا)', number: true,
              hint: 'النسبة = المتبقي ÷ الكمية دي. مثلاً 2000 و فاضل 200 = 10% — 0 = زي ما WE بيقول'),
          Row(children: [
            Expanded(child: _field(_thr, 'اشحن عند (%)', number: true)),
            const SizedBox(width: 10),
            Expanded(child: _field(_warn, 'نبّهني عند (%)', number: true)),
          ]),
          _field(_interval, 'افحص كل (دقيقة)', number: true, hint: 'أقل حاجة 5 دقايق'),
          _field(_balPacks, 'نبّهني لما رصيد WE يقل عن تمن (عدد باقات)',
              number: true, hint: 'مثلاً 2 = تنبيه بدري لما الرصيد ما يكفيش باقتين — 0 يقفله'),
          const Text('الباقة الإضافية اللي تتشحن', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Text(_addonName.isEmpty ? 'لسه ما اخترتش' : _addonName, style: TextStyle(color: _addonName.isEmpty ? kStYellow : kMuted)),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: _loadingOffers ? null : _loadOffers,
            icon: _loadingOffers
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.list_alt, size: 18),
            label: const Text('هات الباقات الإضافية من حساب WE'),
          ),
          for (final o in _offers)
            RadioListTile<String>(
              contentPadding: EdgeInsets.zero,
              value: '${o['offerId']}',
              groupValue: _addonInst,
              onChanged: (v) => setState(() {
                _addonInst = v ?? '';
                _addonName = '${o['name']}${o['price'] != null ? ' — ${_n(o['price'])} ج.م' : ''}';
              }),
              title: Text('${o['name']}'),
              subtitle: Text([
                if (o['price'] != null) '${_n(o['price'])} ج.م',
                if ('${o['group'] ?? ''}'.isNotEmpty) '${o['group']}',
              ].join(' • ')),
            ),
          const Divider(height: 28),
          const Text('تنبيهات تيليجرام', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          _field(_tgToken, 'توكن البوت', hint: s['has_tg_token'] == true ? 'محفوظ — سيبه فاضي عشان يفضل زي ما هو' : 'من @BotFather'),
          _field(_tgChat, 'Chat ID', hint: 'رقمك أو رقم الجروب اللي التنبيهات تروحله'),
          OutlinedButton.icon(onPressed: _tgTest, icon: const Icon(Icons.send, size: 18), label: const Text('ابعت رسالة تجربة')),
          const Divider(height: 28),
          const Text('تنبيهات الإيميل', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          _field(_mailTo, 'الإيميل اللي التنبيهات تروحله', hint: 'ممكن أكتر من إيميل بينهم فاصلة'),
          _field(_mailUser, 'الإيميل اللي هيبعت', hint: 'مثلاً حساب Gmail'),
          _field(_mailPass, 'باسورد التطبيق (App Password)',
              pass: true,
              hint: s['has_mail_pass'] == true
                  ? 'محفوظ — سيبه فاضي عشان يفضل زي ما هو'
                  : 'في Gmail: الحساب ← الأمان ← App passwords (مش باسورد الإيميل العادي)'),
          Row(children: [
            Expanded(flex: 3, child: _field(_mailHost, 'سيرفر SMTP')),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: _field(_mailPort, 'البورت', number: true)),
          ]),
          OutlinedButton.icon(onPressed: _mailTest, icon: const Icon(Icons.mail_outline, size: 18), label: const Text('ابعت إيميل تجربة')),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
            icon: const Icon(Icons.save),
            label: const Text('حفظ'),
          ),
        ]),
      );
}
