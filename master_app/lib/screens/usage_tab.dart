import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../api/topup_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';

/// الاستهلاك: يومي / شهري / سنوي — تنزيل ورفع + رسم بياني
class UsageTab extends StatefulWidget {
  const UsageTab({super.key});
  @override
  State<UsageTab> createState() => _UsageTabState();
}

class _UsageTabState extends State<UsageTab> with AutomaticKeepAliveClientMixin {
  String _type = 'daily'; // daily | monthly | yearly
  DateTime _period = DateTime(DateTime.now().year, DateTime.now().month);
  List<double> _down = [], _up = [];
  List<String> _labels = [];
  dynamic _userId;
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
      if (_userId == null) {
        final me = asMap(await SasApi.instance.get(Endpoints.me));
        _userId = pick(me, ['id', 'user_id', 'user.id']);
      }
      final res = await SasApi.instance.post(Endpoints.traffic, {
        'report_type': _type,
        'month': _period.month,
        'year': _period.year,
        'user_id': _userId,
      });
      final (down, up, labels) = parseTraffic(res);
      _down = down;
      _up = up;
      final n = math.max(down.length, up.length);
      _labels = labels ??
          List.generate(n, (i) => switch (_type) {
                'monthly' => '${i + 1}',
                'yearly' => '${_period.year - n + 1 + i}',
                _ => '${i + 1}',
              });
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
    _type = t;
    _load();
  }

  void _shift(int delta) {
    _period = _type == 'daily'
        ? DateTime(_period.year, _period.month + delta)
        : DateTime(_period.year + delta, _period.month);
    _load();
  }

  String get _periodLabel => switch (_type) {
        'daily' => '${_period.year}/${_period.month.toString().padLeft(2, '0')}',
        'monthly' => '${_period.year}',
        _ => 'كل السنين',
      };

  /// يوم معيّن: من سيرفر الشحن (نفس تقرير الاستهلاك في لوحة SAS)
  Future<void> _pickDay() async {
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime(2018),
      lastDate: DateTime.now(),
    );
    if (d == null || !mounted) return;
    showDialog<void>(
      context: context,
      builder: (c) => FutureBuilder<Map<String, dynamic>>(
        future: TopupApi.instance.myTraffic(d.month, d.year),
        builder: (c, snap) {
          Widget body;
          if (snap.connectionState != ConnectionState.done) {
            body = const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()));
          } else if (snap.hasError) {
            body = Text('${snap.error}', textAlign: TextAlign.center);
          } else {
            num at(String k) {
              final l = (snap.data?[k] as List?) ?? const [];
              return d.day - 1 < l.length ? (l[d.day - 1] as num) : 0;
            }
            final down = at('rx'), up = at('tx');
            body = Column(mainAxisSize: MainAxisSize.min, children: [
              InfoRow('تنزيل', fmtBytes(down), icon: Icons.arrow_downward),
              InfoRow('رفع', fmtBytes(up), icon: Icons.arrow_upward),
              InfoRow('الإجمالي', fmtBytes(down + up), icon: Icons.data_usage),
            ]);
          }
          return AlertDialog(
            title: Text('استهلاك ${d.day}/${d.month}/${d.year}', textAlign: TextAlign.center),
            content: body,
            actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('إغلاق'))],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final totalDown = _down.fold<double>(0, (a, b) => a + b);
    final totalUp = _up.fold<double>(0, (a, b) => a + b);
    final nextStart = _type == 'daily' ? DateTime(_period.year, _period.month + 1) : DateTime(_period.year + 1);
    final isFuture = _type != 'yearly' && nextStart.isAfter(DateTime.now());

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
        // ---------- اختيار الفترة
        Container(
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
        ),
        if (TopupApi.enabled) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _pickDay,
            icon: const Icon(Icons.event_outlined),
            label: const Text('استهلاك يوم معيّن'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
          ),
        ],
        const SizedBox(height: 14),

        // ---------- الإجمالي
        Row(children: [
          Expanded(child: _total('تنزيل', totalDown, Icons.arrow_downward, const Color(0xFF34D399))),
          const SizedBox(width: 12),
          Expanded(child: _total('رفع', totalUp, Icons.arrow_upward, const Color(0xFF60A5FA))),
        ]),
        const SizedBox(height: 14),

        // ---------- الرسم البياني
        Container(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
          decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(20)),
          child: Column(children: [
            Row(children: [
              if (_type != 'yearly')
                IconButton(
                  onPressed: () => _shift(-1),
                  icon: const Icon(Icons.chevron_right),
                  tooltip: 'السابق',
                ),
              Expanded(
                child: Text(_periodLabel,
                    textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ),
              if (_type != 'yearly')
                IconButton(
                  onPressed: isFuture ? null : () => _shift(1),
                  icon: const Icon(Icons.chevron_left),
                  tooltip: 'التالي',
                ),
            ]),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _legend('تنزيل', const Color(0xFF34D399)),
              const SizedBox(width: 18),
              _legend('رفع', const Color(0xFF60A5FA)),
            ]),
            const SizedBox(height: 10),
            SizedBox(
              height: 230,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(child: Text(_error!, textAlign: TextAlign.center))
                      : (_down.isEmpty && _up.isEmpty)
                          ? const Center(child: Text('مفيش استهلاك في الفترة دي', style: TextStyle(color: AppConfig.textMuted)))
                          : Directionality(
                              textDirection: TextDirection.ltr,
                              child: CustomPaint(
                                size: Size.infinite,
                                painter: _ChartPainter(_down, _up, _labels),
                              ),
                            ),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _total(String label, double v, IconData icon, Color c) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.withValues(alpha: 0.25)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: c.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(11)),
              child: Icon(icon, color: c, size: 20),
            ),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(color: AppConfig.textMuted)),
          ]),
          const SizedBox(height: 10),
          Text(_loading ? '...' : fmtBytes(v),
              textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
        ]),
      );

  Widget _legend(String l, Color c) => Row(children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(l, style: const TextStyle(color: AppConfig.textMuted, fontSize: 13)),
      ]);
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
