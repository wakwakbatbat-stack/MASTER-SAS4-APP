import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/topup_api.dart';
import '../config.dart';

/// بيجيب رسائل المدير ويعرضها كنافذة تنبيه مرة واحدة بس.
/// أول ما العميل يقفلها بتتبلغ للسيرفر ومبتظهرش تاني، ومبتتخزنش في التطبيق.
class MessageWatcher with WidgetsBindingObserver {
  MessageWatcher._();
  static final MessageWatcher instance = MessageWatcher._();

  GlobalKey<NavigatorState>? _nav;
  Timer? _timer;
  bool _showing = false;
  bool _started = false;

  void start(GlobalKey<NavigatorState> nav) {
    if (!TopupApi.enabled || _started) return;
    _started = true;
    _nav = nav;
    WidgetsBinding.instance.addObserver(this);
    check();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => check());
  }

  void stop() {
    _timer?.cancel();
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _started = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) check();
  }

  Future<void> check() async {
    if (_showing) return;
    List<dynamic> list;
    try {
      list = await TopupApi.instance.messages();
    } catch (_) {
      return;
    }
    if (list.isEmpty) {
      _clearBadge();
      return;
    }
    _showing = true;
    try {
      for (final m in list) {
        if (m is! Map) continue;
        final ctx = _nav?.currentContext;
        if (ctx == null || !ctx.mounted) break;
        await _show(ctx, m);
        try {
          await TopupApi.instance.seen(m['id']);
        } catch (_) {}
      }
    } finally {
      _showing = false;
      _clearBadge();
    }
  }

  /// العميل شاف التنبيهات: نشيل الإشعار والرقم اللي على الأيقونة
  void _clearBadge() {
    const MethodChannel('master/native').invokeMethod('clearAlerts').catchError((_) => null);
  }

  Future<void> _show(BuildContext ctx, Map m) {
    final level = '${m['level']}';
    final (IconData icon, Color color, String fallbackTitle) = switch (level) {
      'maintenance' => (Icons.build_circle, Colors.orange.shade700, 'صيانة'),
      'warning' => (Icons.warning_amber_rounded, Colors.red.shade600, 'تنبيه'),
      _ => (Icons.campaign, AppConfig.primary, 'رسالة من الإدارة'),
    };
    final title = '${m['title'] ?? ''}'.trim().isEmpty ? fallbackTitle : '${m['title']}';
    return showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          icon: Icon(icon, color: color, size: 52),
          title: Text(title, textAlign: TextAlign.center),
          content: SingleChildScrollView(
            child: Text('${m['body']}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, height: 1.5)),
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: color),
              onPressed: () => Navigator.pop(c),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
  }
}
