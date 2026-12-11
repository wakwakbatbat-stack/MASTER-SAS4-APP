import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../api/topup_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';
import 'topup_screen.dart';

class DashboardTab extends StatefulWidget {
  const DashboardTab({super.key});
  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends State<DashboardTab> {
  Map<String, dynamic>? _data;
  List<double> _dailyDown = [];
  List<double> _dailyUp = [];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<dynamic> _safe(Future<dynamic> f) async {
    try {
      return await f;
    } on SasException catch (e) {
      if (e.unauthorized) rethrow;
      return null;
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = SasApi.instance;
      final results = await Future.wait([
        _safe(api.get(Endpoints.me)),
        _safe(api.get(Endpoints.service)),
        _safe(api.get(Endpoints.dashboard)),
      ]);
      if (results.every((r) => r == null)) {
        throw SasException('تعذّر تحميل بيانات الحساب');
      }
      final merged = <String, dynamic>{};
      for (final r in results) {
        merged.addAll(asMap(r));
      }
      _data = merged;
      await _loadTraffic(merged);
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadTraffic(Map<String, dynamic> d) async {
    final now = DateTime.now();
    try {
      final res = await SasApi.instance.post(Endpoints.traffic, {
        'report_type': 'daily',
        'month': now.month,
        'year': now.year,
        'user_id': pick(d, ['id', 'user_id', 'user.id']),
      });
      final body = res is Map && res['data'] != null ? res['data'] : res;
      List<double> toD(dynamic l) => l is List ? l.map((e) => (asNum(e) ?? 0).toDouble()).toList() : <double>[];
      if (body is Map && (body['rx'] is List || body['tx'] is List)) {
        // في SAS: rx = رفع من المشترك، tx = تحميل للمشترك
        _dailyUp = toD(body['rx']);
        _dailyDown = toD(body['tx']);
      } else if (body is List) {
        _dailyDown = body.map((e) => (asNum(pick(e, ['download', 'tx', 'acctoutputoctets'])) ?? 0).toDouble()).toList();
        _dailyUp = body.map((e) => (asNum(pick(e, ['upload', 'rx', 'acctinputoctets'])) ?? 0).toDouble()).toList();
      }
    } catch (_) {
      // تقرير الاستهلاك اختياري
    }
  }

  Future<void> _redeem() async {
    final ctrl = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('شحن بكارت'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(labelText: 'رقم الكارت', prefixIcon: Icon(Icons.credit_card)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(90, 44)),
            onPressed: () => Navigator.pop(c, ctrl.text.trim()),
            child: const Text('شحن'),
          ),
        ],
      ),
    );
    if (pin == null || pin.isEmpty || !mounted) return;
    await _run(() => SasApi.instance.post(Endpoints.redeem, {'pin': pin}), 'تم شحن الكارت بنجاح');
  }

  Future<void> _activate() async {
    final ok = await confirm(context, 'تجديد الاشتراك', 'هيتم تجديد الباقة الحالية وخصم قيمتها من رصيدك. متأكد؟');
    if (!ok || !mounted) return;
    await _run(() => SasApi.instance.post(Endpoints.activate, {}), 'تم تجديد الاشتراك بنجاح');
  }

  Future<void> _run(Future<dynamic> Function() action, String success) async {
    try {
      final res = await action();
      if (!mounted) return;
      showSnack(context, SasApi.translateMessage(res) ?? success);
      _load();
    } on SasException catch (e) {
      if (!mounted) return;
      showSnack(context, e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) return const LoadingView();
    if (_error != null && _data == null) return ErrorView(message: _error!, onRetry: _load);
    final d = _data ?? {};

    final first = pick(d, ['firstname', 'first_name']) ?? '';
    final last = pick(d, ['lastname', 'last_name']) ?? '';
    final fullName = '$first $last'.trim();
    final username = pick(d, ['username', 'user.username'])?.toString() ?? '';
    final package = pick(d, ['profile_name', 'profile.name', 'service.name', 'package_name', 'package'])?.toString() ?? '-';
    final status = pick(d, ['subscription_status', 'status_name', 'status_text'])?.toString();
    final expiration = pick(d, ['expiration', 'expires', 'expiryDate', 'expiration_date']);
    final remainingDays = asNum(pick(d, ['remaining_days', 'days_remaining']));
    final remainingTraffic = pick(d, ['remaining_traffic', 'remaining_rxtx', 'remaining_download']);
    final trafficLimit = asNum(pick(d, ['traffic_limit', 'profile.traffic_limit']));
    final balance = pick(d, ['balance', 'credit']);
    final online = pick(d, ['online', 'is_online', 'online_status']);

    double? trafficProgress;
    final rem = asNum(remainingTraffic);
    if (rem != null && trafficLimit != null && trafficLimit > 0) {
      trafficProgress = (rem / trafficLimit).clamp(0, 1).toDouble();
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _header(fullName.isEmpty ? username : fullName, username, package, status, online),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Row(children: [
              Expanded(
                child: _statCard(
                  icon: Icons.event_available,
                  title: 'الأيام المتبقية',
                  value: remainingDays == null ? '-' : remainingDays.toStringAsFixed(0),
                  sub: 'ينتهي ${fmtDate(expiration)}',
                  progress: remainingDays == null ? null : (remainingDays / 30).clamp(0, 1).toDouble(),
                  color: AppConfig.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _statCard(
                  icon: Icons.data_usage,
                  title: 'الرصيد المتبقي',
                  value: remainingTraffic == null ? 'غير محدود' : fmtBytes(remainingTraffic),
                  sub: trafficLimit == null || trafficLimit == 0 ? 'الباقة: $package' : 'من ${fmtBytes(trafficLimit)}',
                  progress: trafficProgress,
                  color: const Color(0xFF6C5CE7),
                ),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _redeem,
                  icon: const Icon(Icons.credit_card),
                  label: const Text('شحن كارت'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                  onPressed: _activate,
                  icon: const Icon(Icons.autorenew),
                  label: const Text('تجديد الباقة'),
                ),
              ),
            ]),
          ),
          if (TopupApi.enabled)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: () async {
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TopupScreen()));
                  _load();
                },
                icon: const Icon(Icons.account_balance_wallet_outlined),
                label: const Text('شحن رصيد بالتحويل (فودافون كاش / إنستاباي)'),
              ),
            ),
          SectionCard(
            title: 'تفاصيل الاشتراك',
            icon: Icons.info_outline,
            child: Column(children: [
              InfoRow('الباقة', package, icon: Icons.wifi),
              InfoRow('تاريخ الانتهاء', fmtDate(expiration), icon: Icons.event),
              if (balance != null) InfoRow('الرصيد', fmtMoney(balance), icon: Icons.account_balance_wallet_outlined),
              if (pick(d, ['framedipaddress', 'static_ip', 'ip']) != null)
                InfoRow('IP', pick(d, ['framedipaddress', 'static_ip', 'ip']).toString(), icon: Icons.lan_outlined),
              if (pick(d, ['mac', 'mac_address', 'callingstationid']) != null)
                InfoRow('MAC', pick(d, ['mac', 'mac_address', 'callingstationid']).toString(), icon: Icons.router_outlined),
            ]),
          ),
          if (_dailyDown.isNotEmpty || _dailyUp.isNotEmpty)
            SectionCard(title: 'استهلاك الشهر الحالي', icon: Icons.bar_chart, child: _trafficChart()),
          SectionCard(
            child: Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.list_alt, color: AppConfig.primary),
                title: const Text('كل بيانات الحساب', style: TextStyle(fontWeight: FontWeight.bold)),
                children: flatScalars(d)
                    .entries
                    .where((e) => !e.key.contains('password') && !e.key.contains('token'))
                    .map((e) => InfoRow(e.key, e.value))
                    .toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(String name, String username, String package, String? status, dynamic online) {
    final isOnline = online == true || online == 1 || online?.toString() == '1' || online?.toString() == 'true';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(colors: [AppConfig.primary, Color(0xFF1976D2)]),
      ),
      child: Row(children: [
        CircleAvatar(
          radius: 28,
          backgroundColor: Colors.white24,
          child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase(),
              style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold)),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            if (username.isNotEmpty && username != name)
              Text(username, style: const TextStyle(color: Colors.white70), textDirection: TextDirection.ltr),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              _chip(package, Icons.wifi),
              if (status != null) _chip(status, Icons.verified_user_outlined),
              if (online != null) _chip(isOnline ? 'متصل الآن' : 'غير متصل', Icons.circle, color: isOnline ? Colors.greenAccent : Colors.white54),
            ]),
          ]),
        ),
      ]),
    );
  }

  Widget _chip(String text, IconData icon, {Color color = Colors.white}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(color: Colors.white, fontSize: 12)),
        ]),
      );

  Widget _statCard({
    required IconData icon,
    required String title,
    required String value,
    required String sub,
    required Color color,
    double? progress,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 6),
          Flexible(child: Text(title, style: TextStyle(color: Colors.grey.shade700, fontSize: 13))),
        ]),
        const SizedBox(height: 10),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(value, style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: color)),
        ),
        if (progress != null) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(value: progress, minHeight: 7, color: color, backgroundColor: color.withValues(alpha: 0.15)),
          ),
        ],
        const SizedBox(height: 8),
        Text(sub, style: TextStyle(color: Colors.grey.shade600, fontSize: 11), maxLines: 1, overflow: TextOverflow.ellipsis),
      ]),
    );
  }

  Widget _trafficChart() {
    final days = _dailyDown.length > _dailyUp.length ? _dailyDown.length : _dailyUp.length;
    double maxV = 1;
    double totalDown = 0, totalUp = 0;
    for (var i = 0; i < days; i++) {
      final dn = i < _dailyDown.length ? _dailyDown[i] : 0.0;
      final up = i < _dailyUp.length ? _dailyUp[i] : 0.0;
      totalDown += dn;
      totalUp += up;
      if (dn + up > maxV) maxV = dn + up;
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
        _legend('تحميل', fmtBytes(totalDown), AppConfig.primary),
        _legend('رفع', fmtBytes(totalUp), AppConfig.accent),
      ]),
      const SizedBox(height: 14),
      SizedBox(
        height: 140,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(days, (i) {
              final dn = i < _dailyDown.length ? _dailyDown[i] : 0.0;
              final up = i < _dailyUp.length ? _dailyUp[i] : 0.0;
              return Expanded(
                child: Tooltip(
                  message: 'يوم ${i + 1}\n↓ ${fmtBytes(dn)}\n↑ ${fmtBytes(up)}',
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 1),
                    child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                      Container(height: 120 * up / maxV, color: AppConfig.accent),
                      Container(
                        height: 120 * dn / maxV,
                        decoration: const BoxDecoration(
                          color: AppConfig.primary,
                          borderRadius: BorderRadius.vertical(bottom: Radius.circular(2)),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text('${i + 1}', style: const TextStyle(fontSize: 7)),
                    ]),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    ]);
  }

  Widget _legend(String label, String value, Color color) => Column(children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: Colors.grey.shade700)),
        ]),
        Text(value, style: const TextStyle(fontWeight: FontWeight.bold)),
      ]);
}
