import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class ApiError implements Exception {
  final String message;
  ApiError(this.message);
  @override
  String toString() => message;
}

class Settings {
  static const kServer = 'server_url'; // قديم — بيتعامل كخارجي
  static const kLocal = 'server_local';
  static const kExternal = 'server_external';
  static const localTimeout = Duration(seconds: 5);
  static const externalTimeout = Duration(seconds: 12);
  static const kKey = 'manager_key';
  static const kSenders = 'allowed_senders';
  static const kQueue = 'notif_queue';
  static const kVfPkgs = 'notif_pkgs_vodafone'; // برنامج المحفظة
  static const kIpaPkgs = 'notif_pkgs_instapay'; // برنامج إنستاباي
  static const defaultSenders = 'VF-Cash,VFCash,Vodafone,InstaPay';

  // متسجلين جوه التطبيق نفسه — مش محتاج تكتبهم تاني بعد إعادة التنزيل.
  // المفتاح بييجي من GitHub Secret اسمه MANAGER_KEY وقت البناء.
  static const defaultLocal = 'http://192.168.70.77:8090';
  static const defaultExternal = 'http://prince2ahmed.ddns.net:8090';
  static const defaultKey = String.fromEnvironment('MANAGER_KEY');

  /// لو الإعدادات فاضية (أول تشغيل / بعد إعادة التنزيل) بيحط القيم المتسجلة.
  /// بيكتبها في التخزين علشان مستقبل الرسائل (Kotlin) يشوفها كمان.
  static Future<void> ensureDefaults() async {
    final p = await prefs();
    Future<void> fill(String k, String v) async {
      if (v.isNotEmpty && (p.getString(k) ?? '').trim().isEmpty) await p.setString(k, v);
    }

    await fill(kLocal, defaultLocal);
    if ((p.getString(kServer) ?? '').trim().isEmpty) await fill(kExternal, defaultExternal);
    await fill(kKey, defaultKey);
    await fill(kSenders, defaultSenders);
  }

  static Future<SharedPreferences> prefs() async {
    final p = await SharedPreferences.getInstance();
    await p.reload(); // مستقبل الرسائل (Kotlin) بيكتب في نفس الملف
    return p;
  }
}

class Native {
  static const _ch = MethodChannel('manager/native');
  // موبايل الشحن (موقع WE جوه البرنامج — بأمر السيرفر)
  static Future<Map> chargeGet() async => (await _ch.invokeMethod<Map>('chargeGet')) ?? {};
  static Future<void> chargeEnable(bool on, {String? key}) => _ch.invokeMethod('chargeEnable', {'on': on, 'key': key});
  static Future<void> chargeSetPassword(String p) => _ch.invokeMethod('chargeSetPassword', {'password': p});
  static Future<void> chargeSetCards(List<Map<String, dynamic>> cards) => _ch.invokeMethod('chargeSetCards', {'cards': cards});
  static Future<String> chargeFetchCards() async => (await _ch.invokeMethod<String>('chargeFetchCards')) ?? '[]';
  static Future<String> chargeLog() async => (await _ch.invokeMethod<String>('chargeLog')) ?? '';
  static Future<void> openOverlaySettings() => _ch.invokeMethod('openOverlaySettings');
  static Future<bool> openAutostart() async => (await _ch.invokeMethod<bool>('openAutostart')) ?? false;
  static Future<bool> hasSms() async => (await _ch.invokeMethod<bool>('hasSms')) ?? false;
  static Future<void> requestSms() => _ch.invokeMethod('requestSms');
  static Future<void> checkAlerts() => _ch.invokeMethod('checkAlerts').catchError((_) => null);
  static Future<bool> hasNotifAccess() async => (await _ch.invokeMethod<bool>('hasNotifAccess')) ?? false;
  static Future<void> openNotifAccess() => _ch.invokeMethod('openNotifAccess');
  static Future<void> setKeepAlive(bool on) => _ch.invokeMethod('setKeepAlive', {'on': on}).catchError((_) => null);
  // اتصال SSTP بالميكروتيك
  static Future<Map> sstpGet() async => (await _ch.invokeMethod<Map>('sstpGet')) ?? {};
  static Future<void> sstpSave(Map<String, dynamic> s) => _ch.invokeMethod('sstpSave', s);
  static Future<bool> sstpConnect() async => (await _ch.invokeMethod<bool>('sstpConnect')) ?? false;
  static Future<void> sstpDisconnect() => _ch.invokeMethod('sstpDisconnect');
  static Future<void> sstpTrustCert() => _ch.invokeMethod('sstpTrustCert');
  static Future<void> sstpClearCerts() => _ch.invokeMethod('sstpClearCerts');
  /// اختيار ملف من الموبايل: {name, bytes} أو null لو اتلغى
  static Future<Map?> pickFile() => _ch.invokeMethod<Map>('pickFile');
  static Future<void> rebindListener() => _ch.invokeMethod('rebindListener').catchError((_) => null);
  static Future<List<Map>> listApps() async =>
      ((await _ch.invokeMethod<List>('listApps')) ?? const []).whereType<Map>().toList();
  static Future<bool> isBatteryOptimized() async => (await _ch.invokeMethod<bool>('isBatteryOptimized')) ?? false;
  static Future<void> openBatterySettings() => _ch.invokeMethod('openBatterySettings');
  static Future<void> openAppSettings() => _ch.invokeMethod('openAppSettings');
  static Future<void> openUrl(String url) => _ch.invokeMethod('openUrl', {'url': url});
}

String _clean(String? u) {
  var b = (u ?? '').trim();
  if (b.isEmpty) return b;
  if (!b.startsWith('http://') && !b.startsWith('https://')) b = 'http://$b';
  while (b.endsWith('/')) {
    b = b.substring(0, b.length - 1);
  }
  return b;
}

/// اختيار عنوان سيرفر الشحن: واي فاي ← الداخلي (5 ث) ثم الخارجي (12 ث)، داتا ← الخارجي على طول.
class Resolver {
  static String? current;
  static String via = '';
  static Future<String>? _inFlight;

  static Future<String> resolve() {
    final f = _inFlight;
    if (f != null) return f;
    final n = _do();
    _inFlight = n;
    n.then((_) => _inFlight = null, onError: (_) => _inFlight = null);
    return n;
  }

  static Future<String> _do() async {
    final p = await Settings.prefs();
    final local = _clean(p.getString(Settings.kLocal));
    var external = _clean(p.getString(Settings.kExternal));
    if (external.isEmpty) external = _clean(p.getString(Settings.kServer));
    if (local.isEmpty && external.isEmpty) throw ApiError('اكتب عنوان سيرفر الشحن في الإعدادات');

    final conn = await Connectivity().checkConnectivity();
    if (!conn.any((c) => c != ConnectivityResult.none)) throw ApiError('مفيش اتصال بالإنترنت');
    final onWifi = conn.contains(ConnectivityResult.wifi) || conn.contains(ConnectivityResult.ethernet);

    final candidates = <(String, String, Duration)>[
      if (onWifi && local.isNotEmpty) (local, 'الشبكة الداخلية', Settings.localTimeout),
      if (external.isNotEmpty) (external, 'الإنترنت', Settings.externalTimeout),
      if (!onWifi && external.isEmpty && local.isNotEmpty) (local, 'الشبكة الداخلية', Settings.localTimeout),
    ];
    for (final c in candidates) {
      try {
        final r = await http.get(Uri.parse('${c.$1}/api/payment-info')).timeout(c.$3);
        if (r.statusCode == 200 && r.body.trimLeft().startsWith('{')) {
          current = c.$1;
          via = c.$2;
          return c.$1;
        }
      } catch (_) {}
    }
    current = null;
    via = '';
    throw ApiError('يوجد عطل: سيرفر الشحن مش بيرد (لا الداخلي ولا الخارجي)');
  }
}

class Api {
  static Future<Map> waGet() async => (await req('GET', '/api/manager/wa')) as Map;
  static Future<Map> waSet(Map<String, dynamic> body) async => (await req('PUT', '/api/manager/wa', body)) as Map;
  static Future<void> waTest(String number, {String? text}) async =>
      await req('POST', '/api/manager/wa/test', {'number': number, if (text != null) 'text': text});
  static Future<Map> waPair(String number) async => (await req('POST', '/api/manager/wa/pair', {'number': number})) as Map;
  static Future<void> waLogout() async => await req('POST', '/api/manager/wa/logout');
  static Future<dynamic> req(String method, String path, [Map<String, dynamic>? body, bool retried = false]) async {
    final p = await Settings.prefs();
    final base = Resolver.current ?? await Resolver.resolve();
    final key = p.getString(Settings.kKey) ?? '';
    final uri = Uri.parse('$base$path');
    final headers = {'Content-Type': 'application/json', 'Accept': 'application/json', 'X-Manager-Key': key};
    http.Response res;
    try {
      final f = switch (method) {
        'POST' => http.post(uri, headers: headers, body: jsonEncode(body ?? {})),
        'PUT' => http.put(uri, headers: headers, body: jsonEncode(body ?? {})),
        'PATCH' => http.patch(uri, headers: headers, body: jsonEncode(body ?? {})),
        'DELETE' => http.delete(uri, headers: headers, body: body == null ? null : jsonEncode(body)),
        _ => http.get(uri, headers: headers),
      };
      res = await f.timeout(const Duration(seconds: 30));
    } catch (_) {
      // العنوان الحالي وقع: دوّر على التاني وجرّب مرة كمان
      Resolver.current = null;
      if (!retried) return req(method, path, body, true);
      throw ApiError('تعذّر الوصول لسيرفر الشحن');
    }
    dynamic j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      throw ApiError('رد غير متوقع من السيرفر (${res.statusCode})');
    }
    if (res.statusCode >= 400) {
      throw ApiError((j is Map ? j['detail']?.toString() : null) ?? 'خطأ (${res.statusCode})');
    }
    return j;
  }

  /// رفع ملف (multipart) بمفتاح المدير
  static Future<dynamic> upload(String path, String field, String filename, List<int> data, Map<String, String> fields) async {
    final p = await Settings.prefs();
    final base = Resolver.current ?? await Resolver.resolve();
    final r = http.MultipartRequest('POST', Uri.parse('$base$path'))
      ..headers['X-Manager-Key'] = p.getString(Settings.kKey) ?? ''
      ..headers['Accept'] = 'application/json'
      ..fields.addAll(fields)
      ..files.add(http.MultipartFile.fromBytes(field, data, filename: filename));
    http.Response res;
    try {
      res = await http.Response.fromStream(await r.send().timeout(const Duration(minutes: 3)));
    } catch (_) {
      throw ApiError('تعذّر رفع الملف للسيرفر');
    }
    dynamic j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      throw ApiError('رد غير متوقع من السيرفر (${res.statusCode})');
    }
    if (res.statusCode >= 400) {
      throw ApiError((j is Map ? j['detail']?.toString() : null) ?? 'خطأ (${res.statusCode})');
    }
    return j;
  }

  /// تحميل ملف (زي صورة التحويل) بمفتاح المدير
  static Future<Uint8List> bytes(String path) async {
    final p = await Settings.prefs();
    final base = Resolver.current ?? await Resolver.resolve();
    final res = await http
        .get(Uri.parse('$base$path'), headers: {'X-Manager-Key': p.getString(Settings.kKey) ?? ''})
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw ApiError('الصورة مش متاحة (${res.statusCode})');
    return res.bodyBytes;
  }

  static Future<List<dynamic>> list(String path) async {
    final j = await req('GET', path);
    return j is Map && j['data'] is List ? j['data'] as List : const [];
  }

  static Future<int> queueLength() async {
    final p = await Settings.prefs();
    try {
      return (jsonDecode(p.getString(Settings.kQueue) ?? '[]') as List).length;
    } catch (_) {
      return 0;
    }
  }

  /// يبعت الإشعارات اللي اتحفظت وقت ما كان مفيش نت. يرجّع عدد اللي اتبعت.
  static Future<int> flushQueue() async {
    var p = await Settings.prefs();
    List<dynamic> original;
    try {
      original = jsonDecode(p.getString(Settings.kQueue) ?? '[]') as List;
    } catch (_) {
      original = [];
    }
    if (original.isEmpty) return 0;
    final remaining = <dynamic>[];
    var sent = 0;
    for (final item in original) {
      try {
        await req('POST', '/api/manager/notification', Map<String, dynamic>.from(item as Map));
        sent++;
      } catch (_) {
        remaining.add(item);
      }
    }
    // لو وصلت رسائل جديدة أثناء الإرسال، متضيعهاش
    p = await Settings.prefs();
    List<dynamic> now;
    try {
      now = jsonDecode(p.getString(Settings.kQueue) ?? '[]') as List;
    } catch (_) {
      now = [];
    }
    final originalKeys = original.map((e) => jsonEncode(e)).toSet();
    remaining.addAll(now.where((e) => !originalKeys.contains(jsonEncode(e))));
    await p.setString(Settings.kQueue, jsonEncode(remaining));
    return sent;
  }
}
