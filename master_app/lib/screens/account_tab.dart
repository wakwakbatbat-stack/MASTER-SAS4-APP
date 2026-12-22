import 'package:flutter/material.dart';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'accounts_screen.dart';
import 'devices_screen.dart';
import 'tickets_tab.dart';

import '../api/sas_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../services/server_resolver.dart';
import '../services/session.dart';
import '../utils/data.dart';
import '../widgets/common.dart';

class AccountTab extends StatefulWidget {
  const AccountTab({super.key});
  @override
  State<AccountTab> createState() => _AccountTabState();
}

class _AccountTabState extends State<AccountTab> {
  Map<String, dynamic> _user = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _user = asMap(await SasApi.instance.get(Endpoints.me));
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _logout() async {
    final ok = await confirm(context, 'تسجيل الخروج', 'متأكد إنك عايز تخرج؟');
    if (!ok) return;
    await Session.logout();
    goToLogin();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _user.isEmpty) return const LoadingView();
    final u = _user;
    String v(List<String> keys) => pick(u, keys)?.toString() ?? '-';
    final name = '${pick(u, ['firstname']) ?? ''} ${pick(u, ['lastname']) ?? ''}'.trim();

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.only(top: 16, bottom: 24), children: [
        SectionCard(
          title: 'بياناتي',
          icon: Icons.badge_outlined,
          child: Column(children: [
            InfoRow('الاسم', name.isEmpty ? '-' : name, icon: Icons.person_outline),
            InfoRow('اسم المستخدم', pick(u, ['username'])?.toString() ?? Session.username, icon: Icons.alternate_email),
            InfoRow('الموبايل', v(['phone', 'mobile']), icon: Icons.phone_outlined),
            InfoRow('البريد', v(['email']), icon: Icons.email_outlined),
            InfoRow('العنوان', v(['address', 'city']), icon: Icons.location_on_outlined),
          ]),
        ),
        SectionCard(
          child: Column(children: [
            _tile(Icons.edit_outlined, 'تعديل بياناتي', () async {
              final changed = await Navigator.of(context)
                  .push<bool>(MaterialPageRoute(builder: (_) => EditProfileScreen(user: u)));
              if (changed == true) _load();
            }),
            if (!kIsWeb) ...[
              const Divider(height: 1),
              _tile(Icons.router_outlined, 'الأجهزة المتصلة بالراوتر', () {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DevicesScreen()));
              }),
            ],
            const Divider(height: 1),
            _tile(Icons.support_agent, 'الدعم الفني', () {
              Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => Scaffold(appBar: AppBar(title: const Text('الدعم الفني')), body: const TicketsTab()),
              ));
            }),
            const Divider(height: 1),
            _tile(Icons.lock_reset, 'تغيير كلمة المرور', () {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ChangePasswordScreen()));
            }),
            if (AppConfig.supportPhone.isNotEmpty) ...[
              const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.support_agent, color: AppConfig.primary),
                title: const Text('رقم الدعم'),
                trailing: const Text(AppConfig.supportPhone, textDirection: TextDirection.ltr),
              ),
            ],
            const Divider(height: 1),
            ValueListenableBuilder<String>(
              valueListenable: ServerResolver.connectedVia,
              builder: (context, via, _) => ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.dns_outlined, color: AppConfig.primary),
                title: Text(via.isEmpty ? 'الاتصال بالسيرفر' : 'متصل عن طريق $via'),
                trailing: TextButton(
                  onPressed: () => ServerResolver.resolve().then((_) {}, onError: (_) {}),
                  child: const Text('فحص'),
                ),
              ),
            ),
            const Divider(height: 1),
            _tile(Icons.switch_account_outlined, 'التنقل بين الحسابات', () {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountsScreen()));
            }),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red.shade700,
              minimumSize: const Size.fromHeight(50),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _logout,
            icon: const Icon(Icons.logout),
            label: const Text('تسجيل الخروج'),
          ),
        ),
      ]),
    );
  }

  Widget _tile(IconData icon, String title, VoidCallback onTap) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon, color: AppConfig.primary),
        title: Text(title),
        trailing: const Icon(Icons.chevron_left),
        onTap: onTap,
      );
}

class EditProfileScreen extends StatefulWidget {
  final Map<String, dynamic> user;
  const EditProfileScreen({super.key, required this.user});
  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  static const _fields = {
    'firstname': 'الاسم الأول',
    'lastname': 'اسم العائلة',
    'phone': 'الموبايل',
    'email': 'البريد الإلكتروني',
    'address': 'العنوان',
    'city': 'المدينة',
  };
  late final Map<String, TextEditingController> _ctrls = {
    for (final k in _fields.keys) k: TextEditingController(text: widget.user[k]?.toString() ?? ''),
  };
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await SasApi.instance.put(Endpoints.user, {for (final e in _ctrls.entries) e.key: e.value.text.trim()});
      if (!mounted) return;
      showSnack(context, 'تم حفظ البيانات');
      Navigator.pop(context, true);
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('تعديل بياناتي')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        for (final e in _fields.entries) ...[
          TextField(controller: _ctrls[e.key], decoration: InputDecoration(labelText: e.value)),
          const SizedBox(height: 12),
        ],
        const SizedBox(height: 8),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'جاري الحفظ...' : 'حفظ')),
      ]),
    );
  }
}

class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});
  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  bool _saving = false;

  Future<void> _save() async {
    if (_new.text.length < 4) {
      showSnack(context, 'كلمة المرور الجديدة قصيرة', error: true);
      return;
    }
    if (_new.text != _confirm.text) {
      showSnack(context, 'كلمتين المرور مش متطابقين', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await SasApi.instance.put(Endpoints.user, {
        'current_password': _current.text,
        'password': _new.text,
        'confirm_password': _confirm.text,
      });
      if (!mounted) return;
      showSnack(context, 'تم تغيير كلمة المرور، سجّل دخول بالكلمة الجديدة');
      await Session.logout();
      goToLogin();
    } on SasException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  Widget _field(TextEditingController c, String label) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          obscureText: true,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: label, prefixIcon: const Icon(Icons.lock_outline)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('تغيير كلمة المرور')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        _field(_current, 'كلمة المرور الحالية'),
        _field(_new, 'كلمة المرور الجديدة'),
        _field(_confirm, 'تأكيد كلمة المرور'),
        const SizedBox(height: 8),
        FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'جاري الحفظ...' : 'حفظ')),
      ]),
    );
  }
}
