import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import 'messages_page.dart';
import 'new_user_page.dart';
import 'user_detail_page.dart';

/// كل المشتركين: بحث بالاسم/اليوزر/الموبايل + فلترة بالبروفيل والحالة
class UsersPage extends StatefulWidget {
  /// لو اتفتحت من صفحة البروفيلات، بتبدأ مفلترة على البروفيل ده
  final String? initialProfile;
  const UsersPage({super.key, this.initialProfile});
  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> with AutomaticKeepAliveClientMixin {
  List<Map> _all = [];
  String? _error;
  bool _loading = true;
  String _search = '';
  String? _profile; // بييجي بس من صفحة الباقات (مفيش بحث بالبروفيلات)
  String _state = 'all'; // all | online | offline | disabled
  String _cond = 'any'; // any | debt | expired_days | expired_traffic | negative
  final _searchCtrl = TextEditingController();
  Timer? _auto;
  bool _busy = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _profile = widget.initialProfile;
    _load();
    // تحديث تلقائي كل 30 ثانية — بس والصفحة ظاهرة قدامك (مش في تبويب تاني، ومفيش صفحة فوقها، والبرنامج مفتوح)
    _auto = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_visible()) _load(refresh: true);
    });
  }

  bool _visible() {
    if (!mounted || _busy) return false;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    // الصفحة لما تتفتح من صفحة الباقات بتبقى صفحة لوحدها — غير كده لازم تبويب المشتركين يكون المفتوح
    return widget.initialProfile != null || homeTab.value == 0;
  }

  @override
  void dispose() {
    _auto?.cancel();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
    _busy = true;
    try {
      final list = await Api.list('/api/manager/users${refresh ? '?refresh=true' : ''}');
      if (!mounted) return;
      setState(() {
        _all = list.whereType<Map>().toList();
        _error = null;
        _loading = false;
      });
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } finally {
      _busy = false;
    }
  }

  static bool _truthy(dynamic v) => v == true || v == 1 || '$v' == '1' || '$v'.toLowerCase() == 'true';

  // مديون: أيام المديونية في SAS (debt_days) > 0
  static bool _isDebt(Map u) => (num.tryParse('${u['debt_days'] ?? ''}') ?? 0) > 0;
  // الأيام خلصت: remaining_days أو تاريخ الانتهاء فات
  bool _isExpiredDays(Map u) {
    final d = num.tryParse('${u['remaining_days'] ?? ''}') ?? _daysFromExpiration(u['expiration']);
    return d != null && d <= 0;
  }

  // الجيجات خلصت: المتبقي (available_traffic بالبايت) صفر أو بالسالب، و null = باقة غير محدودة
  // الباقات غير المحدودة بالكمية (بتنتهي بالأيام بس) مش بتدخل هنا
  static bool _isExpiredTraffic(Map u) {
    if (u['traffic_limited'] != true) return false;
    final t = num.tryParse('${u['available_traffic'] ?? ''}');
    return t != null && t <= 0;
  }

  static bool _isNegative(Map u) => (num.tryParse('${u['balance'] ?? ''}') ?? 0) < 0;

  bool _matchCond(Map u) => switch (_cond) {
        'debt' => _isDebt(u),
        'expired_days' => _isExpiredDays(u),
        'expired_traffic' => _isExpiredTraffic(u),
        'expired_any' => _isExpiredDays(u) || _isExpiredTraffic(u),
        'negative' => _isNegative(u),
        _ => true,
      };

  List<Map> get _filtered {
    final q = _search.trim().toLowerCase();
    return _all.where((u) {
      if (_profile != null && '${u['profile_name']}' != _profile) return false;
      if (_state == 'online' && !_truthy(u['online'])) return false;
      if (_state == 'offline' && _truthy(u['online'])) return false;
      if (_state == 'disabled' && (u['enabled'] == null || _truthy(u['enabled']))) return false;
      if (!_matchCond(u)) return false;
      if (q.isEmpty) return true;
      return '${u['username']} ${u['name'] ?? ''} ${u['phone'] ?? ''}'.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _all.isEmpty) return ErrorBox(_error!, () => _load(refresh: true));

    int n(bool Function(Map) f) => _all.where(f).length;
    final items = _filtered;
    final online = _all.where((u) => _truthy(u['online'])).length;

    final body = Column(children: [
      Container(
        color: kSurface,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Column(children: [
          TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _search = v),
            decoration: InputDecoration(
              hintText: 'بحث باليوزر أو الاسم أو الموبايل',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              suffixIcon: _search.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() {
                        _searchCtrl.clear();
                        _search = '';
                      }),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 38,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              _chip('الكل (${_all.length})', _state == 'all', () => setState(() => _state = 'all')),
              _chip('متصل ($online)', _state == 'online', () => setState(() => _state = 'online')),
              _chip('غير متصل', _state == 'offline', () => setState(() => _state = 'offline')),
              _chip('معطّل', _state == 'disabled', () => setState(() => _state = 'disabled')),
              if (_profile != null) ...[
                const VerticalDivider(),
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: InputChip(
                    label: Text('باقة: $_profile'),
                    onDeleted: () => setState(() => _profile = null),
                  ),
                ),
              ],
            ]),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 38,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              _chip('أي حالة', _cond == 'any', () => setState(() => _cond = 'any')),
              _chip('مديون (${n(_isDebt)})', _cond == 'debt', () => setState(() => _cond = 'debt')),
              _chip('منتهي (${n((u) => _isExpiredDays(u) || _isExpiredTraffic(u))})', _cond == 'expired_any',
                  () => setState(() => _cond = 'expired_any')),
              _chip('خلصت الأيام (${n(_isExpiredDays)})', _cond == 'expired_days', () => setState(() => _cond = 'expired_days')),
              _chip('خلص التحميل (${n(_isExpiredTraffic)})', _cond == 'expired_traffic',
                  () => setState(() => _cond = 'expired_traffic')),
              _chip('رصيد بالسالب (${n(_isNegative)})', _cond == 'negative', () => setState(() => _cond = 'negative')),
            ]),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(children: [
          Text('${items.length} مشترك', style: TextStyle(color: kMuted)),
          const Spacer(),
          _legend(kStGreen, 'متصل'),
          _legend(kStGrey, 'غير متصل'),
          _legend(kStYellow, 'خلص جيجا'),
          _legend(kStRed, 'منتهي'),
          _legend(kStStopped, 'موقوف'),
          if (_error != null) Icon(Icons.warning_amber, color: Colors.orange.shade700, size: 18),
        ]),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: () => _load(refresh: true),
          child: items.isEmpty
              ? ListView(children: const [SizedBox(height: 80), Center(child: Text('مفيش نتايج'))])
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: items.length,
                  itemBuilder: (c, i) => _tile(items[i]),
                ),
        ),
      ),
    ]);

    // لو اتفتحت كصفحة مستقلة (من البروفيلات) محتاجة AppBar
    if (widget.initialProfile != null) {
      return Scaffold(appBar: AppBar(title: Text('مشتركين ${widget.initialProfile}')), body: body);
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
        FloatingActionButton.small(
          heroTag: 'msg_all',
          tooltip: 'رسالة للكل',
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ComposeMessagePage())),
          child: const Icon(Icons.campaign_outlined),
        ),
        const SizedBox(height: 10),
        FloatingActionButton.extended(
          heroTag: 'new_user',
          onPressed: () async {
            final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const NewUserPage()));
            if (ok == true) _load(refresh: true);
          },
          icon: const Icon(Icons.person_add_alt_1),
          label: const Text('مشترك جديد'),
        ),
      ]),
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
        padding: const EdgeInsetsDirectional.only(end: 6),
        child: ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap()),
      );

  /// لون كارت المشترك حسب حالته:
  /// أحمر = الأيام خلصت، أصفر = الجيجات خلصت والأيام لسه، أخضر = صالح ومتصل، رمادي = صالح وغير متصل
  Color _statusColor(Map u, Map? ov) {
    final en = ov?['enabled'] ?? u['enabled'];
    if (en != null && !_truthy(en)) return kStStopped;
    final days = ov?['remaining_days'] ?? _daysFromExpiration(u['expiration']);
    if (days is num && days <= 0) return kStRed;
    final rem = num.tryParse('${ov?['remaining_traffic'] ?? ''}');
    if ((rem != null && rem <= 0) || (rem == null && _isExpiredTraffic(u))) return kStYellow;
    return _truthy(u['online']) ? kStGreen : kStGrey;
  }

  Widget _legend(Color c, String t) => Padding(
        padding: const EdgeInsetsDirectional.only(start: 8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: stBg(c), borderRadius: BorderRadius.circular(3),
              border: Border.all(color: Colors.white24))),
          const SizedBox(width: 3),
          Text(t, style: const TextStyle(fontSize: 10, color: kMuted)),
        ]),
      );

  Widget _tile(Map u) => ValueListenableBuilder<double>(
        valueListenable: statusOpacity,
        builder: (_, __, ___) => FutureBuilder<Map?>(
          future: _overview(u['id']),
          builder: (c, snap) => _tileBody(u, _statusColor(u, snap.data)),
        ),
      );

  Widget _tileBody(Map u, Color bg) {
    final on = _truthy(u['online']);
    final disabled = u['enabled'] != null && !_truthy(u['enabled']);
    return CardBox(
      color: stBg(bg),
      borderColor: stBorder(bg),
      child: InkWell(
        onTap: () async {
          final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => UserDetailPage(user: u)));
          if (changed == true) {
            _ovCache.remove('${u['id']}');
            _load(refresh: true);
          }
        },
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Stack(children: [
              CircleAvatar(
                backgroundColor: Colors.white.withValues(alpha: 0.12),
                child: Text('${u['username']}'.characters.first.toUpperCase(),
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
              Positioned(
                bottom: 0,
                right: 0,
                child: Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    color: on ? const Color(0xFF22C55E) : Colors.grey,
                    shape: BoxShape.circle,
                    border: Border.all(color: kBg, width: 2),
                  ),
                ),
              ),
            ]),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${u['username']}',
                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 15),
                    textDirection: TextDirection.ltr),
                if ((u['name'] ?? '').toString().isNotEmpty)
                  Text('${u['name']}', style: const TextStyle(color: Colors.white70, fontSize: 13)),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Pill('${u['profile_name']}', Colors.white),
              if (disabled) ...[const SizedBox(height: 4), const Pill('موقوف', kStStopped)],
            ]),
          ]),
          const SizedBox(height: 10),
          _usage(u),
        ]),
      ),
    );
  }

  /// المتبقي من الباقة: جيجا + شريط النسبة + الأيام (بيتحمّل لما الكارت يظهر)
  final Map<String, Future<Map?>> _ovCache = {};

  Future<Map?> _overview(dynamic id) => _ovCache.putIfAbsent('$id', () async {
        try {
          return await Api.req('GET', '/api/manager/users/$id/overview') as Map;
        } catch (_) {
          return null;
        }
      });

  int? _daysFromExpiration(dynamic exp) {
    final d = DateTime.tryParse('${exp ?? ''}'.replaceFirst(' ', 'T'));
    if (d == null) return null;
    final diff = d.difference(DateTime.now()).inHours;
    return diff <= 0 ? 0 : (diff / 24).ceil();
  }

  /// رصيد المشترك، والمديونية بس لو عليه دين
  Widget _money(Map ov) {
    final bal = num.tryParse('${ov['balance'] ?? ''}');
    final debt = num.tryParse('${ov['debt'] ?? ''}') ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(children: [
        Icon(Icons.account_balance_wallet_outlined, size: 16, color: Colors.white70),
        const SizedBox(width: 4),
        Text('الرصيد: ${bal == null ? '-' : money(bal)}',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: (bal ?? 0) < 0 ? const Color(0xFFFCA5A5) : Colors.white)),
        const Spacer(),
        if (debt > 0)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(8)),
            child: Text('مديونية: ${money(debt)}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFFFCA5A5))),
          ),
      ]),
    );
  }

  Widget _usage(Map u) {
    final localDays = _daysFromExpiration(u['expiration']);
    return FutureBuilder<Map?>(
      future: _overview(u['id']),
      builder: (c, snap) {
        final ov = snap.data;
        final days = ov?['remaining_days'] ?? localDays;
        final percent = num.tryParse('${ov?['percent'] ?? ''}');
        final rem = ov?['remaining_traffic'];
        final color = percent == null ? Colors.white54 : (percent < 15 ? const Color(0xFFF87171) : (percent < 40 ? const Color(0xFFFBBF24) : const Color(0xFF4ADE80)));
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.data_usage, size: 16, color: Colors.white70),
            const SizedBox(width: 4),
            Text(
              snap.connectionState != ConnectionState.done
                  ? '...'
                  : rem == null
                      ? 'غير محدود'
                      : 'متبقي ${gb(rem)}${ov?['traffic_limit'] != null ? ' من ${gb(ov!['traffic_limit'])}' : ''}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.white),
            ),
            const Spacer(),
            Icon(Icons.event_available, size: 16, color: (days is num && days <= 3) ? const Color(0xFFFCA5A5) : Colors.white70),
            const SizedBox(width: 4),
            Text(days == null ? '-' : 'باقي $days يوم',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: (days is num && days <= 3) ? const Color(0xFFFCA5A5) : Colors.white)),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: percent == null ? (snap.connectionState == ConnectionState.done ? 0 : null) : (percent / 100).clamp(0, 1).toDouble(),
              minHeight: 6,
              color: color,
              backgroundColor: Colors.white24,
            ),
          ),
          if (percent != null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Text('${percent.toStringAsFixed(0)}%', style: TextStyle(fontSize: 11, color: Colors.white70)),
            ),
          if (ov != null) _money(ov),
        ]);
      },
    );
  }

  String _date(dynamic v) {
    final s = '${v ?? '-'}';
    return s.length >= 16 ? s.substring(0, 16) : s;
  }


}
