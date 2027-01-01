import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart';
import '../main.dart';
import 'messages_page.dart';
import 'agent_page.dart';
import 'wa_page.dart';
import 'backup_page.dart';
import 'sstp_page.dart';
import 'updates_page.dart';
import '../update_service.dart';
import '../quiet_card.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

String fmtNum(dynamic v) {
  final n = num.tryParse('${v ?? ''}');
  if (n == null) return '';
  return n == n.roundToDouble() ? n.toInt().toString() : n.toString();
}

class _SettingsPageState extends State<SettingsPage> with WidgetsBindingObserver {
  final _local = TextEditingController();
  final _external = TextEditingController();
  final _key = TextEditingController();
  final _payVf = TextEditingController();
  final _payIpa = TextEditingController();
  final _payNote = TextEditingController();
  final _payTimer = TextEditingController();
  final _maxVf = TextEditingController(); // أقصى مبلغ للتحويل الواحد
  final _maxIpa = TextEditingController();
  int _autoProof = 1; // دقايق الإضافة التلقائية بعد رفع صورة التحويل، 0 = مقفولة
  bool _autoTopup = true; // التوجل الرئيسي للشحن التلقائي
  bool _ocrAvail = false;
  String? _payUpdated;
  bool _paySaving = false;
  bool _notif = false;
  bool _alertSound = true;
  bool _notifDismiss = true;
  List<Map> _apps = [];
  Set<String> _vfPkgs = {};
  Set<String> _ipaPkgs = {};
  bool _batteryOptimized = true;
  int _proofKeep = 0;        // مسح صور التحويلات بعد كام يوم (0 = متقفول)
  int _txKeep = 0;           // مسح سجلات التحويلات بعد كام يوم (0 = متقفول)
  int _proofCount = 0, _completedCount = 0;
  bool _retSaving = false;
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
    if (state == AppLifecycleState.resumed) {
      _checkPerms();
      _loadDiag();
    }
  }

  Future<void> _load() async {
    final p = await Settings.prefs();
    _local.text = p.getString(Settings.kLocal) ?? '';
    _external.text = p.getString(Settings.kExternal) ?? p.getString(Settings.kServer) ?? '';
    _key.text = p.getString(Settings.kKey) ?? '';
    Set<String> split(String? v) => (v ?? '').split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    _vfPkgs = split(p.getString(Settings.kVfPkgs));
    _ipaPkgs = split(p.getString(Settings.kIpaPkgs));
    Native.listApps().then((a) {
      if (mounted) setState(() => _apps = a);
    }).catchError((_) {});
    await _checkPerms();
    _loadDiag();
    _loadPay();
    _loadAutoProof();
    _loadRetention();
  }

  Future<void> _loadAutoProof() async {
    try {
      final r = await Api.req('GET', '/api/manager/auto-proof') as Map;
      if (mounted) setState(() {
        _autoProof = (r['minutes'] as num?)?.toInt() ?? 1;
        _autoTopup = r['auto_topup'] != false;
        _ocrAvail = r['ocr_available'] == true;
      });
    } catch (_) {}
  }

  Future<void> _setAutoTopup(bool v) async {
    final old = _autoTopup;
    setState(() => _autoTopup = v);
    try {
      await Api.req('PUT', '/api/manager/auto-proof', {'minutes': _autoProof, 'auto_topup': v});
    } on ApiError catch (e) {
      if (mounted) {
        setState(() => _autoTopup = old);
        snack(context, e.message, error: true);
      }
    }
  }

  Future<void> _setAutoProof(int m) async {
    final old = _autoProof;
    setState(() => _autoProof = m);
    try {
      await Api.req('PUT', '/api/manager/auto-proof', {'minutes': m});
    } on ApiError catch (e) {
      if (mounted) {
        setState(() => _autoProof = old);
        snack(context, e.message, error: true);
      }
    }
  }

  static const _retDays = [0, 7, 14, 30, 60, 90, 180, 365];
  String _retLabel(int d) {
    if (d == 0) return 'متقفول';
    if (d == 7) return 'أسبوع';
    if (d == 14) return 'أسبوعين';
    if (d == 30) return 'شهر';
    if (d == 60) return 'شهرين';
    if (d == 90) return '3 شهور';
    if (d == 180) return '6 شهور';
    if (d == 365) return 'سنة';
    return '$d يوم';
  }

  Future<void> _loadRetention() async {
    try {
      final r = await Api.req('GET', '/api/manager/retention') as Map;
      if (!mounted) return;
      setState(() {
        _proofKeep = (r['proof_keep_days'] as num?)?.toInt() ?? 0;
        _txKeep = (r['tx_keep_days'] as num?)?.toInt() ?? 0;
        _proofCount = (r['proof_count'] as num?)?.toInt() ?? 0;
        _completedCount = (r['completed_count'] as num?)?.toInt() ?? 0;
      });
    } catch (_) {}
  }

  Future<void> _saveRetention() async {
    setState(() => _retSaving = true);
    try {
      final r = await Api.req('PUT', '/api/manager/retention',
          {'proof_keep_days': _proofKeep, 'tx_keep_days': _txKeep}) as Map;
      if (!mounted) return;
      final ci = (r['cleaned_images'] as num?)?.toInt() ?? 0;
      final cr = (r['cleaned_records'] as num?)?.toInt() ?? 0;
      snack(context, 'اتحفظ. اتمسح دلوقتي: $ci صورة و$cr سجل.');
      await _loadRetention();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _retSaving = false);
    }
  }

  Future<void> _loadPay() async {
    try {
      final r = await Api.req('GET', '/api/manager/payment-info') as Map;
      if (!mounted) return;
      setState(() {
        _payVf.text = '${r['vodafone'] ?? ''}';
        _payIpa.text = '${r['instapay'] ?? ''}';
        _payNote.text = '${r['note'] ?? ''}';
        _payTimer.text = '${r['timer_notice'] ?? ''}';
        _maxVf.text = fmtNum(r['max_vodafone']);
        _maxIpa.text = fmtNum(r['max_instapay']);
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
        'timer_notice': _payTimer.text.trim(),
        if (double.tryParse(_maxVf.text.trim()) != null) 'max_vodafone': double.parse(_maxVf.text.trim()),
        if (double.tryParse(_maxIpa.text.trim()) != null) 'max_instapay': double.parse(_maxIpa.text.trim()),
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
      _notif = await Native.hasNotifAccess();
      _batteryOptimized = await Native.isBatteryOptimized();
      _alertSound = (await SharedPreferences.getInstance()).getBool('alerts_sound') ?? true;
      _notifDismiss = (await SharedPreferences.getInstance()).getBool('notif_dismiss') ?? true;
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

  Future<void> _clientErrors() async {
    List list = [];
    try {
      final j = await Api.req('GET', '/api/manager/client-errors') as Map;
      list = (j['data'] as List?) ?? [];
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
      return;
    }
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('رسايل من غير ترجمة'),
        content: SizedBox(
          width: double.maxFinite,
          child: list.isEmpty
              ? const Text('مفيش — كل الرسايل اللي ظهرت للعملاء كانت بالعربي ✓')
              : ListView(shrinkWrap: true, children: [
                  for (final e in list.cast<Map>())
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: SelectableText('${e['msg']}', textDirection: TextDirection.ltr),
                      subtitle: Text('اتكررت ${e['n']} مرة'),
                    ),
                ]),
        ),
        actions: [
          if (list.isNotEmpty)
            TextButton(
              onPressed: () async {
                await Api.req('DELETE', '/api/manager/client-errors');
                if (c.mounted) Navigator.pop(c);
              },
              child: const Text('امسح القايمة'),
            ),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('تمام')),
        ],
      ),
    );
  }

  @override
  /// تثبيت التشغيل على شاومي/أوبو/فيفو — «التشغيل التلقائي» هو الإعداد اللي بيمنع النظام من قفل البرنامج
  Widget _keepRunningCard() => CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Row(children: [
            Icon(Icons.phonelink_lock, color: kStYellow),
            SizedBox(width: 8),
            Expanded(child: Text('خلّي البرنامج مايتقفلش (مهم لموبايل الشحن)',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
          ]),
          const SizedBox(height: 6),
          const Text('على شاومي/أوبو/فيفو النظام بيقفل البرنامج في الخلفية. لازم تعمل 3 حاجات:',
              style: TextStyle(color: kMuted, fontSize: 12.5)),
          const SizedBox(height: 8),
          const Text('١. فعّل «التشغيل التلقائي» (Autostart) للبرنامج.\n'
              '٢. في شاشة المهام الأخيرة، اقفل البرنامج 🔒 عشان مايتمسحش.\n'
              '٣. البطارية: بلا قيود (اللي عامله بالفعل).',
              style: TextStyle(fontSize: 13, height: 1.6)),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: () async {
              final ok = await Native.openAutostart();
              if (mounted && !ok) snack(context, 'افتح الأمان ← الأذونات ← التشغيل التلقائي، وفعّل البرنامج');
            },
            icon: const Icon(Icons.settings),
            label: const Text('افتح إعداد «التشغيل التلقائي»'),
          ),
        ]),
      );

  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
      const QuietCard(),
      CardBox(
        child: SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: Icon(_alertSound ? Icons.volume_up : Icons.volume_off,
              color: _alertSound ? kAccent : kMuted),
          value: _alertSound,
          onChanged: (v) async {
            await (await SharedPreferences.getInstance()).setBool('alerts_sound', v);
            if (mounted) setState(() => _alertSound = v);
          },
          title: const Text('صوت التنبيهات'),
          subtitle: Text(_alertSound
              ? 'التنبيهات تشتغل بصوت وصفّارة'
              : 'صامتة — تظهر في شريط الإشعارات بدون صوت'),
        ),
      ),
      _keepRunningCard(),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.vpn_lock, color: kAccent),
          title: const Text('اتصال SSTP بالشبكة'),
          subtitle: const Text('اتصل بالميكروتيك من أي مكان وادخل على أجهزة الشبكة'),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SstpPage())),
        ),
      ),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.backup_outlined, color: kAccent),
          title: const Text('الباك أب'),
          subtitle: const Text('نسخ تلقائي للسيرفر كل كام ساعة + إرسال على تيليجرام + استرجاع'),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BackupPage())),
        ),
      ),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.bolt, color: kAccent),
          title: const Text('الشحن الآلي لـ WE'),
          subtitle: const Text('موبايل الشحن بيشحن الباقة الإضافية لوحده — ترتيب الدفع، الحدود، جروبات الكابتشا'),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AgentPage())),
        ),
      ),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.chat, color: kAccent),
          title: const Text('واتساب العملاء'),
          subtitle: const Text('إشعارات للعميل عند الشحن والباقات وقرب انتهاء الباقة'),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WaPage())),
        ),
      ),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.translate, color: kAccent),
          title: const Text('رسايل أخطاء العملاء من غير ترجمة'),
          subtitle: const Text('رسايل جات للعميل بالإنجليزي — العميل شاف رسالة عربي عامة. ابعتها عشان تتضاف ترجمتها'),
          trailing: const Icon(Icons.chevron_left),
          onTap: _clientErrors,
        ),
      ),
      CardBox(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.download_for_offline_outlined, color: kAccent),
          title: const Text('تحديث برنامج المدير'),
          subtitle: const Text('يتأكد من السيرفر لو فيه نسخة أحدث وينزّلها'),
          onTap: () => ManagerUpdate.check(context, manual: true),
        ),
      ),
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
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('ألوان كروت المشتركين', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: statusOpacity.value > 0,
            title: const Text('تظليل الكروت بلون الحالة'),
            subtitle: Text(statusOpacity.value > 0 ? 'قوة التظليل: ${(statusOpacity.value * 100).round()}%' : 'مقفول — الكارت عادي وحواليه إطار بلون الحالة',
                style: TextStyle(color: kMuted, fontSize: 12)),
            onChanged: (on) async {
              final p = await Settings.prefs();
              await p.setBool('status_shading', on);
              setState(() => statusOpacity.value = on ? (p.getDouble('status_opacity') ?? 0.45).clamp(0.05, 0.9) : 0);
            },
          ),
          if (statusOpacity.value > 0)
            Slider(
              value: statusOpacity.value.clamp(0.05, 0.9),
              min: 0.05,
              max: 0.9,
              divisions: 17,
              label: '${(statusOpacity.value * 100).round()}%',
              onChanged: (v) => setState(() => statusOpacity.value = v),
              onChangeEnd: (v) async => (await Settings.prefs()).setDouble('status_opacity', v),
            ),
          Row(children: [
            for (final c in const [kStGreen, kStGrey, kStYellow, kStRed])
              Expanded(
                child: Container(
                  height: 34,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: stBg(c),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: stBorder(c)),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 4),
          const Row(children: [
            Expanded(child: Text('متصل', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: kMuted))),
            Expanded(child: Text('غير متصل', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: kMuted))),
            Expanded(child: Text('خلص جيجا', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: kMuted))),
            Expanded(child: Text('منتهي', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: kMuted))),
          ]),
        ]),
      ),
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('بيانات التحويل اللي بتظهر للعملاء', style: TextStyle(fontWeight: FontWeight.bold)),
          if (_payUpdated != null)
            Text('آخر تحديث: $_payUpdated', style: TextStyle(color: kMuted, fontSize: 12)),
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
          const SizedBox(height: 10),
          TextField(
            controller: _payTimer,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: 'تنبيه العميل بعد تسجيل طلب التحويل',
              helperText: 'بيظهر للعميل في رسالة تنبيه أول ما يسجّل الطلب وجنب العداد. اكتب {minutes} مكان عدد الدقايق. فاضي = التنبيه الافتراضي',
              helperMaxLines: 3,
            ),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _maxVf,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'أقصى مبلغ — المحفظة', suffixText: 'ج.م'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _maxIpa,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'أقصى مبلغ — إنستاباي', suffixText: 'ج.م'),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          Text('سيب أي خانة فاضية عشان تخفي طريقة الدفع دي عن العملاء.',
              style: TextStyle(color: kMuted, fontSize: 12)),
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
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _autoTopup,
            onChanged: _setAutoTopup,
            title: const Text('الشحن التلقائي (إضافة الرصيد تلقائيًا)'),
            subtitle: Text(
                _autoTopup
                    ? 'الطلبات اللي يطابقها إشعار التحويل، أو صورة مؤكدة، يتضاف رصيدها تلقائيًا.'
                    : 'موقوف — كل الطلبات تستنى موافقتك اليدوية حتى لو الإشعار طابق.',
                style: const TextStyle(fontSize: 12)),
          ),
        ]),
      ),
      if (_autoTopup)
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _autoProof > 0,
            onChanged: (on) => _setAutoProof(on ? 1 : 0),
            title: const Text('إضافة الرصيد تلقائي بعد رفع صورة التحويل'),
            subtitle: Text(
                _autoProof > 0
                    ? 'لو العميل رفع الصورة ومراجعتهاش خلال ${_autoProof == 1 ? 'دقيقة' : '$_autoProof دقايق'}، الرصيد يتضاف وتراجعه بعدين (سليمة / مشبوهة). من غير صورة الطلب يفضل متعلق.'
                    : 'مقفولة — طلبات الصور بتستنى موافقتك',
                style: const TextStyle(fontSize: 12)),
          ),
          if (_autoProof > 0)
            Row(children: [
              const Text('المهلة بعد رفع الصورة:'),
              const Spacer(),
              DropdownButton<int>(
                value: const [1, 2, 5, 10, 15, 30, 60].contains(_autoProof) ? _autoProof : 1,
                items: [for (final m in const [1, 2, 5, 10, 15, 30, 60]) DropdownMenuItem(value: m, child: Text(m == 1 ? 'دقيقة واحدة' : '$m دقايق'))],
                onChanged: (v) => _setAutoProof(v ?? 1),
              ),
            ]),
        ]),
      ),
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('تخفيف حجم البيانات', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('مسح تلقائي للتحويلات اللي تمت بس — القديمة منها. «متقفول» = يفضل محفوظ للأبد.',
              style: TextStyle(color: kMuted, fontSize: 12)),
          const SizedBox(height: 10),
          Row(children: [
            const Expanded(child: Text('مسح صور التحويلات بعد')),
            DropdownButton<int>(
              value: _retDays.contains(_proofKeep) ? _proofKeep : 0,
              items: [for (final d in _retDays) DropdownMenuItem(value: d, child: Text(_retLabel(d)))],
              onChanged: (v) => setState(() => _proofKeep = v ?? 0),
            ),
          ]),
          Text('بيمسح صورة التحويل بس ويسيب السجل. عندك دلوقتي $_proofCount صورة.',
              style: TextStyle(color: kMuted, fontSize: 11.5)),
          const SizedBox(height: 10),
          Row(children: [
            const Expanded(child: Text('مسح سجلات التحويلات بعد')),
            DropdownButton<int>(
              value: _retDays.contains(_txKeep) ? _txKeep : 0,
              items: [for (final d in _retDays) DropdownMenuItem(value: d, child: Text(_retLabel(d)))],
              onChanged: (v) => setState(() => _txKeep = v ?? 0),
            ),
          ]),
          Text('بيمسح السجل كله (والصورة معاه). عندك دلوقتي $_completedCount تحويل تمّ.',
              style: TextStyle(color: kMuted, fontSize: 11.5)),
          const SizedBox(height: 6),
          Text('⚠️ المسح نهائي ومبيرجعش. الطلبات المعلّقة/قيد المراجعة مش بتتمسح.',
              style: TextStyle(color: Colors.orange.shade300, fontSize: 11.5)),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _retSaving ? null : _saveRetention,
            icon: const Icon(Icons.cleaning_services),
            label: Text(_retSaving ? 'جاري الحفظ والتنظيف...' : 'حفظ وتطبيق المسح الآن'),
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
          const SizedBox(height: 14),
          FilledButton(onPressed: _save, child: const Text('حفظ واختبار')),
          if (_status != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_status!)),
        ]),
      ),
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('تأكيد التحويل من الإشعارات', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('اختار البرنامج اللي بيوصلك منه إشعار استلام الفلوس، والتحليل الذكي بيقرا الإشعار ويأكد التحويل للعميل.',
              style: TextStyle(color: kMuted, fontSize: 12)),
          const SizedBox(height: 8),
          _appPicker('برامج المحافظ (فودافون كاش، AxisPay، أي محفظة)', Icons.account_balance_wallet_outlined, _vfPkgs, Settings.kVfPkgs),
          _appPicker('برنامج إنستاباي', Icons.flash_on_outlined, _ipaPkgs, Settings.kIpaPkgs),
          const Divider(),
          _permTile(_notif, 'قراءة الإشعارات', 'مفعّلة — الإشعارات بتتبعت تلقائي', 'لازم تتفعل عشان التأكيد التلقائي',
              () => Native.openNotifAccess()),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.radar),
            title: const Text('مراقبة مستمرة في الخلفية'),
            subtitle: const Text('بيشيّك كل دقيقة على طلبات الشحن وتذاكر الدعم حتى والموبايل في وضع الخمول (بيظهر إشعار صغير ثابت)',
                style: TextStyle(fontSize: 12)),
            value: _keepAlive,
            onChanged: (v) async {
              setState(() => _keepAlive = v);
              await Native.setKeepAlive(v);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(_notifDismiss ? Icons.notifications_off_outlined : Icons.notifications_none,
                color: _notifDismiss ? kAccent : kMuted),
            title: const Text('مسح الإشعارات بعد قراءتها'),
            subtitle: const Text('أول ما البرنامج يقرا إشعار التحويل ويبعته، يمسحه من شريط الإشعارات — عشان لا يحصل تضارب أو تكرار. '
                'بيمسح بس إشعار تطبيق المحفظة المخصّص؛ مابيلمسش إشعارات الرسائل (SMS) ولا بيكتم صوت الهاتف.',
                style: TextStyle(fontSize: 12)),
            value: _notifDismiss,
            onChanged: (v) async {
              setState(() => _notifDismiss = v);
              await (await SharedPreferences.getInstance()).setBool('notif_dismiss', v);
            },
          ),
          _permTile(!_batteryOptimized, 'العمل في الخلفية', 'مستثنى من توفير البطارية',
              'فعّلها عشان النظام ميوقفش التطبيق', () => Native.openBatterySettings()),
          const SizedBox(height: 6),
          Text(
            'لو «المدير» باهت في قايمة قراءة الإشعارات (أندرويد 13+): افتح إعدادات التطبيق ← النقط الـ3 فوق ← '
            '"السماح بالإعدادات المحظورة"، وبعدين فعّل قراءة الإشعارات.',
            style: TextStyle(color: kMuted, fontSize: 12),
          ),
          TextButton(onPressed: Native.openAppSettings, child: const Text('فتح إعدادات التطبيق')),
        ]),
      ),
      CardBox(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Expanded(child: Text('فحص قراءة الإشعارات', style: TextStyle(fontWeight: FontWeight.bold))),
            IconButton(onPressed: _loadDiag, icon: const Icon(Icons.refresh), tooltip: 'تحديث'),
          ]),
          Text(_listenerLine(), style: TextStyle(color: _diagAt == null ? Colors.orange : kMuted, fontSize: 12)),
          const SizedBox(height: 6),
          if (_diag.isEmpty)
            const Text('لسه مفيش إشعارات وصلت من البرامج المختارة فوق.', style: TextStyle(color: kMuted, fontSize: 12))
          else
            for (final d in _diag.reversed.take(15))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 46, child: Text(_hm(d['t']), style: const TextStyle(color: kMuted, fontSize: 11))),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${_appName('${d['pkg']}')}  (${d['pkg']})',
                          style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis),
                      Text(_diagResult('${d['r']}'),
                          style: TextStyle(fontSize: 11, color: '${d['r']}' == 'sent' ? kStGreen : ('${d['r']}' == 'ignored' ? kMuted : Colors.orange))),
                    ]),
                  ),
                ]),
              ),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: () async {
              await Native.rebindListener();
              if (mounted) snack(context, 'تم إعادة تشغيل خدمة قراءة الإشعارات');
              Future.delayed(const Duration(seconds: 2), _loadDiag);
            },
            icon: const Icon(Icons.restart_alt),
            label: const Text('إعادة تشغيل خدمة القراءة'),
          ),
        ]),
      ),
    ]);
  }

  bool _keepAlive = true;
  List<Map> _diag = [];
  int? _diagAt, _diagOff, _diagBeat;

  Future<void> _loadDiag() async {
    final p = await Settings.prefs();
    try {
      _diag = (jsonDecode(p.getString('notif_debug') ?? '[]') as List).whereType<Map>().toList();
    } catch (_) {
      _diag = [];
    }
    _keepAlive = p.getBool('keep_alive') ?? true;
    _diagAt = int.tryParse(p.getString('notif_listener_at') ?? '');
    _diagOff = int.tryParse(p.getString('notif_listener_off') ?? '');
    _diagBeat = int.tryParse(p.getString('notif_listener_beat') ?? '');
    if (mounted) setState(() {});
  }

  String _hm(dynamic ms) {
    final v = ms is num ? ms.toInt() : int.tryParse('$ms');
    if (v == null) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(v);
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  String _listenerLine() {
    if (_diagAt == null) return 'خدمة القراءة لسه ماشتغلتش — دوس «إعادة تشغيل خدمة القراءة» أو اقفل قراءة الإشعارات وافتحها تاني';
    final on = DateTime.fromMillisecondsSinceEpoch(_diagAt!);
    final off = _diagOff == null ? null : DateTime.fromMillisecondsSinceEpoch(_diagOff!);
    final stopped = off != null && off.isAfter(on);
    // النبضة: الخدمة بتكتب كل 30 ثانية — لو قدمت يبقى واقفة حتى لو النظام قايل إنها متوصلة
    final beat = _diagBeat == null ? null : DateTime.fromMillisecondsSinceEpoch(_diagBeat!);
    if (!stopped && beat != null && DateTime.now().difference(beat).inMinutes >= 3) {
      return 'خدمة القراءة مش شغالة دلوقتي (آخر مرة اشتغلت ${beat.toString().substring(0, 16)}) — '
          'البرنامج بيحاول يشغّلها لوحده، أو دوس «إعادة تشغيل خدمة القراءة»';
    }
    return stopped
        ? 'خدمة القراءة وقفت ${off.toString().substring(0, 16)} — دوس «إعادة تشغيل خدمة القراءة»'
        : 'خدمة القراءة شغالة من ${on.toString().substring(0, 16)}'
            '${beat != null ? ' • آخر فحص ${_hm(_diagBeat)}' : ''}';
  }

  String _diagResult(String r) {
    if (r == 'sent') return 'اتبعت للسيرفر ✓';
    if (r == 'ignored') return 'اتساب — البرنامج ده مش متختار فوق';
    if (r == 'summary') return 'إشعار تجميعي (اتساب)';
    if (r == 'empty') return 'إشعار فاضي';
    if (r == 'dup') return 'متكرر (اتبعت قبل كده)';
    if (r == 'rebind') return 'خدمة القراءة كانت واقفة — اتعمل لها إعادة تشغيل تلقائي';
    if (r.startsWith('queued')) return 'اتحفظ ومتبعتش: ${r.substring(r.indexOf(':') + 1)} — هيتبعت لما السيرفر يرد';
    return r;
  }

  String _appName(String pkg) =>
      pkg == 'listener' ? 'خدمة القراءة' : '${_apps.firstWhere((a) => a['package'] == pkg, orElse: () => {'name': pkg})['name']}';

  Widget _appPicker(String title, IconData icon, Set<String> selected, String key) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon, color: kAccent),
        title: Text(title),
        subtitle: Text(selected.isEmpty ? 'مش متحدد' : selected.map(_appName).join('، '),
            style: TextStyle(color: selected.isEmpty ? Colors.orange.shade300 : kMuted)),
        trailing: const Icon(Icons.chevron_left),
        onTap: () => _pickApps(title, selected, key),
      );

  Future<void> _pickApps(String title, Set<String> selected, String key) async {
    if (_apps.isEmpty) {
      try {
        _apps = await Native.listApps();
      } catch (_) {}
    }
    if (!mounted) return;
    final chosen = {...selected};
    var filter = '';
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          final list = _apps
              .where((a) => filter.isEmpty || '${a['name']} ${a['package']}'.toLowerCase().contains(filter.toLowerCase()))
              .toList();
          return Directionality(
            textDirection: TextDirection.rtl,
            child: SizedBox(
              height: MediaQuery.of(c).size.height * 0.8,
              child: Column(children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'ابحث عن البرنامج', isDense: true),
                    onChanged: (v) => set(() => filter = v),
                  ),
                ),
                Expanded(
                  child: ListView(children: [
                    for (final a in list)
                      CheckboxListTile(
                        value: chosen.contains(a['package']),
                        onChanged: (v) => set(() => v == true ? chosen.add('${a['package']}') : chosen.remove(a['package'])),
                        title: Text('${a['name']}'),
                        subtitle: Text('${a['package']}', style: const TextStyle(fontSize: 11, color: kMuted)),
                      ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                    child: Text('حفظ (${chosen.length})'),
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
    if (ok != true) return;
    final p = await Settings.prefs();
    await p.setString(key, chosen.join(','));
    setState(() {
      selected
        ..clear()
        ..addAll(chosen);
    });
    if (mounted) snack(context, 'تم الحفظ');
  }
}
