import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart';
import '../main.dart';

/// الشحن الآلي لباقة WE: موبايل الشحن (برنامج المدير نفسه) بيفتح موقع WE ويشحن بأمر من السيرفر.
class AgentPage extends StatefulWidget {
  const AgentPage({super.key});
  @override
  State<AgentPage> createState() => _AgentPageState();
}

String _slotName(String s, List cards) {
  if (s == 'balance') return 'رصيد الخط';
  for (final c in cards.cast<Map>()) {
    if (c['slot'] == s) {
      final l = '${c['label'] ?? ''}'.trim();
      final d = '${c['last4'] ?? ''}';
      return '${l.isEmpty ? s.replaceFirst('card', 'كارت ') : l}${d.isEmpty ? '' : ' (•••• $d)'}';
    }
  }
  return s.replaceFirst('card', 'كارت ');
}

String _ago(dynamic at, dynamic server) {
  if (at == null) return 'ماتصلش خالص';
  final s = ((server ?? 0) as num).toInt() - (at as num).toInt();
  if (s < 60) return 'من ثواني';
  if (s < 3600) return 'من ${s ~/ 60} دقيقة';
  if (s < 86400) return 'من ${s ~/ 3600} ساعة';
  return 'من ${s ~/ 86400} يوم';
}

class _AgentPageState extends State<AgentPage> {
  Map? _d;
  String? _err;
  bool _busy = false;

  final _atGb = TextEditingController();
  final _dayMax = TextEditingController();
  final _monthMax = TextEditingController();
  final _offer = TextEditingController();
  final _price = TextEditingController();
  List<String> _order = [];
  final Map<String, TextEditingController> _cardMax = {};
  List<Map> _groups = [];
  Map _ph = {};   // حالة موبايل الشحن على الجهاز ده
  bool _otpReader = false;   // التليفون ده بيقرا OTP البنك من الرسايل
  bool _enabling = false;    // تفعيل موبايل الشحن تلقائيًا (موبايل واحد)
  bool _smsOk = false;

  @override
  void initState() {
    super.initState();
    _load();
    _ensureCharger();   // يتأكد إن الموبايل ده شغّال كموبايل شحن (ويعيد تشغيل الخدمة لو وقفت)
  }

  Future<void> _loadPhone() async {
    try {
      final p = await SharedPreferences.getInstance();
      _otpReader = p.getBool('otp_reader') ?? false;
      _smsOk = await Native.hasSms();
    } catch (_) {}
    try {
      final m = await Native.chargeGet();
      if (mounted) setState(() => _ph = m);
    } catch (_) {}
  }

  /// موبايل واحد: نتأكد إن الموبايل ده مفعّل كموبايل شحن وخدمته شغّالة (بتبعت نبضات للسيرفر).
  /// بيعيد تشغيل الخدمة لو وقفت، وبيعيد الربط تلقائي لو السيرفر رافض المفتاح (401) — زي ما بيحصل
  /// لما تغيّر موبايل الشحن: الموبايل الجديد بيفضل فاكر نفسه مربوط بمفتاح قديم والسيرفر بيرفضه.
  Future<void> _ensureCharger() async {
    if (_enabling) return;
    _enabling = true;
    try {
      final m = await Native.chargeGet();
      // السيرفر شايف الموبايل متصل فعلاً؟ لو مربوط محليًا بس offline عند السيرفر = مفتاح مرفوض (401)
      bool online = false;
      try {
        final r = await Api.req('GET', '/api/manager/agent') as Map;
        online = ((r['agent'] as Map?)?['online'] == true);
      } catch (_) {}
      String? key;
      if (m['paired'] != true || !online) {
        key = '${(await Api.req('POST', '/api/manager/agent/pair') as Map)['key']}';
      }
      await Native.chargeEnable(true, key: key);   // ensure(): يحفظ المفتاح الجديد ويعيد تشغيل خدمة الـ long-poll
      await _loadPhone();
      if (mounted) _load();
    } catch (_) {
    } finally {
      _enabling = false;
    }
  }

  /// إعادة ربط يدوية: مفتاح جديد + إعادة تشغيل الخدمة (fallback لو الربط التلقائي ما اتعملش)
  Future<void> _repair() async {
    try {
      final key = '${(await Api.req('POST', '/api/manager/agent/pair') as Map)['key']}';
      await Native.chargeEnable(true, key: key);
      if (mounted) snack(context, 'اتعمل ربط جديد — الموبايل هيتصل خلال ثواني');
      await Future.delayed(const Duration(seconds: 4));
      await _loadPhone();
      if (mounted) _load();
    } catch (e) {
      if (mounted) snack(context, e is ApiError ? e.message : 'مقدرتش أعيد الربط', error: true);
    }
  }

  List<Map> get _phCards {
    try {
      return (jsonDecode('${_ph['cards'] ?? '[]'}') as List).cast<Map>();
    } catch (_) {
      return [];
    }
  }

  Future<void> _phoneSwitch(bool on) async {
    if (!on) {
      await Native.chargeEnable(false);
      await _loadPhone();
      if (mounted) snack(context, 'الموبايل ده مبقاش موبايل الشحن');
      return;
    }
    String? key;
    if (_ph['paired'] != true || ((_d?['settings'] as Map?)?['paired']) != true) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('موبايل الشحن'),
          content: const Text('الموبايل ده هيبقى هو اللي بيشحن باقة WE بأمر السيرفر. '
              'لو كان فيه جهاز شحن تاني مربوط، هيتفصل.\n\n'
              'خلّي الموبايل على الشاحن والنت شغال.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('فعّل')),
          ],
        ),
      );
      if (ok != true) return;
      try {
        key = '${(await Api.req('POST', '/api/manager/agent/pair') as Map)['key']}';
      } on ApiError catch (e) {
        if (mounted) snack(context, e.message, error: true);
        return;
      }
    }
    await Native.chargeEnable(true, key: key);
    await _loadPhone();
    await Future.delayed(const Duration(seconds: 3));
    _load();
    if (mounted) snack(context, 'موبايل الشحن اتفعّل ✓');
  }

  Future<void> _setPassword() async {
    final c = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: const Text('باسورد حساب WE'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: c, obscureText: true, decoration: const InputDecoration(labelText: 'الباسورد')),
          const SizedBox(height: 8),
          const Text('بيتحفظ مشفر على الموبايل ده بس — مش بيتبعت للسيرفر.', style: TextStyle(fontSize: 12, color: kMuted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(x, true), child: const Text('حفظ')),
        ],
      ),
    );
    if (ok != true || c.text.isEmpty) return;
    await Native.chargeSetPassword(c.text);
    await _loadPhone();
    if (mounted) snack(context, 'اتحفظ ✓');
  }

  /// الكروت المسجلة على حساب WE نفسه — المدير يختار ويكتب الـ CVV
  Future<void> _pickCards() async {
    List<Map> we;
    try {
      we = (jsonDecode(await Native.chargeFetchCards()) as List).cast<Map>();
    } on PlatformException catch (e) {
      if (mounted) snack(context, e.message ?? 'مقدرتش أجيب الكروت', error: true);
      return;
    }
    if (!mounted) return;
    if (we.isEmpty) {
      snack(context, 'مفيش كروت مسجلة على حساب WE', error: true);
      return;
    }
    final saved = {for (final c in _phCards) '${c['last4']}': c};
    final sel = <String, bool>{for (final c in we) '${c['last4']}': saved.containsKey('${c['last4']}')};
    final cvv = <String, TextEditingController>{for (final c in we) '${c['last4']}': TextEditingController()};
    final label = <String, TextEditingController>{
      for (final c in we) '${c['last4']}': TextEditingController(text: '${saved['${c['last4']}']?['label'] ?? c['brand'] ?? ''}')
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => StatefulBuilder(
        builder: (x, ss) => AlertDialog(
          title: const Text('كروت حساب WE'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('اختار الكروت اللي يشحن منها واكتب الـ CVV. الترتيب هنا = card1، card2…',
                  style: TextStyle(fontSize: 12, color: kMuted)),
              for (final c in we) ...[
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: sel['${c['last4']}'] == true,
                  onChanged: c['expired'] == true ? null : (v) => ss(() => sel['${c['last4']}'] = v == true),
                  title: Text('${c['brand'] ?? 'كارت'} •••• ${c['last4']}${c['expired'] == true ? ' (منتهي)' : ''}',
                      textDirection: TextDirection.ltr),
                  subtitle: Text('${c['holder'] ?? ''}  ${c['month'] ?? ''}/${c['year'] ?? ''}'),
                ),
                if (sel['${c['last4']}'] == true)
                  Row(children: [
                    Expanded(child: TextField(controller: label['${c['last4']}'], decoration: const InputDecoration(isDense: true, labelText: 'اسم'))),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: cvv['${c['last4']}'],
                        obscureText: true,
                        keyboardType: TextInputType.number,
                        maxLength: 4,
                        decoration: InputDecoration(
                            isDense: true,
                            labelText: 'CVV',
                            counterText: '',
                            hintText: saved['${c['last4']}']?['has_cvv'] == true ? 'محفوظ' : null),
                      ),
                    ),
                  ]),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('إلغاء')),
            TextButton(onPressed: () => Navigator.pop(x, true), child: const Text('حفظ')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final out = <Map<String, dynamic>>[];
    for (final c in we) {
      final l4 = '${c['last4']}';
      if (sel[l4] != true) continue;
      out.add({'last4': l4, 'label': label[l4]!.text.trim(), 'cvv': cvv[l4]!.text.trim()});
    }
    await Native.chargeSetCards(out);
    await _loadPhone();
    await Future.delayed(const Duration(seconds: 2));
    _load();
    final missing = _phCards.where((c) => c['has_cvv'] != true).length;
    if (mounted) snack(context, missing > 0 ? 'اتحفظ — فيه $missing كارت من غير CVV' : 'اتحفظ ✓', error: missing > 0);
  }

  Future<void> _showLog() async {
    final t = await Native.chargeLog();
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('سجل موبايل الشحن'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            reverse: true,
            child: SelectableText(t.isEmpty ? 'فاضي' : t, style: const TextStyle(fontSize: 11.5)),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('تمام'))],
      ),
    );
  }

  Future<void> _stop({bool force = false}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(force ? 'إلغاء الشحنة المعلّقة؟' : 'وقف الشحن؟'),
        content: Text(force
            ? 'الشحنة علّقت ومش بترد. هيتم إلغاؤها عشان تقدر تبدأ شحنة جديدة. لو كان فيه دفع حصل خلاص مش هيتلغي.'
            : 'الشحن اللي شغال هيقف قبل أي دفع. لو الدفع حصل خلاص، العملية دي مش هتتلغي.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لأ')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(force ? 'إلغاء' : 'وقف', style: const TextStyle(color: kStRed))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await Api.req('POST', '/api/manager/agent/cancel${force ? '?force=true' : ''}') as Map;
      if (mounted) {
        setState(() => _d = r);
        snack(context, force ? 'اتلغت الشحنة المعلّقة' : 'اتبعت أمر الإيقاف ⏹️');
      }
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  void _fill(Map d) {
    final s = (d['settings'] as Map?) ?? {};
    _atGb.text = '${s['at_gb'] ?? 0}';
    _dayMax.text = '${s['day_max'] ?? 1}';
    _monthMax.text = '${s['month_max'] ?? 2}';
    _offer.text = '${s['offer_name'] ?? ''}';
    final p = s['offer_price'];
    _price.text = p is num ? (p == p.roundToDouble() ? '${p.toInt()}' : '$p') : '';
    _order = ((s['pay_order'] as List?) ?? ['balance']).map((e) => '$e').toList();
    final lim = (s['card_month_max'] as Map?) ?? {};
    for (final slot in _allSlots(d)) {
      if (slot == 'balance') continue;
      final v = lim[slot];
      (_cardMax[slot] ??= TextEditingController()).text = v is num && v > 0 ? '${v.toInt()}' : '';
    }
    _groups = ((s['cap_groups'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  List<String> _allSlots(Map d) {
    final cards = (((d['agent'] as Map?)?['cards'] as List?) ?? []).cast<Map>();
    final order = (((d['settings'] as Map?)?['pay_order'] as List?) ?? []).map((e) => '$e').toList();
    final out = <String>['balance', ...order.where((e) => e != 'balance')];
    for (final c in cards) {
      final s = '${c['slot']}';
      if (!out.contains(s)) out.add(s);
    }
    return out;
  }

  Future<void> _load() async {
    _loadPhone();
    try {
      final r = await Api.req('GET', '/api/manager/agent') as Map;
      if (!mounted) return;
      setState(() {
        _d = r;
        _err = null;
        _fill(r);
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _err = e.message);
    }
  }

  Future<void> _put(Map<String, dynamic> body, {String? ok}) async {
    setState(() => _busy = true);
    try {
      final r = await Api.req('PUT', '/api/manager/agent/settings', body) as Map;
      if (!mounted) return;
      setState(() {
        _d = r;
        _fill(r);
      });
      if (ok != null) snack(context, ok);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAll() async {
    final lim = <String, dynamic>{};
    _cardMax.forEach((k, v) => lim[k] = double.tryParse(v.text.trim()) ?? 0);
    await _put({
      'at_gb': int.tryParse(_atGb.text.trim()) ?? 0,
      'day_max': int.tryParse(_dayMax.text.trim()) ?? 1,
      'month_max': int.tryParse(_monthMax.text.trim()) ?? 2,
      'offer_name': _offer.text.trim(),
      'offer_price': double.tryParse(_price.text.trim()) ?? 0,
      'pay_order': _order,
      'card_month_max': lim,
      'cap_groups': _groups,
    }, ok: 'اتحفظ ✓');
  }

  Future<void> _run({bool test = false}) async {
    final s = (_d?['settings'] as Map?) ?? {};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(test ? 'تجربة الشحن' : 'اشحن دلوقتي'),
        content: Text(test
            ? 'موبايل الشحن هيمشي كل الخطوات لحد Confirm ومش هيدوس عليه، ويبعتلك صورة الشاشة على تيليجرام.'
            : 'هيشحن ${s['offer_name']} (${s['offer_price']} جنيه) بالترتيب: '
                '${_order.map((e) => _slotName(e, ((_d?['agent'] as Map?)?['cards'] as List?) ?? [])).join(' ← ')}.'
                '${s['test'] == true ? '\n\nوضع التجربة شغال — مش هيدوس Confirm.' : ''}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(test ? 'جرّب' : 'اشحن')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await Api.req('POST', '/api/manager/agent/run', {'test': test}) as Map;
      if (!mounted) return;
      setState(() => _d = r);
      snack(context, '${r['message'] ?? 'اتبعت ✓'}');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _addGroup() async {
    final id = TextEditingController();
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('جروب كابتشا'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: id,
              keyboardType: const TextInputType.numberWithOptions(signed: true),
              decoration: const InputDecoration(labelText: 'رقم الجروب', hintText: '-1001234567890')),
          TextField(controller: name, decoration: const InputDecoration(labelText: 'اسم للتمييز')),
          const SizedBox(height: 8),
          const Text('ضيف البوت في الجروب الأول، وابعت فيه /id — البوت هيرد برقم الجروب. الأعضاء بيردّوا على صورة الكابتشا بـ Reply.',
              style: TextStyle(fontSize: 12, color: kMuted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('ضيف')),
        ],
      ),
    );
    if (ok != true || id.text.trim().isEmpty) return;
    // بنبعت القايمة الجديدة، ومابنعرضش الجروب غير لما السيرفر يحفظه فعلًا
    final next = [..._groups, {'id': id.text.trim(), 'name': name.text.trim(), 'on': true, 'users': []}];
    setState(() => _busy = true);
    try {
      final r = await Api.req('PUT', '/api/manager/agent/settings', {'cap_groups': next}) as Map;
      if (!mounted) return;
      setState(() {
        _d = r;
        _fill(r);
      });
      snack(context, 'اتحفظ ✓ — عدد الجروبات: ${_groups.length}');
    } on ApiError catch (e) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('الجروب مااتحفظش'),
          content: Text('${e.message}\n\nرقم الجروب بيبدأ بـ -100 وبعده أرقام بس، زي: -1001234567890'),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('تمام'))],
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _num(TextEditingController c, String label, {String? help}) => TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label, helperText: help, helperMaxLines: 2),
      );

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return Scaffold(
      appBar: AppBar(title: const Text('الشحن الآلي لـ WE'), actions: [
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: 'تحديث'),
      ]),
      body: d == null
          ? Center(child: _err != null ? Text(_err!, style: const TextStyle(color: kStRed)) : const CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.only(bottom: 40), children: [
                _statusCard(d),
                _actionsCard(d),
                _phoneCard(),
                _otpCard(),
                _settingsCard(d),
                _orderCard(d),
                _hiddenCard(d),
                _diagButton(),
                _groupsCard(),
                _historyCard(d),
              ]),
            ),
    );
  }

  Widget _statusCard(Map d) {
    final a = (d['agent'] as Map?) ?? {};
    final s = (d['settings'] as Map?) ?? {};
    final online = a['online'] == true;
    final job = d['job'] as Map?;
    final alert = d['alert'] as Map?;
    final lq = (d['last_quota'] as Map?) ?? {};
    const jt = {'pending': 'مستني الموبايل يستلمه', 'running': 'شغال دلوقتي', 'done': 'نجح ✓', 'failed': 'فشل ✗'};
    return CardBox(
      borderColor: online ? kStGreen.withValues(alpha: 0.5) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.phone_android, color: online ? kStGreen : kMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
                s['paired'] != true
                    ? 'موبايل الشحن لسه مااتربطش'
                    : (online ? 'موبايل الشحن متصل ✓' : 'موبايل الشحن'),
                style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        ]),
        if (a['machine'] != null || a['version'] != null)
          Text('${a['machine'] ?? ''}  •  نسخة ${a['version'] ?? '—'}', style: const TextStyle(color: kMuted, fontSize: 12)),
        const SizedBox(height: 6),
        Text('الجيجات المتبقية: ${lq['rem'] ?? '—'}  •  الرصيد: ${lq['bal'] ?? '—'} جنيه'),
        Text('اتشحن النهارده ${d['today']}/${s['day_max']}  •  الشهر ده ${d['month']}/${s['month_max']}'),
        Text(
            'الشحن الآلي: ${s['paused'] == true ? 'موقوف' : (s['enabled'] == true ? 'شغال' : 'مقفول')}'
            '${s['test'] == true ? ' — وضع تجربة' : ''}',
            style: TextStyle(color: s['enabled'] == true && s['paused'] != true ? kStGreen : kStYellow)),
        if (job != null)
          Text('آخر أمر: ${jt[job['status']] ?? job['status']}${(job['error'] ?? '') != '' ? ' — ${job['error']}' : ''}',
              style: const TextStyle(fontSize: 12.5)),
        if (alert != null) ...[
          const SizedBox(height: 6),
          Text('${alert['title']}', style: TextStyle(color: alert['level'] == 'critical' ? kStRed : kStYellow, fontWeight: FontWeight.bold)),
          Text('${alert['text'] ?? ''}', style: const TextStyle(fontSize: 12.5)),
        ],
      ]),
    );
  }

  Widget _actionsCard(Map d) {
    final s = (d['settings'] as Map?) ?? {};
    final job = d['job'] as Map?;
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
              child: FilledButton.icon(
                  onPressed: _busy ? null : () => _run(), icon: const Icon(Icons.bolt), label: const Text('اشحن دلوقتي'))),
          const SizedBox(width: 8),
          Expanded(
              child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _run(test: true), icon: const Icon(Icons.science_outlined), label: const Text('تجربة'))),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => _put({'paused': s['paused'] != true}, ok: s['paused'] == true ? 'رجع يشتغل ▶️' : 'وقف ⏸️'),
              icon: Icon(s['paused'] == true ? Icons.play_arrow : Icons.pause),
              label: Text(s['paused'] == true ? 'شغّل الشحن الآلي' : 'إيقاف الشحن الآلي'),
            ),
          ),
        ]),
        if (job?['status'] == 'pending' || job?['status'] == 'running') ...[
          const SizedBox(height: 6),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: kStRed),
            onPressed: () => _stop(force: job?['stop'] == true),
            icon: const Icon(Icons.stop_circle_outlined),
            label: Text(job?['stop'] == true ? 'لسه معلّقة؟ دوس لإلغائها بالعافية' : 'وقف الشحن دلوقتي'),
          ),
        ],
      ]),
    );
  }

  Widget _phoneCard() {
    final on = _ph['enabled'] == true;
    final cards = _phCards;
    Widget warn(String t, String btn, VoidCallback f) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            const Icon(Icons.warning_amber, color: kStYellow, size: 18),
            const SizedBox(width: 6),
            Expanded(child: Text(t, style: const TextStyle(fontSize: 12.5))),
            TextButton(onPressed: () async {
              f();
              await Future.delayed(const Duration(seconds: 4));
              _loadPhone();
            }, child: Text(btn)),
          ]),
        );
    return CardBox(
      borderColor: on ? kStGreen.withValues(alpha: 0.5) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.phone_android),
          title: const Text('موبايل الشحن', style: TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text(on
              ? 'بيفتح موقع WE ويشحن بأمر السيرفر — حتى والشاشة مقفولة'
              : 'جاري تفعيل الموبايل ده للشحن...'),
          trailing: on ? const Icon(Icons.check_circle, color: kStGreen, size: 20) : null,
        ),
        if (on) ...[
          if (_ph['overlay'] != true)
            warn('لازم «الظهور فوق التطبيقات» عشان شاشة الشحن تفتح لوحدها', 'فعّل', Native.openOverlaySettings),
          if (_ph['battery_ok'] != true)
            warn('توفير البطارية ممكن يوقف الشحن — خليه «بدون قيود»', 'افتح', Native.openBatterySettings),
          if (_ph['secure_lock'] != true)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('💡 الموبايل من غير رمز قفل. الشحن هيشتغل عادي حتى لو عملت رمز (بيظهر فوق شاشة القفل)، والرمز بيحمي الكروت.',
                  style: TextStyle(fontSize: 12, color: kMuted)),
            ),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.password, color: _ph['has_password'] == true ? kStGreen : kStRed),
            title: const Text('باسورد حساب WE'),
            subtitle: Text(_ph['has_password'] == true ? 'محفوظ على الموبايل ده ✓' : 'لسه مااتكتبش'),
            trailing: TextButton(onPressed: _setPassword, child: Text(_ph['has_password'] == true ? 'غيّر' : 'اكتبه')),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.credit_card),
            title: const Text('كروت الشحن'),
            subtitle: Text(cards.isEmpty
                ? 'مفيش — الشحن من رصيد الخط بس'
                : cards.map((c) => '${c['slot']}: ${'${c['label'] ?? ''}'.isEmpty ? 'كارت' : c['label']} •••• ${c['last4']}'
                    '${c['has_cvv'] == true ? ' ✓' : ' (من غير CVV)'}').join('\n')),
            trailing: TextButton(onPressed: _pickCards, child: const Text('هات الكروت')),
          ),
          Row(children: [
            Expanded(
              child: TextButton.icon(onPressed: _showLog, icon: const Icon(Icons.receipt_long, size: 18), label: const Text('سجل موبايل الشحن')),
            ),
            Expanded(
              child: TextButton.icon(onPressed: _repair, icon: const Icon(Icons.link, size: 18), label: const Text('إعادة ربط')),
            ),
          ]),
        ],
      ]),
    );
  }

  Widget _otpCard() {
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.sms_outlined),
          title: const Text('التليفون ده بيقرا كود OTP البنك', style: TextStyle(fontWeight: FontWeight.bold)),
          subtitle: const Text('فعّله على التليفون اللي فيه شريحة البنك. لما البنك يطلب OTP وقت الشحن، الكود بيتقري من رسالة البنك ويتكتب لوحده.'),
          value: _otpReader,
          onChanged: (v) async {
            final p = await SharedPreferences.getInstance();
            await p.setBool('otp_reader', v);
            setState(() => _otpReader = v);
            if (v && !_smsOk) await Native.requestSms();
            await Future.delayed(const Duration(seconds: 2));
            _loadPhone();
            if (mounted) snack(context, v ? 'قراءة OTP اتفعّلت' : 'قراءة OTP اتقفلت');
          },
        ),
        if (_otpReader)
          Row(children: [
            Icon(_smsOk ? Icons.check_circle : Icons.warning_amber, size: 18, color: _smsOk ? kStGreen : kStYellow),
            const SizedBox(width: 6),
            Expanded(child: Text(_smsOk ? 'صلاحية قراية الرسايل (SMS) ✓' : 'لازم تسمح للبرنامج يقرا الرسايل (SMS)', style: const TextStyle(fontSize: 12.5))),
            if (!_smsOk)
              TextButton(onPressed: () async {
                await Native.requestSms();
                await Future.delayed(const Duration(seconds: 3));
                _loadPhone();
              }, child: const Text('اسمح')),
          ]),
        const Text('الكود بيتقبل بس وموبايل الشحن مستني OTP، والمبلغ وآخر 4 أرقام الكارت مطابقين. مابيتحفظش ومابيروحش تيليجرام.',
            style: TextStyle(fontSize: 12, color: kMuted)),
      ]),
    );
  }

  Widget _settingsCard(Map d) {
    final s = (d['settings'] as Map?) ?? {};
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('الإعدادات', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('الشحن الآلي شغال'),
          subtitle: const Text('يشحن لوحده لما الجيجات تقل عن الحد'),
          value: s['enabled'] == true,
          onChanged: _busy ? null : (v) => _put({'enabled': v}),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('وضع التجربة'),
          subtitle: const Text('بيمشي لحد Confirm ومايدوسش — اقفله بعد ما تتأكد من صورة التجربة'),
          value: s['test'] == true,
          onChanged: _busy ? null : (v) => _put({'test': v}),
        ),
        _num(_atGb, 'يشحن لما الجيجات المتبقية تقل عن (جيجا)', help: '0 = مقفول'),
        Row(children: [
          Expanded(child: _num(_dayMax, 'أقصى مرات في اليوم')),
          const SizedBox(width: 10),
          Expanded(child: _num(_monthMax, 'أقصى مرات في الشهر')),
        ]),
        TextField(controller: _offer, decoration: const InputDecoration(labelText: 'اسم الباقة زي ما هو في موقع WE')),
        _num(_price, 'سعر الباقة (جنيه)', help: 'لو السعر في الصفحة مختلف مش هيشتري'),
        const SizedBox(height: 10),
        FilledButton(onPressed: _busy ? null : _saveAll, child: const Text('حفظ')),
      ]),
    );
  }

  Widget _orderCard(Map d) {
    final cards = ((d['agent'] as Map?)?['cards'] as List?) ?? [];
    final all = _allSlots(d);
    final unused = all.where((e) => !_order.contains(e)).toList();
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('ترتيب الدفع', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
        const Text('لو الأولى فشلت يجرّب اللي بعدها. الكروت بتتضاف من «موبايل الشحن»، والـ CVV بيتسجل على الموبايل ده بس.',
            style: TextStyle(color: kMuted, fontSize: 12)),
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorder: (a, b) => setState(() {
            if (b > a) b--;
            _order.insert(b, _order.removeAt(a));
          }),
          children: [
            for (var i = 0; i < _order.length; i++)
              ListTile(
                key: ValueKey(_order[i]),
                contentPadding: EdgeInsets.zero,
                leading: ReorderableDragStartListener(index: i, child: CircleAvatar(radius: 13, child: Text('${i + 1}'))),
                title: Text(_slotName(_order[i], cards)),
                subtitle: _order[i] == 'balance'
                    ? null
                    : TextField(
                        controller: _cardMax.putIfAbsent(_order[i], () => TextEditingController()),
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(isDense: true, hintText: 'أقصى مبلغ في الشهر (فاضي = من غير حد)'),
                      ),
                trailing: IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: _order.length <= 1 ? null : () => setState(() => _order.removeAt(i)),
                ),
              ),
          ],
        ),
        Wrap(spacing: 6, children: [
          for (final s in unused)
            ActionChip(label: Text('+ ${_slotName(s, cards)}'), onPressed: () => setState(() => _order.add(s))),
        ]),
        const SizedBox(height: 6),
        FilledButton(onPressed: _busy ? null : _saveAll, child: const Text('حفظ الترتيب')),
      ]),
    );
  }

  /// شحن خفي ولا ظاهر على شاشة موبايل الشحن
  Widget _hiddenCard(Map d) {
    final hidden = (d['settings'] as Map?)?['hidden'] == true;
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SwitchListTile(
          value: hidden,
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('شحن خفي (المتصفح مايظهرش)'),
          subtitle: Text(
            hidden
                ? 'الشحن بيتم في الخلفية من غير ما ينوّر الموبايل. بس لو WE طلب كابتشا، الشاشة هتظهر عشان تكتبها.'
                : 'المتصفح بيظهر فوق شاشة القفل وإنت شايف كل خطوة.',
            style: const TextStyle(color: kMuted, fontSize: 12),
          ),
          onChanged: _busy ? null : (v) => _put({'hidden': v}, ok: v ? 'الشحن بقى خفي' : 'الشحن بقى ظاهر'),
        ),
      ]),
    );
  }

  Widget _diagButton() => CardBox(
        child: OutlinedButton.icon(
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const _DiagPage())),
          icon: const Icon(Icons.bug_report_outlined),
          label: const Text('سجل التشخيص (آخر عمليات الشحن)'),
        ),
      );

  Widget _groupsCard() {
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(child: Text('جروبات الكابتشا', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
          IconButton(onPressed: _addGroup, icon: const Icon(Icons.add)),
        ]),
        const Text('صورة الكابتشا بتتبعت ليك ولكل الجروبات دي، وأول رد صح بيتاخد. أوامر الشحن من شاتك إنت بس.',
            style: TextStyle(color: kMuted, fontSize: 12)),
        if (_groups.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('مفيش جروبات')),
        for (var i = 0; i < _groups.length; i++)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${_groups[i]['name'] ?? ''}'.isEmpty ? 'جروب' : '${_groups[i]['name']}'),
            subtitle: Row(children: [
              Expanded(child: Text('${_groups[i]['id']}', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12))),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 18, color: kStRed),
                onPressed: () async {
                  setState(() => _groups.removeAt(i));
                  await _put({'cap_groups': _groups}, ok: 'اتشال');
                },
              ),
            ]),
            value: _groups[i]['on'] != false,
            onChanged: (v) async {
              setState(() => _groups[i]['on'] = v);
              await _put({'cap_groups': _groups});
            },
          ),
      ]),
    );
  }

  Widget _historyCard(Map d) {
    final list = ((d['purchases'] as List?) ?? []).cast<Map>();
    final cards = ((d['agent'] as Map?)?['cards'] as List?) ?? [];
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('آخر العمليات', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
        if (list.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('مفيش عمليات لسه')),
        for (final p in list.take(15))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(p['ok'] == true ? Icons.check_circle : Icons.cancel, color: p['ok'] == true ? kStGreen : kStRed),
            title: Text('${p['test'] == true ? 'تجربة' : (p['kind'] == 'manual' ? 'يدوي' : 'آلي')}'
                '${p['method'] != null ? ' — ${_slotName('${p['method']}', cards)}' : ''}'
                '${p['verified'] == true ? ' • اتأكد ✓' : ''}'
                '${{'direct': ' • مباشر', 'browser': ' • متصفح', 'auto→browser': ' • مباشر←متصفح'}[p['mode']] ?? ''}'),
            subtitle: Text('${_ago(p['at'], d['server_time'])}${(p['error'] ?? '') != '' ? ' — ${p['error']}' : ''}'),
          ),
      ]),
    );
  }
}


/// سجل التشخيص: كل خطوة/طلب في آخر عمليات الشحن — من غير أي بيانات سرية.
/// زرار «نسخ» عشان يتبعت للمطوّر لو حصل خطأ.
class _DiagPage extends StatefulWidget {
  const _DiagPage();
  @override
  State<_DiagPage> createState() => _DiagPageState();
}

class _DiagPageState extends State<_DiagPage> {
  List<Map> _runs = [];
  String? _err;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await Api.req('GET', '/api/manager/agent/diag?limit=50') as Map;
      if (!mounted) return;
      setState(() {
        _runs = ((r['runs'] as List?) ?? []).cast<Map>();
        _err = null;
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _err = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _line(Map e) {
    final b = StringBuffer('${e['t']}s  ${e['step']}');
    e.forEach((k, v) {
      if (k != 't' && k != 'step') b.write('  $k=$v');
    });
    return b.toString();
  }

  String _text(Map r) => '# ${r['at_text']} • job ${r['job_id']} • ${r['mode']} • ${r['ok'] == 1 ? 'OK' : 'FAIL'}\n' +
      ((r['entries'] as List?) ?? []).map((e) => _line(e as Map)).join('\n');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('سجل التشخيص'), actions: [
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _err != null
              ? Center(child: Text(_err!, style: const TextStyle(color: kStRed)))
              : _runs.isEmpty
                  ? const Center(child: Text('مفيش عمليات لسه'))
                  : ListView(padding: const EdgeInsets.all(12), children: [
                      for (final r in _runs)
                        Card(
                          child: ExpansionTile(
                            leading: Icon(r['ok'] == 1 ? Icons.check_circle : Icons.cancel,
                                color: r['ok'] == 1 ? kStGreen : kStRed),
                            title: Text('${r['at_text']} • ${r['mode']}'),
                            subtitle: Text('${((r['entries'] as List?) ?? []).length} خطوة'),
                            children: [
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: TextButton.icon(
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: _text(r)));
                                    snack(context, 'اتنسخ — ابعته في الشات');
                                  },
                                  icon: const Icon(Icons.copy, size: 18),
                                  label: const Text('نسخ'),
                                ),
                              ),
                              Directionality(
                                textDirection: TextDirection.ltr,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                                  child: SelectableText(
                                    ((r['entries'] as List?) ?? []).map((e) => _line(e as Map)).join('\n'),
                                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ]),
    );
  }
}
