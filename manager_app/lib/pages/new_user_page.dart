import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// إضافة مشترك جديد — نفس فورم user_form في لوحة SAS
class NewUserPage extends StatefulWidget {
  const NewUserPage({super.key});
  @override
  State<NewUserPage> createState() => _NewUserPageState();
}

class _NewUserPageState extends State<NewUserPage> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _first = TextEditingController();
  final _last = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _notes = TextEditingController();
  final _sessions = TextEditingController(text: '1');
  List<Map> _profiles = [];
  dynamic _profileId;
  bool _enabled = true, _activate = false, _saving = false, _showPass = true;
  String _method = 'manager';

  @override
  void initState() {
    super.initState();
    Api.list('/api/manager/profiles').then((l) {
      if (mounted) setState(() => _profiles = l.whereType<Map>().toList());
    }).catchError((_) {});
  }

  Future<void> _save() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty || _profileId == null) {
      snack(context, 'اسم المستخدم وكلمة السر والباقة مطلوبين', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      final r = await Api.req('POST', '/api/manager/users', {
        'username': _user.text.trim(),
        'password': _pass.text,
        'profile_id': _profileId,
        'firstname': _first.text.trim(),
        'lastname': _last.text.trim(),
        'phone': _phone.text.trim(),
        'address': _address.text.trim(),
        'notes': _notes.text.trim(),
        'enabled': _enabled,
        'simultaneous_sessions': int.tryParse(_sessions.text.trim()) ?? 1,
      }) as Map;
      var msg = 'تم إضافة المشترك';
      if (_activate && r['id'] == null) msg = 'تم إضافة المشترك — فعّل الباقة من صفحته';
      if (_activate && r['id'] != null) {
        try {
          await Api.req('POST', '/api/manager/users/${r['id']}/action', {'action': 'activate', 'method': _method});
          msg = 'تم إضافة المشترك وتفعيل الباقة';
        } on ApiError catch (e) {
          msg = 'اتضاف المشترك بس التفعيل فشل: ${e.message}';
        }
      }
      if (!mounted) return;
      snack(context, msg);
      Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  Widget _f(TextEditingController c, String label, {IconData? icon, TextInputType? kb, bool ltr = false, Widget? suffix, bool obscure = false, int lines = 1}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          keyboardType: kb,
          obscureText: obscure,
          maxLines: lines,
          textDirection: ltr ? TextDirection.ltr : null,
          decoration: InputDecoration(labelText: label, prefixIcon: icon == null ? null : Icon(icon), suffixIcon: suffix),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('مشترك جديد')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('بيانات الدخول', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            _f(_user, 'اسم المستخدم *', icon: Icons.person_outline, ltr: true),
            _f(_pass, 'كلمة السر *',
                icon: Icons.lock_outline,
                ltr: true,
                obscure: !_showPass,
                suffix: IconButton(
                  icon: Icon(_showPass ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _showPass = !_showPass),
                )),
            DropdownButtonFormField<dynamic>(
              value: _profileId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'الباقة *', prefixIcon: Icon(Icons.speed)),
              items: [
                for (final p in _profiles)
                  DropdownMenuItem(
                    value: p['id'],
                    child: Text('${p['name']}${p['price'] != null ? ' — ${money(p['price'])}' : ''}', overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) => setState(() => _profileId = v),
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('الحساب مفعّل'),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
            ),
            _f(_sessions, 'عدد الأجهزة في نفس الوقت', icon: Icons.devices_other, kb: TextInputType.number),
          ]),
        ),
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('البيانات الشخصية', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            _f(_first, 'الاسم الأول', icon: Icons.badge_outlined),
            _f(_last, 'اسم العائلة'),
            _f(_phone, 'الموبايل', icon: Icons.phone_outlined, kb: TextInputType.phone, ltr: true),
            _f(_address, 'العنوان', icon: Icons.home_outlined),
            _f(_notes, 'ملاحظات', icon: Icons.notes, lines: 2),
          ]),
        ),
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('فعّل الباقة دلوقتي'),
              subtitle: const Text('غير كده بيتضاف من غير ما الباقة تبدأ', style: TextStyle(fontSize: 12)),
              value: _activate,
              onChanged: (v) => setState(() => _activate = v),
            ),
            if (_activate)
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'manager', label: Text('من رصيد المدير')),
                  ButtonSegment(value: 'user', label: Text('من رصيد المشترك')),
                ],
                selected: {_method},
                onSelectionChanged: (s) => setState(() => _method = s.first),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.person_add_alt_1),
          label: const Text('إضافة المشترك'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
        ),
      ]),
    );
  }
}
