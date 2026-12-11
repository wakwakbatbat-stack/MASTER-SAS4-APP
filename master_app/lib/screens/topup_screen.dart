import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/sas_api.dart';
import '../api/topup_api.dart';
import '../config.dart';
import '../utils/data.dart';
import '../widgets/common.dart';

/// شحن الرصيد بالتحويل: العميل يحوّل، يسجّل الطلب، وتطبيق المدير يأكد تلقائيًا.
class TopupScreen extends StatefulWidget {
  const TopupScreen({super.key});
  @override
  State<TopupScreen> createState() => _TopupScreenState();
}

class _TopupScreenState extends State<TopupScreen> with WidgetsBindingObserver {
  Map<String, dynamic>? _info;
  List<dynamic> _requests = [];
  String? _error;
  bool _loading = true;
  bool _sending = false;
  String _method = 'vodafone';
  final _sender = TextEditingController();
  final _amount = TextEditingController();
  Timer? _poll;
  final Set<String> _announced = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  /// لو العميل خرج من التطبيق (عشان يحوّل مثلاً) ورجع، نجيب بيانات التحويل من جديد
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshInfo();
  }

  String _payKey(Map<String, dynamic>? i) => '${i?['vodafone'] ?? ''}|${i?['instapay'] ?? ''}';

  /// يرجّع true لو بيانات التحويل اتغيرت عن اللي ظاهرة للعميل
  Future<bool> _refreshInfo() async {
    try {
      final fresh = await TopupApi.instance.paymentInfo();
      final changed = _info != null && _payKey(fresh) != _payKey(_info);
      if (mounted) {
        setState(() {
          _info = fresh;
          _fixMethod();
        });
      }
      return changed;
    } catch (_) {
      return false;
    }
  }

  /// لو طريقة الدفع المختارة اتشالت، اختار المتاحة
  void _fixMethod() {
    final vf = (_info?['vodafone'] ?? '').toString().isNotEmpty;
    final ipa = (_info?['instapay'] ?? '').toString().isNotEmpty;
    if (_method == 'vodafone' && !vf && ipa) _method = 'instapay';
    if (_method == 'instapay' && !ipa && vf) _method = 'vodafone';
  }

  bool get _hasPending => _requests.any((r) => r is Map && r['status'] == 'pending');

  Future<void> _load() async {
    try {
      final results = await Future.wait([TopupApi.instance.paymentInfo(), TopupApi.instance.myRequests()]);
      _info = results[0] as Map<String, dynamic>;
      _fixMethod();
      _setRequests(results[1] as List<dynamic>, announce: false);
      _error = null;
    } on SasException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
    _schedulePoll();
  }

  void _setRequests(List<dynamic> list, {bool announce = true}) {
    for (final r in list) {
      if (r is! Map) continue;
      final key = '${r['id']}';
      final wasPending = _requests.any((o) => o is Map && '${o['id']}' == key && o['status'] == 'pending');
      if (announce && wasPending && r['status'] == 'completed' && !_announced.contains(key)) {
        _announced.add(key);
        WidgetsBinding.instance.addPostFrameCallback((_) => _showDone(r));
      }
    }
    _requests = list;
  }

  void _schedulePoll() {
    _poll?.cancel();
    if (_hasPending) {
      _poll = Timer.periodic(const Duration(seconds: 8), (_) async {
        try {
          final list = await TopupApi.instance.myRequests();
          if (!mounted) return;
          setState(() => _setRequests(list));
          if (!_hasPending) _poll?.cancel();
        } catch (_) {}
      });
    }
  }

  void _showDone(Map r) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.check_circle, color: Colors.green, size: 56),
        title: const Text('تم إضافة الرصيد'),
        content: Text('تم إضافة ${fmtMoney(r['amount'])} لرصيدك.\nتقدر دلوقتي تجدد الباقة من الصفحة الرئيسية.',
            textAlign: TextAlign.center),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('تمام'))],
      ),
    );
  }

  Future<void> _submit() async {
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', '.'));
    if (_sender.text.trim().isEmpty || amount == null) {
      showSnack(context, 'اكتب الرقم اللي حوّلت منه والمبلغ', error: true);
      return;
    }
    setState(() => _sending = true);
    // قبل التسجيل: اتأكد إن رقم التحويل متغيرش من وقت ما الصفحة اتفتحت
    if (await _refreshInfo()) {
      if (mounted) {
        setState(() => _sending = false);
        await showDialog(
          context: context,
          builder: (c) => AlertDialog(
            icon: const Icon(Icons.info_outline, color: Colors.orange, size: 48),
            title: const Text('بيانات التحويل اتحدثت'),
            content: const Text('رقم التحويل اتغير. راجع الرقم الجديد اللي ظاهر فوق، '
                'واتأكد إنك حوّلت عليه قبل ما تسجّل الطلب.'),
            actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('تمام'))],
          ),
        );
      }
      return;
    }
    try {
      final r = await TopupApi.instance.create(_method, _sender.text.trim(), amount);
      final list = await TopupApi.instance.myRequests();
      if (!mounted) return;
      setState(() => _setRequests(list, announce: false));
      if (r['status'] == 'completed') {
        _showDone(r);
      } else {
        showSnack(context, 'تم تسجيل الطلب، أول ما التحويل يوصل هيتضاف الرصيد تلقائي');
      }
      _amount.clear();
      _schedulePoll();
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
    if (mounted) setState(() => _sending = false);
  }

  Future<void> _cancel(dynamic id) async {
    if (!await confirm(context, 'إلغاء الطلب', 'متأكد إنك عايز تلغي الطلب؟')) return;
    try {
      await TopupApi.instance.cancel(id);
      final list = await TopupApi.instance.myRequests();
      if (mounted) setState(() => _setRequests(list, announce: false));
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showSnack(context, 'تم النسخ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('شحن رصيد بالتحويل')),
      body: _loading
          ? const LoadingView()
          : _info == null
              ? ErrorView(message: _error ?? 'حصل خطأ', onRetry: () {
                  setState(() => _loading = true);
                  _load();
                })
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.only(top: 16, bottom: 24), children: [
                    _payInfoCard(),
                    if (!_hasPending &&
                        ((_info?['vodafone'] ?? '').toString().isNotEmpty || (_info?['instapay'] ?? '').toString().isNotEmpty))
                      _formCard(),
                    if (_requests.isNotEmpty)
                      SectionCard(
                        title: 'طلباتي',
                        icon: Icons.history,
                        child: Column(children: _requests.map((r) => _requestTile(r as Map)).toList()),
                      ),
                  ]),
                ),
    );
  }

  Widget _payInfoCard() {
    final vf = (_info?['vodafone'] ?? '').toString();
    final ipa = (_info?['instapay'] ?? '').toString();
    return SectionCard(
      title: '1. حوّل المبلغ على',
      icon: Icons.account_balance_wallet_outlined,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (vf.isNotEmpty) _copyRow('فودافون كاش', vf, Icons.phone_android, const Color(0xFFE60000)),
        if (ipa.isNotEmpty) _copyRow('إنستاباي', ipa, Icons.flash_on, const Color(0xFF5B2C83)),
        if (vf.isEmpty && ipa.isEmpty)
          const Text('الشحن بالتحويل متوقف مؤقتًا', style: TextStyle(color: Colors.red)),
        const SizedBox(height: 8),
        Text((_info?['note'] ?? '').toString(), style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
      ]),
    );
  }

  Widget _copyRow(String label, String value, IconData icon, Color color) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
              Text(value, textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ]),
          ),
          IconButton(onPressed: () => _copy(value), icon: const Icon(Icons.copy), tooltip: 'نسخ'),
        ]),
      );

  Widget _formCard() {
    final isVf = _method == 'vodafone';
    final min = _info?['min'];
    final max = _info?['max'];
    return SectionCard(
      title: '2. سجّل التحويل',
      icon: Icons.edit_note,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SegmentedButton<String>(
          segments: [
            if ((_info?['vodafone'] ?? '').toString().isNotEmpty || (_info?['instapay'] ?? '').toString().isEmpty)
              const ButtonSegment(value: 'vodafone', label: Text('فودافون كاش'), icon: Icon(Icons.phone_android)),
            if ((_info?['instapay'] ?? '').toString().isNotEmpty)
              const ButtonSegment(value: 'instapay', label: Text('إنستاباي'), icon: Icon(Icons.flash_on)),
          ],
          selected: {_method},
          onSelectionChanged: (s) => setState(() => _method = s.first),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _sender,
          keyboardType: isVf ? TextInputType.phone : TextInputType.emailAddress,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: isVf ? 'رقم فودافون كاش اللي حوّلت منه' : 'رقمك أو عنوان إنستاباي اللي حوّلت منه',
            hintText: isVf ? '010xxxxxxxx' : 'name@instapay',
            prefixIcon: const Icon(Icons.person_pin_outlined),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: 'المبلغ المحوَّل (${AppConfig.currency})',
            helperText: min != null && max != null ? 'من ${fmtMoney(min)} لحد ${fmtMoney(max)}' : null,
            prefixIcon: const Icon(Icons.payments_outlined),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _sending ? null : _submit,
          icon: const Icon(Icons.send),
          label: Text(_sending ? 'جاري التسجيل...' : 'تأكيد التحويل'),
        ),
      ]),
    );
  }

  Widget _requestTile(Map r) {
    final status = r['status']?.toString() ?? '';
    final color = switch (status) {
      'completed' => Colors.green,
      'pending' => Colors.orange,
      'failed' => Colors.blue,
      _ => Colors.grey,
    };
    final icon = switch (status) {
      'completed' => Icons.check_circle,
      'pending' => Icons.hourglass_top,
      'failed' => Icons.support_agent,
      _ => Icons.cancel_outlined,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(fmtMoney(r['amount']), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
          Text(r['status_name']?.toString() ?? status, style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 13)),
        ]),
        const SizedBox(height: 6),
        Text('${r['method_name']} • ${r['sender']}', textDirection: TextDirection.ltr, textAlign: TextAlign.right,
            style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
        Text(r['created']?.toString() ?? '', style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
        if (status == 'pending') ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(minHeight: 3),
          const SizedBox(height: 6),
          Row(children: [
            const Expanded(
              child: Text('مستنيين رسالة التحويل توصل... الصفحة بتتحدث لوحدها',
                  style: TextStyle(fontSize: 12)),
            ),
            TextButton(onPressed: () => _cancel(r['id']), child: const Text('إلغاء')),
          ]),
        ],
      ]),
    );
  }
}
