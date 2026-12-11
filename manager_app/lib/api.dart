import 'dart:async';
import 'dart:convert';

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
  static const kServer = 'server_url';
  static const kKey = 'manager_key';
  static const kSenders = 'allowed_senders';
  static const kQueue = 'sms_queue';
  static const defaultSenders = 'VF-Cash,VFCash,Vodafone,InstaPay';

  static Future<SharedPreferences> prefs() async {
    final p = await SharedPreferences.getInstance();
    await p.reload(); // مستقبل الرسائل (Kotlin) بيكتب في نفس الملف
    return p;
  }
}

class Native {
  static const _ch = MethodChannel('manager/native');
  static Future<bool> hasSmsPermission() async => (await _ch.invokeMethod<bool>('hasSmsPermission')) ?? false;
  static Future<void> requestSmsPermission() => _ch.invokeMethod('requestSmsPermission');
  static Future<bool> isBatteryOptimized() async => (await _ch.invokeMethod<bool>('isBatteryOptimized')) ?? false;
  static Future<void> openBatterySettings() => _ch.invokeMethod('openBatterySettings');
  static Future<void> openAppSettings() => _ch.invokeMethod('openAppSettings');
}

class Api {
  static Future<dynamic> req(String method, String path, [Map<String, dynamic>? body]) async {
    final p = await Settings.prefs();
    var base = (p.getString(Settings.kServer) ?? '').trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) throw ApiError('اكتب عنوان سيرفر الشحن في الإعدادات');
    final key = p.getString(Settings.kKey) ?? '';
    final uri = Uri.parse('$base$path');
    final headers = {'Content-Type': 'application/json', 'Accept': 'application/json', 'X-Manager-Key': key};
    http.Response res;
    try {
      final f = switch (method) {
        'POST' => http.post(uri, headers: headers, body: jsonEncode(body ?? {})),
        'DELETE' => http.delete(uri, headers: headers),
        _ => http.get(uri, headers: headers),
      };
      res = await f.timeout(const Duration(seconds: 20));
    } catch (_) {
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

  /// يبعت الرسائل اللي اتحفظت وقت ما كان مفيش نت. يرجّع عدد اللي اتبعت.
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
        await req('POST', '/api/manager/sms', Map<String, dynamic>.from(item as Map));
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
