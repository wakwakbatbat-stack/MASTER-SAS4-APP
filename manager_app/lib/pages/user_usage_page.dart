import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

String fmtBytes(num? b) {
  final v = (b ?? 0).toDouble();
  if (v.abs() >= 1024 * 1024 * 1024) return '${(v / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  if (v.abs() >= 1024 * 1024) return '${(v / (1024 * 1024)).toStringAsFixed(1)} MB';
  if (v.abs() >= 1024) return '${(v / 1024).toStringAsFixed(0)} KB';
  return '${v.toStringAsFixed(0)} B';
}

const _months = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر'];

/// استهلاك المشترك: الجلسات (كل جلسة في سطر) + إجمالي يومي/شهري/سنوي + يوم معيّن
class UserUsagePage extends StatelessWidget {
  final dynamic id;
  final String username;
  const UserUsagePage({super.key, required this.id, required this.username});

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: Text(username, textDirection: TextDirection.ltr),
            bottom: const TabBar(
              indicatorColor: kAccent,
              labelColor: Colors.white,
              tabs: [Tab(text: 'الاستهلاك'), Tab(text: 'الجلسات')],
            ),
          ),
          body: TabBarView(children: [TrafficView(id: id), SessionsView(id: id)]),
        ),
      );
}

// ---------------------------------------------------------------- الاستهلاك
class TrafficView extends StatefulWidget {
  final dynamic id;
  const TrafficView({super.key, required this.id});
  @override
  State<TrafficView> createState() => _TrafficViewState();
}

class _TrafficViewState extends State<TrafficView> with AutomaticKeepAliveClientMixin {
  String _mode = 'daily'; // daily = أيام الشهر، monthly = شهور السنة، day = يوم معيّن
  DateTime _date = DateTime.now();
  Map? _data;
  String? _error;
  bool _loading = true;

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
      final type = _mode == 'monthly' ? 'monthly' : 'daily';
      final r = await Api.req('GET', '/api/manager/users/${widget.id}/traffic?type=$type&month=${_date.month}&year=${_date.year}');
      _data = r as Map;
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  List<double> _arr(String k) => ((_data?[k] as List?) ?? const []).map((e) => (e as num).toDouble()).toList();

  Future<void> _pickDay() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2018),
      lastDate: DateTime.now(),
      builder: (c, child) => Theme(data: Theme.of(c), child: child!),
    );
    if (d == null) return;
    final reload = d.month != _date.month || d.year != _date.year || _mode == 'monthly';
    setState(() {
      _mode = 'day';
      _date = d;
    });
    if (reload || _data == null) _load();
  }

  Future<void> _pickMonth() async {
    final picked = await showModalBottomSheet<DateTime>(
      context: context,
      showDragHandle: true,
      builder: (c) {
        var year = _date.year;
        return StatefulBuilder(
          builder: (c, set) => Directionality(
            textDirection: TextDirection.rtl,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  IconButton(onPressed: () => set(() => year--), icon: const Icon(Icons.chevron_right)),
                  Text('$year', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  IconButton(
                      onPressed: year >= DateTime.now().year ? null : () => set(() => year++),
                      icon: const Icon(Icons.chevron_left)),
                ]),
                if (_mode != 'monthly')
                  GridView.count(
                    crossAxisCount: 4,
                    shrinkWrap: true,
                    childAspectRatio: 2,
                    children: [
                      for (var m = 1; m <= 12; m++)
                        TextButton(
                          onPressed: DateTime(year, m).isAfter(DateTime.now()) ? null : () => Navigator.pop(c, DateTime(year, m, 1)),
                          child: Text(_months[m - 1]),
                        ),
                    ],
                  )
                else
                  FilledButton(onPressed: () => Navigator.pop(c, DateTime(year, 1, 1)), child: const Text('عرض السنة')),
              ]),
            ),
          ),
        );
      },
    );
    if (picked == null) return;
    setState(() => _date = picked);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final rx = _arr('rx'), tx = _arr('tx'), total = _arr('total');
    double sRx, sTx, sTotal;
    String title;
    if (_mode == 'day') {
      final i = _date.day - 1;
      sRx = i < rx.length ? rx[i] : 0;
      sTx = i < tx.length ? tx[i] : 0;
      sTotal = i < total.length ? total[i] : sRx + sTx;
      title = 'يوم ${_date.day} ${_months[_date.month - 1]} ${_date.year}';
    } else {
      sRx = rx.fold(0, (a, b) => a + b);
      sTx = tx.fold(0, (a, b) => a + b);
      sTotal = total.fold(0, (a, b) => a + b);
      title = _mode == 'monthly' ? 'إجمالي سنة ${_date.year}' : 'إجمالي ${_months[_date.month - 1]} ${_date.year}';
    }
    final labels = _mode == 'monthly'
        ? List.generate(total.length, (i) => _months[i % 12])
        : List.generate(total.length, (i) => '${i + 1}');

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'daily', label: Text('شهري')),
              ButtonSegment(value: 'monthly', label: Text('سنوي')),
              ButtonSegment(value: 'day', label: Text('يوم معيّن')),
            ],
            selected: {_mode},
            onSelectionChanged: (v) {
              if (v.first == 'day') {
                _pickDay();
                return;
              }
              final wasMonthly = _mode == 'monthly';
              setState(() => _mode = v.first);
              if (wasMonthly || v.first == 'monthly') _load();
            },
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: OutlinedButton.icon(
            onPressed: _mode == 'day' ? _pickDay : _pickMonth,
            icon: const Icon(Icons.calendar_month_outlined),
            label: Text(_mode == 'day'
                ? '${_date.day}/${_date.month}/${_date.year} — تغيير اليوم'
                : _mode == 'monthly'
                    ? 'سنة ${_date.year} — تغيير'
                    : '${_months[_date.month - 1]} ${_date.year} — تغيير الشهر'),
          ),
        ),
        const SizedBox(height: 10),
        if (_loading)
          const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
        else if (_error != null)
          Padding(padding: const EdgeInsets.all(20), child: Text(_error!, style: TextStyle(color: Colors.red.shade300)))
        else ...[
          CardBox(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              Row(children: [
                _stat('التحميل', fmtBytes(sRx), const Color(0xFF60A5FA)),
                _stat('الرفع', fmtBytes(sTx), const Color(0xFFF472B6)),
                _stat('الإجمالي', fmtBytes(sTotal), kAccent),
              ]),
            ]),
          ),
          if (_mode != 'day' && total.isNotEmpty) ...[
            CardBox(child: SizedBox(height: 170, child: _Bars(values: total, labels: labels))),
            CardBox(
              child: Column(children: [
                for (var i = total.length - 1; i >= 0; i--)
                  if (total[i] > 0)
                    InkWell(
                      onTap: _mode == 'daily'
                          ? () => setState(() {
                                _mode = 'day';
                                _date = DateTime(_date.year, _date.month, i + 1);
                              })
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(children: [
                          SizedBox(
                              width: 70,
                              child: Text(_mode == 'monthly' ? _months[i % 12] : '${i + 1} ${_months[_date.month - 1]}',
                                  style: const TextStyle(fontWeight: FontWeight.w600))),
                          Expanded(
                            child: Text('↓ ${fmtBytes(i < rx.length ? rx[i] : 0)}   ↑ ${fmtBytes(i < tx.length ? tx[i] : 0)}',
                                style: const TextStyle(color: kMuted, fontSize: 12), textDirection: TextDirection.ltr),
                          ),
                          Text(fmtBytes(total[i]), style: const TextStyle(fontWeight: FontWeight.bold)),
                        ]),
                      ),
                    ),
              ]),
            ),
          ],
        ],
      ]),
    );
  }

  Widget _stat(String l, String v, Color c) => Expanded(
        child: Column(children: [
          Text(v, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: c), textDirection: TextDirection.ltr),
          const SizedBox(height: 2),
          Text(l, style: const TextStyle(color: kMuted, fontSize: 11)),
        ]),
      );
}

class _Bars extends StatelessWidget {
  final List<double> values;
  final List<String> labels;
  const _Bars({required this.values, required this.labels});
  @override
  Widget build(BuildContext context) {
    final mx = values.fold<double>(0, (a, b) => b > a ? b : a);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < values.length; i++)
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              Flexible(
                child: FractionallySizedBox(
                  heightFactor: mx <= 0 ? 0.0 : (values[i] / mx).clamp(0.02, 1.0),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1.2),
                    decoration: BoxDecoration(
                      color: values[i] > 0 ? kAccent : Colors.white12,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(values.length > 12 && i % 5 != 0 ? '' : labels[i],
                  style: const TextStyle(fontSize: 8, color: kMuted), maxLines: 1, overflow: TextOverflow.clip),
            ]),
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- الجلسات
class SessionsView extends StatefulWidget {
  final dynamic id;
  const SessionsView({super.key, required this.id});
  @override
  State<SessionsView> createState() => _SessionsViewState();
}

class _SessionsViewState extends State<SessionsView> with AutomaticKeepAliveClientMixin {
  final List<Map> _rows = [];
  int _page = 1;
  int? _total;
  bool _loading = true;
  bool _more = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      _page = 1;
      _rows.clear();
    }
    setState(() {
      _loading = reset;
      _more = !reset;
      _error = null;
    });
    try {
      final r = await Api.req('GET', '/api/manager/users/${widget.id}/sessions?page=$_page&count=50') as Map;
      _rows.addAll(((r['data'] as List?) ?? const []).whereType<Map>());
      _total = (r['total'] as num?)?.toInt();
      _page++;
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) {
      setState(() {
        _loading = false;
        _more = false;
      });
    }
  }

  num _n(dynamic v) => v is num ? v : (num.tryParse('${v ?? ''}') ?? 0);

  DateTime? _dt(dynamic v) => DateTime.tryParse('${v ?? ''}'.replaceFirst(' ', 'T'));

  String _dur(Map s) {
    var secs = _n(s['acctsessiontime']).toInt();
    final a = _dt(s['acctstarttime']), b = _dt(s['acctstoptime']);
    if (secs <= 0 && a != null) secs = ((b ?? DateTime.now()).difference(a).inSeconds);
    final h = secs ~/ 3600, m = (secs % 3600) ~/ 60;
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')} س' : '$m د';
  }

  void _details(Map s) {
    final down = _n(s['acctoutputoctets']), up = _n(s['acctinputoctets']);
    final rows = <(String, String)>[
      ('البداية', '${s['acctstarttime'] ?? '-'}'),
      ('النهاية', s['acctstoptime'] == null ? 'متصل دلوقتي' : '${s['acctstoptime']}'),
      ('المدة', _dur(s)),
      ('التحميل', fmtBytes(down)),
      ('الرفع', fmtBytes(up)),
      ('الإجمالي', fmtBytes(down + up)),
      ('IP', '${s['framedipaddress'] ?? '-'}'),
      ('MAC', '${s['callingstationid'] ?? '-'}'),
      ('الجهاز', '${s['oui'] ?? '-'}'),
      ('الخدمة', '${s['calledstationid'] ?? '-'}'),
      ('NAS', '${s['nasipaddress'] ?? '-'}'),
      ('Port', '${s['nasportid'] ?? '-'}'),
      ('الباقة', '${(s['profile_details'] is Map ? s['profile_details']['name'] : null) ?? '-'}'),
      ('سبب الانتهاء', '${s['acctterminatecause'] ?? '-'}'),
    ];
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('تفاصيل الجلسة', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 10),
              for (final (k, v) in rows)
                if (v != '-' && v != 'null')
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(children: [
                      SizedBox(width: 110, child: Text(k, style: const TextStyle(color: kMuted))),
                      Expanded(child: SelectableText(v, textDirection: TextDirection.ltr, textAlign: TextAlign.left)),
                    ]),
                  ),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _rows.isEmpty) return ErrorBox(_error!, () => _load(reset: true));
    if (_rows.isEmpty) return const Center(child: Text('مفيش جلسات'));
    final hasMore = _total != null && _rows.length < _total!;
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView.builder(
        padding: const EdgeInsets.only(top: 10, bottom: 24),
        itemCount: _rows.length + (hasMore ? 1 : 0),
        itemBuilder: (c, i) {
          if (i == _rows.length) {
            return Padding(
              padding: const EdgeInsets.all(12),
              child: _more
                  ? const Center(child: CircularProgressIndicator())
                  : OutlinedButton(onPressed: () => _load(), child: const Text('تحميل جلسات أقدم')),
            );
          }
          final s = _rows[i];
          final a = _dt(s['acctstarttime']);
          final live = s['acctstoptime'] == null;
          final total = _n(s['acctoutputoctets']) + _n(s['acctinputoctets']);
          return InkWell(
            onTap: () => _details(s),
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Icon(live ? Icons.wifi : Icons.history, size: 18, color: live ? const Color(0xFF22C55E) : kMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    a == null
                        ? '${s['acctstarttime']}'
                        : '${a.day}/${a.month}  ${a.hour.toString().padLeft(2, '0')}:${a.minute.toString().padLeft(2, '0')}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(_dur(s), style: const TextStyle(color: kMuted, fontSize: 12)),
                const SizedBox(width: 12),
                SizedBox(
                  width: 82,
                  child: Text(fmtBytes(total),
                      textAlign: TextAlign.left,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }
}
