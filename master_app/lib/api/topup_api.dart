import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../config.dart';
import 'sas_api.dart';

/// الاتصال بسيرفر الشحن بالتحويل. الهوية = توكن SAS بتاع المشترك.
class TopupApi {
  TopupApi._();
  static final TopupApi instance = TopupApi._();

  static bool get enabled => AppConfig.topupServers.isNotEmpty;

  String? _working;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': 'Bearer ${SasApi.instance.token ?? ''}',
      };

  static bool _isPrivate(String url) {
    final h = Uri.tryParse(url)?.host ?? '';
    return h.startsWith('192.168.') || h.startsWith('10.') || RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(h);
  }

  /// نفس طريقة SAS: واي فاي ← الداخلي (5 ث) ثم الخارجي (12 ث). داتا ← الخارجي على طول.
  Future<List<(String, Duration)>> _order() async {
    // الويب (آيفون): سيرفر الشحن متاح على نفس الدومين https تحت /topup (من غير mixed content)
    if (kIsWeb) return [('${Uri.base.origin}/topup', const Duration(seconds: 20))];
    final all = AppConfig.topupServers.map((e) => e.endsWith('/') ? e.substring(0, e.length - 1) : e).toList();
    var onWifi = true;
    try {
      final conn = await Connectivity().checkConnectivity();
      onWifi = conn.contains(ConnectivityResult.wifi) || conn.contains(ConnectivityResult.ethernet);
    } catch (_) {}
    var list = all.where((u) => onWifi || !_isPrivate(u)).toList();
    if (list.isEmpty) list = all;
    if (_working != null && list.remove(_working)) list.insert(0, _working!);
    return list
        .map((u) => (u, _isPrivate(u) ? Duration(seconds: AppConfig.localTimeoutSeconds) : Duration(seconds: AppConfig.externalTimeoutSeconds)))
        .toList();
  }

  Future<dynamic> _req(String method, String path, [Map<String, dynamic>? body, Duration? timeout]) async {
    for (final (base, wait) in await _order()) {
      final uri = Uri.parse('$base$path');
      http.Response res;
      try {
        final f = switch (method) {
          'POST' => http.post(uri, headers: _headers, body: jsonEncode(body ?? {})),
          'DELETE' => http.delete(uri, headers: _headers),
          _ => http.get(uri, headers: _headers),
        };
        res = await f.timeout(timeout ?? wait);
      } catch (_) {
        continue; // جرّب العنوان اللي بعده
      }
      _working = base;
      dynamic j;
      try {
        j = jsonDecode(utf8.decode(res.bodyBytes));
      } catch (_) {
        throw SasException('رد غير متوقع من سيرفر الشحن');
      }
      if (res.statusCode >= 400) {
        final msg = j is Map ? (j['detail'] ?? j['message'])?.toString() : null;
        throw SasException(msg != null ? SasApi.arabic(msg) : 'حصل خطأ في السيرفر — جرّب تاني بعد شوية',
            unauthorized: res.statusCode == 401);
      }
      return j;
    }
    throw SasException('خدمة الشحن بالتحويل مش متاحة دلوقتي، جرّب بعد شوية', network: true);
  }

  /// ترجمة لوحة SAS للعربي + بلاغ الرسايل اللي ملهاش ترجمة (مرة واحدة عند فتح البرنامج)
  Future<void> loadArabic() async {
    if (!enabled) return;
    try {
      final j = await _req('GET', '/api/i18n');
      final m = j is Map ? j['ar'] : null;
      if (m is Map) SasApi.sasArabic = m.map((k, v) => MapEntry('$k'.toLowerCase(), '$v'));
    } catch (_) {}
    SasApi.onUntranslated = (msg) {
      _req('POST', '/api/client-error', {'msg': msg, 'where': 'app'}).then((_) {}, onError: (_) {});
    };
  }

  Future<Map<String, dynamic>> paymentInfo() async => Map<String, dynamic>.from(await _req('GET', '/api/payment-info') as Map);

  Future<List<dynamic>> myRequests() async {
    final j = await _req('GET', '/api/topup');
    return j is Map && j['data'] is List ? j['data'] as List : const [];
  }

  Future<Map<String, dynamic>> create(String method, String sender, double amount) async =>
      Map<String, dynamic>.from(
          await _req('POST', '/api/topup', {'method': method, 'sender': sender, 'amount': amount}) as Map);

  Future<void> cancel(dynamic id) => _req('DELETE', '/api/topup/$id');

  /// رفع صورة التحويل بعد انتهاء مهلة التأكيد التلقائي
  Future<void> uploadProof(dynamic id, String base64Image) =>
      _req('POST', '/api/topup/$id/proof', {'image_base64': base64Image}, const Duration(seconds: 60));

  /// الباقات الإضافية (Addons)
  /// الباقات الإضافية (extended) من سيرفر الشحن — نفس اللي في لوحة SAS
  Future<Map<String, dynamic>> extensions() async =>
      Map<String, dynamic>.from(await _req('GET', '/api/extensions') as Map);

  Future<Map<String, dynamic>> buyExtension(dynamic id) async =>
      Map<String, dynamic>.from(await _req('POST', '/api/extensions/buy', {'extension_id': id}) as Map);

  /// type: daily = كل يوم في الشهر، monthly = كل شهر في السنة
  Future<Map<String, dynamic>> myTraffic(int month, int year, {String type = 'daily'}) async =>
      Map<String, dynamic>.from(await _req('GET', '/api/my/traffic?type=$type&month=$month&year=$year') as Map);

  /// حركات الرصيد (إضافة رصيد / سحب) من سجل الساس
  Future<List<Map>> myJournal({int count = 20}) async {
    final j = await _req('GET', '/api/my/journal?count=$count');
    return j is Map && j['data'] is List ? (j['data'] as List).whereType<Map>().toList() : <Map>[];
  }

  /// جلسات العميل اللي بدأت بين يومين (YYYY-MM-DD)
  Future<Map<String, dynamic>> mySessions(String from, String to) async => Map<String, dynamic>.from(
      await _req('GET', '/api/my/sessions?date_from=$from&date_to=$to', null, const Duration(seconds: 40)) as Map);

  Future<Map<String, dynamic>> addons() async => Map<String, dynamic>.from(await _req('GET', '/api/addons') as Map);

  Future<void> buyAddon(dynamic id) =>
      _req('POST', '/api/addons/buy', {'addon_id': id is int ? id : int.tryParse('$id') ?? 0}, const Duration(seconds: 30));

  /// آخر نسخة منشورة من التطبيق
  Future<Map<String, dynamic>> latestRelease() async =>
      Map<String, dynamic>.from(await _req('GET', '/api/app/latest?app=client') as Map);

  /// العنوان الكامل لملف على السيرفر اللي شغال دلوقتي
  String? absoluteUrl(String path) => _working == null ? null : '$_working$path';

  /// رسائل المدير اللي لسه العميل مشافهاش
  Future<List<dynamic>> messages() async {
    final j = await _req('GET', '/api/messages');
    return j is Map && j['data'] is List ? j['data'] as List : const [];
  }

  /// العميل قفل الرسالة: متظهرش تاني
  Future<void> seen(dynamic id) => _req('POST', '/api/messages/$id/seen');
}
