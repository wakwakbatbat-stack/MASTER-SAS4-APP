import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';

class TicketsTab extends StatefulWidget {
  const TicketsTab({super.key});
  @override
  State<TicketsTab> createState() => _TicketsTabState();
}

class _TicketsTabState extends State<TicketsTab> {
  List<dynamic> _tickets = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      dynamic res;
      try {
        res = await SasApi.instance.get(Endpoints.tickets);
      } on SasException catch (e) {
        if (e.unauthorized) rethrow;
        // بعض الإصدارات بتعرض التذاكر كجدول
        res = await SasApi.instance.post('index/${Endpoints.tickets}', {
          'page': 1,
          'count': 50,
          'sortBy': 'created_at',
          'direction': 'desc',
          'search': '',
        });
      }
      _tickets = asList(res);
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _newTicket() async {
    final created = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const NewTicketScreen()));
    if (created == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_loading && _tickets.isEmpty) {
      body = const LoadingView();
    } else if (_error != null && _tickets.isEmpty) {
      body = ErrorView(message: _error!, onRetry: _load);
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: _tickets.isEmpty
            ? const EmptyView(text: 'مفيش تذاكر. لو عندك مشكلة افتح تذكرة جديدة')
            : ListView.builder(
                padding: const EdgeInsets.only(top: 14, bottom: 90),
                itemCount: _tickets.length,
                itemBuilder: (c, i) => _ticketCard(_tickets[i]),
              ),
      );
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newTicket,
        icon: const Icon(Icons.add_comment_outlined),
        label: const Text('تذكرة جديدة'),
      ),
    );
  }

  Widget _ticketCard(dynamic t) {
    final subject = pick(t, ['subject', 'title'])?.toString() ?? 'تذكرة';
    final closed = pick(t, ['closed']);
    final status = closed != null
        ? ('$closed' == '1' || closed == true ? ('${pick(t, ['solved'])}' == '1' ? 'اتحلت' : 'مقفولة') : 'مفتوحة')
        : pick(t, ['status_name', 'status'])?.toString();
    final date = pick(t, ['created_at', 'date']);
    final id = pick(t, ['id', 'ticket_id']);
    return GestureDetector(
      onTap: id == null
          ? null
          : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TicketDetailsScreen(id: id.toString(), subject: subject))),
      child: SectionCard(
        child: Row(children: [
          const Icon(Icons.confirmation_number_outlined, color: AppConfig.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(subject, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(fmtDate(date), style: TextStyle(color: AppConfig.textMuted, fontSize: 12)),
            ]),
          ),
          if (status != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppConfig.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(status, style: const TextStyle(fontSize: 12, color: AppConfig.accent)),
            ),
        ]),
      ),
    );
  }
}

class NewTicketScreen extends StatefulWidget {
  const NewTicketScreen({super.key});
  @override
  State<NewTicketScreen> createState() => _NewTicketScreenState();
}

class _NewTicketScreenState extends State<NewTicketScreen> {
  final _subject = TextEditingController();
  final _body = TextEditingController();
  bool _sending = false;

  Future<void> _send() async {
    if (_subject.text.trim().isEmpty || _body.text.trim().isEmpty) {
      showSnack(context, 'اكتب العنوان والتفاصيل', error: true);
      return;
    }
    setState(() => _sending = true);
    try {
      // نفس بوابة المشترك في SAS: POST ticket {subject, message}
      await SasApi.instance.post(Endpoints.tickets, {'subject': _subject.text.trim(), 'message': _body.text.trim()});
      if (!mounted) return;
      showSnack(context, 'تم إرسال التذكرة');
      Navigator.pop(context, true);
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('تذكرة جديدة')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: _subject, decoration: const InputDecoration(labelText: 'عنوان المشكلة')),
        const SizedBox(height: 14),
        TextField(
          controller: _body,
          minLines: 5,
          maxLines: 10,
          decoration: const InputDecoration(labelText: 'التفاصيل', alignLabelWithHint: true),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: _sending ? null : _send,
          icon: const Icon(Icons.send),
          label: Text(_sending ? 'جاري الإرسال...' : 'إرسال'),
        ),
      ]),
    );
  }
}

class TicketDetailsScreen extends StatefulWidget {
  final String id;
  final String subject;
  const TicketDetailsScreen({super.key, required this.id, required this.subject});
  @override
  State<TicketDetailsScreen> createState() => _TicketDetailsScreenState();
}

class _TicketDetailsScreenState extends State<TicketDetailsScreen> {
  Map<String, dynamic>? _ticket;
  List<dynamic> _messages = [];
  String? _error;
  final _reply = TextEditingController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final res = await SasApi.instance.get('${Endpoints.tickets}/${widget.id}');
      final body = res is Map && res['data'] != null ? res['data'] : res;
      final t = body is Map ? Map<String, dynamic>.from(body) : <String, dynamic>{};
      setState(() {
        _ticket = t;
        _messages = ticketMessages(body);
        _error = null;
      });
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      setState(() => _error = e.message);
    }
  }

  Future<void> _sendReply() async {
    final text = _reply.text.trim();
    if (text.isEmpty) return;
    setState(() => _sending = true);
    try {
      // نفس بوابة المشترك في SAS: POST ticket/{id} {message}
      await SasApi.instance.post('${Endpoints.tickets}/${widget.id}', {'message': text});
      _reply.clear();
      await _load();
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    Widget content;
    if (_ticket == null && _error == null) {
      content = const LoadingView();
    } else if (_ticket == null) {
      content = ErrorView(message: _error!, onRetry: _load);
    } else {
      final t = _ticket!;
      content = ListView(padding: const EdgeInsets.only(top: 14, bottom: 14), children: [
        SectionCard(
          title: widget.subject,
          icon: Icons.confirmation_number_outlined,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_messages.isEmpty && pick(t, ['body', 'message', 'description']) != null)
              Text(pick(t, ['body', 'message', 'description']).toString()),
            const SizedBox(height: 8),
            Text(fmtDate(pick(t, ['created_at'])), style: TextStyle(color: AppConfig.textMuted, fontSize: 12)),
          ]),
        ),
        ..._messages.map((m) {
          final fromAdmin = ticketFromManager(m);
          return Align(
            alignment: fromAdmin ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
            child: Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              padding: const EdgeInsets.all(12),
              constraints: const BoxConstraints(maxWidth: 320),
              decoration: BoxDecoration(
                color: fromAdmin ? AppConfig.primary.withValues(alpha: 0.25) : AppConfig.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (fromAdmin)
                  const Text('الدعم الفني', style: TextStyle(fontWeight: FontWeight.bold, color: AppConfig.primary, fontSize: 12)),
                Text(pick(m, ['message', 'body', 'reply', 'comment', 'content'])?.toString() ?? ''),
                const SizedBox(height: 4),
                Text(fmtDate(pick(m, ['created_at'])), style: TextStyle(color: AppConfig.textMuted, fontSize: 11)),
              ]),
            ),
          );
        }),
      ]);
    }
    return Scaffold(
      appBar: AppBar(title: Text('تذكرة #${widget.id}')),
      body: Column(children: [
        Expanded(child: content),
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
                  decoration: const InputDecoration(hintText: 'اكتب رد...'),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _sending ? null : _sendReply,
                icon: _sending
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}


/// رسايل التذكرة من رد SAS (ticket/{id}) — بندوّر على أول قايمة فيها رسايل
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

/// الرسالة من الإدارة؟ (رد المدير)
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
