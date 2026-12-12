import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../api/topup_api.dart';
import '../main.dart' show goToLogin;
import '../config.dart';
import '../utils/data.dart';
import '../widgets/common.dart';
import 'topup_screen.dart';

/// الباقات الإضافية: جيجات زيادة فوق الباقة الأساسية، بتتخصم من الرصيد
class AddonsScreen extends StatefulWidget {
  final dynamic balance;
  const AddonsScreen({super.key, this.balance});
  @override
  State<AddonsScreen> createState() => _AddonsScreenState();
}

class _AddonsScreenState extends State<AddonsScreen> {
  List<Map> _items = [];
  bool _enabled = true;
  bool _loading = true;
  String? _error;
  final List<String> _debug = [];
  dynamic _profileId;
  dynamic _buying;
  bool _fromServer = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// التمديدات (Extend) من SAS نفسه — زي البرنامج القديم.
  /// بنجرب المسارات المحتملة ونسجّل الرد، عشان لو مفيش نتيجة تبان في "تفاصيل للدعم الفني"
  Future<void> _load() async {
    _error = null;
    _debug.clear();
    List<Map> rows = const [];
    // الأول من سيرفر الشحن (بيجيب الباقات الإضافية الصحيحة من لوحة SAS نفسها)
    if (TopupApi.enabled) {
      try {
        final r = await TopupApi.instance.extensions();
        final list = (r['data'] as List? ?? const []).whereType<Map>().toList();
        _fromServer = true;
        _items = list
            .map((a) => <String, dynamic>{
                  'id': a['id'],
                  'name': a['name'] ?? 'باقة إضافية',
                  'price': a['price'],
                  'traffic': a['traffic_mb'] != null ? '${a['traffic_mb']} MB' : null,
                })
            .where((a) => a['id'] != null)
            .toList();
        if (mounted) setState(() => _loading = false);
        return;
      } catch (e) {
        _debug.add('server /api/extensions → $e');
      }
    }
    _fromServer = false;
    // زي البرنامج القديم: GET extensions/{رقم الباقة الأساسية}
    dynamic profileId, userId;
    try {
      final svc = asMap(await SasApi.instance.get(Endpoints.service));
      profileId = pick(svc, ['profile_id', 'profile.id']);
    } catch (_) {}
    try {
      final me = asMap(await SasApi.instance.get(Endpoints.me));
      profileId ??= pick(me, ['profile_id', 'profile.id']);
      userId = pick(me, ['id', 'user_id']);
    } catch (_) {}
    _profileId = profileId;
    final paths = <String>[
      if (profileId != null) 'extensions/$profileId',
      if (userId != null) 'extensions/$userId',
      'extensions/0',
    ];
    for (final ep in paths) {
      try {
        final res = await SasApi.instance.get(ep);
        final txt = res.toString();
        _debug.add('GET $ep → ${txt.length > 600 ? '${txt.substring(0, 600)}…' : txt}');
        rows = res is List ? res.whereType<Map>().toList() : findItemList(res);
        if (rows.isNotEmpty) break;
      } on SasException catch (e) {
        if (e.unauthorized) {
          goToLogin();
          return;
        }
        _debug.add('GET $ep → ${e.code ?? ''} ${e.message}');
      }
    }
    _items = rows.map((a) => <String, dynamic>{
          'id': pick(a, ['id', 'extension_id', 'profile_id']),
          'name': pick(a, ['name', 'extension_name', 'profile_name', 'title']) ?? 'تمديد',
          'price': pick(a, ['price', 'unit_price', 'cost', 'amount']),
          'traffic': pick(a, ['traffic', 'traffic_limit', 'quota', 'rx_tx', 'value']),
          'days': pick(a, ['days', 'duration', 'expiration_amount', 'period']),
          'description': pick(a, ['description', 'notes', 'comment']),
        }).where((a) => a['id'] != null).toList();
    _enabled = true;
    if (mounted) setState(() => _loading = false);
  }

  static dynamic _extensionPart(dynamic v, [int depth = 0]) {
    if (depth > 4) return null;
    if (v is Map) {
      for (final e in v.entries) {
        final k = '${e.key}'.toLowerCase();
        if (k.contains('exten') || k.contains('addon')) return e.value;
      }
      for (final e in v.values) {
        final r = _extensionPart(e, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  /// الشراء بيتم عن طريق سيرفر الشحن (بنفس طلب لوحة SAS: الباقة الإضافية + من رصيد المشترك)
  Future<dynamic> _extend(dynamic id) => TopupApi.instance.buyExtension(id);

  Future<void> _buy(Map a) async {
    final ok = await confirm(
      context,
      'تأكيد الاشتراك',
      'هتشترك في "${a['name']}"'
          '${a['price'] != null ? ' وهيتخصم ${fmtMoney(a['price'])} من رصيدك' : ''}. متأكد؟',
    );
    if (!ok || !mounted) return;
    setState(() => _buying = a['id']);
    try {
      final res = await _extend(a['id']);
      final inv = res is Map ? pick(res, ['invoice_number', 'data.invoice_number', 'invoice', 'data.invoice']) : null;
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.check_circle, color: Color(0xFF34D399), size: 52),
          title: const Text('تمت الإضافة'),
          content: Text('تم إضافة "${a['name']}" لاشتراكك.${inv != null ? '\nرقم الفاتورة: $inv' : ''}',
              textAlign: TextAlign.center),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('تمام'))],
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } on SasException catch (e) {
      if (!mounted) return;
      final noBalance = e.message.contains('كافي') || e.message.contains('كفاية') || e.message.contains('balance');
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(noBalance ? Icons.account_balance_wallet_outlined : Icons.error_outline,
              color: Colors.orange, size: 48),
          title: Text(noBalance ? 'الرصيد مش كفاية' : 'حصلت مشكلة'),
          content: Text(e.message, textAlign: TextAlign.center),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('إغلاق')),
            if (noBalance && TopupApi.enabled)
              FilledButton(
                onPressed: () {
                  Navigator.pop(c);
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TopupScreen()));
                },
                child: const Text('تحويل كاش أو إنستاباي'),
              ),
          ],
        ),
      );
    }
    if (mounted) setState(() => _buying = null);
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_loading) {
      body = const LoadingView();
    } else if (_error != null) {
      body = ErrorView(message: _error!, onRetry: () {
        setState(() => _loading = true);
        _load();
      });
    } else if (!_enabled || _items.isEmpty) {
      body = ListView(padding: const EdgeInsets.all(16), children: [
        const SizedBox(height: 60),
        const Icon(Icons.inbox_outlined, size: 56, color: AppConfig.textMuted),
        const SizedBox(height: 8),
        const Text('مفيش باقات إضافية (تمديد) متاحة لباقتك دلوقتي',
            textAlign: TextAlign.center, style: TextStyle(color: AppConfig.textMuted)),
        const SizedBox(height: 24),
        if (_debug.isNotEmpty)
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              title: const Text('تفاصيل للدعم الفني', style: TextStyle(fontSize: 13, color: AppConfig.textMuted)),
              children: [
                SelectableText(_debug.join('\n\n'),
                    textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
              ],
            ),
          ),
      ]);
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
          if (widget.balance != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text('رصيدك الحالي: ${fmtMoney(widget.balance)}',
                  style: const TextStyle(color: AppConfig.textMuted, fontSize: 14)),
            ),
          ..._items.map(_card),
        ]),
      );
    }
    return Scaffold(appBar: AppBar(title: const Text('باقات إضافية')), body: body);
  }

  Widget _card(Map a) {
    final traffic = asNum(a['traffic']);
    final busy = _buying != null && '$_buying' == '${a['id']}';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppConfig.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Row(children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            gradient: const LinearGradient(colors: [AppConfig.primary, Color(0xFF7C3AED)]),
          ),
          child: const Icon(Icons.add_chart, color: Colors.white, size: 28),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${a['name']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            if (traffic != null && traffic > 0)
              Text('+ ${fmtBytes(traffic)}', textDirection: TextDirection.ltr,
                  style: const TextStyle(color: AppConfig.accent, fontWeight: FontWeight.w700)),
            if (a['days'] != null && '${a['days']}' != '0')
              Text('+ ${a['days']} يوم', style: const TextStyle(color: AppConfig.textMuted, fontSize: 12)),
            if ((a['description'] ?? '').toString().isNotEmpty)
              Text('${a['description']}', style: const TextStyle(color: AppConfig.textMuted, fontSize: 12)),
          ]),
        ),
        const SizedBox(width: 8),
        Column(children: [
          if (a['price'] != null)
            Text(fmtMoney(a['price']), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 6),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(84, 40)),
            onPressed: _buying != null ? null : () => _buy(a),
            child: busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Text('اشترك'),
          ),
        ]),
      ]),
    );
  }
}
