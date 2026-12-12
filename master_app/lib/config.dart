import 'package:flutter/material.dart';

/// ===================== إعدادات التطبيق =====================
/// عدّل القيم دي وبس، وارفع الكود على GitHub يتبني APK جديد.
class AppConfig {
  static const String appName = 'Master';

  /// الـ IP الداخلي لسيرفر SAS (بيتجرب الأول لما الموبايل يكون على واي فاي).
  /// مثال: ['http://192.168.1.10']
  static const List<String> localServers = ['http://192.168.70.77'];

  /// الـ IP الخارجي أو الدومين (بيتجرب لو الداخلي مردش، أو لو المشترك على موبايل داتا).
  /// مثال: ['http://41.33.10.20:8080']
  // من بره: سيرفر الشحن (8090) بيوصّل لبوابة المشترك في الساس — بورت 80 الخارجي مش رايح للساس
  static const List<String> externalServers = ['http://prince2ahmed.ddns.net:8090', 'http://prince2ahmed.ddns.net:8888', 'http://prince2ahmed.ddns.net'];

  /// أقصى وقت (بالثواني) لمحاولة الـ IP الداخلي قبل الانتقال للخارجي.
  static const int localTimeoutSeconds = 5;

  /// أقصى وقت (بالثواني) لمحاولة الـ IP الخارجي قبل إعلان وجود عطل.
  static const int externalTimeoutSeconds = 12;

  /// خانة السيرفر بتختفي من شاشة الدخول طالما فيه عناوين متحددة فوق.
  static bool get hideServerField => localServers.isNotEmpty || externalServers.isNotEmpty;

  /// الرسالة اللي بتظهر لما التطبيق ميوصلش لسيرفر SAS خالص.
  static const String faultMessage =
      'يوجد عطل حاليًا في الوصول لسيرفر الشبكة.\nفريق الدعم بيشتغل على حله، جرّب تاني بعد شوية.';
  static const String offlineMessage = 'مفيش اتصال بالإنترنت. اتأكد إن الواي فاي أو الداتا شغالين.';

  /// سيرفر الشحن بالتحويل (master-topup على سيرفر Ubuntu). بيتجرب بالترتيب.
  /// مثال: ['http://192.168.1.20:8090', 'http://41.33.10.20:8090']
  /// لو فاضي، زرار "شحن بالتحويل" مش هيظهر.
  static const List<String> topupServers = ['http://192.168.70.77:8090', 'http://prince2ahmed.ddns.net:8090'];

  // ألوان التصميم (بطاقة المحفظة — داكن)
  static const Color primary = Color(0xFF4F46E5);
  static const Color accent = Color(0xFFA5B4FC);
  static const Color background = Color(0xFF0E1117);
  static const Color surface = Color(0xFF171B24);
  static const Color surface2 = Color(0xFF1F2430);
  static const Color textMuted = Color(0xFF9CA3AF);
  static const String currency = 'ج.م';

  /// رقم الدعم (واتساب/اتصال) يظهر في صفحة "حسابي". سيبه فاضي لو مش عايزه.
  static const String supportPhone = '';
}

/// مسارات SAS4 User Portal API (نفس اللي البرنامج الأصلي بيستخدمها).
class Endpoints {
  static const String apiPath = '/user/api/index.php/api/';

  static const String login = 'auth/login';
  static const String logout = 'auth/logout';
  static const String me = 'auth/me';
  static const String dashboard = 'dashboard';
  static const String service = 'service';
  static const String traffic = 'traffic';
  static const String redeem = 'redeem';
  static const String activate = 'user/activate';
  static const String user = 'user';
  static const String sessions = 'index/session';
  static const String payments = 'index/payment';
  static const String invoices = 'index/invoice';
  static const String journal = 'index/journal';
  static const String tickets = 'ticket';
  static const String packages = 'packages';
  static const String changeService = 'service';
  static const String extend = 'user/extend';
}
