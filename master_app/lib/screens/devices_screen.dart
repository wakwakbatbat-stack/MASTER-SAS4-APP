import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';

/// «الأجهزة المتصلة بالراوتر» — فحص شبكة الواي فاي زي Fing (الفحص نفسه في LanScanner.kt).
/// الأسماء اللي المشترك بيكتبها و«أول مرة اتشاف» بيتحفظوا على الموبايل بس.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});
  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

const _ch = MethodChannel('master/native');

const _typeIcon = <String, IconData>{
  'me': Icons.smartphone,
  'router': Icons.router,
  'router2': Icons.wifi_tethering,
  'phone': Icons.smartphone,
  'tablet': Icons.tablet_android,
  'tv': Icons.tv,
  'computer': Icons.computer,
  'printer': Icons.print,
  'camera': Icons.videocam_outlined,
};
const _typeName = <String, String>{
  'me': 'جهازك',
  'router': 'الراوتر',
  'router2': 'راوتر / أكسس بوينت',
  'phone': 'موبايل',
  'tablet': 'تابلت',
  'tv': 'شاشة ذكية',
  'computer': 'كمبيوتر',
  'printer': 'طابعة',
  'camera': 'كاميرا',
};

class _DevicesScreenState extends State<DevicesScreen> {
  Map _info = {};
  List<Map> _devs = [];
  bool _running = false;
  int _scanned = 0, _total = 0;
  String _err = '';
  Timer? _poll;
  Map<String, String> _names = {};
  Map<String, int> _first = {};
  Set<String> _newKeys = {};
  SharedPreferences? _p;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  String get _net => '${_info['gateway'] ?? ''}';
  String _key(Map d) => '${d['name'] ?? ''}'.isNotEmpty ? 'n:${d['name']}' : 'ip:${d['ip']}';

  Future<void> _init() async {
    if (kIsWeb) return;
    _p = await SharedPreferences.getInstance();
    await _scan();
  }

  void _loadSaved() {
    final p = _p;
    if (p == null || _net.isEmpty) return;
    try {
      _names = Map<String, String>.from(jsonDecode(p.getString('lan_names_$_net') ?? '{}'));
      _first = Map<String, int>.from(jsonDecode(p.getString('lan_first_$_net') ?? '{}'));
    } catch (_) {}
  }

  Future<void> _scan() async {
    try {
      _info = jsonDecode(await _ch.invokeMethod<String>('lanInfo') ?? '{}');
      _loadSaved();
      final ok = await _ch.invokeMethod<bool>('lanStart') ?? false;
      setState(() {
        _err = ok ? '' : 'nowifi';
        _running = ok;
        _newKeys = {};
      });
      if (!ok) return;
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(milliseconds: 700), (_) => _tick());
    } on PlatformException catch (_) {
      setState(() => _err = 'fail');
    }
  }

  Future<void> _tick() async {
    try {
      final s = jsonDecode(await _ch.invokeMethod<String>('lanStatus') ?? '{}') as Map;
      final devs = ((s['devices'] as List?) ?? []).cast<Map>();
      final now = DateTime.now().millisecondsSinceEpoch;
      final hadHistory = _first.isNotEmpty;
      for (final d in devs) {
        final k = _key(d);
        if (!_first.containsKey(k)) {
          _first[k] = now;
          if (hadHistory && d['type'] != 'me' && d['type'] != 'router') _newKeys.add(k);
        }
      }
      if (!mounted) return;
      setState(() {
        _devs = devs;
        _running = s['running'] == true;
        _scanned = (s['scanned'] as num?)?.toInt() ?? 0;
        _total = (s['total'] as num?)?.toInt() ?? 0;
      });
      if (!_running) {
        _poll?.cancel();
        _p?.setString('lan_first_$_net', jsonEncode(_first));
      }
    } catch (_) {}
  }

  String _title(Map d) {
    final custom = _names[_key(d)];
    if (custom != null && custom.isNotEmpty) return custom;
    final n = '${d['name'] ?? ''}';
    if (n.isNotEmpty) return n;
    if ('${d['model'] ?? ''}'.isNotEmpty) return '${d['vendor'] ?? ''} ${d['model']}'.trim();
    if (d['type'] == 'router') return 'الراوتر';
    return 'جهاز غير معروف';
  }

  String _sub(Map d) {
    final parts = <String>['${d['ip']}'];
    if ('${d['vendor'] ?? ''}'.isNotEmpty) parts.add('${d['vendor']}');
    return parts.join(' • ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('الأجهزة المتصلة بالراوتر'),
        actions: [
          if (!kIsWeb)
            IconButton(onPressed: _running ? null : _scan, icon: const Icon(Icons.refresh), tooltip: 'دوّر تاني'),
        ],
      ),
      body: kIsWeb
          ? _msg(Icons.phone_android, 'الخاصية دي في تطبيق أندرويد بس', 'المتصفح مابيسمحش بالبحث عن الأجهزة على الشبكة.')
          : _err == 'nowifi'
              ? _msg(Icons.wifi_off, 'اتصل بواي فاي البيت الأول', 'البحث بيشتغل على شبكة الواي فاي اللي الموبايل متوصل عليها.',
                  action: FilledButton(onPressed: _scan, child: const Text('جرّب تاني')))
              : _err == 'fail'
                  ? _msg(Icons.error_outline, 'مقدرتش أدوّر على الشبكة', 'حدّث التطبيق وجرّب تاني.')
                  : _list(),
    );
  }

  Widget _msg(IconData i, String t, String s, {Widget? action}) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(i, size: 56, color: AppConfig.textMuted),
            const SizedBox(height: 14),
            Text(t, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(s, style: const TextStyle(color: AppConfig.textMuted), textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 16), action],
          ]),
        ),
      );

  Widget _list() {
    final mine = _devs.where((d) => d['type'] == 'router' || d['type'] == 'me').toList()
      ..sort((a, b) => a['type'] == 'router' ? -1 : 1);
    final others = _devs.where((d) => d['type'] != 'router' && d['type'] != 'me').toList();
    final counts = <String, int>{};
    for (final d in others) {
      final t = '${d['type'] ?? ''}';
      final g = t == 'tablet' ? 'phone' : (t == 'router2' || t == 'printer' || t == 'camera' ? 'other' : (t.isEmpty ? 'unknown' : t));
      counts[g] = (counts[g] ?? 0) + 1;
    }
    return RefreshIndicator(
      onRefresh: () async {
        if (!_running) await _scan();
      },
      child: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        Container(
          margin: const EdgeInsets.all(14),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: const LinearGradient(colors: [AppConfig.primary, Color(0xFF7C3AED)]),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('الشبكة: ${_info['gateway'] ?? ''} • موبايلك ${_info['ip'] ?? ''}',
                style: const TextStyle(fontSize: 12.5, color: Colors.white70), textDirection: TextDirection.rtl),
            const SizedBox(height: 4),
            Text('${_devs.length} ${_devs.length > 10 || _devs.length < 3 ? 'جهاز' : 'أجهزة'}',
                style: const TextStyle(fontSize: 34, fontWeight: FontWeight.bold, color: Colors.white)),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              if ((counts['phone'] ?? 0) > 0) _chip('📱 ${counts['phone']} موبايل'),
              if ((counts['computer'] ?? 0) > 0) _chip('💻 ${counts['computer']} كمبيوتر'),
              if ((counts['tv'] ?? 0) > 0) _chip('📺 ${counts['tv']} شاشة'),
              if ((counts['other'] ?? 0) > 0) _chip('🔌 ${counts['other']} أجهزة تانية'),
              if ((counts['unknown'] ?? 0) > 0) _chip('❔ ${counts['unknown']} مش معروف'),
            ]),
            if (_running) ...[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: _total > 0 ? _scanned / _total : null,
                  minHeight: 6,
                  backgroundColor: Colors.white24,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              Text(_scanned < _total ? 'بيدوّر… $_scanned من $_total' : 'بيتعرّف على أسماء الأجهزة…',
                  style: const TextStyle(fontSize: 12.5, color: Colors.white70)),
            ],
          ]),
        ),
        if (mine.isNotEmpty) _section('الراوتر وجهازك'),
        for (final d in mine) _row(d),
        if (others.isNotEmpty) _section('أجهزة تانية على الشبكة'),
        for (final d in others) _row(d),
        if (!_running && others.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('مفيش أجهزة تانية ظاهرة على الشبكة دلوقتي', textAlign: TextAlign.center, style: TextStyle(color: AppConfig.textMuted)),
          ),
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 8, 18, 0),
          child: Text('بعض الأجهزة مابتعلنش عن اسمها، فبتظهر «جهاز غير معروف». تقدر تسمّيها بنفسك.',
              style: TextStyle(fontSize: 12, color: AppConfig.textMuted)),
        ),
      ]),
    );
  }

  Widget _chip(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(10)),
        child: Text(t, style: const TextStyle(fontSize: 12, color: Colors.white)),
      );

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
        child: Text(t, style: const TextStyle(color: AppConfig.textMuted, fontSize: 13)),
      );

  Widget _row(Map d) {
    final t = '${d['type'] ?? ''}';
    final isNew = _newKeys.contains(_key(d));
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: BoxDecoration(color: AppConfig.surface, borderRadius: BorderRadius.circular(14)),
      child: ListTile(
        onTap: () => _details(d),
        leading: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(color: AppConfig.surface2, borderRadius: BorderRadius.circular(12)),
          child: Icon(_typeIcon[t] ?? Icons.devices_other, color: AppConfig.accent),
        ),
        title: Text(_title(d), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(_sub(d), textDirection: TextDirection.ltr, textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12, color: AppConfig.textMuted)),
        trailing: t == 'router'
            ? _badge('الراوتر', const Color(0xFF34D399))
            : t == 'me'
                ? _badge('جهازك', AppConfig.accent)
                : isNew
                    ? _badge('جديد', const Color(0xFFF87171))
                    : null,
      ),
    );
  }

  Widget _badge(String t, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: c.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(8)),
        child: Text(t, style: TextStyle(color: c, fontSize: 11)),
      );

  String _date(int? ms) {
    if (ms == null) return '—';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int x) => x.toString().padLeft(2, '0');
    return '${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _details(Map d) async {
    final t = '${d['type'] ?? ''}';
    final via = ((d['via'] as List?) ?? []).where((v) => v != 'this').join(' • ');
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppConfig.background,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 70,
            height: 70,
            decoration: BoxDecoration(color: AppConfig.surface2, borderRadius: BorderRadius.circular(18)),
            child: Icon(_typeIcon[t] ?? Icons.devices_other, size: 36, color: AppConfig.accent),
          ),
          const SizedBox(height: 10),
          Text(_title(d), style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
          const SizedBox(height: 10),
          _kv('العنوان (IP)', '${d['ip']}'),
          if ('${d['vendor'] ?? ''}'.isNotEmpty) _kv('الشركة', '${d['vendor']}'),
          if ('${d['model'] ?? ''}'.isNotEmpty) _kv('الموديل', '${d['model']}'),
          _kv('النوع', _typeName[t] ?? 'مش معروف'),
          if ('${d['name'] ?? ''}'.isNotEmpty && _names[_key(d)] != null) _kv('اسمه على الشبكة', '${d['name']}'),
          if (via.isNotEmpty) _kv('اتعرف من', via),
          _kv('أول مرة اتشاف', _date(_first[_key(d)])),
          const SizedBox(height: 14),
          if (t != 'me')
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48), backgroundColor: AppConfig.primary),
              onPressed: () async {
                Navigator.pop(ctx);
                await _rename(d);
              },
              icon: const Icon(Icons.edit_outlined),
              label: const Text('سمّي الجهاز ده'),
            ),
          const SizedBox(height: 8),
          const Text('الاسم اللي هتكتبه بيتحفظ على موبايلك بس، وبيظهر بدل اسم الجهاز كل مرة.',
              style: TextStyle(fontSize: 12, color: AppConfig.textMuted), textAlign: TextAlign.center),
        ]),
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Text(k, style: const TextStyle(color: AppConfig.textMuted)),
          const Spacer(),
          Flexible(child: Text(v, textAlign: TextAlign.left, textDirection: TextDirection.ltr)),
        ]),
      );

  Future<void> _rename(Map d) async {
    final c = TextEditingController(text: _names[_key(d)] ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (x) => AlertDialog(
        title: const Text('اسم الجهاز'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: 'مثلًا: تليفزيون الصالة')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(x, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(x, true), child: const Text('حفظ')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      if (c.text.trim().isEmpty) {
        _names.remove(_key(d));
      } else {
        _names[_key(d)] = c.text.trim();
      }
    });
    await _p?.setString('lan_names_$_net', jsonEncode(_names));
  }
}
