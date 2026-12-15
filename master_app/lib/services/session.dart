import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/sas_api.dart';
import '../config.dart';
import 'server_resolver.dart';

class Session {
  static const _kServer = 'server';
  static const _kManual = 'manual_server';
  static const _kToken = 'token';
  static const _kUser = 'username';
  static const _kPass = 'password';

  static const _kAccounts = 'accounts';
  static const _native = MethodChannel('master/native');

  static String username = '';
  static bool _relogging = false;

  /// عناوين سيرفر الشحن — بتتحفظ علشان فحص التنبيهات في الخلفية (والبرنامج مقفول)
  static Future<void> _syncAlerts(SharedPreferences p) async {
    await p.setString('topup_servers', AppConfig.topupServers.join(','));
    try {
      await _native.invokeMethod('checkAlerts');
    } catch (_) {}
  }

  // ---------------- التنقل بين الحسابات ----------------
  /// الحسابات المحفوظة: [{user, pass}] — من غير حد أقصى
  static Future<List<Map<String, String>>> accounts() async {
    final p = await SharedPreferences.getInstance();
    try {
      return (jsonDecode(p.getString(_kAccounts) ?? '[]') as List)
          .whereType<Map>()
          .map((m) => {'user': '${m['user']}', 'pass': _dec('${m['pass']}')})
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveAccounts(List<Map<String, String>> list) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kAccounts, jsonEncode(list.map((m) => {'user': m['user'], 'pass': _enc(m['pass'] ?? '')}).toList()));
  }

  static Future<void> rememberAccount(String user, String pass) async {
    final list = await accounts();
    list.removeWhere((m) => m['user']!.toLowerCase() == user.toLowerCase());
    list.insert(0, {'user': user, 'pass': pass});
    await _saveAccounts(list);
  }

  static Future<void> forgetAccount(String user) async {
    final list = await accounts();
    list.removeWhere((m) => m['user']!.toLowerCase() == user.toLowerCase());
    await _saveAccounts(list);
  }

  /// يدخل بحساب محفوظ مكان الحساب الحالي
  static Future<void> switchTo(String user) async {
    final acc = (await accounts()).firstWhere((m) => m['user']!.toLowerCase() == user.toLowerCase(),
        orElse: () => throw SasException('الحساب ده مش محفوظ'));
    final p = await SharedPreferences.getInstance();
    await login(server: p.getString(_kManual) ?? '', user: acc['user']!, password: acc['pass']!, remember: true);
  }

  // تشويش بسيط علشان كلمة السر متتحفظش كنص واضح
  static String _enc(String s) => base64Encode(utf8.encode(s).reversed.toList());
  static String _dec(String s) {
    try {
      return utf8.decode(base64Decode(s).reversed.toList());
    } catch (_) {
      return s;
    }
  }

  static String normalize(String url) => ServerResolver.normalize(url);

  static Future<String> savedServer() async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_kManual) ?? '';
  }

  static Future<String> savedUsername() async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_kUser) ?? '';
  }

  /// يرجّع true لو فيه جلسة محفوظة. بيبدأ فحص السيرفر في الخلفية من غير ما يأخر فتح التطبيق.
  static Future<bool> restore() async {
    final p = await SharedPreferences.getInstance();
    SasApi.instance.onUnauthorized = relogin;
    ServerResolver.manualServer = p.getString(_kManual) ?? '';
    final token = p.getString(_kToken);
    if (token == null || token.isEmpty) return false;
    SasApi.instance.baseUrl = p.getString(_kServer) ?? '';
    SasApi.instance.token = token;
    username = p.getString(_kUser) ?? '';
    _syncAlerts(p);
    ServerResolver.resolve().then((_) {}, onError: (_) {});
    ServerResolver.startMonitoring();
    return true;
  }

  static Future<void> login({
    required String server,
    required String user,
    required String password,
    required bool remember,
  }) async {
    ServerResolver.manualServer = server;
    if (normalize(server).isEmpty && !AppConfig.hideServerField) {
      throw SasException('اكتب عنوان السيرفر');
    }
    final base = await ServerResolver.resolve(); // داخلي ← خارجي ← عطل
    await SasApi.instance.login(base, user.trim(), password);

    final p = await SharedPreferences.getInstance();
    await p.setString(_kServer, base);
    await p.setString(_kManual, normalize(server));
    await p.setString(_kToken, SasApi.instance.token ?? '');
    await p.setString(_kUser, user.trim());
    if (remember) {
      await p.setString(_kPass, password);
      await rememberAccount(user.trim(), password);
    } else {
      await p.remove(_kPass);
    }
    username = user.trim();
    await getAlertsState(p, user.trim());
    _syncAlerts(p);
    SasApi.instance.onUnauthorized = relogin;
    ServerResolver.startMonitoring();
  }

  /// كلمة السر المحفوظة (لو العميل اختار يفتكرها) — لازمة لتجديد الباقة زي لوحة SAS
  static Future<String?> savedPassword() async {
    final v = (await SharedPreferences.getInstance()).getString(_kPass);
    return v == null || v.isEmpty ? null : v;
  }

  static Future<bool> relogin() async {
    if (_relogging) return false;
    _relogging = true;
    try {
      final p = await SharedPreferences.getInstance();
      final user = p.getString(_kUser);
      final pass = p.getString(_kPass);
      if (user == null || pass == null) return false;
      await SasApi.instance.login(SasApi.instance.baseUrl, user, pass);
      await p.setString(_kToken, SasApi.instance.token ?? '');
      return true;
    } catch (_) {
      return false;
    } finally {
      _relogging = false;
    }
  }

  /// لما الحساب يتغير، التنبيهات القديمة تتشال
  static Future<void> getAlertsState(SharedPreferences p, String user) async {
    if ((p.getString('alerts_user') ?? '') != user) {
      await p.setString('alerts_user', user);
      try {
        await _native.invokeMethod('clearAlerts');
      } catch (_) {}
    }
  }

  static Future<void> logout() async {
    try {
      await SasApi.instance.post(Endpoints.logout);
    } catch (_) {}
    final p = await SharedPreferences.getInstance();
    await p.remove(_kToken);
    await p.remove(_kPass);
    SasApi.instance.token = null;
  }
}
