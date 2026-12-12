import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

const _months = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر'];
const _kIn = Color(0xFF22C55E);
const _kOut = Color(0xFFF87171);

String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// سجل الرصيد: مين اتشحن له ومين اتخصم منه وفي إيه — يومي / شهري / سنوي مع الإجماليات
/// (من سجل SAS لكل مشترك، السيرفر بيحدّثه كل 10 دقايق)
class JournalPage extends StatefulWidget {
  final dynamic uid; // لو محدد: سجل مشترك واحد
  final String? username;
  const JournalPage({super.key, this.uid, this.username});
  @override
  State<JournalPage> createState() => _JournalPageState();
}

class _JournalPageState extends State<JournalPage> {
  String _type = 'daily'; // daily | monthly | yearly
  DateTime _day = DateTime.now();
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  int _year = DateTime.now().year;
  String _dir = 'all'; // all | in | out
  final _search = TextEditingController();
  Timer? _debounce, _poll;
  Map? _res;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  (String, String) get _range => switch (_type) {
        'daily' => (_ymd(_day), _ymd(_day)),
        'monthly' => (_ymd(_month), _ymd(DateTime(_month.year, _month.month + 1, 0))),
        _ => ('$_year-01-01', '$_year-12-31'),
      };

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final (f, t) = _range;
    final qs = {
      'date_from': f,
      'date_to': t,
      'direction': _dir,
      'group': _type == 'yearly' ? 'month' : 'day',
      if (_search.text.trim().isNotEmpty) 'search': _search.text.trim(),
      if (widget.uid != null) 'uid': '${widget.uid}',
    };
    try {
      _res = await Api.req('GET', '/api/manager/journal?${Uri(queryParameters: qs).query}') as Map;
      _watchSync();
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  // لو السيرفر بيحدّث السجل دلوقتي: نعيد التحميل لما يخلص
  void _watchSync() {
    _poll?.cancel();
    if (_res?['sync']?['running'] == true) {
      _poll = Timer(const Duration(seconds: 4), _load);
    }
  }

  Future<void> _syncNow() async {
    try {
      await Api.req('POST', '/api/manager/journal/sync');
      if (mounted) snack(context, 'بيتم تحديث السجل من SAS…');
      _load();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  bool get _canNext => switch (_type) {
        'daily' => DateTime(_day.year, _day.month, _day.day + 1).isBefore(DateTime.now()),
        'monthly' => DateTime(_month.year, _month.month + 1).isBefore(DateTime.now()),
        _ => _year < DateTime.now().year,
      };

  void _shift(int d) {
    switch (_type) {
      case 'daily':
        _day = DateTime(_day.year, _day.month, _day.day + d);
      case 'monthly':
        _month = DateTime(_month.year, _month.month + d);
      default:
        _year += d;
    }
    _load();
  }

  String get _label => switch (_type) {
        'daily' => '${_day.day} ${_months[_day.month - 1]} ${_day.year}',
        'monthly' => '${_months[_month.month - 1]} ${_month.year}',
        _ => '$_year',
      };

  Future<void> _pick() async {
    if (_type == 'daily') {
      final d = await showDatePicker(context: context, initialDate: _day, firstDate: DateTime(2018), lastDate: DateTime.now());
      if (d == null) return;
      _day = d;
    } else if (_type == 'monthly') {
      final m = await _pickMonth(context, _month);
      if (m == null) return;
      _month = m;
    } else {
      return;
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final res = _res ?? {};
    final rows = ((res['data'] as List?) ?? const []).whereType<Map>().toList();
    final buckets = ((res['buckets'] as List?) ?? const []).whereType<Map>().toList();
    final sync = res['sync'] as Map?;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.username == null ? 'سجل الرصيد' : 'سجل رصيد ${widget.username}'),
        actions: [IconButton(onPressed: _syncNow, icon: const Icon(Icons.sync), tooltip: 'تحديث من SAS')],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.only(top: 10, bottom: 24), children: [
          _tabs(),
          _periodBar(),
          _summary(res),
          _filters(),
          if (sync != null) _syncLine(sync),
          if (_error != null)
            Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center))
          else if (_loading && _res == null)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
          else ...[
            if (_type != 'daily' && buckets.isNotEmpty) _bucketBox(buckets),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
              child: Text('العمليات (${res['count'] ?? rows.length})', style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            if (rows.isEmpty)
              const Padding(
                padding: EdgeInsets.all(30),
                child: Text('مفيش عمليات في الفترة دي', textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
              ),
            for (final r in rows) _row(r),
            if ((res['count'] ?? 0) is num && (res['count'] as num) > rows.length)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text('ظاهر آخر ${rows.length} عملية — اختار فترة أصغر أو ابحث بمشترك',
                    textAlign: TextAlign.center, style: const TextStyle(color: kMuted, fontSize: 12)),
              ),
          ],
        ]),
      ),
    );
  }

  Widget _tabs() => Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          for (final (t, l) in const [('daily', 'يومي'), ('monthly', 'شهري'), ('yearly', 'سنوي')])
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  if (_type == t) return;
                  setState(() => _type = t);
                  _load();
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _type == t ? kAccent.withValues(alpha: 0.85) : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(l,
                      style: TextStyle(
                          fontWeight: _type == t ? FontWeight.w800 : FontWeight.w500,
                          color: _type == t ? Colors.white : kMuted)),
                ),
              ),
            ),
        ]),
      );

  Widget _periodBar() => Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          IconButton(onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_right)),
          Expanded(
            child: InkWell(
              onTap: _type == 'yearly' ? null : _pick,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (_type != 'yearly') const Icon(Icons.event_outlined, size: 18, color: kAccent),
                  if (_type != 'yearly') const SizedBox(width: 6),
                  Text(_label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                ]),
              ),
            ),
          ),
          IconButton(onPressed: _canNext ? () => _shift(1) : null, icon: const Icon(Icons.chevron_left)),
        ]),
      );

  Widget _summary(Map res) {
    final tin = (res['total_in'] as num?) ?? 0, tout = (res['total_out'] as num?) ?? 0;
    final net = tin - tout;
    String v(num x) => _loading && _res == null ? '...' : money(x);
    return CardBox(
      child: Column(children: [
        Row(children: [
          Expanded(child: _sum('إجمالي الشحن', v(tin), _kIn, Icons.south_west, '${res['count_in'] ?? 0} عملية')),
          Container(width: 1, height: 50, color: Colors.white12),
          Expanded(child: _sum('إجمالي الخصم', v(tout), _kOut, Icons.north_east, '${res['count_out'] ?? 0} عملية')),
        ]),
        const Divider(height: 22),
        Row(children: [
          const Text('الصافي', style: TextStyle(color: kMuted)),
          const Spacer(),
          Text(v(net), style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: net >= 0 ? _kIn : _kOut)),
        ]),
      ]),
    );
  }

  Widget _sum(String l, String v, Color c, IconData i, String sub) => Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(i, size: 16, color: c),
          const SizedBox(width: 4),
          Text(l, style: const TextStyle(color: kMuted, fontSize: 13)),
        ]),
        const SizedBox(height: 6),
        Text(v, style: TextStyle(color: c, fontWeight: FontWeight.w900, fontSize: 20)),
        Text(sub, style: const TextStyle(color: kMuted, fontSize: 11)),
      ]);

  Widget _filters() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: Column(children: [
          Row(children: [
            for (final (d, l) in const [('all', 'الكل'), ('in', 'شحن'), ('out', 'خصم')])
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ChoiceChip(
                  label: Text(l),
                  selected: _dir == d,
                  onSelected: (_) {
                    setState(() => _dir = d);
                    _load();
                  },
                ),
              ),
          ]),
          if (widget.uid == null) ...[
            const SizedBox(height: 6),
            TextField(
              controller: _search,
              decoration: const InputDecoration(
                hintText: 'ابحث باسم المشترك أو العملية',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (_) {
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 500), _load);
              },
            ),
          ],
        ]),
      );

  Widget _syncLine(Map s) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
        child: Text(
          s['running'] == true
              ? 'بيتم تحديث السجل من SAS… ${s['progress'] ?? ''}'
              : 'آخر تحديث: ${s['last_sync'] ?? 'لسه'}${s['error'] != null ? ' — ${s['error']}' : ''}',
          style: TextStyle(color: s['error'] != null ? Colors.orange : kMuted, fontSize: 11),
        ),
      );

  /// تقسيم الفترة: يوم بيوم (للشهري) أو شهر بشهر (للسنوي) — الضغط بيفتح الفترة دي
  Widget _bucketBox(List<Map> buckets) => CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(_type == 'yearly' ? 'شهر بشهر' : 'يوم بيوم', style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          for (final b in buckets)
            InkWell(
              onTap: () {
                final k = '${b['k']}';
                setState(() {
                  if (_type == 'yearly') {
                    _type = 'monthly';
                    _month = DateTime(int.parse(k.substring(0, 4)), int.parse(k.substring(5, 7)));
                  } else {
                    _type = 'daily';
                    _day = DateTime.parse(k);
                  }
                });
                _load();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Expanded(child: Text(_bucketName('${b['k']}'), style: const TextStyle(fontWeight: FontWeight.w600))),
                  Text('+${money(b['tin'])}', style: const TextStyle(color: _kIn, fontSize: 12, fontWeight: FontWeight.w700)),
                  const SizedBox(width: 10),
                  Text('−${money(b['tout'])}', style: const TextStyle(color: _kOut, fontSize: 12, fontWeight: FontWeight.w700)),
                  const Icon(Icons.chevron_left, size: 18, color: kMuted),
                ]),
              ),
            ),
        ]),
      );

  String _bucketName(String k) {
    if (k.length >= 10) return '${int.parse(k.substring(8, 10))} ${_months[int.parse(k.substring(5, 7)) - 1]}';
    if (k.length >= 7) return '${_months[int.parse(k.substring(5, 7)) - 1]} ${k.substring(0, 4)}';
    return k;
  }

  Widget _row(Map r) {
    final inbound = r['inbound'] == 1 || r['inbound'] == true;
    final c = inbound ? _kIn : _kOut;
    final t = '${r['created_at'] ?? ''}';
    final time = t.length >= 16 ? (_type == 'daily' ? t.substring(11, 16) : '${t.substring(5, 10)}  ${t.substring(11, 16)}') : t;
    return CardBox(
      child: InkWell(
        onTap: () => _details(r),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: c.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(11)),
            child: Icon(inbound ? Icons.add : Icons.remove, color: c),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (widget.uid == null)
                Text('${r['username'] ?? '-'}',
                    style: const TextStyle(fontWeight: FontWeight.bold), textDirection: TextDirection.ltr, overflow: TextOverflow.ellipsis),
              Text('${r['label']}${(r['description'] ?? '').toString().isNotEmpty ? ' — ${r['description']}' : ''}',
                  style: TextStyle(color: widget.uid == null ? kMuted : Colors.white, fontSize: 13), overflow: TextOverflow.ellipsis),
              Text(time, textDirection: TextDirection.ltr, style: const TextStyle(color: kMuted, fontSize: 11)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${inbound ? '+' : '−'}${money(r['amount'])}', style: TextStyle(color: c, fontWeight: FontWeight.w900)),
            if (r['balance'] != null) Text('الرصيد ${money(r['balance'])}', style: const TextStyle(color: kMuted, fontSize: 11)),
          ]),
        ]),
      ),
    );
  }

  void _details(Map r) {
    final inbound = r['inbound'] == 1 || r['inbound'] == true;
    final items = <(String, String)>[
      ('المشترك', '${r['username'] ?? '-'}'),
      ('النوع', inbound ? 'شحن (إضافة للرصيد)' : 'خصم من الرصيد'),
      ('العملية', '${r['label']}'),
      ('المبلغ', money(r['amount'])),
      ('رصيد المشترك بعدها', r['balance'] == null ? '-' : money(r['balance'])),
      (inbound ? 'جاي من' : 'راح لـ', '${r['source'] ?? '-'}'),
      ('الوقت', '${r['created_at'] ?? '-'}'),
      if ((r['description'] ?? '').toString().isNotEmpty) ('الوصف', '${r['description']}'),
      ('اسم العملية في SAS', '${r['operation'] ?? '-'}'),
      ('رقم العملية', '${r['jid']}'),
    ];
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 0, 20, 24), children: [
          const Text('تفاصيل العملية', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
          const SizedBox(height: 8),
          for (final (k, v) in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 130, child: Text(k, style: const TextStyle(color: kMuted))),
                Expanded(child: SelectableText(v)),
              ]),
            ),
        ]),
      ),
    );
  }
}

Future<DateTime?> _pickMonth(BuildContext context, DateTime initial) {
  var year = initial.year;
  final now = DateTime.now();
  return showDialog<DateTime>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => AlertDialog(
        title: Row(children: [
          IconButton(onPressed: () => set(() => year--), icon: const Icon(Icons.chevron_right)),
          Expanded(child: Text('$year', textAlign: TextAlign.center)),
          IconButton(onPressed: year < now.year ? () => set(() => year++) : null, icon: const Icon(Icons.chevron_left)),
        ]),
        content: SizedBox(
          width: 300,
          child: GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            childAspectRatio: 2,
            children: [
              for (var m = 1; m <= 12; m++)
                TextButton(
                  onPressed: DateTime(year, m).isAfter(now) ? null : () => Navigator.pop(c, DateTime(year, m)),
                  child: Text(_months[m - 1]),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
