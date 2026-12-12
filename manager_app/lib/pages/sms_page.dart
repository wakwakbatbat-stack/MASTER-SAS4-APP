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

  /// تجربة: لصق نص إشعار والتحليل الذكي يقراه
  Future<void> _manual() async {
    var method = 'vodafone';
    final body = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('تجربة إشعار يدويًا'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'vodafone', label: Text('فودافون كاش')),
                  ButtonSegment(value: 'instapay', label: Text('إنستاباي')),
                ],
                selected: {method},
                onSelectionChanged: (v) => set(() => method = v.first),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: body,
                minLines: 4,
                maxLines: 8,
                decoration: const InputDecoration(labelText: 'نص الإشعار'),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('تحليل')),
          ],
        ),
      ),
    );
    if (ok != true || body.text.trim().isEmpty) return;
    try {
      final r = await Api.req('POST', '/api/manager/notification',
          {'method': method, 'app_name': 'يدوي', 'package': 'manual', 'text': body.text.trim()});
      if (!mounted) return;
      final st = r is Map ? r['status'] : null;
      final a = r is Map ? (r['analysis'] as Map? ?? {}) : {};
      final conf = ((a['confidence'] as num?) ?? 0) * 100;
      snack(
          context,
          switch (st) {
            'matched' => 'تمت المطابقة وإضافة الرصيد',
            'review' => 'اتحول طلب للمراجعة (ثقة ${conf.toStringAsFixed(0)}%)',
            'unmatched' || 'uncertain' => 'المبلغ ${a['amount']} — ثقة ${conf.toStringAsFixed(0)}% — مفيش طلب مطابق لسه',
            'duplicate' => 'الإشعار ده اتبعت قبل كده',
            _ => 'الإشعار متقريش كتحويل وارد',
          },
          error: st == 'ignored' || st == null);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Future<void> _undoNotTransfer(Map s) async {
    try {
      final r = await Api.req('POST', '/api/manager/notifications/${s['id']}/undo-not-transfer') as Map;
      if (mounted) {
        snack(context, r['request_id'] != null ? 'رجع واتطابق مع طلب #${r['request_id']}' : 'رجع للمراجعة — هيتطابق لو فيه طلب بنفس المبلغ');
      }
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Future<void> _delete(Map s) async {
    try {
      await Api.req('DELETE', '/api/manager/notifications/${s['id']}');
      if (mounted) snack(context, 'تم المسح');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Future<void> _purge() async {
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text('مسح من القائمة', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            ListTile(
              leading: const Icon(Icons.call_received, color: Colors.orange),
              title: const Text('التحويلات اللي جت من غير طلب'),
              onTap: () => Navigator.pop(c, 'unmatched'),
            ),
            ListTile(
              leading: const Icon(Icons.block, color: Colors.grey),
              title: const Text('المتجاهلة والمتكررة'),
              onTap: () => Navigator.pop(c, 'ignored'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_sweep_outlined, color: Colors.red),
              title: const Text('كل اللي متأكدش بطلب'),
              subtitle: const Text('الإشعارات اللي اتأكد بيها طلب بتفضل', style: TextStyle(fontSize: 12)),
              onTap: () => Navigator.pop(c, 'all'),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
    if (kind == null) return;
    try {
      final r = await Api.req('POST', '/api/manager/notifications/purge?kind=$kind') as Map;
      if (mounted) snack(context, 'اتمسح ${r['deleted'] ?? 0} إشعار');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Future<void> _notTransfer(Map s) async {
    try {
      await Api.req('POST', '/api/manager/notifications/${s['id']}/not-transfer');
      if (mounted) snack(context, 'تمام — التحليل اتعلم إن الشكل ده مش تحويل');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Color _color(String? s) => switch (s) {
        'matched' => Colors.green,
        'review' => Colors.purpleAccent,
        'unmatched' => Colors.orange,
        'uncertain' => Colors.amber,
        'duplicate' => Colors.blueGrey,
        _ => Colors.grey,
      };

  String _label(String? s) => switch (s) {
        'matched' => 'اتأكد',
        'review' => 'مراجعة',
        'unmatched' => 'مستني طلب',
        'uncertain' => 'مش متأكد',
        'duplicate' => 'مكرر',
        _ => 'متجاهل',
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
                Expanded(child: Text('$_queue إشعار متأجل (كان مفيش نت)')),
                TextButton(
                  onPressed: () async {
                    await Api.flushQueue();
                    _load();
                  },
                  child: const Text('إرسال الآن'),
                ),
              ]),
            ),
          if (_items.any((e) => e is Map && e['status'] != 'matched'))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: OutlinedButton.icon(
                onPressed: _purge,
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('مسح التحويلات اللي من غير طلب'),
              ),
            ),
          if (_items.isEmpty)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: Text('لسه موصلش إشعارات تحويل — اختار البرامج من الإعدادات'))),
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
                Text('${s['body']}', style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 4),
                Row(children: [
                  Expanded(
                    child: Text(
                      '${s['sender']}  •  ${s['received']}'
                      '${s['confidence'] != null ? '  •  ثقة ${(((s['confidence'] as num?) ?? 0) * 100).toStringAsFixed(0)}%' : ''}'
                      '${s['request_id'] != null ? '  •  طلب #${s['request_id']}' : ''}',
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ),
                  if (s['source'] == 'notification' && ['unmatched', 'uncertain', 'review'].contains(s['status']))
                    TextButton(onPressed: () => _notTransfer(s), child: const Text('مش تحويل')),
                  if (s['status'] != 'matched')
                    IconButton(
                      onPressed: () => _delete(s),
                      icon: const Icon(Icons.delete_outline, size: 20),
                      tooltip: 'مسح',
                      visualDensity: VisualDensity.compact,
                    ),
                  if (s['source'] == 'notification' && s['status'] == 'ignored' && '${s['note'] ?? ''}'.contains('مش تحويل'))
                    TextButton.icon(
                      onPressed: () => _undoNotTransfer(s),
                      icon: const Icon(Icons.undo, size: 16),
                      label: const Text('رجوع'),
                    ),
                ]),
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
        label: const Text('تجربة إشعار'),
      ),
    );
  }
}
