import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// قوالب رسائل التحويل: الصق رسالة حقيقية وحط مكان المتغيرات {amount} {phone} {ref} {*}
class TemplatesPage extends StatefulWidget {
  const TemplatesPage({super.key});
  @override
  State<TemplatesPage> createState() => _TemplatesPageState();
}

class _TemplatesPageState extends State<TemplatesPage> {
  List<dynamic> _items = [];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await Api.list('/api/manager/templates');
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

  Future<void> _delete(Map t) async {
    try {
      await Api.req('DELETE', '/api/manager/templates/${t['id']}');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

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
          CardBox(
            child: Text(
              'لو مفيش قالب، السيرفر بيحاول يقرا الرسالة تلقائي. '
              'الأدق إنك تضيف قالب لكل نوع رسالة بتوصلك (فودافون كاش، ورسالة البنك بتاعة إنستاباي).',
              style: TextStyle(color: Colors.grey.shade700),
            ),
          ),
          ..._items.map((e) {
            final t = e as Map;
            return CardBox(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(
                    child: Text(
                      '${(t['name'] ?? '').toString().isEmpty ? 'قالب #${t['id']}' : t['name']}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  Pill(t['method'] == 'vodafone' ? 'فودافون كاش' : 'إنستاباي',
                      t['method'] == 'vodafone' ? Colors.red : Colors.deepPurple),
                  IconButton(onPressed: () => _delete(t), icon: const Icon(Icons.delete_outline)),
                ]),
                if ((t['sender'] ?? '').toString().isNotEmpty)
                  Text('المرسل: ${t['sender']}', style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                const SizedBox(height: 6),
                Text('${t['template']}', style: const TextStyle(fontSize: 13)),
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
        onPressed: () async {
          final added = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const TemplateEditor()));
          if (added == true) _load();
        },
        icon: const Icon(Icons.add),
        label: const Text('قالب جديد'),
      ),
    );
  }
}

class TemplateEditor extends StatefulWidget {
  const TemplateEditor({super.key});
  @override
  State<TemplateEditor> createState() => _TemplateEditorState();
}

class _TemplateEditorState extends State<TemplateEditor> {
  final _name = TextEditingController();
  final _sender = TextEditingController(text: 'VF-Cash');
  final _sample = TextEditingController();
  final _template = TextEditingController();
  String _method = 'vodafone';
  String? _result;
  bool _ok = false;

  void _insert(String tag) {
    final t = _template;
    final sel = t.selection;
    if (!sel.isValid) {
      t.text += tag;
      return;
    }
    // لو فيه جزء متحدد، استبدله بالمتغير
    final text = t.text.replaceRange(sel.start, sel.end, tag);
    t.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: sel.start + tag.length));
  }

  Future<void> _test() async {
    if (_sample.text.trim().isEmpty || _template.text.trim().isEmpty) {
      snack(context, 'الصق رسالة حقيقية واكتب القالب الأول', error: true);
      return;
    }
    try {
      final r = await Api.req('POST', '/api/manager/parse', {
        'sender': _sender.text.trim(),
        'body': _sample.text.trim(),
        'template': _template.text.trim(),
        'method': _method,
      });
      final m = r as Map;
      setState(() {
        _ok = m['template_matched'] == true;
        _result = _ok
            ? 'القالب اشتغل ✓\nالمبلغ: ${m['amount']}\nالمحوِّل: ${m['phone']}\nرقم العملية: ${m['ref'] ?? '-'}'
            : 'القالب مطابقش الرسالة ✗\nاتأكد إن باقي النص زي الرسالة بالظبط، وحط {*} مكان أي جزء بيتغير.';
      });
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _save() async {
    if (!_template.text.contains('{amount}')) {
      snack(context, 'لازم تحط {amount} مكان المبلغ', error: true);
      return;
    }
    try {
      await Api.req('POST', '/api/manager/templates', {
        'name': _name.text.trim(),
        'method': _method,
        'sender': _sender.text.trim(),
        'template': _template.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('قالب رسالة جديد')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'vodafone', label: Text('فودافون كاش')),
            ButtonSegment(value: 'instapay', label: Text('إنستاباي')),
          ],
          selected: {_method},
          onSelectionChanged: (s) => setState(() {
            _method = s.first;
            if (_sender.text == 'VF-Cash' && _method == 'instapay') _sender.text = '';
          }),
        ),
        const SizedBox(height: 12),
        TextField(controller: _name, decoration: const InputDecoration(labelText: 'اسم القالب (اختياري)')),
        const SizedBox(height: 10),
        TextField(
          controller: _sender,
          decoration: const InputDecoration(
            labelText: 'اسم المرسل (اختياري)',
            helperText: 'زي ما بيظهر في الرسائل: VF-Cash أو اسم البنك',
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _sample,
          minLines: 3,
          maxLines: 6,
          decoration: const InputDecoration(labelText: '1) الصق رسالة تحويل حقيقية', alignLabelWithHint: true),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => setState(() => _template.text = _sample.text),
            icon: const Icon(Icons.content_copy, size: 18),
            label: const Text('انسخها للقالب'),
          ),
        ),
        TextField(
          controller: _template,
          minLines: 3,
          maxLines: 6,
          decoration: const InputDecoration(
            labelText: '2) القالب',
            alignLabelWithHint: true,
            helperText: 'حدد الجزء اللي بيتغير ودوس على الزرار المناسب',
            helperMaxLines: 2,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          ActionChip(label: const Text('المبلغ {amount}'), onPressed: () => _insert('{amount}')),
          ActionChip(label: const Text('المحوِّل {phone}'), onPressed: () => _insert('{phone}')),
          ActionChip(label: const Text('رقم العملية {ref}'), onPressed: () => _insert('{ref}')),
          ActionChip(label: const Text('أي حاجة {*}'), onPressed: () => _insert('{*}')),
        ]),
        const SizedBox(height: 14),
        OutlinedButton.icon(onPressed: _test, icon: const Icon(Icons.science_outlined), label: const Text('3) جرّب القالب')),
        if (_result != null)
          Container(
            margin: const EdgeInsets.only(top: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: (_ok ? Colors.green : Colors.red).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_result!),
          ),
        const SizedBox(height: 14),
        FilledButton(onPressed: _ok ? _save : null, child: const Text('حفظ القالب')),
        const SizedBox(height: 6),
        Text('الحفظ بيتفعل بعد ما التجربة تنجح', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
      ]),
    );
  }
}
