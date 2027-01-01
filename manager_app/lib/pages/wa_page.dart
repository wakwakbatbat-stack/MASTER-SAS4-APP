import 'dart:async';
import 'package:flutter/material.dart';
import '../api.dart';
import '../main.dart';

// إعدادات إشعارات واتساب للعملاء (خدمة Baileys على السيرفر).
// رسايل خدمة فقط: شحن / باقة / قرب انتهاء. مكتبة غير رسمية — الرقم ممكن يتحظر.
class WaPage extends StatefulWidget {
  const WaPage({super.key});
  @override
  State<WaPage> createState() => _WaPageState();
}

class _WaPageState extends State<WaPage> {
  bool _loading = true;
  String? _err;
  Map _s = {};
  Map? _status;
  List _log = [];

  final _company = TextEditingController();
  final _number = TextEditingController();
  String? _pairCode;
  Timer? _poll;
  final _depTpl = TextEditingController();
  final _addTpl = TextEditingController();
  final _renewTpl = TextEditingController();
  final _expTpl = TextEditingController();
  final _q80Tpl = TextEditingController();
  final _q100Tpl = TextEditingController();
  final _debtTpl = TextEditingController();
  final _debtMin = TextEditingController(text: '1');
  bool _enabled = false, _onDep = true, _onAdd = true, _onExp = true, _onQuota = true, _onDebt = false;
  int _expDays = 3, _expHour = 11, _debtHour = 11;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final r = await Api.waGet();
      final s = (r['settings'] as Map?) ?? {};
      setState(() {
        _s = s;
        _status = r['status'] as Map?;
        _log = (r['log'] as List?) ?? [];
        _enabled = s['enabled'] == true;
        _onDep = s['on_deposit'] == true;
        _onAdd = s['on_addon'] == true;
        _onExp = s['on_expiry'] == true;
        _onQuota = s['on_quota'] == true;
        _onDebt = s['on_debt'] == true;
        _expDays = (s['expiry_days'] ?? 3) as int;
        _expHour = (s['expiry_hour'] ?? 11) as int;
        _debtHour = (s['debt_hour'] ?? 11) as int;
        _debtMin.text = '${s['debt_min'] ?? 1}';
        _company.text = (s['company'] ?? '').toString();
        _number.text = (s['number'] ?? '').toString();
        _pairCode = (r['status'] is Map) ? (r['status']['pairCode'] as String?) : _pairCode;
        _depTpl.text = (s['tpl_deposit'] ?? '').toString();
        _addTpl.text = (s['tpl_addon'] ?? '').toString();
        _renewTpl.text = (s['tpl_renew'] ?? '').toString();
        _expTpl.text = (s['tpl_expiry'] ?? '').toString();
        _q80Tpl.text = (s['tpl_q80'] ?? '').toString();
        _q100Tpl.text = (s['tpl_q100'] ?? '').toString();
        _debtTpl.text = (s['tpl_debt'] ?? '').toString();
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _err = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    try {
      await Api.waSet({
        'enabled': _enabled,
        'company': _company.text.trim(),
        'on_deposit': _onDep,
        'on_addon': _onAdd,
        'on_expiry': _onExp,
        'on_quota': _onQuota,
        'on_debt': _onDebt,
        'expiry_days': _expDays,
        'expiry_hour': _expHour,
        'debt_hour': _debtHour,
        'debt_min': double.tryParse(_debtMin.text.trim()) ?? 1,
        'tpl_deposit': _depTpl.text,
        'tpl_addon': _addTpl.text,
        'tpl_renew': _renewTpl.text,
        'tpl_expiry': _expTpl.text,
        'tpl_q80': _q80Tpl.text,
        'tpl_q100': _q100Tpl.text,
        'tpl_debt': _debtTpl.text,
      });
      if (mounted) snack(context, 'اتحفظ ✅');
      _load();
    } catch (e) {
      if (mounted) snack(context, 'خطأ: $e');
    }
  }

  Future<void> _test() async {
    final ctrl = TextEditingController();
    final num = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('رسالة تجربة'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'رقم الموبايل', hintText: '01xxxxxxxxx'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, ctrl.text.trim()), child: const Text('ابعت')),
        ],
      ),
    );
    if (num == null || num.isEmpty) return;
    try {
      await Api.waTest(num);
      if (mounted) snack(context, 'اتبعت ✅');
    } catch (e) {
      if (mounted) snack(context, 'فشل: $e');
    }
    _load();
  }

  Widget _statusChip() {
    final st = _status;
    String txt;
    Color c;
    if (st == null) {
      txt = 'الخدمة مش شغّالة على السيرفر';
      c = kStRed;
    } else if (st['connected'] == true) {
      txt = 'واتساب متصل ✓';
      c = kAccent;
    } else if (st['hasQR'] == true) {
      txt = 'محتاج مسح QR (من السيرفر)';
      c = kStYellow;
    } else {
      txt = 'بيحاول الاتصال…';
      c = kStYellow;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: c.withOpacity(.15), borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Icon(Icons.circle, size: 10, color: c),
        const SizedBox(width: 8),
        Expanded(child: Text(txt, style: TextStyle(color: c, fontWeight: FontWeight.bold))),
      ]),
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _pair() async {
    final num = _number.text.trim();
    if (num.isEmpty) {
      snack(context, 'اكتب رقم الواتساب المخصص الأول');
      return;
    }
    try {
      final r = await Api.waPair(num);
      if (r['connected'] == true) {
        if (mounted) snack(context, 'متصل بالفعل ✅');
        _load();
        return;
      }
      setState(() => _pairCode = r['code'] as String?);
      // لو الكود لسه مش جاهز، نعيد المحاولة كمان شوية
      if (_pairCode == null) {
        await Future.delayed(const Duration(seconds: 2));
        final r2 = await Api.waPair(num);
        setState(() => _pairCode = r2['code'] as String?);
      }
      _startPoll();
    } catch (e) {
      if (mounted) snack(context, 'خطأ: $e');
    }
  }

  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 4), (t) async {
      try {
        final r = await Api.waGet();
        final st = r['status'] as Map?;
        if (st != null && st['connected'] == true) {
          t.cancel();
          if (mounted) {
            setState(() => _pairCode = null);
            snack(context, 'اتربط ✅');
            _load();
          }
        }
      } catch (_) {}
    });
  }

  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('فصل الواتساب'),
        content: const Text('هيتفصل الربط وهتحتاج تربط تاني بكود. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('فصل')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.waLogout();
      if (mounted) snack(context, 'اتفصل — اطلب كود ربط جديد');
      _load();
    } catch (e) {
      if (mounted) snack(context, 'خطأ: $e');
    }
  }

  Widget _linkCard() {
    final connected = _status != null && _status!['connected'] == true;
    if (connected) {
      return CardBox(
        child: Row(children: [
          const Expanded(child: Text('الواتساب مربوط وشغّال')),
          TextButton.icon(
            onPressed: _logout,
            icon: const Icon(Icons.link_off, size: 18),
            label: const Text('إعادة ربط'),
          ),
        ]),
      );
    }
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('ربط الواتساب', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
        const SizedBox(height: 4),
        const Text('اكتب رقم الواتساب المخصص، اطلب كود، وادخله في واتساب بيزنس:\n'
            'الأجهزة المرتبطة ← ربط جهاز ← «ربط برقم الهاتف».',
            style: TextStyle(color: kMuted, fontSize: 12.5)),
        const SizedBox(height: 8),
        TextField(
          controller: _number,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'رقم الواتساب المخصص', hintText: '01xxxxxxxxx'),
        ),
        const SizedBox(height: 10),
        if (_pairCode != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(vertical: 14),
            decoration: BoxDecoration(color: kAccent.withOpacity(.12), borderRadius: BorderRadius.circular(10)),
            child: Center(
              child: Text(
                _pairCode!,
                style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold, letterSpacing: 6, color: kAccent),
              ),
            ),
          ),
          const SizedBox(height: 6),
          const Text('اكتب الكود ده في واتساب بيزنس خلال دقيقة. الصفحة بتتحدّث لوحدها لما يتربط.',
              style: TextStyle(color: kMuted, fontSize: 11.5)),
          const SizedBox(height: 8),
        ],
        FilledButton.icon(
          onPressed: _pair,
          icon: const Icon(Icons.link),
          label: Text(_pairCode == null ? 'اطلب كود ربط' : 'اطلب كود جديد'),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('واتساب العملاء'), actions: [
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _err != null
              ? Center(child: Text(_err!, style: const TextStyle(color: kStRed)))
              : ListView(padding: const EdgeInsets.all(12), children: [
                  _statusChip(),
                  const SizedBox(height: 10),
                  _linkCard(),
                  CardBox(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _enabled,
                        onChanged: (v) => setState(() => _enabled = v),
                        title: const Text('تشغيل إشعارات الواتساب'),
                        subtitle: const Text('رسايل خدمة للعملاء عند الشحن والباقات وقرب الانتهاء'),
                      ),
                      TextField(
                        controller: _company,
                        decoration: const InputDecoration(labelText: 'اسم الشركة (بيظهر في الرسالة)'),
                      ),
                    ]),
                  ),
                  CardBox(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      const Text('الأحداث', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _onDep,
                        onChanged: (v) => setState(() => _onDep = v),
                        title: const Text('عند الشحن / إضافة رصيد'),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _onAdd,
                        onChanged: (v) => setState(() => _onAdd = v),
                        title: const Text('عند تفعيل باقة إضافية أو تجديد الباقة'),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _onExp,
                        onChanged: (v) => setState(() => _onExp = v),
                        title: const Text('تنبيه قرب انتهاء الباقة'),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _onQuota,
                        onChanged: (v) => setState(() => _onQuota = v),
                        title: const Text('تحذير استهلاك الكوتة (80٪ و100٪)'),
                      ),
                      if (_onExp)
                        Row(children: [
                          Expanded(
                            child: Row(children: [
                              const Text('قبل الانتهاء بـ'),
                              const SizedBox(width: 8),
                              DropdownButton<int>(
                                value: _expDays,
                                items: [1, 2, 3, 4, 5, 7]
                                    .map((d) => DropdownMenuItem(value: d, child: Text('$d يوم')))
                                    .toList(),
                                onChanged: (v) => setState(() => _expDays = v ?? 3),
                              ),
                            ]),
                          ),
                          Row(children: [
                            const Text('الساعة'),
                            const SizedBox(width: 8),
                            DropdownButton<int>(
                              value: _expHour,
                              items: List.generate(24, (h) => h)
                                  .map((h) => DropdownMenuItem(value: h, child: Text('$h:00')))
                                  .toList(),
                              onChanged: (v) => setState(() => _expHour = v ?? 11),
                            ),
                          ]),
                        ]),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _onDebt,
                        onChanged: (v) => setState(() => _onDebt = v),
                        title: const Text('تذكير السداد (رصيد سالب / مديونية)'),
                        subtitle: const Text('تذكير يومي مهذّب للعميل اللي عليه مستحقات، لحد ما يسدّد',
                            style: TextStyle(fontSize: 11.5)),
                      ),
                      if (_onDebt)
                        Row(children: [
                          Expanded(
                            child: Row(children: [
                              const Text('أقل مبلغ'),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 70,
                                child: TextField(
                                  controller: _debtMin,
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  decoration: const InputDecoration(isDense: true, suffixText: 'ج.م'),
                                ),
                              ),
                            ]),
                          ),
                          Row(children: [
                            const Text('الساعة'),
                            const SizedBox(width: 8),
                            DropdownButton<int>(
                              value: _debtHour,
                              items: List.generate(24, (h) => h)
                                  .map((h) => DropdownMenuItem(value: h, child: Text('$h:00')))
                                  .toList(),
                              onChanged: (v) => setState(() => _debtHour = v ?? 11),
                            ),
                          ]),
                        ]),
                    ]),
                  ),
                  CardBox(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      const Text('نصوص الرسايل', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                      const SizedBox(height: 4),
                      const Text('المتغيرات: {name} {amount} {balance} {cur} {company} {addon} {expiry} {days} {remaining} {percent} {due} {debt}',
                          style: TextStyle(color: kMuted, fontSize: 11.5)),
                      const SizedBox(height: 8),
                      TextField(controller: _depTpl, maxLines: 3, decoration: const InputDecoration(labelText: 'رسالة الشحن')),
                      const SizedBox(height: 8),
                      TextField(controller: _addTpl, maxLines: 3, decoration: const InputDecoration(labelText: 'رسالة الباقة الإضافية')),
                      const SizedBox(height: 8),
                      TextField(controller: _renewTpl, maxLines: 3, decoration: const InputDecoration(labelText: 'رسالة تجديد الباقة')),
                      const SizedBox(height: 8),
                      TextField(controller: _expTpl, maxLines: 3, decoration: const InputDecoration(labelText: 'رسالة قرب الانتهاء')),
                      const SizedBox(height: 8),
                      TextField(controller: _q80Tpl, maxLines: 3, decoration: const InputDecoration(labelText: 'رسالة استهلاك 80٪')),
                      const SizedBox(height: 8),
                      TextField(controller: _q100Tpl, maxLines: 3, decoration: const InputDecoration(labelText: 'رسالة استهلاك 100٪')),
                      const SizedBox(height: 8),
                      TextField(controller: _debtTpl, maxLines: 4, decoration: const InputDecoration(labelText: 'رسالة تذكير السداد ({due} = المبلغ المستحق)')),
                    ]),
                  ),
                  Row(children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.save),
                        label: const Text('حفظ'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton.icon(
                      onPressed: _enabled ? _test : null,
                      icon: const Icon(Icons.send),
                      label: const Text('تجربة'),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  const Text(
                    'ملاحظة: دي مكتبة غير رسمية — استخدم رقم مخصص للبيزنس. الرسايل بتتبعت بتأخير بسيط وفيها خيار إيقاف للعميل.',
                    style: TextStyle(color: kMuted, fontSize: 11.5),
                  ),
                  if (_log.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    const Text('آخر العمليات', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    ..._log.take(20).map((e) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Icon(e['level'] == 'ok' ? Icons.check_circle : Icons.error,
                                size: 14, color: e['level'] == 'ok' ? kAccent : kStRed),
                            const SizedBox(width: 6),
                            Expanded(
                                child: Text('${e['text']}  ·  ${e['at']}',
                                    style: const TextStyle(fontSize: 12, color: kMuted))),
                          ]),
                        )),
                  ],
                ]),
    );
  }
}
