import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';

/// الباقات: الباقات اللي العميل يقدر يحوّل ليها (زي البرنامج القديم)
class PackagesTab extends StatefulWidget {
  const PackagesTab({super.key});
  @override
  State<PackagesTab> createState() => _PackagesTabState();
}

class _PackagesTabState extends State<PackagesTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>> _items = [];
  String? _currentId;
  String? _currentName;
  bool _loading = true;
  String? _error;
  dynamic _busy;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        SasApi.instance.get(Endpoints.me).then<dynamic>((v) => v, onError: (_) => null),
        SasApi.instance.get(Endpoints.packages).then<dynamic>((v) => v, onError: (e) => e),
      ]);
      final me = asMap(results[0]);
      _currentId = pick(me, ['profile_id', 'profile.id', 'service.id'])?.toString();
      _currentName = pick(me, ['profile_name', 'profile.name'])?.toString();
      var res = results[1];
      if (res is SasException) {
        if (res.unauthorized) {
          goToLogin();
          return;
        }
        // بعض الإصدارات بتعرض الباقات المتاحة جوه "service"
        res = await SasApi.instance.get(Endpoints.service);
      }
      var rows = asList(res);
      if (rows.isEmpty && res is Map && res['data'] is Map) {
        final d = res['data'] as Map;
        rows = asList(d['packages'] ?? d['profiles'] ?? d['available'] ?? const []);
      }
      _items = rows
          .whereType<Map>()
          .map((p) => <String, dynamic>{
                'id': pick(p, ['id', 'profile_id', 'package_id']),
                'name': pick(p, ['name', 'profile_name', 'title']) ?? '-',
                'price': pick(p, ['price', 'unit_price', 'cost']),
                'speed': pick(p, ['speed', 'downrate', 'download_rate', 'rate']),
                'traffic': pick(p, ['traffic', 'traffic_limit', 'quota']),
                'duration': pick(p, ['duration', 'expiration_amount', 'days']),
              })
          .where((p) => p['id'] != null)
          .toList();
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _change(Map p) async {
    final ok = await confirm(
      context,
      'تحويل الباقة',
      'هتحوّل لباقة "${p['name']}"'
          '${p['price'] != null ? ' بسعر ${fmtMoney(p['price'])}' : ''}.\nالتغيير بيتطبق حسب نظام الشركة. متأكد؟',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = p['id']);
    try {
      dynamic res;
      try {
        res = await SasApi.instance.post(Endpoints.changeService, {'new_service': p['id'], 'package_id': p['id']});
      } on SasException catch (e) {
        if (e.code != 404 && e.code != 405) rethrow;
        res = await SasApi.instance.post('user/service', {'new_service': p['id'], 'package_id': p['id']});
      }
      if (!mounted) return;
      showSnack(context, SasApi.translateMessage(res) ?? 'تم تحويل الباقة');
      _load();
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
    if (mounted) setState(() => _busy = null);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const LoadingView();
    if (_error != null && _items.isEmpty) return ErrorView(message: _error!, onRetry: _load);
    if (_items.isEmpty) return const EmptyView(text: 'مفيش باقات متاحة للتحويل دلوقتي');
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
        if (_currentName != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text('باقتك الحالية: $_currentName', style: const TextStyle(color: AppConfig.textMuted)),
          ),
        ..._items.map(_card),
      ]),
    );
  }

  Widget _card(Map p) {
    final current = _currentId != null && '${p['id']}' == _currentId || (_currentName != null && p['name'] == _currentName);
    final details = <String>[
      if (p['speed'] != null) '${p['speed']}',
      if (asNum(p['traffic']) != null && asNum(p['traffic'])! > 0) fmtBytes(p['traffic']),
      if (p['duration'] != null) '${p['duration']} يوم',
    ];
    final busy = _busy != null && '$_busy' == '${p['id']}';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppConfig.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: current ? AppConfig.primary : Colors.white.withValues(alpha: 0.06), width: current ? 2 : 1),
      ),
      child: Row(children: [
        Container(
          width: 50,
          height: 50,
          decoration: BoxDecoration(
            color: current ? AppConfig.primary : AppConfig.surface2,
            borderRadius: BorderRadius.circular(15),
          ),
          child: Icon(Icons.wifi, color: current ? Colors.white : AppConfig.accent),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${p['name']}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            if (details.isNotEmpty)
              Text(details.join('  •  '), style: const TextStyle(color: AppConfig.textMuted, fontSize: 12)),
            if (p['price'] != null)
              Text(fmtMoney(p['price']), style: const TextStyle(color: AppConfig.accent, fontWeight: FontWeight.w700)),
          ]),
        ),
        if (current)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(color: AppConfig.primary.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(20)),
            child: const Text('الحالية', style: TextStyle(color: AppConfig.accent, fontWeight: FontWeight.w700, fontSize: 12)),
          )
        else
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(80, 40)),
            onPressed: _busy != null ? null : () => _change(p),
            child: busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Text('تحويل'),
          ),
      ]),
    );
  }
}
