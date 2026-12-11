import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// كتابة رسالة تظهر للعميل كنافذة تنبيه مرة واحدة
class ComposeMessagePage extends StatefulWidget {
  /// null = كل المشتركين
  final String? username;
  const ComposeMessagePage({super.key, this.username});
  @override
  State<ComposeMessagePage> createState() => _ComposeMessagePageState();
}

class _ComposeMessagePageState extends State<ComposeMessagePage> {
  late String? _target = widget.username;
  final _title = TextEditingController();
  final _body = TextEditingController();
  String _level = 'maintenance';
  double _hours = 24;
  bool _sending = false;

  static const _presets = {
    'maintenance': ('صيانة', 'سيتم إجراء صيانة على الشبكة اليوم من الساعة __ إلى الساعة __، وقد يحدث انقطاع مؤقت. نعتذر عن الإزعاج.'),
    'warning': ('تنبيه', ''),
    'info': ('رسالة من الإدارة', ''),
  };

  @override
  void initState() {
    super.initState();
    _applyPreset();
  }

  void _applyPreset() {
    final p = _presets[_level]!;
    if (_title.text.isEmpty || _presets.values.any((v) => v.$1 == _title.text)) _title.text = p.$1;
    if (_body.text.isEmpty || _presets.values.any((v) => v.$2 == _body.text && v.$2.isNotEmpty)) _body.text = p.$2;
  }

  Future<void> _pickUser() async {
    final picked = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const _UserPicker()));
    if (picked != null) setState(() => _target = picked);
  }

  Future<void> _send() async {
    if (_body.text.trim().isEmpty) {
      snack(context, 'اكتب نص الرسالة', error: true);
      return;
    }
    if (_target == null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('إرسال لكل المشتركين؟'),
          content: const Text('الرسالة هتظهر لكل العملاء أول ما يفتحوا التطبيق.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('إرسال للكل')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _sending = true);
    try {
      await Api.req('POST', '/api/manager/messages', {
        'target': _target ?? '*',
        'title': _title.text.trim(),
        'body': _body.text.trim(),
        'level': _level,
        'expires_hours': _hours,
      });
      if (!mounted) return;
      snack(context, _target == null ? 'تم الإرسال لكل المشتركين' : 'تم الإرسال لـ $_target');
      Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _sending = false);
  }

  String get _hoursLabel => _hours < 1
      ? '${(_hours * 60).round()} دقيقة'
      : _hours < 24
          ? '${_hours.round()} ساعة'
          : '${(_hours / 24).round()} يوم';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('رسالة للعملاء')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('المستلم', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('كل المشتركين'), icon: Icon(Icons.groups)),
                ButtonSegment(value: false, label: Text('مشترك معين'), icon: Icon(Icons.person)),
              ],
              selected: {_target == null},
              onSelectionChanged: (s) {
                if (s.first) {
                  setState(() => _target = null);
                } else {
                  _pickUser();
                }
              },
            ),
            if (_target != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.person, color: kAccent),
                title: Text(_target!, textDirection: TextDirection.ltr, textAlign: TextAlign.right),
                trailing: TextButton(onPressed: _pickUser, child: const Text('تغيير')),
              ),
          ]),
        ),
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('نوع الرسالة', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'maintenance', label: Text('صيانة'), icon: Icon(Icons.build)),
                ButtonSegment(value: 'warning', label: Text('تحذير'), icon: Icon(Icons.warning_amber)),
                ButtonSegment(value: 'info', label: Text('معلومة'), icon: Icon(Icons.campaign)),
              ],
              selected: {_level},
              onSelectionChanged: (s) => setState(() {
                _level = s.first;
                _applyPreset();
              }),
            ),
            const SizedBox(height: 14),
            TextField(controller: _title, decoration: const InputDecoration(labelText: 'العنوان')),
            const SizedBox(height: 10),
            TextField(
              controller: _body,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(labelText: 'نص الرسالة', alignLabelWithHint: true),
            ),
            const SizedBox(height: 14),
            Text('تفضل متاحة لمدة: $_hoursLabel', style: TextStyle(color: Colors.grey.shade700)),
            Slider(
              value: _hours,
              min: 1,
              max: 168,
              divisions: 167,
              label: _hoursLabel,
              onChanged: (v) => setState(() => _hours = v),
            ),
            Text(
              'العميل بيشوفها مرة واحدة بس كنافذة تنبيه، وبتتمسح أول ما يقفلها. '
              'لو مفتحش التطبيق خلال المدة دي، مش هتظهرله.',
              style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
            ),
          ]),
        ),
        const SizedBox(height: 6),
        FilledButton.icon(
          onPressed: _sending ? null : _send,
          icon: const Icon(Icons.send),
          label: Text(_sending ? 'جاري الإرسال...' : (_target == null ? 'إرسال لكل المشتركين' : 'إرسال لـ $_target')),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
        ),
      ]),
    );
  }
}

/// اختيار مشترك من القائمة
class _UserPicker extends StatefulWidget {
  const _UserPicker();
  @override
  State<_UserPicker> createState() => _UserPickerState();
}

class _UserPickerState extends State<_UserPicker> {
  List<Map> _all = [];
  String _q = '';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    Api.list('/api/manager/users').then((l) {
      if (mounted) {
        setState(() {
          _all = l.whereType<Map>().toList();
          _loading = false;
        });
      }
    }, onError: (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase();
    final items = _all
        .where((u) => q.isEmpty || '${u['username']} ${u['name'] ?? ''} ${u['phone'] ?? ''}'.toLowerCase().contains(q))
        .take(300)
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('اختار مشترك')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            autofocus: true,
            onChanged: (v) => setState(() => _q = v),
            decoration: const InputDecoration(hintText: 'بحث', prefixIcon: Icon(Icons.search), isDense: true),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _all.isEmpty
                  // لو القائمة مش متاحة، اكتب اليوزر بإيدك
                  ? ListView(padding: const EdgeInsets.all(16), children: [
                      Text(_error!),
                      const SizedBox(height: 10),
                      FilledButton(
                        onPressed: _q.trim().isEmpty ? null : () => Navigator.pop(context, _q.trim()),
                        child: Text('إرسال لـ ${_q.trim()}'),
                      ),
                    ])
                  : ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (c, i) {
                        final u = items[i];
                        return ListTile(
                          leading: const Icon(Icons.person_outline),
                          title: Text('${u['username']}'),
                          subtitle: Text('${u['name'] ?? ''}  •  ${u['profile_name'] ?? ''}'),
                          onTap: () => Navigator.pop(context, '${u['username']}'),
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}

/// الرسائل المرسلة: مين شافها، وحذف رسالة قبل ما حد يشوفها
class SentMessagesPage extends StatefulWidget {
  const SentMessagesPage({super.key});
  @override
  State<SentMessagesPage> createState() => _SentMessagesPageState();
}

class _SentMessagesPageState extends State<SentMessagesPage> {
  List<dynamic> _items = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final l = await Api.list('/api/manager/messages');
      if (mounted) {
        setState(() {
          _items = l;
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

  Future<void> _delete(Map m) async {
    try {
      await Api.req('DELETE', '/api/manager/messages/${m['id']}');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('الرسائل المرسلة')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final sent = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const ComposeMessagePage()));
          if (sent == true) _load();
        },
        icon: const Icon(Icons.edit),
        label: const Text('رسالة جديدة'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _items.isEmpty
              ? ErrorBox(_error!, _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 90), children: [
                    if (_items.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(40),
                        child: Center(child: Text('مفيش رسائل شغالة دلوقتي')),
                      ),
                    ..._items.map((e) {
                      final m = e as Map;
                      final all = m['target'] == '*';
                      final color = switch ('${m['level']}') {
                        'maintenance' => Colors.orange,
                        'warning' => Colors.red,
                        _ => kAccent,
                      };
                      return CardBox(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Row(children: [
                            Pill(all ? 'كل المشتركين' : '${m['target']}', color),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text('${m['title'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.bold)),
                            ),
                            IconButton(onPressed: () => _delete(m), icon: const Icon(Icons.delete_outline)),
                          ]),
                          Text('${m['body']}'),
                          const SizedBox(height: 6),
                          Text(
                            all
                                ? 'شافها ${m['seen']} مشترك  •  متاحة لحد ${m['expires']}'
                                : 'لسه مشافهاش  •  متاحة لحد ${m['expires']}',
                            style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                          ),
                        ]),
                      );
                    }),
                  ]),
                ),
    );
  }
}
