import 'dart:io';

import 'package:flutter/material.dart';

import 'config.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/session.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  HttpOverrides.global = _OwnServersCerts();
  WidgetsFlutterBinding.ensureInitialized();
  final loggedIn = await Session.restore();
  runApp(MasterApp(loggedIn: loggedIn));
}

/// يرجّع المستخدم لشاشة الدخول (مثلاً لو الجلسة انتهت)
void goToLogin() {
  navigatorKey.currentState?.pushAndRemoveUntil(
    MaterialPageRoute(builder: (_) => const LoginScreen()),
    (_) => false,
  );
}

class MasterApp extends StatelessWidget {
  final bool loggedIn;
  const MasterApp({super.key, required this.loggedIn});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppConfig.primary,
      brightness: Brightness.dark,
      primary: AppConfig.primary,
      onPrimary: Colors.white,
      secondary: AppConfig.accent,
      surface: AppConfig.surface,
    );
    return MaterialApp(
      title: AppConfig.appName,
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        visualDensity: VisualDensity.compact,
        colorScheme: scheme,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppConfig.background,
        fontFamilyFallback: const ['Cairo'],
        appBarTheme: const AppBarTheme(
          backgroundColor: AppConfig.background,
          foregroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          centerTitle: true,
          elevation: 0,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: AppConfig.surface2,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 50),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
        ),
      ),
      // التصميم يتظبط على شاشة الموبايل: حجم الخط ميكبرش مع إعدادات "الخط الكبير" لدرجة تبوّظ الشكل
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: mq.textScaler.clamp(minScaleFactor: 0.85, maxScaleFactor: 1.0)),
          child: Directionality(textDirection: TextDirection.rtl, child: child!),
        );
      },
      home: loggedIn ? const HomeScreen() : const LoginScreen(),
    );
  }
}


/// سيرفر الساس ممكن تكون شهادته self-signed على https — بنقبلها لعناويننا بس
class _OwnServersCerts extends HttpOverrides {
  static final _hosts = {
    for (final u in [...AppConfig.localServers, ...AppConfig.externalServers, ...AppConfig.topupServers])
      Uri.tryParse(u)?.host ?? '',
  }..remove('');

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..badCertificateCallback = (cert, host, port) => _hosts.contains(host);
}
