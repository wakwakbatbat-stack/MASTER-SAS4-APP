import 'dart:math';

import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../api/topup_api.dart';
import '../config.dart';
import '../services/session.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';
import 'addons_screen.dart';
import 'topup_screen.dart';

/// الصفحة الرئيسية — تصميم "بطاقة المحفظة" (داكن)
class DashboardTab extends StatefulWidget {
  /// فتح تبويب الدعم / السجلات من الصفحة الرئيسية
  final VoidCallback? onOpenSupport;
  final VoidCallback? onOpenRecords;
  const DashboardTab({super.key, this.onOpenSupport, this.onOpenRecords});
  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends State<DashboardTab> {
  Map<String, dynamic>? _data;
  List<Map> _ops = [];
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
      await _loadOps();
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  /// آخر عمليات الرصيد: إضافة رصيد أو سحب (من سجل الساس عن طريق سيرفر الشحن)
  Future<void> _loadOps() async {
    if (TopupApi.enabled) {
      try {
        _ops = await TopupApi.instance.myJournal(count: 30);
        return;
      } catch (_) {}
    }
    // احتياطي: من سجل بوابة المشترك — الفرق بين الرصيد قبل وبعد
    try {
      final res = await SasApi.instance.post(Endpoints.journal, {
        'page': 1,
        'count': 30,
        'sortBy': 'created_at',
        'direction': 'desc',
        'search': '',
      });
      final rows = asList(res).whereType<Map>().toList();
      final out = <Map>[];
      for (var i = 0; i < rows.length; i++) {
        final after = asNum(pick(rows[i], ['balance', 'balance_after', 'new_balance']));
        final before = i + 1 < rows.length ? asNum(pick(rows[i + 1], ['balance', 'balance_after', 'new_balance'])) : null;
        if (after == null || before == null) continue;
        final diff = after - before;
        if (diff.abs() < 0.001) continue;
        out.add({
          ...rows[i],
          'amount': diff.abs(),
          'inbound': diff > 0,
          'label': arOperation('${pick(rows[i], ['description', 'comment', 'notes', 'operation', 'type']) ?? ''}'),
          'balance': after,
        });
      }
      _ops = out;
    } catch (_) {
      _ops = [];
    }
  }

  bool _renewing = false;

  /// نفس guid اللي لوحة SAS بتعمله لكل محاولة تجديد
  static String _guid() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Future<String?> _askPassword() async {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأكيد التجديد'),
        content: TextField(
          controller: c,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'كلمة السر بتاعة حسابك'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('تجديد')),
        ],
      ),
    );
  }

  Future<void> _activate() async {
    if (_renewing) return; // منع الضغط مرتين (SAS بيرد operation already in progress)
    final ok = await confirm(context, 'تجديد الباقة', 'هيتم تجديد الباقة الحالية وخصم قيمتها من رصيدك. متأكد؟');
    if (!ok || !mounted) return;
    // لوحة SAS بتبعت: user/activate {uuid, current_password}
    var pass = await Session.savedPassword();
    if (pass == null) {
      pass = await _askPassword();
      if (pass == null || pass.isEmpty || !mounted) return;
    }
    setState(() => _renewing = true);
    try {
      final res = await SasApi.instance.post(Endpoints.activate, {'uuid': _guid(), 'current_password': pass});
      if (!mounted) return;
      showSnack(context, SasApi.translateMessage(res) ?? 'تم تجديد الباقة بنجاح');
      _load();
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _renewing = false);
    }
  }

  Future<void> _openTopup() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TopupScreen()));
    _load();
  }

  String _greeting() {
    final h = DateTime.now().hour;
    return h < 12 ? 'صباح الخير' : 'مساء الخير';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) return const LoadingView();
    if (_error != null && _data == null) return ErrorView(message: _error!, onRetry: _load);
    final d = _data ?? {};

    final first = '${pick(d, ['firstname', 'first_name']) ?? ''}'.trim();
    final username = pick(d, ['username', 'user.username'])?.toString() ?? '';
    final package = pick(d, ['profile_name', 'profile.name', 'service.name', 'package_name', 'package'])?.toString() ?? '-';
    final status = statusLabel(pick(d, ['subscription_status', 'status_name', 'status_text']));
    final expiration = pick(d, ['expiration', 'expires', 'expiryDate', 'expiration_date']);
    final remainingDays = asNum(pick(d, ['remaining_days', 'days_remaining']));
    final remainingTraffic = pick(d, ['remaining_traffic', 'remaining_rxtx', 'remaining_download']);
    final trafficLimit = asNum(pick(d, ['traffic_limit', 'profile.traffic_limit']));
    final balance = pick(d, ['balance', 'credit']);

    final rem = asNum(remainingTraffic);
    final hasQuota = rem != null && trafficLimit != null && trafficLimit > 0;
    final progress = hasQuota ? (rem / trafficLimit).clamp(0, 1).toDouble() : null;

    final actions = <Widget>[
      _action(Icons.autorenew, 'تجديد الباقة', _activate),
      if (TopupApi.enabled) _action(Icons.swap_horiz, 'تحويل كاش\nأو إنستاباي', _openTopup, iconWidget: const CashInstaIcon()),
      _action(Icons.chat_bubble_outline, 'الدعم', widget.onOpenSupport ?? () {}),
    ];

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
        children: [
          // ---------- الترحيب
          Row(children: [
            const Text(AppConfig.appName, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            const Spacer(),
            Text('${_greeting()}${first.isNotEmpty ? '، $first' : ''}',
                style: const TextStyle(color: AppConfig.textMuted, fontSize: 14)),
          ]),
          const SizedBox(height: 18),

          // ---------- بطاقة الاشتراك
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppConfig.primary,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [BoxShadow(color: AppConfig.primary.withValues(alpha: 0.35), blurRadius: 40, offset: const Offset(0, 16))],
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('الباقة الحالية', style: TextStyle(color: Color(0xFFE0E7FF), fontSize: 12)),
                    Text(package,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
                  ]),
                ),
                if (status != null)
                  Container(
                    constraints: const BoxConstraints(maxWidth: 130),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(20)),
                    child: Text(status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
              ]),
              const SizedBox(height: 18),
              Row(children: [
                const Text('الرصيد المتبقي', style: TextStyle(color: Colors.white, fontSize: 13)),
                const Spacer(),
                Text(
                  remainingTraffic == null
                      ? 'غير محدود'
                      : hasQuota
                          ? '${fmtBytes(rem)} / ${fmtBytes(trafficLimit)}'
                          : fmtBytes(remainingTraffic),
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ]),
              if (progress != null) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    color: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: 0.22),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('ينتهي', style: TextStyle(color: Color(0xFFE0E7FF), fontSize: 11)),
                    Text(fmtDate(expiration).split(' ').first,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                    if (remainingDays != null)
                      Text('باقي ${remainingDays.toStringAsFixed(0)} يوم',
                          style: const TextStyle(color: Color(0xFFE0E7FF), fontSize: 12)),
                  ]),
                ),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  if (balance != null) ...[
                    const Text('الرصيد', style: TextStyle(color: Color(0xFFE0E7FF), fontSize: 11)),
                    Text(fmtMoney(balance), style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                  ] else
                    Text(username,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(color: Colors.white, fontSize: 15, letterSpacing: 2)),
                ]),
              ]),
            ]),
          ),
          const SizedBox(height: 18),

          // ---------- الأزرار
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(child: actions[i]),
            ],
          ]),
          ...[
            const SizedBox(height: 16),
            // ---------- الباقات الإضافية (تمديد من SAS)
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () async {
                final bought = await Navigator.of(context)
                    .push<bool>(MaterialPageRoute(builder: (_) => AddonsScreen(balance: balance)));
                if (bought == true) _load();
              },
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  gradient: const LinearGradient(colors: [Color(0xFF1F2430), Color(0xFF2A2350)]),
                  border: Border.all(color: AppConfig.primary.withValues(alpha: 0.5)),
                ),
                child: const Row(children: [
                  Icon(Icons.add_chart, color: AppConfig.accent, size: 30),
                  SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('باقات إضافية', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                      Text('زوّد جيجات على باقتك من رصيدك', style: TextStyle(color: AppConfig.textMuted, fontSize: 13)),
                    ]),
                  ),
                  Icon(Icons.chevron_left, color: AppConfig.textMuted),
                ]),
              ),
            ),
          ],
          const SizedBox(height: 18),

          // ---------- آخر العمليات
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(20)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Text('آخر العمليات', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                const Spacer(),
                if (_ops.length > 5)
                  TextButton(
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => Scaffold(
                              appBar: AppBar(title: const Text('كل العمليات')),
                              body: ListView(
                                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [..._ops.map(_opRow)]),
                            ))),
                    child: const Text('عرض الكل'),
                  ),

              ]),
              if (_ops.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text('مفيش عمليات لسه', textAlign: TextAlign.center, style: TextStyle(color: AppConfig.textMuted)),
                )
              else
                ..._ops.take(5).map(_opRow),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap, {Widget? iconWidget}) => InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Column(children: [
          Container(
            height: 76,
            width: double.infinity,
            decoration: BoxDecoration(color: AppConfig.surface2, borderRadius: BorderRadius.circular(22)),
            alignment: Alignment.center,
            child: iconWidget ?? Icon(icon, size: 30, color: AppConfig.accent),
          ),
          const SizedBox(height: 8),
          Text(label, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, height: 1.3)),
        ]),
      );

  Widget _opRow(Map o) {
    final inbound = o['inbound'] == true;
    final c = inbound ? const Color(0xFF34D399) : const Color(0xFFF87171);
    final kind = inbound ? 'إضافة رصيد' : 'سحب';
    final value = asNum(o['amount']) ?? 0;
    final after = o['balance'];
    final label = '${o['label'] ?? ''}';
    final desc = (o['description'] ?? '').toString();
    final title = label.isNotEmpty && label != kind ? label : kind;
    final details = <String, dynamic>{
      'النوع': kind,
      if (label.isNotEmpty) 'العملية': label,
      'المبلغ': value.toStringAsFixed(2),
      if (after != null) 'الرصيد بعد العملية': '$after',
      if (desc.isNotEmpty) 'الوصف': desc,
      if (o['created_at'] != null) 'الوقت': '${o['created_at']}',
    };
    return GestureDetector(
      onTap: () => showDetailsSheet(context, 'تفاصيل العملية', details),
      child: Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppConfig.surface2, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: c.withValues(alpha: 0.15), shape: BoxShape.circle),
            child: Icon(inbound ? Icons.arrow_upward : Icons.arrow_downward, color: c, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
              if (desc.isNotEmpty)
                Text(desc, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppConfig.textMuted, fontSize: 11)),
              if (o['created_at'] != null)
                Text(fmtDate(o['created_at']),
                    textDirection: TextDirection.ltr, style: const TextStyle(color: AppConfig.textMuted, fontSize: 11)),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${inbound ? '+' : '−'}${value.toStringAsFixed(2)}',
                textDirection: TextDirection.ltr, style: TextStyle(color: c, fontWeight: FontWeight.w800, fontSize: 15)),
            Text(kind, style: TextStyle(color: c, fontSize: 11)),
            if (after != null) Text('الرصيد: ${fmtMoney(after)}', style: const TextStyle(color: AppConfig.accent, fontSize: 11)),
          ]),
        ]),
      ),
    );
  }
}

/// أيقونة "تحويل كاش أو إنستاباي": تدرّج من أحمر المحفظة لبنفسجي إنستاباي،
/// تليفون محفظة + برق التحويل اللحظي (تصميم خاص، مش شعار أي شركة)
class CashInstaIcon extends StatelessWidget {
  const CashInstaIcon({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFFE60000), Color(0xFF7B2FBF)],
        ),
        boxShadow: [BoxShadow(color: const Color(0xFF7B2FBF).withValues(alpha: 0.45), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: const Stack(alignment: Alignment.center, children: [
        Icon(Icons.phone_android, size: 26, color: Colors.white),
        Positioned(
          left: 4,
          bottom: 3,
          child: Icon(Icons.bolt, size: 18, color: Color(0xFFFFD54F)),
        ),
      ]),
    );
  }
}
