import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// الباك أب: الإعدادات بس — السيرفر هو اللي بياخد النسخ ويبعتها لتيليجرام لوحده (حتى لو البرنامج مقفول).
class BackupPage extends StatefulWidget {
  const BackupPage({super.key});

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  Map? _d;
  bool _busy = false;
  String? _err;
  final _hours = TextEditingController();
  final _keep = TextEditingController();
  final _pass = TextEditingController();
  bool _tg = true, _proofs = false, _sas = true, _sasAcct = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _apply(Map r) {
    final s = (r['settings'] as Map?) ?? {};
    _d = r;
    _hours.text = _n(s['hours']);
    _keep.text = _n(s['keep']);
    _tg = s['tg'] == true;
    _proofs = s['proofs'] == true;
    _sas = s['sas'] == true;
    _sasAcct = s['sas_acct'] == true;
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final r = await Api.req('GET', '/api/manager/backup') as Map;
      setState(() => _apply(r));
    } on ApiError catch (e) {
      setState(() => _err = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _n(dynamic v) {
    final n = num.tryParse('$v');
    return n == null ? '' : (n == n.roundToDouble() ? n.toInt().toString() : '$n');
  }

  static String _time(dynamic ts) {
    final t = int.tryParse('$ts');
    if (t == null || t == 0) return '—';
    final d = DateTime.fromMillisecondsSinceEpoch(t * 1000);
    String p(int x) => x.toString().padLeft(2, '0');
    return '${d.year}-${p(d.month)}-${p(d.day)} ${p(d.hour)}:${p(d.minute)}';
  }

  static String _size(dynamic b) {
    final n = num.tryParse('$b') ?? 0;
    return n >= 1048576 ? '${(n / 1048576).toStringAsFixed(2)} ميجا' : '${(n / 1024).toStringAsFixed(0)} ك.ب';
  }

  Future<void> _save({bool clearPass = false}) async {
    setState(() => _busy = true);
    try {
      final body = <String, dynamic>{
        'hours': double.tryParse(_hours.text.trim()) ?? 0,
        'keep': int.tryParse(_keep.text.trim()) ?? 10,
        'tg': _tg,
        'proofs': _proofs,
        'sas': _sas,
        'sas_acct': _sasAcct,
        if (clearPass) 'password': '' else if (_pass.text.isNotEmpty) 'password': _pass.text,
      };
      final r = await Api.req('PUT', '/api/manager/backup/settings', body) as Map;
      _pass.clear();
      setState(() => _apply(r));
      if (mounted) snack(context, 'اتحفظت إعدادات الباك أب ✓');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _now() async {
    setState(() => _busy = true);
    try {
      final r = await Api.req('POST', '/api/manager/backup/now') as Map;
      setState(() => _apply(r));
      final res = (r['result'] as Map?) ?? {};
      if (mounted) {
        snack(
            context,
            res['tg'] == true
                ? 'اتعمل باك أب واتبعت على تيليجرام ✓'
                : res['tg'] == false
                    ? 'اتعمل باك أب على السيرفر — تيليجرام: ${res['tg_err']}'
                    : 'اتعمل باك أب على السيرفر ✓',
            error: res['tg'] == false);
      }
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// اختيارات الاسترجاع + تأكيد
  Future<Map<String, dynamic>?> _restoreOptions(String what, {bool askPass = false}) async {
    bool env = false, proofs = true;
    final pw = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('استرجاع باك أب'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('هترجّع: $what\n\nكل البيانات الحالية (الطلبات والإعدادات والكروت…) هتتبدل بالنسخة دي. '
                  'السيرفر بياخد نسخة أمان من الوضع الحالي الأول، وبعدين بيعيد تشغيل نفسه.',
                  style: const TextStyle(fontSize: 13)),
              if (askPass)
                TextField(
                  controller: pw,
                  obscureText: true,
                  decoration: const InputDecoration(
                      labelText: 'باسورد الباك أب', helperText: 'سيبه فاضي لو الملف مش مشفّر أو نفس الباسورد الحالي'),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: proofs,
                onChanged: (v) => setD(() => proofs = v),
                title: const Text('رجّع صور التحويل (لو موجودة)', style: TextStyle(fontSize: 13)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: env,
                onChanged: (v) => setD(() => env = v),
                title: const Text('رجّع ملف .env كمان', style: TextStyle(fontSize: 13)),
                subtitle: const Text('للنقل لسيرفر جديد بس — فيه بيانات SAS ومفتاح المدير', style: TextStyle(fontSize: 11)),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kStRed),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('استرجع'),
            ),
          ],
        ),
      ),
    );
    final r = ok == true ? {'env': env, 'proofs': proofs, 'password': pw.text} : null;
    pw.dispose();
    return r;
  }

  Future<void> _afterRestore(Map r) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('اتعمل الاسترجاع ✓'),
        content: Text('اترجّع: ${(r['restored'] as List?)?.join('، ') ?? ''}\n${r['note'] ?? ''}'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('تمام'))],
      ),
    );
    await Future.delayed(const Duration(seconds: 4));
    if (mounted) _load();
  }

  Future<void> _restoreLocal(Map f) async {
    final o = await _restoreOptions('${f['name']}\n(${_time(f['created_at'])})');
    if (o == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await Api.req('POST', '/api/manager/backup/restore', {
        'name': f['name'],
        'env': o['env'],
        'proofs': o['proofs'],
      }) as Map;
      await _afterRestore(r);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFile() async {
    Map? pick;
    try {
      pick = await Native.pickFile();
    } catch (e) {
      if (mounted) snack(context, 'مقدرتش أفتح الملف: $e', error: true);
      return;
    }
    final bytes = pick?['bytes'] as List<int>?;
    final name = '${pick?['name'] ?? 'backup'}';
    if (bytes == null || !mounted) return;
    final o = await _restoreOptions('$name (${_size(bytes.length)})', askPass: true);
    if (o == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final r = await Api.upload('/api/manager/backup/restore-upload', 'file', name, bytes, {
        if ((o['password'] as String).isNotEmpty) 'password': o['password'] as String,
        'env': '${o['env']}',
        'proofs': '${o['proofs']}',
      }) as Map;
      await _afterRestore(r);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(Map f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('مسح النسخة'),
        content: Text('تمسح ${f['name']} من السيرفر؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لأ')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('امسح')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await Api.req('DELETE', '/api/manager/backup/${Uri.encodeComponent('${f['name']}')}') as Map;
      setState(() => _apply(r));
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Widget _field(TextEditingController c, String label, {String? hint, bool number = true, bool secret = false}) => Padding(
        padding: const EdgeInsets.only(top: 10),
        child: TextField(
          controller: c,
          obscureText: secret,
          keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
          decoration: InputDecoration(labelText: label, helperText: hint, helperMaxLines: 3),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = (_d?['settings'] as Map?) ?? {};
    final last = (_d?['last'] as Map?) ?? {};
    final files = ((_d?['files'] as List?) ?? const []).whereType<Map>().toList();
    return Scaffold(
      appBar: AppBar(title: const Text('الباك أب')),
      body: _d == null
          ? Center(
              child: _err != null
                  ? Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_err!, style: const TextStyle(color: kStRed)),
                      TextButton(onPressed: _load, child: const Text('جرّب تاني')),
                    ])
                  : const CircularProgressIndicator(),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
                CardBox(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      const Icon(Icons.backup_outlined, color: kAccent),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('آخر باك أب', style: TextStyle(fontWeight: FontWeight.bold))),
                      Text(_time(last['at']), style: TextStyle(color: kMuted, fontSize: 12)),
                    ]),
                    const SizedBox(height: 6),
                    if (last['error'] != null)
                      Text('فشل: ${last['error']}', style: const TextStyle(color: kStRed, fontSize: 12))
                    else if (last['name'] != null) ...[
                      Text('${last['name']} — ${_size(last['size'])}${last['encrypted'] == true ? ' 🔒' : ''}${last['sas'] == true ? ' + SAS' : ''}',
                          textDirection: TextDirection.ltr, style: TextStyle(color: kMuted, fontSize: 12)),
                      Text(
                        last['tg'] == true
                            ? 'اتبعت على تيليجرام ✓'
                            : last['tg'] == false
                                ? 'ما اتبعتش على تيليجرام: ${last['tg_err']}'
                                : 'على السيرفر بس',
                        style: TextStyle(fontSize: 12, color: last['tg'] == false ? kStYellow : kStGreen),
                      ),
                    ] else
                      Text('لسه مفيش باك أب', style: TextStyle(color: kMuted, fontSize: 12)),
                    if (_d?['next_at'] != null)
                      Text('الباك أب الجاي: ${_time(_d!['next_at'])}', style: TextStyle(color: kMuted, fontSize: 12)),
                    if (_d?['tg_ready'] != true)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text('⚠ تيليجرام مش متظبط — ظبطه من «خطوط WE» ← الإعدادات',
                            style: TextStyle(color: kStYellow, fontSize: 12)),
                      ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _busy ? null : _now,
                      icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                      label: const Text('اعمل باك أب دلوقتي'),
                    ),
                  ]),
                ),
                CardBox(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const Text('الإعدادات', style: TextStyle(fontWeight: FontWeight.bold)),
                    Text('السيرفر بياخد الباك أب ويبعته لوحده حتى لو برنامج المدير مقفول.',
                        style: TextStyle(color: kMuted, fontSize: 12)),
                    _field(_hours, 'باك أب كل كام ساعة', hint: '0 = مقفول. مثلاً 24 = مرة في اليوم'),
                    _field(_keep, 'يحتفظ بكام نسخة على السيرفر', hint: 'الأقدم بيتمسح لوحده'),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _tg,
                      onChanged: (v) => setState(() => _tg = v),
                      title: const Text('ابعته على تيليجرام'),
                      subtitle: const Text('نفس البوت والشات بتوع تنبيهات WE', style: TextStyle(fontSize: 11)),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _sas,
                      onChanged: (v) => setState(() => _sas = v),
                      title: const Text('ضم قاعدة بيانات SAS4'),
                      subtitle: const Text('المشتركين والباقات والأرصدة والمتبقي والكروت — الاسترجاع بتاعها يدوي من السيرفر',
                          style: TextStyle(fontSize: 11)),
                    ),
                    if (_sas)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _sasAcct,
                        onChanged: (v) => setState(() => _sasAcct = v),
                        title: const Text('ضم سجلات الاستهلاك (radacct)'),
                        subtitle: const Text('كبيرة جدًا — ممكن الملف يعدّي حد تيليجرام (50 ميجا) ويتحفظ على السيرفر بس',
                            style: TextStyle(fontSize: 11)),
                      ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _proofs,
                      onChanged: (v) => setState(() => _proofs = v),
                      title: const Text('ضم صور التحويل'),
                      subtitle: const Text('بتكبّر الملف — حد تيليجرام 50 ميجا', style: TextStyle(fontSize: 11)),
                    ),
                    _field(_pass, s['has_pass'] == true ? 'غيّر باسورد التشفير 🔒' : 'باسورد التشفير (مستحسن)',
                        number: false,
                        secret: true,
                        hint: 'الملف فيه بيانات حساسة (باسورد WE والتوكنات) — بالباسورد مفيش حد يقدر يفتحه من تيليجرام. '
                            'احفظ الباسورد في مكان أمين: من غيره مش هتعرف ترجّع.'),
                    if (s['has_pass'] == true)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: _busy ? null : () => _save(clearPass: true),
                          child: const Text('شيل الباسورد', style: TextStyle(color: kStRed)),
                        ),
                      ),
                    const SizedBox(height: 10),
                    FilledButton(onPressed: _busy ? null : _save, child: const Text('حفظ')),
                  ]),
                ),
                CardBox(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const Text('الاسترجاع', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _restoreFile,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('استرجاع من ملف (من تيليجرام مثلاً)'),
                    ),
                    const SizedBox(height: 8),
                    if (files.isEmpty) Text('مفيش نسخ على السيرفر', style: TextStyle(color: kMuted, fontSize: 12)),
                    for (final f in files)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        leading: Icon(
                            '${f['name']}'.endsWith('.mbk') ? Icons.lock_outline : Icons.inventory_2_outlined,
                            color: kMuted),
                        title: Text(_time(f['created_at'])),
                        subtitle: Text('${_size(f['size'])}  •  ${f['name']}',
                            textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 11)),
                        trailing: PopupMenuButton<String>(
                          onSelected: (v) => v == 'r' ? _restoreLocal(f) : _delete(f),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'r', child: Text('استرجع النسخة دي')),
                            PopupMenuItem(value: 'd', child: Text('امسحها')),
                          ],
                        ),
                      ),
                  ]),
                ),
              ]),
            ),
    );
  }
}
