import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// اتصال SSTP بسيرفر الميكروتيك (محرك Open SSTP Client جوه البرنامج)
class SstpPage extends StatefulWidget {
  const SstpPage({super.key});
  @override
  State<SstpPage> createState() => _SstpPageState();
}

class _SstpPageState extends State<SstpPage> {
  final _host = TextEditingController();
  final _port = TextEditingController(text: '443');
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _verify = false;
  bool _all = false;
  bool _connected = false;
  bool _busy = false;
  bool _showPass = false;
  String _status = '';
  String _error = '';
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _load(first: true);
    _t = Timer.periodic(const Duration(seconds: 2), (_) => _load());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _load({bool first = false}) async {
    try {
      final m = await Native.sstpGet();
      if (!mounted) return;
      setState(() {
        if (first) {
          _host.text = '${m['host'] ?? ''}';
          _port.text = '${m['port'] ?? 443}';
          _user.text = '${m['user'] ?? ''}';
          _pass.text = '${m['pass'] ?? ''}';
          _verify = m['verify'] == true;
          _all = m['allTraffic'] == true;
        }
        _connected = m['connected'] == true;
        _status = '${m['status'] ?? ''}';
        _error = '${m['error'] ?? ''}';
      });
    } catch (_) {}
  }

  Future<void> _save() => Native.sstpSave({
        'host': _host.text.trim(),
        'port': int.tryParse(_port.text.trim()) ?? 443,
        'user': _user.text.trim(),
        'pass': _pass.text,
        'verify': _verify,
        'allTraffic': _all,
      });

  Future<void> _toggle() async {
    if (!_connected && (_host.text.trim().isEmpty || _user.text.trim().isEmpty)) {
      snack(context, 'اكتب عنوان السيرفر واسم المستخدم', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      if (_connected) {
        await Native.sstpDisconnect();
      } else {
        await _save();
        final ok = await Native.sstpConnect();
        if (!ok && mounted) snack(context, 'لازم توافق على إذن الـ VPN علشان يتصل', error: true);
      }
    } catch (e) {
      if (mounted) snack(context, '$e', error: true);
    }
    await Future.delayed(const Duration(seconds: 2));
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Widget _field(TextEditingController c, String label, {bool number = false, bool pass = false, String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          enabled: !_connected,
          obscureText: pass && !_showPass,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          textDirection: TextDirection.ltr,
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

  @override
  Widget build(BuildContext context) {
    final color = _connected ? kStGreen : (_error.isNotEmpty ? kStRed : kMuted);
    return Scaffold(
      appBar: AppBar(title: const Text('اتصال SSTP')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        CardBox(
          borderColor: color.withValues(alpha: 0.6),
          child: Row(children: [
            Icon(_connected ? Icons.vpn_lock : Icons.vpn_key_off_outlined, color: color, size: 34),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_connected ? 'متصل بالشبكة' : 'غير متصل', style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 16)),
                if (_connected && _status.isNotEmpty)
                  Text(_status, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: kMuted)),
                if (!_connected && _error.isNotEmpty)
                  Text('آخر خطأ: $_error', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: kStRed)),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 10),
        _field(_host, 'عنوان سيرفر الميكروتيك', hint: 'مثلاً prince2ahmed.ddns.net'),
        _field(_port, 'البورت', number: true, hint: 'نفس بورت SSTP Server على الميكروتيك'),
        _field(_user, 'اسم المستخدم', hint: 'من PPP › Secrets على الميكروتيك'),
        _field(_pass, 'كلمة السر', pass: true),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _all,
          onChanged: _connected ? null : (v) => setState(() => _all = v),
          title: const Text('كل الإنترنت يعدّي من الشبكة'),
          subtitle: Text(_all ? 'كل النت بتاع الموبايل هيعدّي من الميكروتيك' : 'شبكة الميكروتيك بس، والنت يفضل من خط الموبايل',
              style: const TextStyle(fontSize: 12)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _verify,
          onChanged: _connected ? null : (v) => setState(() => _verify = v),
          title: const Text('التحقق من شهادة السيرفر'),
          subtitle: const Text('سيبه مقفول لو الميكروتيك بشهادة عاملها بنفسه', style: TextStyle(fontSize: 12)),
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _busy ? null : _toggle,
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(50),
            backgroundColor: _connected ? kStRed : null,
          ),
          icon: Icon(_connected ? Icons.link_off : Icons.link),
          label: Text(_busy ? 'لحظة...' : (_connected ? 'فصل' : 'اتصال')),
        ),
        const SizedBox(height: 14),
        Text('محرك الاتصال مبني على Open SSTP Client (رخصة MIT).', style: TextStyle(color: kMuted, fontSize: 11)),
      ]),
    );
  }
}
