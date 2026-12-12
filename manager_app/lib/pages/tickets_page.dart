import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// تذاكر الدعم من المشتركين — نفس صفحة Tickets في لوحة SAS
class TicketsPage extends StatefulWidget {
  const TicketsPage({super.key});
  @override
  State<TicketsPage> createState() => _TicketsPageState();
}

class _TicketsPageState extends State<TicketsPage> {
  List<Map> _items = [];
  bool _loading = true;
  String? _error;
  String _filter = 'open'; // open | closed | all

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _items = (await Api.list('/api/manager/tickets${refresh ? '?refresh=true' : ''}')).whereType<Map>().toList();
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final list = _items.where((t) => switch (_filter) {
          'open' => t['closed'] != true,
          'closed' => t['closed'] == true,
          _ => true,
        }).toList();
    final open = _items.where((t) => t['closed'] != true).length;
    return Scaffold(
      appBar: AppBar(title: const Text('تذاكر الدعم')),
      body: RefreshIndicator(
        onRefresh: () => _load(refresh: true),
        child: ListView(padding: const EdgeInsets.only(top: 10, bottom: 24), children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Row(children: [
              for (final (f, l) in [('open', 'مفتوحة ($open)'), ('closed', 'مقفولة'), ('all', 'الكل')])
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: ChoiceChip(label: Text(l), selected: _filter == f, onSelected: (_) => setState(() => _filter = f)),
                ),
            ]),
          ),
          if (_loading && _items.isEmpty)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
          else if (_error != null && _items.isEmpty)
            ErrorBox(_error!, () => _load(refresh: true))
          else if (list.isEmpty)
            const Padding(
              padding: EdgeInsets.all(40),
              child: Text('مفيش تذاكر', textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
            )
          else
            for (final t in list) _tile(t),
        ]),
      ),
    );
  }

  Widget _tile(Map t) {
    final closed = t['closed'] == true;
    final c = closed ? (t['solved'] == true ? kStGreen : kMuted) : kStYellow;
    final st = closed ? (t['solved'] == true ? 'اتحلت' : 'مقفولة') : 'مفتوحة';
    return CardBox(
      child: InkWell(
        onTap: () async {
          final changed = await Navigator.of(context)
              .push<bool>(MaterialPageRoute(builder: (_) => TicketThreadPage(ticket: t)));
          if (changed == true) _load(refresh: true);
        },
        child: Row(children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: c.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
            child: Icon(closed ? Icons.check_circle_outline : Icons.support_agent, color: c),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                if (t['unread'] == true) ...[
                  Container(width: 9, height: 9, decoration: const BoxDecoration(color: Colors.redAccent, shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                ],
                Expanded(child: Text('${t['subject'] ?? 'تذكرة'}', style: const TextStyle(fontWeight: FontWeight.bold))),
              ]),
              if (t['unread'] == true) const Text('رسالة جديدة', style: TextStyle(color: Colors.redAccent, fontSize: 11)),
              Text('${t['username']}', textDirection: TextDirection.ltr, style: const TextStyle(color: kMuted, fontSize: 12)),
              Text('${t['created_at'] ?? ''}', textDirection: TextDirection.ltr, style: const TextStyle(color: kMuted, fontSize: 11)),
            ]),
          ),
          Pill(st, c),
        ]),
      ),
    );
  }
}

/// محادثة التذكرة + الرد + القفل
class TicketThreadPage extends StatefulWidget {
  final Map ticket;
  const TicketThreadPage({super.key, required this.ticket});
  @override
  State<TicketThreadPage> createState() => _TicketThreadPageState();
}

class _TicketThreadPageState extends State<TicketThreadPage> {
  List _msgs = [];
  Map _data = {};
  bool _loading = true, _sending = false, _changed = false;
  String? _error;
  final _reply = TextEditingController();
  final _scroll = ScrollController();

  dynamic get _id => widget.ticket['id'];
  bool get _closed => widget.ticket['closed'] == true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/tickets/$_id') as Map;
      final d = r['data'];
      _data = d is Map ? d : {};
      _msgs = ticketMessages(d);
      _error = null;
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (!mounted) return;
    setState(() => _loading = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _send() async {
    final text = _reply.text.trim();
    if (text.length < 2) return;
    setState(() => _sending = true);
    try {
      await Api.req('POST', '/api/manager/tickets/$_id/reply', {'message': text});
      _reply.clear();
      _changed = true;
      await _load();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _sending = false);
  }

  Future<void> _close() async {
    final solved = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('قفل التذكرة'),
        content: const Text('المشكلة اتحلت؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('اتقفلت من غير حل')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('اتحلت')),
        ],
      ),
    );
    if (solved == null) return;
    try {
      await Api.req('POST', '/api/manager/tickets/$_id/close', {'solved': solved});
      if (!mounted) return;
      snack(context, 'تم قفل التذكرة');
      Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف التذكرة'),
        content: const Text('هتتحذف التذكرة وكل رسايلها. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.req('DELETE', '/api/manager/tickets/$_id');
      if (mounted) Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.ticket;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${t['subject'] ?? 'تذكرة #$_id'}', style: const TextStyle(fontSize: 16)),
            Text('${t['username']}', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: kMuted)),
          ]),
          actions: [
            if (!_closed) IconButton(onPressed: _close, icon: const Icon(Icons.task_alt), tooltip: 'قفل التذكرة'),
            IconButton(onPressed: _delete, icon: const Icon(Icons.delete_outline), tooltip: 'حذف'),
          ],
        ),
        body: Column(children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? ErrorBox(_error!, _load)
                    : ListView(controller: _scroll, padding: const EdgeInsets.all(12), children: [
                        if (_msgs.isEmpty && (_data['message'] ?? '').toString().isNotEmpty) _bubble(_data, false),
                        if (_msgs.isEmpty && (_data['message'] ?? '').toString().isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(30),
                            child: Text('مفيش رسايل', textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
                          ),
                        for (final m in _msgs) _bubble(m as Map, ticketFromManager(m)),
                      ]),
          ),
          if (_closed)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              color: kSurface,
              child: const Text('التذكرة مقفولة', textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
            )
          else
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _reply,
                      minLines: 1,
                      maxLines: 4,
                      decoration: const InputDecoration(hintText: 'اكتب ردك للمشترك...'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                  ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _bubble(Map m, bool mine) {
    final text = '${m['message'] ?? m['body'] ?? m['content'] ?? ''}';
    final when = '${m['created_at'] ?? ''}';
    return Align(
      alignment: mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(maxWidth: 300),
        decoration: BoxDecoration(
          color: mine ? kAccent.withValues(alpha: 0.25) : kSurface,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(mine ? 'إنت' : '${widget.ticket['username']}',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: mine ? kAccent : kMuted)),
          const SizedBox(height: 4),
          Text(text),
          if (when.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(when, textDirection: TextDirection.ltr, style: const TextStyle(color: kMuted, fontSize: 11)),
          ],
        ]),
      ),
    );
  }
}

/// رسايل التذكرة من رد SAS (ticket/{id}) — أول قايمة فيها رسايل
List ticketMessages(dynamic v, [int depth = 0]) {
  if (depth > 3 || v == null) return const [];
  if (v is List) {
    final maps = v.whereType<Map>().toList();
    if (maps.isNotEmpty && maps.any((m) => m.containsKey('message') || m.containsKey('body') || m.containsKey('content'))) {
      return maps;
    }
    return const [];
  }
  if (v is Map) {
    for (final k in ['messages', 'replies', 'thread', 'posts', 'comments', 'responses', 'data']) {
      final r = ticketMessages(v[k], depth + 1);
      if (r.isNotEmpty) return r;
    }
    for (final e in v.values) {
      if (e is List || e is Map) {
        final r = ticketMessages(e, depth + 1);
        if (r.isNotEmpty) return r;
      }
    }
  }
  return const [];
}

/// الرسالة من الإدارة؟
bool ticketFromManager(dynamic m) {
  if (m is! Map) return false;
  bool truthy(dynamic x) => x != null && x != false && '$x' != '0' && '$x' != '' && '$x' != 'null';
  for (final k in ['is_manager', 'from_manager', 'is_admin', 'admin', 'manager_reply']) {
    if (m.containsKey(k)) return truthy(m[k]);
  }
  for (final k in ['sender_type', 'writer_type', 'type', 'sender', 'author_type']) {
    final v = '${m[k] ?? ''}'.toLowerCase();
    if (v.contains('manager') || v.contains('admin')) return true;
    if (v.contains('user')) return false;
  }
  if (m.containsKey('manager_id')) return truthy(m['manager_id']);
  return false;
}
