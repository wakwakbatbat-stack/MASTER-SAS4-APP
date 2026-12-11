import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

class SmsPage extends StatefulWidget {
  const SmsPage({super.key});
  @override
  State<SmsPage> createState() => _SmsPageState();
}

class _SmsPageState extends State<SmsPage> {
  List<dynamic> _items = [];
  String? _error;
  bool _loading = true;
  int _queue = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _queue = await Api.queueLength();
    try {
      final list = await Api.list('/api/manager/sms');
      if (!mounted) return;
      setState(() {
        _items = list;
        _error = null;
        _loading = false;
      });
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _manual() async {
    final sender = TextEditingController(text: 'VF-Cash');
    final body = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('إضافة رسالة تحويل يدويًا'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: sender, decoration: const InputDecoration(labelText: 'المرسل')),
            const SizedBox(height: 10),
            TextField(
              controller: body,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(labelText: 'نص الرسالة (انسخها من الرسائل)'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('إرسال')),
        ],
      ),
    );
    if (ok != true || body.text.trim().isEmpty) return;
    try {
      final r = await Api.req('POST', '/api/manager/sms', {'sender': sender.text.trim(), 'body': body.text.trim()});
      if (!mounted) return;
      final st = r is Map ? r['status'] : null;
      snack(
          context,
          switch (st) {
            'matched' => 'تمت المطابقة وإضافة الرصيد',
            'unmatched' => 'اتقرت الرسالة، بس مفيش طلب مطابق لسه',
            'duplicate' => 'الرسالة دي اتبعتت قبل كده',
            _ => 'الرسالة متقريتش كتحويل وارد — راجع القوالب',
          },
          error: st != 'matched' && st != 'unmatched');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Color _color(String? s) => switch (s) {
        'matched' => Colors.green,
        'unmatched' => Colors.orange,
        'duplicate' => Colors.blueGrey,
        _ => Colors.grey,
      };

  String _label(String? s) => switch (s) {
        'matched' => 'اتطابقت',
        'unmatched' => 'مستنية طلب',
        'duplicate' => 'مكررة',
        _ => 'متجاهلة',
      };

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null && _items.isEmpty) {
      body = ErrorBox(_error!, _load);
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 90), children: [
          if (_queue > 0)
            CardBox(
              child: Row(children: [
                const Icon(Icons.schedule_send, color: Colors.orange),
                const SizedBox(width: 10),
                Expanded(child: Text('$_queue رسالة متأجلة (كان مفيش نت)')),
                TextButton(
                  onPressed: () async {
                    await Api.flushQueue();
                    _load();
                  },
                  child: const Text('إرسال الآن'),
                ),
              ]),
            ),
          if (_items.isEmpty)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: Text('لسه موصلش رسائل تحويل'))),
          ..._items.map((e) {
            final s = e as Map;
            return CardBox(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(
                    child: Text(
                      s['amount'] != null ? '${money(s['amount'])}  •  ${s['phone'] ?? ''}' : '${s['sender']}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  Pill(_label(s['status'] as String?), _color(s['status'] as String?)),
                ]),
                const SizedBox(height: 6),
                Text('${s['body']}', style: TextStyle(color: Colors.grey.shade800, fontSize: 13)),
                const SizedBox(height: 4),
                Text(
                  '${s['sender']}  •  ${s['received']}${s['request_id'] != null ? '  •  طلب #${s['request_id']}' : ''}',
                  style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
                ),
              ]),
            );
          }),
        ]),
      );
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _manual,
        icon: const Icon(Icons.add),
        label: const Text('رسالة يدوي'),
      ),
    );
  }
}
