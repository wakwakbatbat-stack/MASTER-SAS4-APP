import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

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
  Timer? _tick;
  int _clockOffset = 0; // فرق ساعة السيرفر عن الموبايل
  bool _uploading = false;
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
    _tick?.cancel();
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

  bool _hasStatus(List<String> st) => _requests.any((r) => r is Map && st.contains(r['status']));
  bool get _hasPending => _hasStatus(['pending', 'review']);
  bool get _hasOpen => _hasStatus(['pending', 'awaiting_proof', 'review']);

  int get _nowServer => DateTime.now().millisecondsSinceEpoch ~/ 1000 + _clockOffset;

  /// الثواني الباقية على انتهاء مهلة التأكيد التلقائي
  int _remaining(Map r) {
    final until = r['wait_until'];
    if (until is! num) return 0;
    final left = until.toInt() - _nowServer;
    return left < 0 ? 0 : left;
  }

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
      if (r is Map && r['server_now'] is num) {
        _clockOffset = (r['server_now'] as num).toInt() - DateTime.now().millisecondsSinceEpoch ~/ 1000;
        break;
      }
    }
    for (final r in list) {
      if (r is! Map) continue;
      final key = '${r['id']}';
      final wasPending = _requests.any(
          (o) => o is Map && '${o['id']}' == key && ['pending', 'awaiting_proof', 'review'].contains(o['status']));
      if (announce && wasPending && r['status'] == 'completed' && !_announced.contains(key)) {
        _announced.add(key);
        WidgetsBinding.instance.addPostFrameCallback((_) => _showDone(r));
      }
    }
    _requests = list;
  }

  void _schedulePoll() {
    _poll?.cancel();
    _tick?.cancel();
    if (_hasPending) {
      final every = _hasStatus(['pending']) ? 8 : 20;
      _poll = Timer.periodic(Duration(seconds: every), (_) => _refreshRequests());
    }
    // عداد الـ 300 ثانية
    if (_hasStatus(['pending'])) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final expired = _requests.any((r) => r is Map && r['status'] == 'pending' && _remaining(r) == 0);
        setState(() {});
        if (expired) {
          _tick?.cancel();
          Future.delayed(const Duration(seconds: 2), _refreshRequests);
        }
      });
    }
  }

  Future<void> _refreshRequests() async {
    try {
      final list = await TopupApi.instance.myRequests();
      if (!mounted) return;
      final before = _requests.map((r) => r is Map ? '${r['id']}:${r['status']}' : '').join(',');
      setState(() => _setRequests(list));
      final after = _requests.map((r) => r is Map ? '${r['id']}:${r['status']}' : '').join(',');
      if (before != after) _schedulePoll();
    } catch (_) {}
  }

  Future<void> _uploadProof(dynamic id) async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 80);
    if (picked == null) return;
    setState(() => _uploading = true);
    try {
      final bytes = await picked.readAsBytes();
      await TopupApi.instance.uploadProof(id, base64Encode(bytes));
      if (mounted) showSnack(context, 'تم رفع صورة التحويل، الطلب قيد المراجعة من الإدارة');
      await _refreshRequests();
      _schedulePoll();
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
    if (mounted) setState(() => _uploading = false);
  }

  /// الرقم اللي العميل كتبه هو رقم التحويل بتاعنا؟
  bool _isOwnNumber(String input) {
    String digits(String s) {
      var d = s.replaceAll(RegExp(r'[^0-9٠-٩]'), '');
      const ar = '٠١٢٣٤٥٦٧٨٩';
      for (var i = 0; i < 10; i++) {
        d = d.replaceAll(ar[i], '$i');
      }
      if (d.startsWith('0020')) d = d.substring(4);
      if (d.startsWith('20') && d.length == 12) d = d.substring(2);
      if (d.length == 10 && d.startsWith('1')) d = '0$d';
      return d;
    }

    final vf = digits('${_info?['vodafone'] ?? ''}');
    final ipa = '${_info?['instapay'] ?? ''}'.trim().toLowerCase();
    final i = input.trim().toLowerCase();
    if (vf.isNotEmpty && digits(i) == vf) return true;
    if (ipa.isNotEmpty && (i == ipa || i == ipa.split('@').first)) return true;
    return false;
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

  /// تنبيه بعد تسجيل الطلب: ابدأ التحويل حالًا قبل ما المدة تخلص
  /// التنبيه اللي المدير كاتبه من الإعدادات ({minutes} = المدة)
  String _timerNotice() {
    final mins = (((_info?['wait_seconds'] as num?)?.toInt() ?? 300) / 60).ceil();
    final t = (_info?['timer_notice'] ?? '').toString().trim();
    if (t.isEmpty) {
      return '⚠️ لازم التحويل يتم خلال $mins دقايق من دلوقتي، من نفس الرقم اللي كتبته وبنفس المبلغ بالظبط.\n'
          'لو الوقت خلص قبل ما التحويل يوصل، هتحتاج ترفع صورة إيصال التحويل وتستنى المراجعة.';
    }
    return t.replaceAll('{minutes}', '$mins');
  }

  void _showStartNow(double amount) {
    if (!mounted) return;
    final mins = (((_info?['wait_seconds'] as num?)?.toInt() ?? 300) / 60).ceil();
    final to = _method == 'instapay' ? '${_info?['instapay'] ?? ''}' : '${_info?['vodafone'] ?? ''}';
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.timer_outlined, color: Colors.orange, size: 52),
        title: const Text('ابدأ التحويل دلوقتي', textAlign: TextAlign.center),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('حوّل ${fmtMoney(amount)} على', textAlign: TextAlign.center),
          if (to.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: SelectableText(to,
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 20)),
            ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: Text(
              _timerNotice(),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, height: 1.6, fontWeight: FontWeight.w600),
            ),
          ),
        ]),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(c),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
            child: const Text('فهمت، هحوّل دلوقتي'),
          ),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', '.'));
    if (_sender.text.trim().isEmpty || amount == null) {
      showSnack(context, 'اكتب الرقم اللي هتحوّل منه والمبلغ', error: true);
      return;
    }
    if (_isOwnNumber(_sender.text)) {
      showSnack(context, 'خطأ في الرقم، برجاء إدخال رقمك الذي تريد التحويل منه', error: true);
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
        _showStartNow(amount);
      }
      _amount.clear();
      _sender.clear(); // كل مرة العميل بيكتب الرقم من جديد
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
      appBar: AppBar(title: const Text('تحويل كاش أو إنستاباي')),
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
                    if (!_hasOpen &&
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
        Text((_info?['note'] ?? '').toString(), style: TextStyle(color: AppConfig.textMuted, fontSize: 13)),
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
              Text(label, style: TextStyle(fontSize: 12, color: AppConfig.textMuted)),
              Text(value, textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ]),
          ),
          IconButton(onPressed: () => _copy(value), icon: const Icon(Icons.copy), tooltip: 'نسخ'),
        ]),
      );

  Widget _formCard() {
    final isVf = _method == 'vodafone';
    final min = _info?['min'];
    final max = _info?['max_$_method'] ?? _info?['max'];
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
            labelText: isVf ? 'رقم فودافون كاش بتاعك اللي هتحوّل منه' : 'رقمك أو عنوان إنستاباي اللي هتحوّل منه',
            helperText: 'اكتب رقمك انت، مش رقم التحويل اللي فوق',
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
      'awaiting_proof' => Colors.deepOrange,
      'review' || 'failed' => Colors.blue,
      _ => Colors.grey,
    };
    final icon = switch (status) {
      'completed' => Icons.check_circle,
      'pending' => Icons.hourglass_top,
      'awaiting_proof' => Icons.upload_file,
      'review' || 'failed' => Icons.support_agent,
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
            style: TextStyle(color: AppConfig.textMuted, fontSize: 13)),
        Text(r['created']?.toString() ?? '', style: TextStyle(color: AppConfig.textMuted, fontSize: 12)),
        if (status == 'pending') ...[
          const SizedBox(height: 8),
          Builder(builder: (_) {
            final left = _remaining(r);
            final total = (_info?['wait_seconds'] as num?)?.toInt() ?? 300;
            final mm = (left ~/ 60).toString().padLeft(2, '0');
            final ss = (left % 60).toString().padLeft(2, '0');
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              LinearProgressIndicator(
                  value: total > 0 ? 1 - left / total : null, minHeight: 4, color: left <= 60 ? Colors.red : null),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(8),
                margin: const EdgeInsets.only(bottom: 4),
                decoration: BoxDecoration(
                  color: (left <= 60 ? Colors.red : Colors.orange).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  left <= 60
                      ? '⏰ فاضل أقل من دقيقة! لو لسه ماحولتش، حوّل حالًا.'
                      : _timerNotice(),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: left <= 60 ? Colors.red.shade300 : Colors.orange.shade300),
                ),
              ),
              Row(children: [
                Expanded(
                  child: Text('حوّل دلوقتي — مستنيين تأكيد التحويل... باقي $mm:$ss',
                      style: const TextStyle(fontSize: 12)),
                ),
                TextButton(onPressed: () => _cancel(r['id']), child: const Text('إلغاء')),
              ]),
            ]);
          }),
        ],
        if (status == 'awaiting_proof') ...[
          const SizedBox(height: 8),
          const Text(
            'لم يصل تأكيد التحويل تلقائيًا. لو حوّلت فعلًا، ارفع صورة (سكرين شوت) من إيصال التحويل وهتتراجع من الإدارة.',
            style: TextStyle(fontSize: 12),
          ),
          if (r['proof_deadline'] != null)
            Text('متاح لحد ${r['proof_deadline']}', style: TextStyle(fontSize: 11, color: AppConfig.textMuted)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _uploading ? null : () => _uploadProof(r['id']),
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: Text(_uploading ? 'جاري الرفع...' : 'رفع صورة التحويل'),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(onPressed: () => _cancel(r['id']), child: const Text('إلغاء')),
          ]),
        ],
        if (status == 'review') ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(minHeight: 3),
          const SizedBox(height: 6),
          const Text('صورة التحويل وصلت للإدارة، وأول ما تتم الموافقة هيتضاف الرصيد.', style: TextStyle(fontSize: 12)),
        ],
        if (status == 'rejected' && (r['note'] ?? '').toString().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('السبب: ${r['note']}', style: TextStyle(fontSize: 12, color: Colors.red.shade700)),
          ),
      ]),
    );
  }
}
