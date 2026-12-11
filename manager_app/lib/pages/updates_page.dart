import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// تحديثات تطبيق العميل: النسخة المنشورة + فتح لوحة رفع التحديث
class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key});
  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  Map? _client;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/app/releases') as Map;
      if (mounted) {
        setState(() {
          _client = r['client'] as Map?;
          _loading = false;
          _error = null;
        });
      }
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _openPanel() async {
    try {
      final base = Resolver.current ?? await Resolver.resolve();
      await Native.openUrl('$base/panel');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('تحديثات تطبيق العميل')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
                CardBox(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const Text('النسخة المنشورة دلوقتي', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    if (_error != null)
                      Text(_error!, style: TextStyle(color: Colors.red.shade700))
                    else if (_client == null)
                      const Text('مفيش تحديث منشور لسه')
                    else ...[
                      Row(children: [
                        Expanded(
                          child: Text('نسخة ${_client!['version_name']} (${_client!['version_code']})',
                              style: const TextStyle(fontSize: 16)),
                        ),
                        Pill(_client!['force'] == true ? 'إجباري' : 'اختياري',
                            _client!['force'] == true ? Colors.red : kAccent),
                      ]),
                      Text('اتنشر: ${_client!['uploaded'] ?? '-'}', style: TextStyle(color: Colors.grey.shade600)),
                      if ('${_client!['notes'] ?? ''}'.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text('${_client!['notes']}'),
                      ],
                    ],
                  ]),
                ),
                CardBox(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const Text('نشر تحديث جديد', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text(
                      '1) نزّل Master-APK من GitHub (Actions ← آخر build ← Artifacts) وفكّه.\n'
                      '2) افتح لوحة التحديثات، واختار الملف، واكتب الجديد، وارفع.\n'
                      '3) العملاء هيظهرلهم التحديث أول ما يفتحوا التطبيق.',
                      style: TextStyle(color: Colors.grey.shade800, height: 1.6),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _openPanel,
                      icon: const Icon(Icons.open_in_browser),
                      label: const Text('فتح لوحة التحديثات'),
                    ),
                  ]),
                ),
              ]),
            ),
    );
  }
}
