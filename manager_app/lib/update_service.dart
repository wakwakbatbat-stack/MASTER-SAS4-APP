import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'api.dart';
import 'main.dart';

/// تحديث برنامج المدير من السيرفر (زي برنامج العميل): بيسأل عن نسخة أحدث، ينزّلها، ويطلب «تثبيت».
/// (أندرويد مش بيسمح بالتثبيت من غير موافقة صاحب الموبايل)
class ManagerUpdate {
  static const _ch = MethodChannel('manager/native');
  static bool _checking = false;
  static DateTime? _last;

  static Future<void> check(BuildContext context, {bool manual = false}) async {
    if (_checking) return;
    if (!manual && _last != null && DateTime.now().difference(_last!) < const Duration(hours: 3)) return;
    _checking = true;
    _last = DateTime.now();
    try {
      final info = await _ch.invokeMapMethod<String, dynamic>('appInfo');
      final latest = await Api.req('GET', '/api/app/latest?app=manager') as Map;
      if (info == null || latest['available'] != true) {
        if (manual && context.mounted) snack(context, 'مفيش نسخة متنشورة على السيرفر');
        return;
      }
      if (latest['package'] != null && latest['package'] != info['package']) return;
      final remote = (latest['version_code'] as num?)?.toInt() ?? 0;
      final local = (info['versionCode'] as num?)?.toInt() ?? 0;
      if (remote <= local) {
        if (manual && context.mounted) snack(context, 'عندك آخر نسخة ✓ (${info['versionName']})');
        return;
      }
      final base = Resolver.current ?? await Resolver.resolve();
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: latest['force'] != true,
        builder: (_) => _UpdateDialog(release: latest, url: '$base${latest['url']}', local: '${info['versionName']}'),
      );
    } catch (_) {
      if (manual && context.mounted) snack(context, 'مقدرتش أتأكد من التحديث', error: true);
    } finally {
      _checking = false;
    }
  }
}

class _UpdateDialog extends StatefulWidget {
  final Map release;
  final String url;
  final String local;
  const _UpdateDialog({required this.release, required this.url, required this.local});
  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> with WidgetsBindingObserver {
  double? _progress;
  bool _busy = false;
  bool _needPermission = false;
  String? _file;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _needPermission && _file != null) _install();
  }

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _error = null;
      _progress = 0;
    });
    final client = http.Client();
    try {
      final dir = await ManagerUpdate._ch.invokeMethod<String>('updatesDir');
      final path = '$dir/manager_update.apk';
      final res = await client.send(http.Request('GET', Uri.parse(widget.url)));
      if (res.statusCode != 200) throw Exception('(${res.statusCode})');
      final total = res.contentLength ?? (widget.release['size'] as num?)?.toInt() ?? 0;
      final sink = File(path).openWrite();
      var got = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0 && mounted) setState(() => _progress = got / total);
      }
      await sink.close();
      final size = (widget.release['size'] as num?)?.toInt();
      if (size != null && size > 0 && got != size) throw Exception('ناقص');
      _file = path;
      await _install();
    } catch (e) {
      if (mounted) setState(() => _error = 'فشل تحميل التحديث — اتأكد من النت وجرّب تاني');
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install() async {
    final can = await ManagerUpdate._ch.invokeMethod<bool>('canInstall') ?? false;
    if (!can) {
      setState(() => _needPermission = true);
      return;
    }
    _needPermission = false;
    await ManagerUpdate._ch.invokeMethod('installApk', {'path': _file});
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release;
    final notes = '${r['notes'] ?? ''}'.trim();
    return AlertDialog(
      title: const Text('تحديث جديد لبرنامج المدير'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('النسخة الجديدة: ${r['version_name'] ?? ''}\nعندك: ${widget.local}'),
        if (notes.isNotEmpty) ...[const SizedBox(height: 8), Text(notes, style: const TextStyle(fontSize: 13))],
        if (_busy) ...[const SizedBox(height: 12), LinearProgressIndicator(value: _progress)],
        if (_needPermission) ...[
          const SizedBox(height: 10),
          const Text('لازم تسمح لبرنامج المدير يسطّب تحديثات — دوس «السماح» وارجع.', style: TextStyle(color: kStYellow)),
        ],
        if (_error != null) ...[const SizedBox(height: 10), Text(_error!, style: const TextStyle(color: kStRed))],
      ]),
      actions: [
        if (r['force'] != true) TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('بعدين')),
        if (_needPermission)
          TextButton(onPressed: () => ManagerUpdate._ch.invokeMethod('openInstallSettings'), child: const Text('السماح'))
        else
          FilledButton(onPressed: _busy ? null : (_file != null ? _install : _download), child: Text(_file != null ? 'تثبيت' : 'نزّل وسطّب')),
      ],
    );
  }
}
