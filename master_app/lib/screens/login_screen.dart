import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../config.dart';
import '../services/session.dart';
import '../services/update_service.dart';
import 'home_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _remember = true;
  bool _hidePass = true;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    Session.savedServer().then((v) => _server.text = v);
    Session.savedUsername().then((v) => _user.text = v);
    WidgetsBinding.instance.addPostFrameCallback((_) => UpdateService.check(context));
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await Session.login(server: _server.text, user: _user.text, password: _pass.text, remember: _remember);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const HomeScreen()));
    } on SasException catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = 'حصل خطأ — اتأكد من النت وجرّب تاني');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppConfig.primary, Color(0xFF2E2A8A), AppConfig.background],
            stops: [0, 0.35, 0.35],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Form(
                key: _form,
                child: Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: Image.asset('assets/logo.png', width: 96, height: 96),
                    ),
                    const SizedBox(height: 12),
                    const Text(AppConfig.appName,
                        style: TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold)),
                    const Text('متابعة الاستهلاك والباقة', style: TextStyle(color: Colors.white70)),
                    const SizedBox(height: 28),
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: AppConfig.surface,
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 20)],
                      ),
                      child: Column(
                        children: [
                          if (!AppConfig.hideServerField) ...[
                            TextFormField(
                              controller: _server,
                              keyboardType: TextInputType.url,
                              textDirection: TextDirection.ltr,
                              decoration: const InputDecoration(
                                labelText: 'عنوان السيرفر',
                                hintText: '192.168.1.10',
                                prefixIcon: Icon(Icons.dns_outlined),
                              ),
                              validator: (v) => (v == null || v.trim().isEmpty) ? 'اكتب عنوان السيرفر' : null,
                            ),
                            const SizedBox(height: 14),
                          ],
                          TextFormField(
                            controller: _user,
                            textDirection: TextDirection.ltr,
                            decoration: const InputDecoration(
                              labelText: 'اسم المستخدم',
                              prefixIcon: Icon(Icons.person_outline),
                            ),
                            validator: (v) => (v == null || v.trim().isEmpty) ? 'اكتب اسم المستخدم' : null,
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _pass,
                            obscureText: _hidePass,
                            textDirection: TextDirection.ltr,
                            decoration: InputDecoration(
                              labelText: 'كلمة المرور',
                              prefixIcon: const Icon(Icons.lock_outline),
                              suffixIcon: IconButton(
                                icon: Icon(_hidePass ? Icons.visibility_off : Icons.visibility),
                                onPressed: () => setState(() => _hidePass = !_hidePass),
                              ),
                            ),
                            validator: (v) => (v == null || v.isEmpty) ? 'اكتب كلمة المرور' : null,
                            onFieldSubmitted: (_) => _submit(),
                          ),
                          CheckboxListTile(
                            value: _remember,
                            onChanged: (v) => setState(() => _remember = v ?? true),
                            title: const Text('تذكرني'),
                            controlAffinity: ListTileControlAffinity.leading,
                            contentPadding: EdgeInsets.zero,
                          ),
                          if (_error != null)
                            Container(
                              width: double.infinity,
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.red.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.red.shade200),
                              ),
                              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Icon(Icons.warning_amber_rounded, color: Colors.red.shade700),
                                const SizedBox(width: 8),
                                Expanded(child: Text(_error!, style: TextStyle(color: Colors.red.shade800))),
                              ]),
                            ),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                            onPressed: _loading ? null : _submit,
                            child: _loading
                                ? const SizedBox(
                                    width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                                : const Text('تسجيل الدخول'),
                          ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
