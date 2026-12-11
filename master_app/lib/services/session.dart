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

  static String username = '';
  static bool _relogging = false;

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
    } else {
      await p.remove(_kPass);
    }
    username = user.trim();
    SasApi.instance.onUnauthorized = relogin;
    ServerResolver.startMonitoring();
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
