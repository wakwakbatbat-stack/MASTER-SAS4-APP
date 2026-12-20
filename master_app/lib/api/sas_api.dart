import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../services/server_resolver.dart';
import 'sas_crypto.dart';

class SasException implements Exception {
  final String message;
  final bool unauthorized;

  /// true لو المشكلة في الوصول للسيرفر نفسه (مش رفض من السيرفر).
  final bool network;

  /// كود HTTP لو السيرفر رد بخطأ (404 = المسار مش موجود)
  final int? code;

  SasException(this.message, {this.unauthorized = false, this.network = false, this.code});

  @override
  String toString() => message;
}

class SasApi {
  SasApi._();
  static final SasApi instance = SasApi._();

  String baseUrl = '';
  String? token;

  /// بيتنادى لما السيرفر يرجع 401، يرجع true لو اتعمل دخول تاني بنجاح.
  Future<bool> Function()? onUnauthorized;

  static const Duration _timeout = Duration(seconds: 15);

  Uri _uri(String path) {
    var b = baseUrl.trim();
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    return Uri.parse('$b${Endpoints.apiPath}$path');
  }

  Map<String, String> get _headers => <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (token != null && token!.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  String _body(Map<String, dynamic> data) => jsonEncode({'payload': SasCrypto.encryptJson(data)});

  Future<dynamic> get(String path) => _send(() => http.get(_uri(path), headers: _headers));

  Future<dynamic> post(String path, [Map<String, dynamic> data = const {}]) =>
      _send(() => http.post(_uri(path), headers: _headers, body: _body(data)));

  Future<dynamic> put(String path, [Map<String, dynamic> data = const {}]) =>
      _send(() => http.put(_uri(path), headers: _headers, body: _body(data)));

  Future<void> login(String server, String username, String password) async {
    baseUrl = server;
    token = null;
    final res = await _send(
      () => http.post(_uri(Endpoints.login),
          headers: _headers,
          body: _body({'username': username, 'password': password, 'language': 'en'})),
      retry: false,
    );
    String? t;
    if (res is Map) {
      t = (res['token'] ?? (res['data'] is Map ? res['data']['token'] : null))?.toString();
    }
    if (t == null || t.isEmpty) {
      throw SasException('اسم المستخدم أو كلمة المرور غير صحيحة');
    }
    token = t;
  }

  Future<dynamic> _send(Future<http.Response> Function() request, {bool retry = true}) async {
    // لو فيه فحص للسيرفر شغال، استناه عشان الطلب يروح للعنوان الصح
    final pending = ServerResolver.inFlight;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }

    http.Response? response;
    try {
      response = await request().timeout(_timeout);
    } catch (_) {
      response = null;
    }

    if (response == null) {
      // العنوان الحالي مش بيرد: دوّر على عنوان شغال (داخلي/خارجي) وجرّب تاني مرة واحدة
      if (retry) {
        await ServerResolver.resolve(); // بترمي SasException برسالة العطل لو مفيش ولا عنوان شغال
        return _send(request, retry: false);
      }
      ServerResolver.fault.value = AppConfig.faultMessage;
      throw SasException(AppConfig.faultMessage, network: true);
    }
    final res = response;
    ServerResolver.fault.value = null;

    if (res.statusCode == 401) {
      if (retry && onUnauthorized != null && await onUnauthorized!()) {
        return _send(request, retry: false);
      }
      throw SasException('انتهت الجلسة، سجّل دخول تاني', unauthorized: true);
    }

    dynamic body;
    try {
      body = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      throw SasException('رد غير متوقع من السيرفر (${res.statusCode})', network: res.statusCode >= 500 || res.statusCode == 404);
    }

    // بعض الإصدارات بترجع الرد متشفر
    if (body is Map && body['payload'] is String) {
      try {
        body = jsonDecode(SasCrypto.decryptText(body['payload'] as String));
      } catch (_) {}
    }

    if (res.statusCode >= 400) {
      throw SasException(translateMessage(body) ?? 'خطأ من السيرفر (${res.statusCode})', code: res.statusCode);
    }
    if (body is Map) {
      final s = body['status'];
      if ((s is num && s < 0) || s == false) {
        throw SasException(translateMessage(body) ?? 'العملية لم تتم');
      }
    }
    return body;
  }

  static const Map<String, String> _messages = {
    'operation already in progress': 'فيه عملية تجديد شغالة بالفعل — استنى دقيقة وجرّب تاني',
    'invalid current password': 'كلمة السر غلط',
    'rsp_invalid_current_password': 'كلمة السر غلط',
    'user_pass_err': 'اسم المستخدم أو كلمة المرور غير صحيحة',
    'rsp_invalid_password': 'كلمة المرور الحالية غير صحيحة',
    'rsp_card_used': 'الكارت ده اتستخدم قبل كده',
    'rsp_invalid_card': 'رقم الكارت غير صحيح',
    'rsp_card_not_found': 'رقم الكارت غير صحيح',
    'rsp_card_expired': 'الكارت منتهي الصلاحية',
    'rsp_insufficient_balance': 'الرصيد غير كافي',
    'rsp_insufficient_credit': 'الرصيد غير كافي',
    'rsp_success': 'تمت العملية بنجاح',
  };

  /// ترجمة لوحة SAS نفسها للعربي (بتيجي من سيرفر الشحن: /api/i18n) — للرسايل اللي مش في القايمة فوق
  static Map<String, String> sasArabic = {};

  /// بيتنده لما رسالة ملهاش ترجمة: بتتبعت للسيرفر وتظهر للمدير عشان تتضاف
  static void Function(String msg)? onUntranslated;

  static final RegExp _arabic = RegExp('[\u0600-\u06FF]');

  /// أي رسالة من السيرفر → عربي. اللي ملوش ترجمة معروفة: رسالة عربي عامة + بلاغ للمدير.
  static String arabic(String raw) {
    final key = raw.trim();
    if (key.isEmpty) return 'العملية ماتمتش';
    if (_arabic.hasMatch(key)) return key; // عربي أصلًا
    final low = key.toLowerCase();
    final known = _messages[key] ?? _messages[low] ?? sasArabic[low] ?? sasArabic['messages.$low'];
    if (known != null) return known;
    if (low.contains('balance') || low.contains('credit')) return 'الرصيد غير كافي';
    if (low.contains('password')) return 'كلمة السر غلط';
    if (low.contains('expired')) return 'منتهي الصلاحية';
    if (low.contains('not found')) return 'مش موجود';
    if (low.contains('in progress') || low.contains('too many')) return 'فيه عملية شغالة — استنى دقيقة وجرّب تاني';
    try {
      onUntranslated?.call(key);
    } catch (_) {}
    return 'العملية ماتمتش — لو المشكلة اتكررت كلّم الدعم';
  }

  static String? translateMessage(dynamic body) {
    if (body is! Map) return null;
    // أخطاء التحقق (Laravel 422): نعرض أول سبب فعلي بدل "The given data was invalid"
    final errs = body['errors'];
    if (errs is Map && errs.isNotEmpty) {
      final first = errs.values.first;
      final txt = first is List && first.isNotEmpty ? '${first.first}' : '$first';
      return _arabic.hasMatch(txt) ? txt : 'البيانات اللي اتكتبت مش صحيحة — راجعها وجرّب تاني';
    }
    final m = body['message'] ?? body['error'] ?? body['msg'];
    if (m == null) return null;
    return arabic(m.toString());
  }
}
