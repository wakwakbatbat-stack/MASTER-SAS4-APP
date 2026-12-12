import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../api/topup_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';

const _kDown = Color(0xFF34D399);
const _kUp = Color(0xFF60A5FA);
const _months = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر'];

String _ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
List<double> _nums(dynamic l) => l is List ? l.map((e) => (asNum(e) ?? 0).toDouble()).toList() : <double>[];

/// الاستهلاك:
/// يومي = يوم واحد تختاره (المجموع + جلسات اليوم)
/// شهري = شهر واحد (المجموع + كل يوم فيه + جلسات الشهر)
/// سنوي = سنة (المجموع + كل شهر فيها)
class UsageTab extends StatefulWidget {
  const UsageTab({super.key});
  @override
  State<UsageTab> createState() => _UsageTabState();
}

class _UsageTabState extends State<UsageTab> with AutomaticKeepAliveClientMixin {
  String _type = 'daily'; // daily | monthly | yearly
  DateTime _day = DateTime.now();
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  int _year = DateTime.now().year;
  List<double> _down = [], _up = [];
  bool _loading = true;
  String? _error;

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
      final r = switch (_type) {
        'daily' => await TopupApi.instance.myTraffic(_day.month, _day.year),
        'monthly' => await TopupApi.instance.myTraffic(_month.month, _month.year),
        _ => await TopupApi.instance.myTraffic(1, _year, type: 'monthly'),
      };
      _down = _nums(r['rx']); // rx = تحميل
      _up = _nums(r['tx']); // tx = رفع
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  void _setType(String t) {
    if (t == _type) return;
    setState(() => _type = t);
    _load();
  }

  DateTime get _now => DateTime.now();

  bool get _canNext => switch (_type) {
        'daily' => DateTime(_day.year, _day.month, _day.day + 1).isBefore(_now),
        'monthly' => DateTime(_month.year, _month.month + 1).isBefore(_now),
        _ => _year < _now.year,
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
      final d = await showDatePicker(context: context, initialDate: _day, firstDate: DateTime(2018), lastDate: _now);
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

  // قيمة يوم معيّن من مصفوفة الشهر
  double _at(List<double> l, int i) => i >= 0 && i < l.length ? l[i] : 0;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!TopupApi.enabled) {
      return const Center(child: Text('الاستهلاك محتاج سيرفر الشحن', style: TextStyle(color: AppConfig.textMuted)));
    }
    double down, up;
    if (_type == 'daily') {
      down = _at(_down, _day.day - 1);
      up = _at(_up, _day.day - 1);
    } else {
      down = _down.fold<double>(0, (a, b) => a + b);
      up = _up.fold<double>(0, (a, b) => a + b);
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
        _tabs(),
        const SizedBox(height: 12),
        _periodBar(),
        const SizedBox(height: 12),
        if (_error != null)
          Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center))
        else ...[
          _totalCard(down, up),
          const SizedBox(height: 12),
          if (_type == 'daily') _sessionsTile(_day, _day, 'جلسات اليوم'),
          if (_type == 'monthly') ...[
            _sessionsTile(_month, DateTime(_month.year, _month.month + 1, 0), 'جلسات الشهر'),
            const SizedBox(height: 12),
            _chart(List.generate(math.max(_down.length, _up.length), (i) => '${i + 1}')),
            const SizedBox(height: 12),
            _monthDays(),
          ],
          if (_type == 'yearly') ...[
            _chart(List.generate(math.max(_down.length, _up.length), (i) => '${i + 1}')),
            const SizedBox(height: 12),
            _yearMonths(),
          ],
        ],
      ]),
    );
  }

  Widget _tabs() => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          for (final (t, l) in const [('daily', 'يومي'), ('monthly', 'شهري'), ('yearly', 'سنوي')])
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _setType(t),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _type == t ? AppConfig.primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(l,
                      style: TextStyle(
                        fontWeight: _type == t ? FontWeight.w800 : FontWeight.w500,
                        color: _type == t ? Colors.white : AppConfig.textMuted,
                      )),
                ),
              ),
            ),
        ]),
      );

  Widget _periodBar() => Container(
        decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          IconButton(onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_right), tooltip: 'السابق'),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _type == 'yearly' ? null : _pick,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (_type != 'yearly') const Icon(Icons.event_outlined, size: 18, color: AppConfig.primary),
                  if (_type != 'yearly') const SizedBox(width: 6),
                  Text(_label, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                ]),
              ),
            ),
          ),
          IconButton(onPressed: _canNext ? () => _shift(1) : null, icon: const Icon(Icons.chevron_left), tooltip: 'التالي'),
        ]),
      );

  Widget _totalCard(double down, double up) => Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [AppConfig.primary.withValues(alpha: 0.28), AppConfig.surface]),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(children: [
          Text(
            switch (_type) { 'daily' => 'إجمالي استهلاك اليوم', 'monthly' => 'إجمالي استهلاك الشهر', _ => 'إجمالي استهلاك السنة' },
            style: const TextStyle(color: AppConfig.textMuted),
          ),
          const SizedBox(height: 6),
          Text(_loading ? '...' : fmtBytes(down + up),
              textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900)),
          const Text('تحميل + رفع', style: TextStyle(color: AppConfig.textMuted, fontSize: 12)),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: _mini(Icons.arrow_downward, 'تحميل', down, _kDown)),
            Expanded(child: _mini(Icons.arrow_upward, 'رفع', up, _kUp)),
          ]),
        ]),
      );

  Widget _mini(IconData i, String l, double v, Color c) => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(i, size: 16, color: c),
        const SizedBox(width: 4),
        Text('$l ', style: const TextStyle(color: AppConfig.textMuted, fontSize: 13)),
        Text(_loading ? '...' : fmtBytes(v),
            textDirection: TextDirection.ltr, style: TextStyle(color: c, fontWeight: FontWeight.w800, fontSize: 13)),
      ]);

  Widget _sessionsTile(DateTime from, DateTime to, String title) => Material(
        color: AppConfig.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => SessionsPeriodPage(from: from, to: to, title: from == to ? 'جلسات $_label' : 'جلسات $_label'))),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: _kUp.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.lan_outlined, color: _kUp),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700))),
              const Text('اضغط للعرض', style: TextStyle(color: AppConfig.textMuted, fontSize: 12)),
              const Icon(Icons.chevron_left, color: AppConfig.textMuted),
            ]),
          ),
        ),
      );

  Widget _chart(List<String> labels) => Container(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
        decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(20)),
        child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            _legend('تحميل', _kDown),
            const SizedBox(width: 18),
            _legend('رفع', _kUp),
          ]),
          const SizedBox(height: 10),
          SizedBox(
            height: 200,
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : (_down.isEmpty && _up.isEmpty)
                    ? const Center(child: Text('مفيش استهلاك في الفترة دي', style: TextStyle(color: AppConfig.textMuted)))
                    : Directionality(
                        textDirection: TextDirection.ltr,
                        child: CustomPaint(size: Size.infinite, painter: _ChartPainter(_down, _up, labels)),
                      ),
          ),
        ]),
      );

  /// كل يوم في الشهر — الضغط على اليوم بيفتح جلساته
  Widget _monthDays() {
    if (_loading) return const SizedBox.shrink();
    final n = math.max(_down.length, _up.length);
    final rows = <Widget>[];
    for (var i = n - 1; i >= 0; i--) {
      final d = DateTime(_month.year, _month.month, i + 1);
      if (d.isAfter(_now)) continue;
      final t = _at(_down, i) + _at(_up, i);
      if (t <= 0) continue;
      rows.add(_periodRow('${d.day} ${_months[d.month - 1]}', t, _at(_down, i), _at(_up, i), () {
        Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => SessionsPeriodPage(from: d, to: d, title: 'جلسات ${d.day} ${_months[d.month - 1]} ${d.year}')));
      }));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return _listBox('الاستهلاك يوم بيوم', rows);
  }

  /// كل شهر في السنة — الضغط بيفتح الشهر
  Widget _yearMonths() {
    if (_loading) return const SizedBox.shrink();
    final rows = <Widget>[];
    for (var i = math.min(11, math.max(_down.length, _up.length) - 1); i >= 0; i--) {
      final t = _at(_down, i) + _at(_up, i);
      if (t <= 0) continue;
      rows.add(_periodRow('${_months[i]} $_year', t, _at(_down, i), _at(_up, i), () {
        setState(() {
          _type = 'monthly';
          _month = DateTime(_year, i + 1);
        });
        _load();
      }));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return _listBox('الاستهلاك شهر بشهر', rows);
  }

  Widget _listBox(String title, List<Widget> rows) => Container(
        decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(20)),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
          ...rows,
        ]),
      );

  Widget _periodRow(String title, double total, double down, double up, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text('↓ ${fmtBytes(down)}   ↑ ${fmtBytes(up)}',
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(color: AppConfig.textMuted, fontSize: 11)),
              ]),
            ),
            Text(fmtBytes(total),
                textDirection: TextDirection.ltr, style: const TextStyle(color: _kDown, fontWeight: FontWeight.w800)),
            const Icon(Icons.chevron_left, size: 18, color: AppConfig.textMuted),
          ]),
        ),
      );

  Widget _legend(String l, Color c) => Row(children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(l, style: const TextStyle(color: AppConfig.textMuted, fontSize: 13)),
      ]);
}

/// اختيار شهر وسنة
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
                  child: Text(_months[m - 1],
                      style: TextStyle(
                          fontWeight: year == initial.year && m == initial.month ? FontWeight.w900 : FontWeight.w500)),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// جلسات يوم أو فترة — كل جلسة في سطر، والضغط عليها بيعرض تفاصيلها
class SessionsPeriodPage extends StatefulWidget {
  final DateTime from, to;
  final String title;
  const SessionsPeriodPage({super.key, required this.from, required this.to, required this.title});
  @override
  State<SessionsPeriodPage> createState() => _SessionsPeriodPageState();
}

class _SessionsPeriodPageState extends State<SessionsPeriodPage> {
  Map<String, dynamic>? _res;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _res = null;
      _error = null;
    });
    try {
      _res = await TopupApi.instance.mySessions(_ymd(widget.from), _ymd(widget.to));
    } on SasException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() {});
  }

  static String _dur(dynamic s) {
    final v = asNum(s)?.toInt();
    if (v == null) return '';
    final h = v ~/ 3600, m = (v % 3600) ~/ 60;
    return h > 0 ? '$h س $m د' : '$m د';
  }

  static String _hm(dynamic t) {
    final s = '${t ?? ''}';
    return s.length >= 16 ? s.substring(11, 16) : s;
  }

  @override
  Widget build(BuildContext context) {
    final list = ((_res?['data'] as List?) ?? const []).whereType<Map>().toList();
    final sum = (asNum(_res?['sum_download']) ?? 0) + (asNum(_res?['sum_upload']) ?? 0);
    final multiDay = widget.from != widget.to;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: _error != null
            ? ErrorView(message: _error!, onRetry: _load)
            : _res == null
                ? const LoadingView()
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(16)),
                        child: Row(children: [
                          Expanded(
                            child: Column(children: [
                              Text('${list.length}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
                              const Text('عدد الجلسات', style: TextStyle(color: AppConfig.textMuted, fontSize: 12)),
                            ]),
                          ),
                          Expanded(
                            child: Column(children: [
                              Text(fmtBytes(sum),
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: _kDown)),
                              const Text('مجموع الجلسات', style: TextStyle(color: AppConfig.textMuted, fontSize: 12)),
                            ]),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 12),
                      if (list.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(40),
                          child: Text('مفيش جلسات في الفترة دي', textAlign: TextAlign.center, style: TextStyle(color: AppConfig.textMuted)),
                        ),
                      for (final s in list) _row(s, multiDay),
                    ]),
                  ),
      ),
    );
  }

  Widget _row(Map s, bool multiDay) {
    final down = asNum(s['download']) ?? 0, up = asNum(s['upload']) ?? 0;
    final live = s['stop'] == null || '${s['stop']}'.isEmpty;
    final start = '${s['start'] ?? ''}';
    final title = multiDay && start.length >= 10 ? '${start.substring(0, 10)}  ${_hm(start)}' : 'من ${_hm(start)}';
    final sub = [
      if (!live) 'لحد ${_hm(s['stop'])}',
      if (_dur(s['duration']).isNotEmpty) '⏱ ${_dur(s['duration'])}',
    ].join('   ');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppConfig.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _details(s),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Icon(live ? Icons.wifi : Icons.lan_outlined, color: live ? _kDown : _kUp),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Text(title, textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (live) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(color: _kDown.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(6)),
                        child: const Text('شغالة', style: TextStyle(color: _kDown, fontSize: 11)),
                      ),
                    ],
                  ]),
                  if (sub.isNotEmpty) Text(sub, style: const TextStyle(color: AppConfig.textMuted, fontSize: 12)),
                ]),
              ),
              Text(fmtBytes(down + up),
                  textDirection: TextDirection.ltr, style: const TextStyle(color: _kDown, fontWeight: FontWeight.w800)),
              const Icon(Icons.chevron_left, size: 18, color: AppConfig.textMuted),
            ]),
          ),
        ),
      ),
    );
  }

  void _details(Map s) {
    final down = asNum(s['download']) ?? 0, up = asNum(s['upload']) ?? 0;
    final live = s['stop'] == null || '${s['stop']}'.isEmpty;
    showDetailsSheet(context, 'تفاصيل الجلسة', {
      'البداية': s['start'],
      'النهاية': live ? 'لسه شغالة' : s['stop'],
      'المدة': _dur(s['duration']),
      'التحميل': fmtBytes(down),
      'الرفع': fmtBytes(up),
      'الإجمالي (تحميل + رفع)': fmtBytes(down + up),
      'الباقة': s['profile'],
      'IP': s['ip'],
      'MAC': s['mac'],
      'الجهاز': s['device'],
      'سبب الإنهاء': s['terminate'],
    });
  }
}

/// رسم بياني خطّي ناعم لخطين (تنزيل ورفع) — من غير مكتبات خارجية
class _ChartPainter extends CustomPainter {
  final List<double> down, up;
  final List<String> labels;
  _ChartPainter(this.down, this.up, this.labels);

  static String _short(double b) {
    if (b <= 0) return '0';
    const u = ['B', 'K', 'M', 'G', 'T'];
    var i = 0;
    var x = b;
    while (x >= 1024 && i < u.length - 1) {
      x /= 1024;
      i++;
    }
    return '${x >= 10 ? x.toStringAsFixed(0) : x.toStringAsFixed(1)}${u[i]}';
  }

  @override
  void paint(Canvas canvas, Size size) {
    const left = 38.0, bottom = 22.0, top = 6.0, right = 6.0;
    final w = size.width - left - right, h = size.height - top - bottom;
    final n = math.max(down.length, up.length);
    if (n == 0 || w <= 0 || h <= 0) return;
    final maxV = math.max(1.0, [...down, ...up].fold<double>(0, math.max)) * 1.1;

    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.07)
      ..strokeWidth = 1;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    for (var g = 0; g <= 4; g++) {
      final y = top + h - h * g / 4;
      canvas.drawLine(Offset(left, y), Offset(left + w, y), grid);
      tp.text = TextSpan(text: _short(maxV * g / 4), style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 10));
      tp.layout();
      tp.paint(canvas, Offset(left - tp.width - 4, y - tp.height / 2));
    }

    Offset pt(int i, double v) => Offset(left + (n == 1 ? w / 2 : w * i / (n - 1)), top + h - h * (v / maxV));

    void line(List<double> data, Color c, {bool fill = false}) {
      if (data.isEmpty) return;
      final p = Path()..moveTo(pt(0, data[0]).dx, pt(0, data[0]).dy);
      for (var i = 1; i < data.length; i++) {
        final a = pt(i - 1, data[i - 1]), b = pt(i, data[i]);
        final mx = (a.dx + b.dx) / 2;
        p.cubicTo(mx, a.dy, mx, b.dy, b.dx, b.dy);
      }
      if (fill) {
        final f = Path.from(p)
          ..lineTo(pt(data.length - 1, 0).dx, top + h)
          ..lineTo(pt(0, 0).dx, top + h)
          ..close();
        canvas.drawPath(
          f,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [c.withValues(alpha: 0.28), c.withValues(alpha: 0.0)],
            ).createShader(Rect.fromLTWH(left, top, w, h)),
        );
      }
      canvas.drawPath(
        p,
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round,
      );
    }

    line(down, const Color(0xFF34D399), fill: true);
    line(up, const Color(0xFF60A5FA), fill: true);

    // تسميات المحور الأفقي (حوالي 6 تسميات)
    final step = math.max(1, (n / 6).ceil());
    for (var i = 0; i < n; i += step) {
      final x = pt(i, 0).dx;
      tp.text = TextSpan(
          text: i < labels.length ? labels[i] : '${i + 1}',
          style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 10));
      tp.layout();
      tp.paint(canvas, Offset(x - tp.width / 2, top + h + 6));
    }
  }

  @override
  bool shouldRepaint(covariant _ChartPainter old) => old.down != down || old.up != up || old.labels != labels;
}
