import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// اتصال SSTP بسيرفر الميكروتيك (محرك Open SSTP Client جوه البرنامج)
/// أكتر من حساب محفوظ، والتنقل بينهم بضغطة
class SstpPage extends StatefulWidget {
  const SstpPage({super.key});
  @override
  State<SstpPage> createState() => _SstpPageState();
}

class _SstpPageState extends State<SstpPage> {
  static const _kList = 'sstp_accounts';
  static const _kSel = 'sstp_selected';

  List<Map<String, dynamic>> _accounts = [];
  int _sel = 0;
  bool _connected = false;
  bool _busy = false;
  String _status = '';
  String _error = '';
  String _pin = '';
  String _pinNew = '';
  String _activeUser = '';
  String _activeHost = '';
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _init();
    _t = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final p = await Settings.prefs();
    var list = <Map<String, dynamic>>[];
    try {
      list = (jsonDecode(p.getString(_kList) ?? '[]') as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (_) {}
    if (list.isEmpty) {
      // أول مرة: الحساب اللي كان محفوظ قبل كده يبقى أول حساب في القايمة
      try {
        final m = await Native.sstpGet();
        if ('${m['host'] ?? ''}'.isNotEmpty) {
          list.add({
            'name': 'الحساب 1',
            'host': m['host'],
            'port': m['port'] ?? 443,
            'user': m['user'],
            'pass': m['pass'],
            'verify': m['verify'] == true,
            'allTraffic': m['allTraffic'] == true,
          });
          await p.setString(_kList, jsonEncode(list));
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _accounts = list;
      _sel = (p.getInt(_kSel) ?? 0).clamp(0, list.isEmpty ? 0 : list.length - 1);
    });
    _poll();
  }

  Future<void> _store() async {
    final p = await Settings.prefs();
    await p.setString(_kList, jsonEncode(_accounts));
    await p.setInt(_kSel, _sel);
  }

  Future<void> _poll() async {
    try {
      final m = await Native.sstpGet();
      if (!mounted) return;
      setState(() {
        _connected = m['connected'] == true;
        _status = '${m['status'] ?? ''}';
        _error = '${m['error'] ?? ''}';
        _pin = '${m['pin'] ?? ''}';
        _pinNew = '${m['pinNew'] ?? ''}';
        _activeUser = '${m['user'] ?? ''}';
        _activeHost = '${m['host'] ?? ''}';
      });
    } catch (_) {}
  }

  /// الحساب المتصل دلوقتي (حسب اليوزر والسيرفر اللي في المحرك)
  int get _activeIndex => _accounts.indexWhere((a) => a['user'] == _activeUser && a['host'] == _activeHost);

  Future<void> _connect(int i) async {
    final a = _accounts[i];
    setState(() {
      _busy = true;
      _sel = i;
    });
    await _store();
    try {
      if (_connected) {
        // تنقّل: افصل الحالي الأول
        await Native.sstpDisconnect();
        await Future.delayed(const Duration(seconds: 2));
      }
      await Native.sstpSave({
        'host': a['host'],
        'port': a['port'] ?? 443,
        'user': a['user'],
        'pass': a['pass'],
        'verify': a['verify'] == true,
        'allTraffic': a['allTraffic'] == true,
        'auth': a['auth'] ?? 'auto',
      });
      final ok = await Native.sstpConnect();
      if (!ok && mounted) snack(context, 'لازم توافق على إذن الـ VPN علشان يتصل', error: true);
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
    await Future.delayed(const Duration(seconds: 2));
    await _poll();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _disconnect() async {
    setState(() => _busy = true);
    try {
      await Native.sstpDisconnect();
    } catch (_) {}
    await Future.delayed(const Duration(seconds: 2));
    await _poll();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _edit([int? i]) async {
    final r = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(builder: (_) => _AccountForm(initial: i == null ? null : _accounts[i], index: _accounts.length + 1)),
    );
    if (r == null) return;
    setState(() {
      if (i == null) {
        _accounts.add(r);
        if (_accounts.length == 1) _sel = 0;
      } else {
        _accounts[i] = r;
      }
    });
    await _store();
  }

  Future<void> _delete(int i) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('مسح الحساب'),
        content: Text('تمسح «${_accounts[i]['name']}»؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لا')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('امسح')),
        ],
      ),
    );
    if (ok != true) return;
    if (_connected && _activeIndex == i) await Native.sstpDisconnect();
    setState(() {
      _accounts.removeAt(i);
      if (_sel >= _accounts.length) _sel = _accounts.isEmpty ? 0 : _accounts.length - 1;
    });
    await _store();
  }

  Future<void> _clearCerts() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('مسح الشهادة المحفوظة'),
        content: const Text('هتتمسح بصمة شهادة السيرفر، وأول اتصال جاي هيحفظ الشهادة من جديد.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('امسح')),
        ],
      ),
    );
    if (ok != true) return;
    await Native.sstpClearCerts();
    await _poll();
    if (mounted) snack(context, 'اتمسحت ✓');
  }

  Future<void> _trustNew() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('شهادة السيرفر اتغيّرت'),
        content: Text('البصمة الجديدة:\n$_pinNew\n\n'
            'وافق بس لو إنت اللي غيّرت شهادة SSTP على الميكروتيك. '
            'تقدر تقارنها بـ fingerprint في: /certificate print detail'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('أيوه أنا غيّرتها')),
        ],
      ),
    );
    if (ok != true) return;
    await Native.sstpTrustCert();
    await _poll();
    if (mounted) snack(context, 'تمام — دوس اتصال تاني');
  }

  @override
  Widget build(BuildContext context) {
    final active = _connected ? _activeIndex : -1;
    final color = _connected ? kStGreen : (_error.isNotEmpty ? kStRed : kMuted);
    return Scaffold(
      appBar: AppBar(title: const Text('اتصال SSTP')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('حساب جديد'),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 90), children: [
        CardBox(
          borderColor: color.withValues(alpha: 0.6),
          child: Row(children: [
            Icon(_connected ? Icons.vpn_lock : Icons.vpn_key_off_outlined, color: color, size: 34),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  _connected ? 'متصل${active >= 0 ? ' — ${_accounts[active]['name']}' : ''}' : 'غير متصل',
                  style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 16),
                ),
                if (_connected && _status.isNotEmpty)
                  Text(_status, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: kMuted)),
                if (!_connected && _error.isNotEmpty)
                  Text('آخر خطأ: $_error', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: kStRed)),
                if (_pin.isNotEmpty)
                  Row(children: [
                    Expanded(
                      child: Text('بصمة شهادة السيرفر المحفوظة: ${_pin.substring(0, _pin.length < 23 ? _pin.length : 23)}…',
                          textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 11, color: kMuted)),
                    ),
                    TextButton(onPressed: _clearCerts, child: const Text('امسح الشهادة', style: TextStyle(fontSize: 12))),
                  ]),
                if (!_connected && _pinNew.isNotEmpty && _error.contains('CERT_PATH'))
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: OutlinedButton.icon(
                      onPressed: _trustNew,
                      icon: const Icon(Icons.verified_user_outlined, size: 18),
                      label: const Text('ثق في شهادة السيرفر الجديدة'),
                    ),
                  ),
              ]),
            ),
            if (_connected)
              TextButton.icon(
                onPressed: _busy ? null : _disconnect,
                icon: const Icon(Icons.link_off, color: kStRed),
                label: const Text('فصل', style: TextStyle(color: kStRed)),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        if (_accounts.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('مفيش حسابات لسه — اضغط «حساب جديد»', textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
          ),
        for (var i = 0; i < _accounts.length; i++) _accountTile(i, i == active),
        const SizedBox(height: 10),
        Text('محرك الاتصال مبني على Open SSTP Client (رخصة MIT).', style: TextStyle(color: kMuted, fontSize: 11)),
      ]),
    );
  }

  Widget _accountTile(int i, bool isActive) {
    final a = _accounts[i];
    return CardBox(
      borderColor: isActive ? kStGreen.withValues(alpha: 0.7) : null,
      child: Row(children: [
        Icon(isActive ? Icons.check_circle : Icons.account_circle_outlined, color: isActive ? kStGreen : kMuted),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${a['name']}', style: const TextStyle(fontWeight: FontWeight.bold)),
            Text('${a['user']} @ ${a['host']}:${a['port'] ?? 443}',
                textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: kMuted)),
          ]),
        ),
        if (isActive)
          const Text('متصل', style: TextStyle(color: kStGreen, fontSize: 12))
        else
          FilledButton(
            onPressed: _busy ? null : () => _connect(i),
            style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
            child: Text(_connected ? 'انتقل' : 'اتصال'),
          ),
        PopupMenuButton<String>(
          onSelected: (v) => v == 'edit' ? _edit(i) : _delete(i),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'edit', child: Text('تعديل')),
            PopupMenuItem(value: 'del', child: Text('مسح')),
          ],
        ),
      ]),
    );
  }
}

/// إضافة / تعديل حساب SSTP
class _AccountForm extends StatefulWidget {
  final Map<String, dynamic>? initial;
  final int index;
  const _AccountForm({this.initial, required this.index});
  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm> {
  late final _name = TextEditingController(text: '${widget.initial?['name'] ?? 'الحساب ${widget.index}'}');
  late final _host = TextEditingController(text: '${widget.initial?['host'] ?? ''}');
  late final _port = TextEditingController(text: '${widget.initial?['port'] ?? 443}');
  late final _user = TextEditingController(text: '${widget.initial?['user'] ?? ''}');
  late final _pass = TextEditingController(text: '${widget.initial?['pass'] ?? ''}');
  late bool _verify = widget.initial?['verify'] == true;
  late bool _all = widget.initial?['allTraffic'] == true;
  late String _auth = '${widget.initial?['auth'] ?? 'auto'}';
  bool _showPass = false;

  Widget _field(TextEditingController c, String label, {bool number = false, bool pass = false, String? hint, bool ltr = true}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          obscureText: pass && !_showPass,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          textDirection: ltr ? TextDirection.ltr : null,
          decoration: InputDecoration(
            labelText: label,
            helperText: hint,
            suffixIcon: pass
                ? IconButton(
                    icon: Icon(_showPass ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _showPass = !_showPass),
                  )
                : null,
          ),
        ),
      );

  void _save() {
    if (_host.text.trim().isEmpty || _user.text.trim().isEmpty) {
      snack(context, 'اكتب عنوان السيرفر واسم المستخدم', error: true);
      return;
    }
    Navigator.of(context).pop(<String, dynamic>{
      'name': _name.text.trim().isEmpty ? _user.text.trim() : _name.text.trim(),
      'host': _host.text.trim(),
      'port': int.tryParse(_port.text.trim()) ?? 443,
      'user': _user.text.trim(),
      'pass': _pass.text,
      'verify': _verify,
      'allTraffic': _all,
      'auth': _auth,
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.initial == null ? 'حساب SSTP جديد' : 'تعديل الحساب')),
        body: ListView(padding: const EdgeInsets.all(14), children: [
          _field(_name, 'اسم الحساب', hint: 'مثلاً: الفرع الرئيسي', ltr: false),
          _field(_host, 'عنوان سيرفر الميكروتيك', hint: 'مثلاً prince2ahmed.ddns.net'),
          _field(_port, 'البورت', number: true, hint: 'نفس بورت SSTP Server على الميكروتيك'),
          _field(_user, 'اسم المستخدم', hint: 'من PPP › Secrets على الميكروتيك'),
          _field(_pass, 'كلمة السر', pass: true),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _all,
            onChanged: (v) => setState(() => _all = v),
            title: const Text('كل الإنترنت يعدّي من الشبكة'),
            subtitle: Text(_all ? 'كل النت بتاع الموبايل هيعدّي من الميكروتيك' : 'شبكة الميكروتيك بس، والنت يفضل من خط الموبايل',
                style: const TextStyle(fontSize: 12)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _verify,
            onChanged: (v) => setState(() => _verify = v),
            title: const Text('التحقق من شهادة السيرفر'),
            subtitle: const Text('سيبه مقفول لو الميكروتيك بشهادة عاملها بنفسه — البرنامج بيحفظ شهادته من أول اتصال '
                'ومش بيقبل غيرها بعد كده', style: TextStyle(fontSize: 12)),
          ),
          DropdownButtonFormField<String>(
            initialValue: _auth,
            decoration: const InputDecoration(
                labelText: 'طريقة الدخول',
                helperText: 'لو ظهر MSCHAPV2: ERR_AUTHENTICATION_FAILED والباسورد صح جرّب PAP'),
            items: const [
              DropdownMenuItem(value: 'auto', child: Text('تلقائي (PAP أو MSCHAPv2)')),
              DropdownMenuItem(value: 'pap', child: Text('PAP بس')),
              DropdownMenuItem(value: 'mschap2', child: Text('MSCHAPv2 بس')),
            ],
            onChanged: (v) => setState(() => _auth = v ?? 'auto'),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _save,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
            icon: const Icon(Icons.save),
            label: const Text('حفظ'),
          ),
        ]),
      );
}
