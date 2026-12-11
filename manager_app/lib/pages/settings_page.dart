import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import 'messages_page.dart';
import 'updates_page.dart';
import 'templates_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> with WidgetsBindingObserver {
  final _local = TextEditingController();
  final _external = TextEditingController();
  final _key = TextEditingController();
  final _senders = TextEditingController();
  final _payVf = TextEditingController();
  final _payIpa = TextEditingController();
  final _payNote = TextEditingController();
  String? _payUpdated;
  bool _paySaving = false;
  bool _sms = false;
  bool _batteryOptimized = true;
  String? _status;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkPerms();
  }

  Future<void> _load() async {
    final p = await Settings.prefs();
    _local.text = p.getString(Settings.kLocal) ?? '';
    _external.text = p.getString(Settings.kExternal) ?? p.getString(Settings.kServer) ?? '';
    _key.text = p.getString(Settings.kKey) ?? '';
    _senders.text = p.getString(Settings.kSenders) ?? Settings.defaultSenders;
    if (p.getString(Settings.kSenders) == null) await p.setString(Settings.kSenders, Settings.defaultSenders);
    await _checkPerms();
    _loadPay();
  }

  Future<void> _loadPay() async {
    try {
      final r = await Api.req('GET', '/api/manager/payment-info') as Map;
      if (!mounted) return;
      setState(() {
        _payVf.text = '${r['vodafone'] ?? ''}';
        _payIpa.text = '${r['instapay'] ?? ''}';
        _payNote.text = '${r['note'] ?? ''}';
        _payUpdated = r['updated']?.toString();
      });
    } catch (_) {}
  }

  Future<void> _savePay() async {
    setState(() => _paySaving = true);
    try {
      final r = await Api.req('POST', '/api/manager/payment-info', {
        'vodafone': _payVf.text.trim(),
        'instapay': _payIpa.text.trim(),
        'note': _payNote.text.trim(),
      }) as Map;
      if (mounted) {
        setState(() {
          _payVf.text = '${r['vodafone'] ?? ''}';
          _payUpdated = r['updated']?.toString();
        });
        snack(context, 'تم التحديث — العملاء هيشوفوا البيانات الجديدة فورًا');
      }
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _paySaving = false);
  }

  Future<void> _checkPerms() async {
    try {
      _sms = await Native.hasSmsPermission();
      _batteryOptimized = await Native.isBatteryOptimized();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _save() async {
    final p = await Settings.prefs();
    await p.setString(Settings.kLocal, _local.text.trim());
    await p.setString(Settings.kExternal, _external.text.trim());
    await p.remove(Settings.kServer);
    Resolver.current = null;
    await p.setString(Settings.kKey, _key.text.trim());
    await p.setString(Settings.kSenders, _senders.text.trim());
    if (mounted) snack(context, 'تم الحفظ');
    _test();
    _loadPay();
  }

  Future<void> _test() async {
    setState(() => _status = 'جاري الفحص...');
    try {
      final r = await Api.req('GET', '/api/manager/ping') as Map;
      final via = Resolver.via.isEmpty ? '' : ' (عن طريق ${Resolver.via})';
      setState(() => _status = r['sas'] == true
          ? '✓ متصل بسيرفر الشحن$via، ودخول الأدمن على SAS شغال'
          : '⚠ متصل بسيرفر الشحن$via، بس دخول SAS فشل: ${r['error']}');
    } on ApiError catch (e) {
      setState(() => _status = '✗ ${e.message}');
    }
  }

  Widget _permTile(bool ok, String title, String okText, String badText, VoidCallback onFix) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(ok ? Icons.check_circle : Icons.error, color: ok ? Colors.green : Colors.red),
        title: Text(title),
        subtitle: Text(ok ? okText : badText),
        trailing: ok ? null : TextButton(onPressed: onFix, child: const Text('تفعيل')),
      );

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.system_update, color: kAccent),
          title: const Text('تحديثات تطبيق العميل'),
          subtitle: const Text('انشر نسخة جديدة توصل للعملاء تلقائي'),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const UpdatesPage())),
        ),
      ),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.campaign_outlined, color: kAccent),
          title: const Text('رسائل العملاء'),
          subtitle: const Text('رسائل صيانة أو تنبيه بتظهر للعميل مرة واحدة'),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SentMessagesPage())),
        ),
      ),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.text_snippet_outlined, color: kAccent),
          title: const Text('قوالب رسائل التحويل'),
          subtitle: const Text('علّم التطبيق شكل رسائل فودافون كاش والبنك'),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => Scaffold(appBar: AppBar(title: const Text('قوالب الرسائل')), body: const TemplatesPage()),
          )),
        ),
      ),
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('بيانات التحويل اللي بتظهر للعملاء', style: TextStyle(fontWeight: FontWeight.bold)),
          if (_payUpdated != null)
            Text('آخر تحديث: $_payUpdated', style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
          const SizedBox(height: 10),
          TextField(
            controller: _payVf,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(labelText: 'رقم فودافون كاش', hintText: '010xxxxxxxx'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _payIpa,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(labelText: 'عنوان إنستاباي', hintText: 'name@instapay'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _payNote,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(labelText: 'ملاحظة للعميل'),
          ),
          const SizedBox(height: 6),
          Text('سيب أي خانة فاضية عشان تخفي طريقة الدفع دي عن العملاء.',
              style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _paySaving ? null : _savePay,
            icon: const Icon(Icons.sync),
            label: Text(_paySaving ? 'جاري التحديث...' : 'تحديث للعملاء'),
          ),
        ]),
      ),
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('سيرفر الشحن', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          TextField(
            controller: _local,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'الـ IP الداخلي',
              hintText: 'http://192.168.1.20:8090',
              helperText: 'بيتجرب الأول على الواي فاي (5 ثواني)',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _external,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'الـ IP الخارجي',
              hintText: 'http://41.x.x.x:8090',
              helperText: 'على الداتا على طول، أو بعد فشل الداخلي (12 ثانية)',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _key,
            textDirection: TextDirection.ltr,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'مفتاح المدير (MANAGER_KEY)'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _senders,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              labelText: 'المرسلين المسموحين',
              helperText: 'مفصولين بفاصلة. ضيف اسم البنك اللي بيبعتلك رسائل إنستاباي',
              helperMaxLines: 2,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton(onPressed: _save, child: const Text('حفظ واختبار')),
          if (_status != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_status!)),
        ]),
      ),
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('الصلاحيات', style: TextStyle(fontWeight: FontWeight.bold)),
          _permTile(_sms, 'قراءة الرسائل', 'مفعّلة — الرسائل بتتبعت تلقائي', 'لازم تتفعل عشان التأكيد التلقائي',
              () => Native.requestSmsPermission().then((_) => _checkPerms())),
          _permTile(!_batteryOptimized, 'العمل في الخلفية', 'مستثنى من توفير البطارية',
              'فعّلها عشان النظام ميوقفش التطبيق', () => Native.openBatterySettings()),
          const SizedBox(height: 6),
          Text(
            'لو زرار الصلاحية مش بيظهر حاجة (أندرويد 13+): افتح إعدادات التطبيق ← النقط الـ3 فوق ← '
            '"السماح بالإعدادات المحظورة"، وبعدين فعّل صلاحية الرسائل.',
            style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
          ),
          TextButton(onPressed: Native.openAppSettings, child: const Text('فتح إعدادات التطبيق')),
        ]),
      ),
    ]);
  }
}
