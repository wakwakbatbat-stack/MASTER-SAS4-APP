import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin, navigatorKey;
import '../services/session.dart';
import '../widgets/common.dart';
import 'home_screen.dart';

/// التنقل بين الحسابات: حسابات محفوظة (أي عدد) والدخول بأي واحد بدوسة
class AccountsScreen extends StatefulWidget {
  const AccountsScreen({super.key});
  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  List<Map<String, String>> _list = [];
  String? _busy;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final l = await Session.accounts();
    if (mounted) setState(() => _list = l);
  }

  Future<void> _switch(String user) async {
    if (user.toLowerCase() == Session.username.toLowerCase()) return;
    setState(() => _busy = user);
    try {
      await Session.switchTo(user);
      navigatorKey.currentState?.pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const HomeScreen()),
        (_) => false,
      );
    } on SasException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('مقدرناش ندخل بالحساب ده: ${e.message}')));
      }
    }
    if (mounted) setState(() => _busy = null);
  }

  Future<void> _remove(String user) async {
    final ok = await confirm(context, 'حذف الحساب', 'هيتشال «$user» من الحسابات المحفوظة على الموبايل ده بس.');
    if (!ok) return;
    await Session.forgetAccount(user);
    _load();
  }

  Future<void> _add() async {
    // تسجيل خروج من غير ما نمسح الحسابات المحفوظة، وبعدين شاشة الدخول
    await Session.logout();
    goToLogin();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('التنقل بين الحسابات')),
      body: ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
        SectionCard(
          title: 'الحسابات المحفوظة',
          icon: Icons.switch_account_outlined,
          child: Column(children: [
            if (_list.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('لسه مفيش حسابات محفوظة. أي حساب تدخل بيه مع «تذكرني» بيتحفظ هنا.',
                    textAlign: TextAlign.center),
              ),
            for (final a in _list) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: AppConfig.primary.withValues(alpha: 0.2),
                  child: Text(a['user']!.characters.first.toUpperCase(),
                      style: const TextStyle(color: AppConfig.accent, fontWeight: FontWeight.bold)),
                ),
                title: Text(a['user']!, textDirection: TextDirection.ltr, textAlign: TextAlign.right),
                subtitle: a['user']!.toLowerCase() == Session.username.toLowerCase()
                    ? const Text('الحساب الحالي', style: TextStyle(color: AppConfig.accent))
                    : const Text('دوس للدخول'),
                trailing: _busy == a['user']
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                    : IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => _remove(a['user']!)),
                onTap: _busy == null ? () => _switch(a['user']!) : null,
              ),
              if (a != _list.last) const Divider(height: 1),
            ],
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: FilledButton.icon(
            onPressed: _add,
            icon: const Icon(Icons.person_add_alt_1),
            label: const Text('إضافة حساب'),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          ),
        ),
      ]),
    );
  }
}
