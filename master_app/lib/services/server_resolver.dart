import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../api/sas_api.dart';
import '../config.dart';

/// بيختار أنسب عنوان لسيرفر SAS تلقائيًا:
/// - على واي فاي: الداخلي الأول (بحد أقصى 5 ثواني)، ولو مردش الخارجي (بحد أقصى 12 ثانية).
/// - على موبايل داتا: الخارجي على طول.
/// - لو مفيش ولا واحد رد: يعلن وجود عطل.
class ServerResolver {
  /// null = كله تمام، غير كده = رسالة العطل اللي بتظهر للمشترك.
  static final ValueNotifier<String?> fault = ValueNotifier<String?>(null);

  /// "الشبكة الداخلية" أو "الإنترنت" — بيظهر في صفحة حسابي.
  static final ValueNotifier<String> connectedVia = ValueNotifier<String>('');

  /// العنوان اللي المشترك كتبه بإيده (لو مفيش عناوين في config).
  static String manualServer = '';

  static Future<String>? _inFlight;
  static StreamSubscription<List<ConnectivityResult>>? _sub;

  /// لو فيه فحص شغال دلوقتي، الطلبات بتستناه بدل ما تروح لعنوان قديم.
  static Future<String>? get inFlight => _inFlight;

  static String normalize(String url) {
    var u = url.trim();
    if (u.isEmpty) return u;
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'http://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  static Future<String> resolve() {
    final existing = _inFlight;
    if (existing != null) return existing;
    final f = _doResolve();
    _inFlight = f;
    f.then((_) => _inFlight = null, onError: (_) => _inFlight = null);
    return f;
  }

  /// يعيد الفحص تلقائيًا كل ما الشبكة تتغير (دخل واي فاي / خرج على الداتا).
  static void startMonitoring() {
    _sub ??= Connectivity().onConnectivityChanged.listen((_) {
      resolve().then((_) {}, onError: (_) {});
    });
  }

  static Future<String> _doResolve() async {
    final conn = await Connectivity().checkConnectivity();
    final hasNetwork = conn.any((c) => c != ConnectivityResult.none);
    if (!hasNetwork) {
      fault.value = AppConfig.offlineMessage;
      throw SasException(AppConfig.offlineMessage, network: true);
    }
    final onWifi = conn.contains(ConnectivityResult.wifi) || conn.contains(ConnectivityResult.ethernet);

    // الويب (آيفون): اللوحة متقدمة من نفس دومين الساس، فالـAPI على نفس العنوان
    if (kIsWeb) {
      final origin = Uri.base.origin;
      if (await _isSas(origin, const Duration(seconds: AppConfig.externalTimeoutSeconds))) {
        SasApi.instance.baseUrl = origin;
        connectedVia.value = 'الإنترنت';
        fault.value = null;
        return origin;
      }
      fault.value = AppConfig.faultMessage;
      throw SasException(AppConfig.faultMessage, network: true);
    }

    final local = AppConfig.localServers.map(normalize).where((e) => e.isNotEmpty).toList();
    final external = AppConfig.externalServers.map(normalize).where((e) => e.isNotEmpty).toList();
    final candidates = <(String, String, Duration)>[];
    const localWait = Duration(seconds: AppConfig.localTimeoutSeconds);
    const externalWait = Duration(seconds: AppConfig.externalTimeoutSeconds);
    void add(String url, String label) {
      final wait = label == 'الشبكة الداخلية' ? localWait : externalWait;
      if (!candidates.any((c) => c.$1 == url)) candidates.add((url, label, wait));
    }

    if (onWifi) {
      for (final l in local) {
        add(l, 'الشبكة الداخلية');
      }
    }
    for (final e in external) {
      add(e, 'الإنترنت');
    }
    // على الداتا ومفيش عنوان خارجي: نجرب الداخلي على أي حال (ممكن يكون VPN)
    if (!onWifi && external.isEmpty) {
      for (final l in local) {
        add(l, 'الشبكة الداخلية');
      }
    }
    final manual = normalize(manualServer);
    if (manual.isNotEmpty) add(manual, 'السيرفر');

    for (final c in candidates) {
      if (await _isSas(c.$1, c.$3)) {
        SasApi.instance.baseUrl = c.$1;
        connectedVia.value = c.$2;
        fault.value = null;
        return c.$1;
      }
    }
    fault.value = AppConfig.faultMessage;
    throw SasException(AppConfig.faultMessage, network: true);
  }

  /// يتأكد إن العنوان ده فعلاً سيرفر SAS (مش راوتر تاني على نفس الـ IP).
  /// طلب auth/me من غير توكن: SAS بيرد 401 أو JSON.
  static Future<bool> _isSas(String base, Duration wait) async {
    try {
      final res = await http
          .get(Uri.parse('$base${Endpoints.apiPath}${Endpoints.me}'), headers: {'Accept': 'application/json'})
          .timeout(wait);
      if (res.statusCode == 401) return true;
      // 404/5xx = سيرفر تاني على نفس العنوان (مش الساس) حتى لو رده JSON
      if (res.statusCode == 404 || res.statusCode >= 500) return false;
      final type = res.headers['content-type'] ?? '';
      final body = res.body.trimLeft();
      return type.contains('json') || body.startsWith('{');
    } catch (_) {
      return false;
    }
  }
}
