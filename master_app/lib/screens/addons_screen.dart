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
  dynamic _buying;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// التمديدات (Extend) من SAS نفسه — زي البرنامج القديم
  Future<void> _load() async {
    _error = null;
    dynamic res;
    for (final ep in [Endpoints.extend, 'extend', 'user/extensions']) {
      try {
        res = await SasApi.instance.get(ep);
        if (asList(res).isNotEmpty || (res is Map && res['data'] is Map)) break;
      } on SasException catch (e) {
        if (e.unauthorized) {
          goToLogin();
          return;
        }
        if (e.code == 404 || e.code == 405) continue;
        _error = e.message;
        break;
      }
    }
    var rows = asList(res);
    // بعض الإصدارات بترجّعها جوه data.extensions / data.packages
    if (rows.isEmpty && res is Map && res['data'] is Map) {
      final d = res['data'] as Map;
      rows = asList(d['extensions'] ?? d['packages'] ?? d['data'] ?? const []);
    }
    _items = rows.whereType<Map>().map((a) => <String, dynamic>{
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

  Future<void> _extend(dynamic id) async {
    final payload = {'extension_id': id, 'id': id};
    try {
      await SasApi.instance.post(Endpoints.extend, payload);
    } on SasException catch (e) {
      if (e.code == 404 || e.code == 405) {
        await SasApi.instance.post('extend', payload);
      } else {
        rethrow;
      }
    }
  }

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
      await _extend(a['id']);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.check_circle, color: Color(0xFF34D399), size: 52),
          title: const Text('تمت الإضافة'),
          content: Text('تم إضافة "${a['name']}" لاشتراكك.', textAlign: TextAlign.center),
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
      body = const EmptyView(text: 'مفيش باقات إضافية (تمديد) متاحة لباقتك دلوقتي');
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
