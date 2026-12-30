import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

class RequestsPage extends StatefulWidget {
  const RequestsPage({super.key});
  @override
  State<RequestsPage> createState() => _RequestsPageState();
}

class _RequestsPageState extends State<RequestsPage> {
  List<dynamic> _items = [];
  String? _error;
  bool _loading = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    try {
      final list = await Api.list('/api/manager/requests');
      if (!mounted) return;
      setState(() {
        _items = list;
        _error = null;
        _loading = false;
      });
    } on ApiError catch (e) {
      if (!mounted) return;
      if (!silent || _items.isEmpty) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _approve(Map r) async {
    final ctrl = TextEditingController(text: '${r['amount']}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('إضافة الرصيد'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (r['has_proof'] == true) SizedBox(width: 300, child: ProofThumb(id: r['id'], height: 220)),
          Text('${r['customer_name'] ?? r['username']} — ${money(r['amount'])}\nاتأكد إن التحويل وصلك فعلًا من ${r['sender']} قبل ما توافق.'),
          const SizedBox(height: 12),
          TextField(
            controller: ctrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'المبلغ'),
          ),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('إضافة')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.req('POST', '/api/manager/requests/${r['id']}/approve', {'amount': double.tryParse(ctrl.text)});
      if (mounted) snack(context, 'تمت إضافة الرصيد');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  /// طلب اتضاف تلقائي بعد رفع الصورة: سليمة أو مشبوهة
  Future<void> _verdict(Map r, String v) async {
    bool withdraw = true, disable = false;
    if (v == 'suspect') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => StatefulBuilder(
          builder: (c, set) => AlertDialog(
            title: const Text('عملية مشبوهة'),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              if (r['has_proof'] == true) SizedBox(width: 300, child: ProofThumb(id: r['id'], height: 200)),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: withdraw,
                onChanged: (x) => set(() => withdraw = x == true),
                title: Text('اسحب ${money(r['amount'])} من رصيد ${r['username']}'),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: disable,
                onChanged: (x) => set(() => disable = x == true),
                title: const Text('وقّف المشترك'),
              ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.red),
                onPressed: () => Navigator.pop(c, true),
                child: const Text('تأكيد'),
              ),
            ],
          ),
        ),
      );
      if (ok != true) return;
    }
    try {
      await Api.req('POST', '/api/manager/requests/${r['id']}/verdict', {'verdict': v, 'withdraw': withdraw, 'disable': disable});
      if (mounted) snack(context, v == 'ok' ? 'تمام — العملية سليمة' : 'اتسجلت مشبوهة');
      _load();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _reject(Map r) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('رفض الطلب'),
        content: TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'السبب (اختياري)')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('رفض'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.req('POST', '/api/manager/requests/${r['id']}/reject', {'note': ctrl.text});
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Color _color(String s) => switch (s) {
        'completed' => Colors.green,
        'review' => Colors.blue,
        'awaiting_proof' => Colors.deepOrange,
        'pending' => Colors.orange,
        'failed' => Colors.red,
        'rejected' => Colors.red.shade300,
        _ => Colors.grey,
      };

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _items.isEmpty) return ErrorBox(_error!, _load);
    final pending = _items.where((r) => r['status'] == 'pending' || r['status'] == 'awaiting_proof').length;
    final failed = _items.where((r) => r['status'] == 'failed' || r['status'] == 'review' || r['needs_review'] == true).length;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
        CardBox(
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            _stat('في الانتظار', '$pending', Colors.orange),
            _stat('محتاج تدخل', '$failed', Colors.red),
            _stat('الكل', '${_items.length}', kPrimary),
          ]),
        ),
        if (_items.any((r) => ['expired', 'cancelled', 'rejected', 'awaiting_proof'].contains(r['status'])))
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: OutlinedButton.icon(
              onPressed: _purge,
              icon: const Icon(Icons.delete_sweep_outlined),
              label: const Text('مسح الطلبات المنتهية والملغية'),
            ),
          ),
        if (_items.isEmpty)
          const Padding(padding: EdgeInsets.all(40), child: Center(child: Text('مفيش طلبات لسه'))),
        ..._items.map((e) => _card(e as Map)),
      ]),
    );
  }

  static const _deletable = ['pending', 'awaiting_proof', 'expired', 'cancelled', 'rejected'];

  Future<void> _delete(Map r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('مسح الطلب'),
        content: Text('هيتمسح طلب ${r['username']} بمبلغ ${money(r['amount'])} نهائيًا. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('مسح')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.req('DELETE', '/api/manager/requests/${r['id']}');
      if (mounted) snack(context, 'تم مسح الطلب');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Future<void> _purge() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('مسح الطلبات المنتهية'),
        content: const Text('هيتمسح كل طلب انتهت مدته أو اتلغى أو اترفض، والطلبات اللي مترفعلهاش صورة بعد ما وقتها خلص. '
            'الطلبات اللي تمت أو اللي قيد المراجعة مش هتتمسح.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('امسح')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await Api.req('POST', '/api/manager/requests/purge') as Map;
      if (mounted) snack(context, 'اتمسح ${r['deleted'] ?? 0} طلب');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  Widget _stat(String label, String v, Color c) => Column(children: [
        Text(v, style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: c)),
        Text(label, style: const TextStyle(fontSize: 12)),
      ]);

  Widget _card(Map r) {
    final s = r['status']?.toString() ?? '';
    final actionable = s == 'pending' || s == 'failed' || s == 'review' || s == 'awaiting_proof';
    final customer = [
      if ((r['customer_name'] ?? '').toString().isNotEmpty) '${r['customer_name']}',
      if ((r['customer_phone'] ?? '').toString().isNotEmpty) '${r['customer_phone']}',
    ].join('  •  ');
    return CardBox(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text('${r['username']}  •  ${money(r['amount'])}',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          ),
          Pill(r['status_name']?.toString() ?? s, _color(s)),
          if (_deletable.contains(s))
            IconButton(
              onPressed: () => _delete(r),
              icon: const Icon(Icons.delete_outline, size: 20),
              tooltip: 'مسح الطلب',
              visualDensity: VisualDensity.compact,
            ),
        ]),
        const SizedBox(height: 6),
        if (customer.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(children: [
              const Icon(Icons.person_outline, size: 16),
              const SizedBox(width: 4),
              Expanded(child: Text(customer, style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
          ),
        Text('${r['method_name']} من ${r['sender']}', style: TextStyle(color: kMuted)),
        if (r['has_proof'] == true) ProofThumb(id: r['id']),
        if (r['has_proof'] == true && '${r['proof_ocr'] ?? ''}'.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: (r['proof_verified'] == true
                      ? Colors.green
                      : r['proof_verified'] == false
                          ? Colors.red
                          : Colors.grey)
                  .withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(
                r['proof_verified'] == true
                    ? Icons.verified
                    : r['proof_verified'] == false
                        ? Icons.gpp_bad
                        : Icons.help_outline,
                size: 16,
                color: r['proof_verified'] == true
                    ? Colors.green
                    : r['proof_verified'] == false
                        ? Colors.red
                        : kMuted,
              ),
              const SizedBox(width: 6),
              Expanded(
                  child: Text(
                '${r['proof_verified'] == true ? 'صورة مؤكدة — ' : r['proof_verified'] == false ? 'غير مؤكدة — ' : ''}${r['proof_ocr']}',
                style: const TextStyle(fontSize: 12),
              )),
            ]),
          ),
        if (r['evidence'] is Map)
          Container(
            margin: const EdgeInsets.symmetric(vertical: 6),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: kSurface2, borderRadius: BorderRadius.circular(10)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.notifications_active_outlined, size: 16, color: kAccent),
                const SizedBox(width: 4),
                Expanded(child: Text('إشعار ${r['evidence']['app'] ?? ''}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))),
                if (r['evidence']['confidence'] != null)
                  Text('ثقة ${(((r['evidence']['confidence'] as num?) ?? 0) * 100).toStringAsFixed(0)}%',
                      style: const TextStyle(fontSize: 11, color: kMuted)),
              ]),
              const SizedBox(height: 4),
              Text('${r['evidence']['text']}', style: const TextStyle(fontSize: 13)),
            ]),
          ),
        if (s == 'review' && (r['note'] ?? '').toString().isNotEmpty)
          Text('${r['note']}', style: TextStyle(color: Colors.purple.shade200, fontSize: 12)),
        Text('#${r['id']}  •  ${r['created']}', style: TextStyle(color: kMuted, fontSize: 12)),
        if ((r['note'] ?? '').toString().isNotEmpty && s == 'failed')
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('${r['note']}', style: TextStyle(color: Colors.red.shade700, fontSize: 12)),
          ),
        if (r['auto_credited'] == true)
          Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: (r['needs_review'] == true ? Colors.orange : (r['verdict'] == 'suspect' ? Colors.red : Colors.green)).withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(
                switch (r['verdict']) {
                  'ok' => '✅ اتضاف تلقائي بعد الصورة — راجعتها: سليمة',
                  'suspect' => '⚠️ اتضاف تلقائي بعد الصورة — راجعتها: مشبوهة',
                  _ => '⏱ اتضاف تلقائي بعد رفع الصورة — محتاج مراجعتك',
                },
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              if (r['verdict'] == 'suspect' && (r['note'] ?? '').toString().contains('مشبوهة'))
                Text('${r['note']}'.split('|').last.trim(), style: const TextStyle(fontSize: 12)),
              if (r['needs_review'] == true) ...[
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _verdict(r, 'ok'),
                      icon: const Icon(Icons.verified, size: 18),
                      label: const Text('سليمة'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                      onPressed: () => _verdict(r, 'suspect'),
                      icon: const Icon(Icons.report_gmailerrorred, size: 18),
                      label: const Text('مشبوهة'),
                    ),
                  ),
                ]),
              ],
            ]),
          ),
        if (actionable) ...[
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () => _approve(r),
                icon: const Icon(Icons.check, size: 18),
                label: Text(switch (s) {
                  'failed' => 'إعادة الإضافة',
                  'review' => 'موافقة وإضافة الرصيد',
                  _ => 'إضافة يدويًا',
                }),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(onPressed: () => _reject(r), child: const Text('رفض')),
          ]),
        ],
      ]),
    );
  }
}


/// صورة التحويل اللي رفعها العميل — دوس عليها تتكبر
class ProofThumb extends StatefulWidget {
  final dynamic id;
  final double height;
  const ProofThumb({super.key, required this.id, this.height = 140});
  @override
  State<ProofThumb> createState() => _ProofThumbState();
}

class _ProofThumbState extends State<ProofThumb> {
  static final Map<String, Future<Uint8List>> _cache = {};
  late final Future<Uint8List> _f =
      _cache.putIfAbsent('${widget.id}', () => Api.bytes('/api/manager/requests/${widget.id}/proof'));

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: FutureBuilder<Uint8List>(
        future: _f,
        builder: (c, snap) {
          if (snap.hasError) return Text('تعذر تحميل الصورة', style: TextStyle(color: Colors.red.shade700));
          if (!snap.hasData) {
            return SizedBox(height: widget.height, child: const Center(child: CircularProgressIndicator()));
          }
          return GestureDetector(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => Scaffold(
                backgroundColor: Colors.black,
                appBar: AppBar(title: const Text('صورة التحويل')),
                body: InteractiveViewer(maxScale: 5, child: Center(child: Image.memory(snap.data!))),
              ),
            )),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(snap.data!, height: widget.height, width: double.infinity, fit: BoxFit.cover),
            ),
          );
        },
      ),
    );
  }
}
