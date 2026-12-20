import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../main.dart';

/// الشحن الآلي لباقة WE: برنامج على كمبيوتر ويندوز بيفتح كروم ويشحن بأمر من السيرفر.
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

  @override
  void initState() {
    super.initState();
    _load();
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
            ? 'الكمبيوتر هيمشي كل الخطوات لحد Confirm ومش هيدوس عليه، ويبعتلك صورة الشاشة على تيليجرام.'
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

  Future<void> _pair() async {
    final paired = ((_d?['settings'] as Map?)?['paired']) == true;
    if (paired) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('مفتاح ربط جديد'),
          content: const Text('المفتاح القديم هيبطل، والكمبيوتر محتاج يتكتب فيه المفتاح الجديد. متأكد؟'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('اعمل جديد')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      final r = await Api.req('POST', '/api/manager/agent/pair') as Map;
      if (!mounted) return;
      final key = '${r['key']}';
      await showDialog(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('مفتاح الربط'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('اكتبه في برنامج الشحن على الكمبيوتر. مش هيظهر تاني.'),
            const SizedBox(height: 10),
            SelectableText(key, textDirection: TextDirection.ltr, style: const TextStyle(fontFamily: 'monospace')),
          ]),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: key));
                snack(context, 'اتنسخ');
              },
              child: const Text('انسخ'),
            ),
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('تمام')),
          ],
        ),
      );
      _load();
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
                _settingsCard(d),
                _orderCard(d),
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
    const jt = {'pending': 'مستني الكمبيوتر يستلمه', 'running': 'شغال دلوقتي', 'done': 'نجح ✓', 'failed': 'فشل ✗'};
    return CardBox(
      borderColor: (online ? kStGreen : kStRed).withValues(alpha: 0.5),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.computer, color: online ? kStGreen : kStRed),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
                s['paired'] != true
                    ? 'كمبيوتر الشحن لسه مااتربطش'
                    : (online ? 'كمبيوتر الشحن متصل ✓' : 'كمبيوتر الشحن مش متصل (${_ago(a['last_seen'], d['server_time'])})'),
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
          if (job?['status'] == 'pending') ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: () async {
                final r = await Api.req('POST', '/api/manager/agent/cancel') as Map;
                if (mounted) setState(() => _d = r);
              },
              child: const Text('إلغاء الأمر', style: TextStyle(color: kStRed)),
            ),
          ],
        ]),
        TextButton.icon(
          onPressed: _pair,
          icon: const Icon(Icons.key),
          label: Text(s['paired'] == true ? 'مفتاح ربط جديد للكمبيوتر' : 'اعمل مفتاح ربط للكمبيوتر'),
        ),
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
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('الاستعانة بالـ AI لو الصفحة اتغيرت'),
          value: s['ai'] == true,
          onChanged: _busy ? null : (v) => _put({'ai': v}),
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
        const Text('لو الأولى فشلت يجرّب اللي بعدها. الكروت والـ CVV بيتسجلوا على الكمبيوتر بس.',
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
          ActionChip(
            label: const Text('+ كارت'),
            onPressed: () => setState(() {
              var n = 1;
              while (_order.contains('card$n') || unused.contains('card$n')) {
                n++;
              }
              if (n <= 9) _order.add('card$n');
            }),
          ),
        ]),
        const SizedBox(height: 6),
        FilledButton(onPressed: _busy ? null : _saveAll, child: const Text('حفظ الترتيب')),
      ]),
    );
  }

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
                '${p['verified'] == true ? ' • اتأكد ✓' : ''}'),
            subtitle: Text('${_ago(p['at'], d['server_time'])}${(p['error'] ?? '') != '' ? ' — ${p['error']}' : ''}'),
          ),
      ]),
    );
  }
}
