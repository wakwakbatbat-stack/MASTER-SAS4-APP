import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../api/topup_api.dart';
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

  Future<void> _load() async {
    try {
      final r = await TopupApi.instance.addons();
      _enabled = r['enabled'] != false;
      _items = (r['data'] is List ? r['data'] as List : const []).whereType<Map>().toList();
      _error = null;
    } on SasException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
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
      await TopupApi.instance.buyAddon(a['id']);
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
      final noBalance = e.message.contains('مش كفاية');
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: Icon(noBalance ? Icons.account_balance_wallet_outlined : Icons.error_outline,
              color: Colors.orange, size: 48),
          title: Text(noBalance ? 'الرصيد مش كفاية' : 'حصلت مشكلة'),
          content: Text(e.message, textAlign: TextAlign.center),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('إغلاق')),
            if (noBalance)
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
      body = const EmptyView(text: 'مفيش باقات إضافية متاحة دلوقتي');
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
