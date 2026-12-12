import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';

/// السجلات: الجلسات والفواتير — كل عنصر سطر واحد في مربع، والتفاصيل بالضغط
class RecordsTab extends StatelessWidget {
  const RecordsTab({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Column(children: [
        Container(
          margin: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(16)),
          child: TabBar(
            dividerColor: Colors.transparent,
            indicatorSize: TabBarIndicatorSize.tab,
            indicator: BoxDecoration(color: AppConfig.primary, borderRadius: BorderRadius.circular(12)),
            labelColor: Colors.white,
            unselectedLabelColor: AppConfig.textMuted,
            labelStyle: const TextStyle(fontWeight: FontWeight.w800),
            tabs: const [
              Tab(height: 40, icon: null, text: 'الجلسات'),
              Tab(height: 40, text: 'الفواتير'),
            ],
          ),
        ),
        const Expanded(
          child: TabBarView(children: [
            CompactList(kind: RecordKind.sessions),
            CompactList(kind: RecordKind.invoices),
          ]),
        ),
      ]),
    );
  }
}

enum RecordKind { sessions, invoices }

class CompactList extends StatefulWidget {
  final RecordKind kind;
  const CompactList({super.key, required this.kind});
  @override
  State<CompactList> createState() => _CompactListState();
}

class _CompactListState extends State<CompactList> with AutomaticKeepAliveClientMixin {
  final List<Map> _items = [];
  int _page = 1;
  int? _total;
  bool _loading = false;
  String? _error;
  static const _count = 30;

  bool get _sessions => widget.kind == RecordKind.sessions;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _page = 1;
        _items.clear();
        _total = null;
      }
    });
    try {
      final res = await SasApi.instance.post(_sessions ? Endpoints.sessions : Endpoints.invoices, {
        'page': _page,
        'count': _count,
        'sortBy': _sessions ? 'acctstarttime' : 'created_at',
        'direction': 'desc',
        'search': '',
      });
      final list = asList(res).whereType<Map>().toList();
      _items.addAll(list);
      _total = asTotal(res) ?? (list.length < _count ? _items.length : null);
      _page++;
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_items.isEmpty && _loading) return const LoadingView();
    if (_items.isEmpty && _error != null) return ErrorView(message: _error!, onRetry: () => _load(reset: true));
    final hasMore = _total == null || _items.length < _total!;
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: _items.isEmpty
          ? EmptyView(text: _sessions ? 'مفيش جلسات' : 'مفيش فواتير')
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
              itemCount: _items.length + (hasMore ? 1 : 0),
              itemBuilder: (c, i) {
                if (i == _items.length) {
                  return Padding(
                    padding: const EdgeInsets.all(12),
                    child: _loading
                        ? const Center(child: CircularProgressIndicator())
                        : OutlinedButton(onPressed: _load, child: const Text('تحميل المزيد')),
                  );
                }
                return _sessions ? _sessionRow(_items[i]) : _invoiceRow(_items[i]);
              },
            ),
    );
  }

  /// "2026-12-11 18:47:33" → ("11/12", "18:47")
  (String, String) _dt(dynamic v) {
    final s = '${v ?? ''}';
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})').firstMatch(s);
    if (m == null) return (s, '');
    return ('${m[3]}/${m[2]}', '${m[4]}:${m[5]}');
  }

  String _duration(Map s) {
    final human = pick(s, ['acctsessiontime_human', 'duration']);
    if (human != null) return '$human';
    final sec = asNum(s['acctsessiontime'])?.toInt();
    if (sec == null) return '';
    final h = sec ~/ 3600, m = (sec % 3600) ~/ 60;
    return '$h:${m.toString().padLeft(2, '0')}';
  }

  Widget _row({
    required IconData icon,
    required Color color,
    required String title,
    required String sub,
    required String trailing,
    required Color trailingColor,
    required VoidCallback onTap,
    bool live = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppConfig.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, size: 18, color: color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(color: AppConfig.textMuted, fontSize: 12)),
                  ),
                  if (live) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(color: const Color(0x3334D399), borderRadius: BorderRadius.circular(8)),
                      child: const Text('متصل', style: TextStyle(color: Color(0xFF34D399), fontSize: 10)),
                    ),
                  ],
                ]),
              ),
              Text(trailing,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(color: trailingColor, fontWeight: FontWeight.w800, fontSize: 13)),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_left, size: 18, color: AppConfig.textMuted),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _sessionRow(Map s) {
    final (date, time) = _dt(s['acctstarttime']);
    final down = asNum(s['acctoutputoctets']);
    final up = asNum(s['acctinputoctets']);
    final total = (down == null && up == null) ? null : (down ?? 0) + (up ?? 0);
    final live = s['acctstoptime'] == null || '${s['acctstoptime']}'.isEmpty;
    final dur = _duration(s);
    return _row(
      icon: Icons.lan_outlined,
      color: const Color(0xFF60A5FA),
      title: date,
      sub: [time, if (dur.isNotEmpty) '⏱ $dur'].join('  '),
      trailing: total == null ? '' : fmtBytes(total),
      trailingColor: const Color(0xFF34D399),
      live: live,
      onTap: () => showDetailsSheet(context, 'تفاصيل الجلسة', {
        ...s,
        if (total != null) 'الإجمالي (تنزيل + رفع)': fmtBytes(total),
      }),
    );
  }

  Widget _invoiceRow(Map inv) {
    final (date, time) = _dt(pick(inv, ['created_at', 'date', 'issued_at']));
    final amount = asNum(pick(inv, ['amount', 'total', 'price']));
    return _row(
      icon: Icons.receipt_outlined,
      color: AppConfig.accent,
      title: date,
      sub: time,
      trailing: amount == null ? '' : '−${amount.abs().toStringAsFixed(2)}',
      trailingColor: const Color(0xFFF87171),
      onTap: () => showDetailsSheet(context, 'تفاصيل الفاتورة', inv),
    );
  }
}
