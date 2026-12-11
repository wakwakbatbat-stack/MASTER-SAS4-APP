import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../api/topup_api.dart';
import '../config.dart';
import '../utils/data.dart';

/// التحديث التلقائي: بيسأل السيرفر عن نسخة أحدث، ينزّلها، ويطلب من العميل يدوس "تثبيت".
/// (أندرويد مش بيسمح بالتثبيت من غير موافقة صاحب الموبايل)
class UpdateService {
  static const _ch = MethodChannel('master/native');
  static bool _checking = false;

  static Future<void> check(BuildContext context) async {
    if (!TopupApi.enabled || _checking) return;
    _checking = true;
    try {
      final info = await _ch.invokeMapMethod<String, dynamic>('appInfo');
      final latest = await TopupApi.instance.latestRelease();
      if (info == null || latest['available'] != true) return;
      if (latest['package'] != null && latest['package'] != info['package']) return;
      final remote = (latest['version_code'] as num?)?.toInt() ?? 0;
      final local = (info['versionCode'] as num?)?.toInt() ?? 0;
      if (remote <= local) return;
      final url = TopupApi.instance.absoluteUrl('${latest['url']}');
      if (url == null || !context.mounted) return;
      final force = latest['force'] == true;
      await showDialog<void>(
        context: context,
        barrierDismissible: !force,
        builder: (_) => _UpdateDialog(release: latest, url: url, force: force),
      );
    } catch (_) {
      // التحديث مش لازم يوقف التطبيق
    } finally {
      _checking = false;
    }
  }
}

class _UpdateDialog extends StatefulWidget {
  final Map<String, dynamic> release;
  final String url;
  final bool force;
  const _UpdateDialog({required this.release, required this.url, required this.force});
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

  // رجع من إعدادات "السماح بالتثبيت"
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
      final dir = await UpdateService._ch.invokeMethod<String>('updatesDir');
      final path = '$dir/master_update.apk';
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
      final expected = widget.release['sha256']?.toString();
      if (expected != null && expected.isNotEmpty) {
        final digest = sha256.convert(await File(path).readAsBytes()).toString();
        if (digest != expected) throw Exception('الملف اتنزل ناقص، جرّب تاني');
      }
      _file = path;
      await _install();
    } catch (e) {
      if (mounted) setState(() => _error = 'فشل التحميل: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install() async {
    final can = await UpdateService._ch.invokeMethod<bool>('canInstall') ?? false;
    if (!can) {
      setState(() => _needPermission = true);
      return;
    }
    setState(() => _needPermission = false);
    await UpdateService._ch.invokeMethod('installApk', {'path': _file});
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release;
    final notes = '${r['notes'] ?? ''}'.trim();
    return PopScope(
      canPop: !widget.force,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          icon: const Icon(Icons.system_update, size: 48, color: AppConfig.primary),
          title: Text(widget.force ? 'تحديث مطلوب' : 'فيه تحديث جديد'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('النسخة ${r['version_name']}  •  ${fmtBytes(r['size'])}', textAlign: TextAlign.center),
              if (notes.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(notes, textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade700)),
              ],
              if (widget.force)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text('لازم تحدّث عشان تكمّل استخدام التطبيق.', textAlign: TextAlign.center),
                ),
              if (_progress != null && _busy) ...[
                const SizedBox(height: 14),
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 4),
                Text('${((_progress ?? 0) * 100).toStringAsFixed(0)}%', textAlign: TextAlign.center),
              ],
              if (_needPermission)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text('محتاج تسمح للتطبيق بتثبيت التحديثات مرة واحدة: دوس "السماح"، فعّل الاختيار، وارجع.',
                      textAlign: TextAlign.center),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: Colors.red.shade700)),
                ),
            ]),
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            if (!widget.force && !_busy)
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('لاحقًا')),
            if (_needPermission)
              FilledButton(
                onPressed: () => UpdateService._ch.invokeMethod('openInstallSettings'),
                child: const Text('السماح'),
              )
            else
              FilledButton(
                onPressed: _busy ? null : (_file != null ? _install : _download),
                child: Text(_busy ? 'جاري التحميل...' : (_file != null ? 'تثبيت' : 'تحديث الآن')),
              ),
          ],
        ),
      ),
    );
  }
}
