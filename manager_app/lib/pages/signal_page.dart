import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// مراقبة إشارة أجهزة Ubiquiti: قسم الإرسال (AP) وقسم الاستقبال (Station)،
/// وسرعة كارت الشبكة لكل جهاز (التنبيه بس لو حددت السرعة المفروضة).
class SignalPage extends StatefulWidget {
  const SignalPage({super.key});
  @override
  State<SignalPage> createState() => _SignalPageState();
}

const _lvColor = {'ok': kStGreen, 'warn': kStYellow, 'crit': kStRed, 'offline': kStStopped, 'unknown': kStGrey};
const _lvName = {'ok': 'كويسة', 'warn': 'ضعيفة', 'crit': 'وحشة جدًا', 'offline': 'مابيردش', 'unknown': 'لسه بيتفحص'};

String _n(dynamic v, [String unit = '']) {
  if (v == null) return '—';
  final d = (v as num).toDouble();
  return '${d == d.roundToDouble() ? d.toInt() : d.toStringAsFixed(1)}$unit';
}

/// زي صفحة الجهاز: «-49 (-53 / -52) Δ1 dBm» — Δ = الفرق بين السلسلتين (الكابلين/الاستقطابين).
String _sigTxt(dynamic sig, dynamic ch) {
  if (sig == null) return '—';
  final c = ch is Map ? ((ch['chains'] as List?) ?? []) : [];
  final parts = StringBuffer(_n(sig));
  if (c.isNotEmpty) parts.write(' (${c.join(' / ')})');
  if (ch is Map && ch['delta'] != null) parts.write(' Δ${ch['delta']}');
  parts.write(' dBm');
  return '\u2066$parts\u2069'; // عزل من اليسار لليمين عشان الأرقام ماتتقلبش جوه النص العربي
}

String _ago(dynamic at, dynamic server) {
  if (at == null) return 'لسه';
  final s = ((server ?? 0) as num).toInt() - (at as num).toInt();
  if (s < 60) return 'من ثواني';
  if (s < 3600) return 'من ${s ~/ 60} دقيقة';
  if (s < 86400) return 'من ${s ~/ 3600} ساعة';
  return 'من ${s ~/ 86400} يوم';
}

class _SignalPageState extends State<SignalPage> {
  Map? _d;
  bool _loading = true;
  String? _err;
  String _tab = 'ap';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/signal') as Map;
      if (mounted) setState(() { _d = r; _err = null; _loading = false; });
    } on ApiError catch (e) {
      if (mounted) setState(() { _err = e.message; _loading = false; });
    }
  }

  List<Map> get _devices => ((_d?['devices'] as List?) ?? []).cast<Map>();

  Future<void> _check(Map d) async {
    try {
      await Api.req('POST', '/api/manager/signal/devices/${d['id']}/check');
      await _load();
      if (mounted) snack(context, 'اتفحص ✓');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _delete(Map d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف الجهاز'),
        content: Text('هتحذف «${d['name']}» وسجل الإشارة بتاعه. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('حذف', style: TextStyle(color: kStRed))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await Api.req('DELETE', '/api/manager/signal/devices/${d['id']}') as Map;
      if (mounted) setState(() => _d = r);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _edit([Map? d]) async {
    final r = await showModalBottomSheet<Map>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kSurface,
      builder: (_) => _DeviceForm(device: d),
    );
    if (r != null && mounted) setState(() => _d = r);
  }

  Future<void> _reboot(Map d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('إعادة تشغيل الجهاز؟'),
        content: Text('هيتعمل Restart لـ «${d['name']}». الوصلة هتقطع دقيقة-دقيقتين لحد ما يرجع.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لأ')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('إعادة تشغيل', style: TextStyle(color: kStRed))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await Api.req('POST', '/api/manager/signal/devices/${d['id']}/reboot') as Map;
      if (mounted) snack(context, '${r['msg'] ?? 'اتبعت أمر إعادة التشغيل'} 🔁');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _radio(Map d) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      backgroundColor: kSurface,
      builder: (_) => _RadioSheet(device: d),
    );
    if (mounted) _load();
  }

  Future<void> _ddwrtChannel(Map d) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: kSurface,
      builder: (_) => _DdwrtChannelSheet(device: d),
    );
    if (mounted) _load();
  }

  Future<void> _settings() async {
    final r = await showModalBottomSheet<Map>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kSurface,
      builder: (_) => _SettingsForm(s: (_d?['settings'] as Map?) ?? {}),
    );
    if (r != null && mounted) setState(() => _d = r);
  }

  @override
  Widget build(BuildContext context) {
    final devs = _devices;
    final ap = devs.where((d) => d['role'] == 'ap').toList();
    final sta = devs.where((d) => d['role'] != 'ap').toList();
    final shown = _tab == 'ap' ? ap : sta;
    final c = (_d?['counts'] as Map?) ?? {};
    return Scaffold(
      appBar: AppBar(title: const Text('إشارة الوصلات'), actions: [
        IconButton(tooltip: 'إعدادات التنبيه', icon: const Icon(Icons.tune), onPressed: _d == null ? null : _settings),
        IconButton(tooltip: 'تحديث', icon: const Icon(Icons.refresh), onPressed: _load),
      ]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(Icons.add),
        label: const Text('إضافة جهاز'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _err != null
              ? Center(child: Text(_err!, style: const TextStyle(color: kStRed)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.only(top: 10, bottom: 90), children: [
                    CardBox(
                      child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                        for (final k in ['ok', 'warn', 'crit', 'offline'])
                          Column(children: [
                            Text('${c[k] ?? 0}',
                                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: _lvColor[k])),
                            Text(_lvName[k]!, style: const TextStyle(color: kMuted, fontSize: 12)),
                          ]),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      child: SegmentedButton<String>(
                        segments: [
                          ButtonSegment(value: 'ap', icon: const Icon(Icons.cell_tower), label: Text('الإرسال (${ap.length})')),
                          ButtonSegment(value: 'sta', icon: const Icon(Icons.settings_input_antenna), label: Text('الاستقبال (${sta.length})')),
                        ],
                        selected: {_tab},
                        onSelectionChanged: (s) => setState(() => _tab = s.first),
                      ),
                    ),
                    if (shown.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(30),
                        child: Text(
                            _tab == 'ap'
                                ? 'مفيش أجهزة إرسال. نوع الجهاز بيتعرف لوحده بعد أول فحص، أو حدده من تعديل الجهاز.'
                                : 'مفيش أجهزة استقبال لسه — دوس «إضافة جهاز».',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: kMuted)),
                      ),
                    for (final d in shown) _deviceCard(d),
                    if (((_d?['log'] as List?) ?? []).isNotEmpty) _logCard(),
                  ]),
                ),
    );
  }

  Widget _lanLine(Map d) {
    final lan = (d['data'] as Map?)?['lan'] as Map?;
    final exp = (d['lan_expect'] ?? 0) as int;
    if (lan == null) {
      return const Text('كارت الشبكة: الجهاز مابيرجّعش سرعة الكارت', style: TextStyle(color: kMuted, fontSize: 12));
    }
    final speed = lan['speed'];
    final full = lan['full'];
    final unplugged = lan['plugged'] == false;
    final bad = exp > 0 && (unplugged || (speed != null && (speed as num) < exp) || full == false);
    final txt = unplugged
        ? 'كارت الشبكة: الكابل مفصول'
        : 'كارت الشبكة: ${speed ?? '—'} ميجا${full == null ? '' : (full == true ? ' Full' : ' Half')}';
    return Row(children: [
      Icon(Icons.settings_ethernet, size: 16, color: bad ? kStRed : kMuted),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          '$txt  •  ${exp > 0 ? 'المفروض $exp' : 'من غير تنبيه'}',
          style: TextStyle(fontSize: 12.5, color: bad ? kStRed : Colors.white70, fontWeight: bad ? FontWeight.bold : null),
        ),
      ),
    ]);
  }

  // سطر كارت الشبكة لأجهزة DD-WRT — السرعة جاية من swconfig (حقل data.lan).
  // شكل البيانات: {speed_mbps, gigabit, duplex, label, physical, ports}
  Widget _lanLineDdwrt(Map d) {
    final lan = (d['data'] as Map?)?['lan'] as Map?;
    if (lan == null || lan.isEmpty || lan['speed_mbps'] == null) {
      return const SizedBox.shrink();   // مش متأكدين → ما نعرضش سطر فاضي
    }
    final giga = lan['gigabit'] == true;
    final label = (lan['label'] ?? '${lan['speed_mbps']} ميجا') as String;
    final dup = lan['duplex'];
    final dupTxt = dup == 'full' ? ' Full' : (dup == 'half' ? ' Half' : '');
    // physical=false يعني ماقدرناش نميّز منافذ الـ CPU — نبقى أقل تأكيدًا
    final uncertain = lan['physical'] == false;
    return Row(children: [
      Icon(Icons.settings_ethernet, size: 16, color: giga ? kStGreen : kStYellow),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          'كارت الشبكة: $label$dupTxt${uncertain ? ' (تقريبي)' : ''}',
          style: TextStyle(fontSize: 12.5, color: Colors.white70),
        ),
      ),
    ]);
  }

  Widget _deviceCard(Map d) {
    final lv = '${d['level']}';
    final col = d['enabled'] == true ? (_lvColor[lv] ?? kStGrey) : kStGrey;
    final data = d['data'] as Map?;
    final dev = (data?['device'] as Map?) ?? {};
    final loc = (data?['local'] as Map?) ?? {};
    final rem = (data?['remote'] as Map?) ?? {};
    final link = (data?['link'] as Map?) ?? {};
    final stations = ((data?['stations'] as List?) ?? []).cast<Map>();
    final reasons = ((d['reasons'] as List?) ?? []).cast<dynamic>();
    Map? weakest;
    for (final s in stations) {
      if (s['signal'] == null) continue;
      if (weakest == null || (s['signal'] as num) < (weakest['signal'] as num)) weakest = s;
    }
    final isAp = d['role'] == 'ap';
    final isDdwrt = d['kind'] == 'ddwrt';
    return CardBox(
      borderColor: col.withValues(alpha: 0.45),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(
            child: Text('${d['name']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
          Text(d['enabled'] == true ? (_lvName[lv] ?? lv) : 'موقوف', style: TextStyle(color: col, fontSize: 12.5)),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'check') _check(d);
              if (v == 'edit') _edit(d);
              if (v == 'del') _delete(d);
              if (v == 'radio') _radio(d);
              if (v == 'channel') _ddwrtChannel(d);
              if (v == 'reboot') _reboot(d);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'check', child: Text('افحص دلوقتي')),
              if (isAp && !isDdwrt) const PopupMenuItem(value: 'radio', child: Text('تغيير التردد / عرض الموجة')),
              if (isDdwrt && isAp) const PopupMenuItem(value: 'channel', child: Text('تغيير القناة')),
              const PopupMenuItem(value: 'reboot', child: Text('إعادة تشغيل الجهاز')),
              const PopupMenuItem(value: 'edit', child: Text('تعديل')),
              const PopupMenuItem(value: 'del', child: Text('حذف', style: TextStyle(color: kStRed))),
            ],
          ),
        ]),
        Text(
          [
            '${d['host']}',
            if (dev['model'] != null) '${dev['model']}',
            if (isDdwrt && data?['channel_ch'] != null) 'قناة ${_n(data?['channel_ch'])}',
            if (dev['freq'] != null) '${_n(dev['freq'])} MHz',
            if (dev['chanbw'] != null) 'عرض ${_n(dev['chanbw'])}',
            if (isDdwrt && data?['ssid'] != null) '${data?['ssid']}',
          ].join('  •  '),
          style: const TextStyle(color: kMuted, fontSize: 12),
        ),
        const SizedBox(height: 8),
        if (data != null && isDdwrt) ...[
          Text('المتصلين: ${stations.length}'
              '${weakest != null ? '  •  الأضعف: ${weakest['hostname'] ?? weakest['mac'] ?? '—'} ${_n(weakest['signal'], ' dBm')}' : ''}'),
          if (stations.isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                initiallyExpanded: stations.length <= 2,
                title: const Text('الأجهزة المتصلة', style: TextStyle(fontSize: 13)),
                children: [
                  for (final s in stations)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('${s['hostname'] ?? s['mac'] ?? '—'}'),
                      subtitle: Text(
                          'إشارة ${_n(s['signal'], ' dBm')}  •  تشويش ${_n(s['noise'], ' dBm')}  •  SNR ${_n(s['snr'])}\n'
                          'جودة ${_n(s['quality'], '%')}  •  TX ${s['txrate'] ?? '—'}  •  RX ${s['rxrate'] ?? '—'}\n'
                          'النوع ${s['info'] ?? '—'}  •  مدة ${s['uptime'] ?? '—'}'),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          _lanLineDdwrt(d),
        ],
        if (data != null && isAp && !isDdwrt) ...[
          Text('متوصل بيه: ${stations.length} مستقبل'
              '${weakest != null ? '  •  الأضعف: ${weakest['hostname'] ?? weakest['ip'] ?? '—'} ${_n(weakest['signal'], ' dBm')}' : ''}'),
          if (stations.isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('المستقبلين', style: TextStyle(fontSize: 13)),
                children: [
                  for (final s in stations)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('${s['hostname'] ?? s['ip'] ?? '—'}'),
                      subtitle: Text('إشارة ${_sigTxt(s['signal'], s['ch'])}\n'
                          'الطرف التاني ${_sigTxt(s['rsignal'], s['rch'])}\n'
                          'SNR ${_n(s['snr'])}  •  جودة ${_n(s['dl_score'])}↓ ${_n(s['ul_score'])}↑\n'
                          'سعة القناة: ${_n(s['dl_mbps'])}↓ ${_n(s['ul_mbps'])}↑ ميجا'),
                    ),
                ],
              ),
            ),
        ],
        if (data != null && !isAp) ...[
          Text('الإشارة: ${_sigTxt(loc['signal'], loc['ch'])}'),
          Text('الطرف التاني: ${_sigTxt(rem['signal'], rem['ch'])}'),
          Text('SNR: ${_n(loc['snr'])} / ${_n(rem['snr'])}   •   جودة الوصلة: ${_n(link['dl_score'])}↓ ${_n(link['ul_score'])}↑'),
        ],
        if (data != null && !isDdwrt && _capOf(isAp, link, stations) != null) ...[
          const SizedBox(height: 8),
          _capRow(_capOf(isAp, link, stations)!),
        ],
        if (data != null && (link['tx_mbps'] != null || link['rx_mbps'] != null)) ...[
          const SizedBox(height: 8),
          _speedRow(link),
        ],
        if (!isDdwrt) ...[
          const SizedBox(height: 6),
          _lanLine(d),
        ],
        if (reasons.isNotEmpty && lv != 'ok') ...[
          const SizedBox(height: 6),
          for (final r in reasons) Text('• $r', style: TextStyle(color: col, fontSize: 12.5)),
        ],
        if (d['error'] != null) ...[
          const SizedBox(height: 6),
          Text('${d['error']}', style: const TextStyle(color: kStRed, fontSize: 12.5)),
        ],
        const SizedBox(height: 4),
        Text('آخر فحص ${_ago(d['checked_at'], _d?['server_time'])}', style: const TextStyle(color: kMuted, fontSize: 11)),
      ]),
    );
  }

  /// سعة القناة (قوة الربط): dl_capacity / ul_capacity من status.cgi — زي الدواير في صفحة الجهاز.
  /// dl = من الإرسال للمستقبل، ul = من المستقبل للإرسال. على جهاز إرسال عليه مستقبل واحد بناخد بتاعه.
  Map? _capOf(bool isAp, Map link, List<Map> stations) {
    if (!isAp) return link['dl_mbps'] == null && link['ul_mbps'] == null ? null : link;
    if (stations.length != 1) return null; // أكتر من مستقبل: كل واحد سعته في قايمة المستقبلين
    final s = stations.first;
    return s['dl_mbps'] == null && s['ul_mbps'] == null ? null : s;
  }

  Widget _capRow(Map c) {
    Widget cell(String label, dynamic v) => Expanded(
          child: Column(children: [
            Text(label, style: const TextStyle(color: kMuted, fontSize: 11.5)),
            Text(_n(v, ' ميجا'), style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 18, fontWeight: FontWeight.bold)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF38BDF8).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.35)),
      ),
      child: Column(children: [
        const Row(children: [
          Icon(Icons.speed, color: Color(0xFF38BDF8), size: 18),
          SizedBox(width: 6),
          Text('سعة القناة (قوة الربط)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
        ]),
        const SizedBox(height: 4),
        Row(children: [
          cell('للمستقبل ↓', c['dl_mbps']),
          Container(width: 1, height: 30, color: kMuted.withValues(alpha: 0.3)),
          cell('للإرسال ↑', c['ul_mbps']),
        ]),
      ]),
    );
  }

  /// السرعة الحالية اللي ماشية على الجهاز (wireless.throughput من status.cgi) — من ناحية الجهاز نفسه:
  /// الرفع = اللي الجهاز بيبعته (TX)، التحميل = اللي بيستقبله (RX).
  Widget _speedRow(Map link) {
    Widget chip(IconData ic, Color c, String label, dynamic v) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
            decoration: BoxDecoration(
              color: c.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.withValues(alpha: 0.35)),
            ),
            child: Row(children: [
              Icon(ic, color: c, size: 22),
              const SizedBox(width: 6),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: const TextStyle(color: kMuted, fontSize: 11.5)),
                  Text(_n(v, ' ميجا'), style: TextStyle(color: c, fontSize: 16, fontWeight: FontWeight.bold)),
                ]),
              ),
            ]),
          ),
        );
    return Row(children: [
      chip(Icons.arrow_downward, kAccent, 'التحميل (RX)', link['rx_mbps']),
      const SizedBox(width: 8),
      chip(Icons.arrow_upward, kStYellow, 'الرفع (TX)', link['tx_mbps']),
    ]);
  }

  Widget _logCard() {
    final lg = ((_d?['log'] as List?) ?? []).cast<Map>();
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('آخر التنبيهات', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        for (final e in lg.take(15))
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('${_ago(e['at'], _d?['server_time'])} — ${e['text']}',
                style: TextStyle(
                    fontSize: 12.5,
                    color: e['level'] == 'critical' ? kStRed : (e['level'] == 'warn' ? kStYellow : Colors.white70))),
          ),
      ]),
    );
  }
}

class _DeviceForm extends StatefulWidget {
  final Map? device;
  const _DeviceForm({this.device});
  @override
  State<_DeviceForm> createState() => _DeviceFormState();
}

class _DeviceFormState extends State<_DeviceForm> {
  late final _name = TextEditingController(text: '${widget.device?['name'] ?? ''}');
  late final _host = TextEditingController(text: '${widget.device?['host'] ?? ''}');
  late final _user = TextEditingController(text: '${widget.device?['username'] ?? ''}');
  final _pass = TextEditingController();
  late String _role = '${widget.device?['role_set'] ?? ''}';
  late int _lan = (widget.device?['lan_expect'] ?? 0) as int;
  late String _kind = '${widget.device?['kind'] ?? 'ubnt'}';
  late bool _enabled = widget.device?['enabled'] != false;
  bool get _isDdwrt => _kind == 'ddwrt';
  bool _busy = false;
  String? _test;

  bool get _isEdit => widget.device != null;

  Map<String, dynamic> _body() => {
        'name': _name.text.trim(),
        'host': _host.text.trim(),
        'username': _user.text.trim(),
        if (_pass.text.isNotEmpty) 'password': _pass.text,
        'role': _isDdwrt ? (_role == 'sta' ? 'sta' : 'ap') : _role,
        'lan_expect': _isDdwrt ? 0 : _lan,
        if (!_isEdit) 'kind': _kind,
        if (_isEdit) 'enabled': _enabled,
      };

  Future<void> _doTest() async {
    setState(() { _busy = true; _test = null; });
    try {
      final r = await Api.req('POST', '/api/manager/signal/devices/test', {
        if (_isEdit) 'id': widget.device!['id'],
        'host': _host.text.trim(),
        'username': _user.text.trim(),
        if (_pass.text.isNotEmpty) 'password': _pass.text,
        'kind': _kind,
      }) as Map;
      if (r['ok'] != true) {
        setState(() => _test = '✗ ${r['error']}');
      } else {
        final sm = r['summary'] as Map;
        final dev = (sm['device'] as Map?) ?? {};
        if (_isDdwrt) {
          final n = ((sm['stations'] as List?) ?? []).length;
          final lan = sm['lan'] as Map?;
          final card = (lan != null && lan['speed_mbps'] != null)
              ? '  •  الكارت: ${lan['label'] ?? '${lan['speed_mbps']} ميجا'}'
              : '';
          setState(() => _test = '✓ اتصل: ${dev['ssid'] ?? dev['hostname'] ?? 'DD-WRT'}\n'
              'قناة ${sm['channel_ch'] ?? '—'}  •  متصل بيه: $n جهاز$card');
        } else {
          final lan = sm['lan'] as Map?;
          setState(() => _test = '✓ اتصل: ${dev['hostname'] ?? ''} ${dev['model'] ?? ''}\n'
              'النوع: ${sm['role'] == 'ap' ? 'إرسال' : (sm['role'] == 'sta' ? 'استقبال' : 'مش معروف')}  •  '
              'الكارت: ${lan?['speed'] ?? '—'} ميجا');
        }
      }
    } on ApiError catch (e) {
      setState(() => _test = '✗ ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      final r = _isEdit
          ? await Api.req('PUT', '/api/manager/signal/devices/${widget.device!['id']}', _body())
          : await Api.req('POST', '/api/manager/signal/devices', _body());
      if (mounted) Navigator.pop(context, r as Map);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).viewInsets.bottom + 16),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(_isEdit ? 'تعديل الجهاز' : 'إضافة جهاز',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'نوع الجهاز'),
            items: const [
              DropdownMenuItem(value: 'ubnt', child: Text('Ubiquiti / LiteBeam (AirOS)')),
              DropdownMenuItem(value: 'ddwrt', child: Text('DD-WRT (TP-Link وغيره)')),
            ],
            // النوع مايتغيّرش بعد الإضافة (بروتوكول مختلف)
            onChanged: _isEdit ? null : (v) => setState(() => _kind = v ?? 'ubnt'),
          ),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'الاسم (مثلًا برج المعادي)')),
          TextField(
              controller: _host,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'IP الجهاز', hintText: '192.168.1.20')),
          TextField(controller: _user, decoration: const InputDecoration(labelText: 'اليوزر')),
          TextField(
              controller: _pass,
              obscureText: true,
              decoration: InputDecoration(
                  labelText: 'الباسورد', helperText: _isEdit ? 'سيبه فاضي لو مش هتغيّره' : null)),
          const SizedBox(height: 12),
          if (_isDdwrt) ...[
            DropdownButtonFormField<String>(
              initialValue: _role == 'sta' ? 'sta' : 'ap',
              decoration: const InputDecoration(
                  labelText: 'الوظيفة', helperText: 'تغيير القناة بيتعمل من جهاز الإرسال بس'),
              items: const [
                DropdownMenuItem(value: 'ap', child: Text('إرسال (AP)')),
                DropdownMenuItem(value: 'sta', child: Text('استقبال (Client)')),
              ],
              onChanged: (v) => setState(() => _role = v ?? 'ap'),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('جهاز DD-WRT — هتشوف الأجهزة المتصلة بإشارتها، وتعمل Restart. تغيير القناة لجهاز الإرسال (على VHT80).',
                  style: TextStyle(fontSize: 12, color: kMuted)),
            ),
          ],
          if (!_isDdwrt) ...[
            DropdownButtonFormField<String>(
              initialValue: _role,
              decoration: const InputDecoration(labelText: 'الوظيفة (إرسال/استقبال)'),
              items: const [
                DropdownMenuItem(value: '', child: Text('تلقائي (من وضع الجهاز)')),
                DropdownMenuItem(value: 'ap', child: Text('إرسال (AP)')),
                DropdownMenuItem(value: 'sta', child: Text('استقبال (Station)')),
              ],
              onChanged: (v) => setState(() => _role = v ?? ''),
            ),
            DropdownButtonFormField<int>(
              initialValue: _lan,
              decoration: const InputDecoration(
                  labelText: 'سرعة الكارت المفروضة', helperText: 'لو الكارت اشتغل بأقل منها أو Half يوصلك تنبيه'),
              items: const [
                DropdownMenuItem(value: 0, child: Text('من غير تنبيه')),
                DropdownMenuItem(value: 1000, child: Text('1000 ميجا (جيجا)')),
                DropdownMenuItem(value: 100, child: Text('100 ميجا')),
                DropdownMenuItem(value: 10, child: Text('10 ميجا')),
              ],
              onChanged: (v) => setState(() => _lan = v ?? 0),
            ),
          ],
          if (_isEdit)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('المراقبة شغالة'),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
            ),
          if (_test != null) ...[
            const SizedBox(height: 8),
            Text(_test!, style: TextStyle(color: _test!.startsWith('✓') ? kStGreen : kStRed)),
          ],
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: _busy ? null : _doTest, child: const Text('جرّب الاتصال'))),
            const SizedBox(width: 10),
            Expanded(
                child: FilledButton(
                    onPressed: _busy ? null : _save,
                    child: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('حفظ'))),
          ]),
        ]),
      ),
    );
  }
}

class _SettingsForm extends StatefulWidget {
  final Map s;
  const _SettingsForm({required this.s});
  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
  late final _dbm = TextEditingController(text: _n(widget.s['limit_dbm']));
  late final _snr = TextEditingController(text: _n(widget.s['limit_snr']));
  late final _score = TextEditingController(text: _n(widget.s['limit_score']));
  late final _interval = TextEditingController(text: '${widget.s['interval'] ?? 60}');
  late final _offline = TextEditingController(text: '${widget.s['offline_after'] ?? 3}');
  late final _keep = TextEditingController(text: '${widget.s['keep_days'] ?? 7}');
  late bool _alerts = widget.s['alerts'] != false;
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      final r = await Api.req('PUT', '/api/manager/signal/settings', {
        'limit_dbm': double.tryParse(_dbm.text.trim()),
        'limit_snr': double.tryParse(_snr.text.trim()),
        'limit_score': double.tryParse(_score.text.trim()),
        'interval': int.tryParse(_interval.text.trim()),
        'offline_after': int.tryParse(_offline.text.trim()),
        'keep_days': int.tryParse(_keep.text.trim()),
        'alerts': _alerts,
      }..removeWhere((k, v) => v == null));
      if (mounted) Navigator.pop(context, r as Map);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _f(TextEditingController c, String label, [String? help]) => TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(signed: true, decimal: true),
        decoration: InputDecoration(labelText: label, helperText: help),
      );

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).viewInsets.bottom + 16),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          const Text('إعدادات تنبيه الإشارة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('التنبيهات (برنامج المدير + تيليجرام)'),
            value: _alerts,
            onChanged: (v) => setState(() => _alerts = v),
          ),
          _f(_dbm, 'حد الإشارة (dBm)', 'أضعف من كده = تنبيه، وأضعف بـ 8 = تنبيه شديد'),
          _f(_snr, 'حد SNR (dB)'),
          _f(_score, 'حد جودة الوصلة (5–95)'),
          _f(_interval, 'الفحص كل (ثانية)', 'من 30 لـ 600'),
          _f(_offline, 'يعتبر الجهاز مابيردش بعد كام فحص فاشل'),
          _f(_keep, 'يحتفظ بسجل الإشارة كام يوم', 'من 1 لـ 60'),
          const SizedBox(height: 14),
          FilledButton(onPressed: _busy ? null : _save, child: const Text('حفظ')),
        ]),
      ),
    );
  }
}


/// تغيير التردد وعرض الموجة لجهاز الإرسال: بيتبعت بوضع Test، والسيرفر يثبّت بس لو المستقبل رجع اتصل.
class _RadioSheet extends StatefulWidget {
  final Map device;
  const _RadioSheet({required this.device});
  @override
  State<_RadioSheet> createState() => _RadioSheetState();
}

class _RadioSheetState extends State<_RadioSheet> {
  Map? _info;
  Map? _job;
  String? _err;
  int? _w, _center, _ctl;
  bool _sending = false;
  bool _closed = false;

  String get _base => '/api/manager/signal/devices/${widget.device['id']}/radio';
  Map<String, dynamic> get _widths => ((_info?['widths'] as Map?) ?? {}).cast<String, dynamic>();
  List<List> get _centers => ((_widths['$_w'] as List?) ?? []).cast<List>();
  List<int> get _ctls {
    for (final c in _centers) {
      if (c[0] == _center) return (c[1] as List).cast<int>();
    }
    return [];
  }

  bool get _running => _job?['state'] == 'running';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', _base) as Map;
      if (!mounted) return;
      setState(() {
        _job = r['job'] as Map?;
        if (r['current'] != null) {
          _info = r;
          final cur = r['current'] as Map;
          _w = (cur['chanbw'] as num?)?.toInt();
          _center = (cur['center'] as num?)?.toInt();
          _ctl = (cur['control'] as num?)?.toInt();
        }
        _err = null;
      });
      if (_running) _poll();
    } on ApiError catch (e) {
      if (mounted) setState(() => _err = e.message);
    }
  }

  Future<void> _poll() async {
    while (!_closed && _running) {
      await Future.delayed(const Duration(seconds: 3));
      try {
        final r = await Api.req('GET', '$_base/job') as Map;
        if (!mounted) return;
        setState(() => _job = r['job'] as Map?);
      } on ApiError catch (_) {}
    }
    if (!_closed && mounted && _info == null) _load();
  }

  void _pickWidth(int w) {
    setState(() {
      _w = w;
      final centers = _centers.map((c) => c[0] as int).toList();
      if (!centers.contains(_center)) {
        // أقرب سنتر للحالي
        centers.sort((a, b) => (a - (_center ?? a)).abs().compareTo((b - (_center ?? b)).abs()));
        _center = centers.isEmpty ? null : centers.first;
      }
      final ctls = _ctls;
      if (!ctls.contains(_ctl)) _ctl = ctls.isEmpty ? null : ctls.first;
    });
  }

  void _pickCenter(int c) {
    setState(() {
      _center = c;
      final ctls = _ctls;
      if (!ctls.contains(_ctl)) _ctl = ctls.isEmpty ? null : ctls.first;
    });
  }

  Future<void> _send() async {
    final cur = (_info?['current'] as Map?) ?? {};
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('تأكيد التغيير'),
        content: Text('من: عرض ${cur['chanbw']}، سنتر ${cur['center']}، كنترول ${cur['control']}\n'
            'إلى: عرض $_w، سنتر $_center، كنترول $_ctl\n\n'
            'الوصلة هتقطع حوالي دقيقة لحد ما المستقبل يلاقي الإعدادات الجديدة.\n'
            'لو المستقبل مااتصلش خلال 3 دقايق، الجهاز يرجع للقديم لوحده.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('غيّر')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _sending = true);
    try {
      final r = await Api.req('POST', _base, {'chanbw': _w, 'center': _center, 'control': _ctl}) as Map;
      if (!mounted) return;
      setState(() { _job = r['job'] as Map?; _info = null; });
      _poll();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _dd(String label, int? value, List<int> items, void Function(int) on, [String suffix = '']) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: DropdownButtonFormField<int>(
          value: items.contains(value) ? value : null,
          isExpanded: true,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
          items: [for (final i in items) DropdownMenuItem(value: i, child: Text('$i$suffix'))],
          onChanged: _running || _sending ? null : (v) => v == null ? null : on(v),
        ),
      );

  Widget _jobBox() {
    final st = '${_job?['state']}';
    final col = {'running': kStYellow, 'done': kStGreen, 'failed': kStRed, 'reverted': kStRed}[st] ?? kMuted;
    return Container(
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: col.withValues(alpha: 0.1),
        border: Border.all(color: col.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        if (st == 'running')
          const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
        else
          Icon(st == 'done' ? Icons.check_circle : Icons.error, color: col, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text('${_job?['msg'] ?? ''}', style: const TextStyle(fontSize: 13.5))),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cur = (_info?['current'] as Map?) ?? {};
    final widths = _widths.keys.map(int.parse).toList()..sort((a, b) => b.compareTo(a));
    final changed = _info != null &&
        (_w != (cur['chanbw'] as num?)?.toInt() ||
            _center != (cur['center'] as num?)?.toInt() ||
            _ctl != (cur['control'] as num?)?.toInt());
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.settings_input_antenna, color: kAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text('التردد وعرض الموجة — ${widget.device['name']}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
            IconButton(
              onPressed: _running ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ]),
          const SizedBox(height: 8),
          if (_job != null) _jobBox(),
          if (_err != null) Text(_err!, style: const TextStyle(color: kStRed)),
          if (_info == null && _err == null && !_running && _job == null)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          if (_info != null) ...[
            Text('دلوقتي: عرض ${cur['chanbw']} ميجا  •  سنتر ${cur['center']}  •  كنترول ${cur['control']}'
                '  •  مستقبلين متصلين: ${cur['stations']}',
                style: const TextStyle(color: kMuted, fontSize: 12.5)),
            const SizedBox(height: 12),
            if (_info!['supported'] != true)
              const Text('الجهاز ده مش جهاز إرسال، أو وضع الراديو بتاعه مش مدعوم.', style: TextStyle(color: kStRed))
            else ...[
              _dd('عرض الموجة', _w, widths, _pickWidth, ' MHz'),
              _dd('السنتر (Center Frequency)', _center, _centers.map((c) => c[0] as int).toList(), _pickCenter, ' MHz'),
              _dd('الكنترول (Control Frequency)', _ctl, _ctls, (v) => setState(() => _ctl = v), ' MHz'),
              const Text(
                'التغيير بيتبعت بوضع Test: البرنامج يستنى لحد 3 دقايق، ولو المستقبل اتصل يثبّت، لو لأ الجهاز يرجع للقديم.\n'
                'لو المستقبل عليه «Control Frequency List» لازم التردد الجديد يكون فيها.',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: changed && !_sending && !_running && _ctl != null ? _send : null,
                icon: _sending
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.swap_horiz),
                label: const Text('جرّب وثبّت'),
              ),
            ],
          ],
        ]),
      ),
    );
  }
}

/// اختيار قناة لجهاز DD-WRT: بيجيب القنوات المتاحة من الجهاز، وتختار وتبعت التغيير.
class _DdwrtChannelSheet extends StatefulWidget {
  final Map device;
  const _DdwrtChannelSheet({required this.device});
  @override
  State<_DdwrtChannelSheet> createState() => _DdwrtChannelSheetState();
}

class _DdwrtChannelSheetState extends State<_DdwrtChannelSheet> {
  List<Map> _opts = [];
  int? _cur;
  int? _sel;
  bool _busy = true, _sending = false;
  String? _err;

  String get _base => '/api/manager/signal/devices/${widget.device['id']}/ddwrt';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _busy = true; _err = null; });
    try {
      final r = await Api.req('GET', '$_base/channels') as Map;
      _opts = ((r['options'] as List?) ?? []).cast<Map>();
      _cur = r['current_mhz'] as int?;
      _sel = _cur;
      setState(() => _busy = false);
    } on ApiError catch (e) {
      setState(() { _err = e.message; _busy = false; });
    }
  }

  Future<void> _send() async {
    if (_sel == null) return;
    final lbl = _opts.firstWhere((o) => o['mhz'] == _sel, orElse: () => {'label': '$_sel'})['label'];
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('تغيير القناة؟'),
        content: Text('هتتغيّر القناة لـ «$lbl». الوايرلس ممكن يقطع ثواني ويرجع، والأجهزة المتصلة هتعيد الاتصال.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لأ')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('غيّر', style: TextStyle(color: kStYellow))),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _sending = true);
    try {
      final r = await Api.req('POST', '$_base/channel', {'mhz': _sel}) as Map;
      if (mounted) {
        snack(context, '${r['msg'] ?? 'اتبعت أمر تغيير القناة'} 📶');
        Navigator.pop(context);
      }
    } on ApiError catch (e) {
      if (mounted) { snack(context, e.message, error: true); setState(() => _sending = false); }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).viewInsets.bottom + 16),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(child: Text('تغيير قناة «${widget.device['name']}»',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
          ]),
          const SizedBox(height: 8),
          if (_busy) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          if (_err != null) Text(_err!, style: const TextStyle(color: kStRed)),
          if (!_busy && _err == null) ...[
            DropdownButtonFormField<int>(
              initialValue: _opts.any((o) => o['mhz'] == _sel) ? _sel : null,
              decoration: const InputDecoration(labelText: 'القناة'),
              items: [
                for (final o in _opts)
                  DropdownMenuItem(
                    value: o['mhz'] as int?,
                    child: Text('${o['label']}${o['mhz'] == _cur ? '  (الحالية)' : ''}'),
                  ),
              ],
              onChanged: (v) => setState(() => _sel = v),
            ),
            const SizedBox(height: 10),
            const Text('التغيير بيتطبّق فورًا على الجهاز. لو اخترت Auto الجهاز بيختار أحسن قناة لوحده.',
                style: TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: (_sel != null && !_sending) ? _send : null,
              icon: _sending
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.wifi_channel),
              label: const Text('غيّر القناة'),
            ),
          ],
        ]),
      ),
    );
  }
}
