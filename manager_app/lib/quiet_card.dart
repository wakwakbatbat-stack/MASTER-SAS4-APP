import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'main.dart';

/// «إغلاق تام» للموبايل ده — لموبايل المراجعة (موبايل تاني هو اللي بيستقبل الإشعارات).
class QuietCard extends StatefulWidget {
  const QuietCard({super.key});
  @override
  State<QuietCard> createState() => _QuietCardState();
}

class _QuietCardState extends State<QuietCard> {
  static const _ch = MethodChannel('manager/native');
  bool _on = false;

  @override
  void initState() {
    super.initState();
    _ch.invokeMethod<bool>('quietOn').then((v) {
      if (mounted) setState(() => _on = v ?? false);
    }).catchError((_) {});
  }

  Future<void> _shutdown() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('إغلاق البرنامج تمامًا؟'),
        content: const Text('على الموبايل ده بس هيتقفل:\n'
            '• قراية إشعارات المحافظ (التحويلات)\n'
            '• المراقبة في الخلفية وكل الإشعارات والتنبيهات\n'
            '• موبايل الشحن وقراية OTP البنك\n\n'
            'ومش هيرجع لوحده ولا بعد ريستارت. تقدر تفتح البرنامج تراجع عادي، ولما تحب ترجّعه دوس «رجّع التشغيل».\n\n'
            '⚠️ اتأكد إن الموبايل التاني هو اللي بيستقبل الإشعارات.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لأ')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kStRed),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('اقفل تمامًا'),
          ),
        ],
      ),
    );
    if (ok == true) await _ch.invokeMethod('quietShutdown');
  }

  Future<void> _resume() async {
    await _ch.invokeMethod('quietResume');
    if (!mounted) return;
    setState(() => _on = false);
    snack(context, 'البرنامج رجع يشتغل على الموبايل ده ✓ — اتأكد من «فحص قراءة الإشعارات»');
  }

  @override
  Widget build(BuildContext context) {
    return CardBox(
      borderColor: (_on ? kStYellow : kStRed).withValues(alpha: 0.5),
      child: _on
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.visibility_outlined, color: kStYellow),
                title: Text('وضع المراجعة', style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('الإشعارات والخدمات الخلفية مقفولة على الموبايل ده — البرنامج شغال للمراجعة بس'),
              ),
              FilledButton.icon(onPressed: _resume, icon: const Icon(Icons.play_arrow), label: const Text('رجّع التشغيل')),
            ])
          : ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.power_settings_new, color: kStRed),
              title: const Text('إغلاق البرنامج تمامًا', style: TextStyle(fontWeight: FontWeight.bold)),
              subtitle: const Text('يقفل البرنامج والإشعارات والخدمات الخلفية على الموبايل ده (لموبايل المراجعة)'),
              trailing: const Icon(Icons.chevron_left),
              onTap: _shutdown,
            ),
    );
  }
}
