import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'pages/profiles_page.dart';
import 'pages/requests_page.dart';
import 'pages/settings_page.dart';
import 'pages/sms_page.dart';
import 'pages/cards_page.dart';
import 'pages/journal_page.dart';
import 'pages/tickets_page.dart';
import 'pages/users_page.dart';
import 'pages/we_page.dart';
import 'pages/signal_page.dart';
import 'update_service.dart';

const kPrimary = Color(0xFF171B24);
const kAccent = Color(0xFF10B981);
// الوضع الداكن
const kBg = Color(0xFF0E1117);
const kSurface = Color(0xFF171B24);
const kSurface2 = Color(0xFF1F2430);
const kMuted = Color(0xFF9CA3AF);
// ألوان حالة المشترك
// ألوان حالة المشترك (درجة الشفافية بتتظبط من الإعدادات)
const kStRed = Color(0xFFEF4444); // الأيام خلصت
const kStYellow = Color(0xFFEAB308); // الجيجات خلصت والأيام لسه
const kStGreen = Color(0xFF22C55E); // صالح ومتصل
const kStGrey = Color(0xFF9CA3AF); // صالح وغير متصل
const kStStopped = Color(0xFF8B5CF6); // موقوف من المدير

/// قوة تظليل كروت المشتركين (0.05 – 0.9)، و0 = التظليل مقفول (الكارت عادي وحواليه إطار بلون الحالة)
final statusOpacity = ValueNotifier<double>(0.45);

Color stBg(Color base) => statusOpacity.value <= 0
    ? kSurface
    : base == kStGrey
        ? Colors.white.withValues(alpha: statusOpacity.value * 0.4)
        : base.withValues(alpha: statusOpacity.value);
Color stBorder(Color base) => statusOpacity.value <= 0
    ? (base == kStGrey ? Colors.white.withValues(alpha: 0.18) : base.withValues(alpha: 0.8))
    : base == kStGrey
        ? Colors.white.withValues(alpha: 0.18)
        : base.withValues(alpha: (statusOpacity.value * 1.8).clamp(0.4, 1.0));

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Settings.ensureDefaults();
    final p = await Settings.prefs();
    statusOpacity.value = (p.getBool('status_shading') ?? true) ? (p.getDouble('status_opacity') ?? 0.45).clamp(0.05, 0.9) : 0;
  } catch (_) {}
  runApp(const ManagerApp());
}

class ManagerApp extends StatelessWidget {
  const ManagerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'المدير',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: kAccent,
          brightness: Brightness.dark,
          primary: kAccent,
          surface: kSurface,
        ),
        scaffoldBackgroundColor: kBg,
        appBarTheme: const AppBarTheme(backgroundColor: kPrimary, foregroundColor: Colors.white, centerTitle: true),
        cardColor: kSurface,
        dialogTheme: const DialogThemeData(backgroundColor: kSurface),
        bottomSheetTheme: const BottomSheetThemeData(backgroundColor: kSurface),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: kPrimary,
          indicatorColor: kAccent.withValues(alpha: 0.25),
        ),
        snackBarTheme: const SnackBarThemeData(contentTextStyle: TextStyle(color: Colors.white)),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: kSurface2,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      builder: (context, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

/// التبويب المفتوح دلوقتي في الشاشة الرئيسية (صفحة المشتركين بتحدّث نفسها بس وهي ظاهرة)
final homeTab = ValueNotifier<int>(0);

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  int _index = 0;
  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _net;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _flush();
    // تحديث برنامج المدير من السيرفر (كل 3 ساعات بالكتير)
    Future.delayed(const Duration(seconds: 4), () { if (mounted) ManagerUpdate.check(context); });
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _flush());
    // لما الشبكة تتغير (واي فاي ↔ داتا) نعيد اختيار العنوان
    _net = Connectivity().onConnectivityChanged.listen((_) {
      Resolver.current = null;
      _flush();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _net?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _flush();
  }

  Future<void> _flush() async {
    try {
      Native.checkAlerts();
      final n = await Api.flushQueue();
      if (n > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تم إرسال $n إشعار كان متأجل')));
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    const titles = ['المشتركين', 'البروفيلات', 'طلبات الشحن', 'رسائل التحويل', 'الإعدادات'];
    return Scaffold(
      appBar: AppBar(title: Text(titles[_index]), actions: [
        IconButton(
          tooltip: 'خطوط WE',
          icon: const Icon(Icons.router_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WePage())),
        ),
        IconButton(
          tooltip: 'إشارة الوصلات',
          icon: const Icon(Icons.cell_tower),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SignalPage())),
        ),
        IconButton(
          tooltip: 'الكروت',
          icon: const Icon(Icons.style_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CardsPage())),
        ),
        IconButton(
          tooltip: 'تذاكر الدعم',
          icon: const Icon(Icons.support_agent),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TicketsPage())),
        ),
        IconButton(
          tooltip: 'سجل الرصيد',
          icon: const Icon(Icons.account_balance_wallet_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const JournalPage())),
        ),
      ]),
      body: IndexedStack(index: _index, children: const [UsersPage(), ProfilesPage(), RequestsPage(), SmsPage(), SettingsPage()]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) {
          homeTab.value = i;
          setState(() => _index = i);
        },
        labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.people_outline), selectedIcon: Icon(Icons.people), label: 'المشتركين'),
          NavigationDestination(icon: Icon(Icons.speed_outlined), selectedIcon: Icon(Icons.speed), label: 'البروفيلات'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), label: 'الطلبات'),
          NavigationDestination(icon: Icon(Icons.notifications_active_outlined), label: 'الإشعارات'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'الإعدادات'),
        ],
      ),
    );
  }
}

// ---------- أدوات مشتركة ----------
void snack(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
  ));
}

String money(dynamic v) {
  final n = v is num ? v : num.tryParse('$v');
  if (n == null) return '$v';
  return '${n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(2)} ج.م';
}

class Pill extends StatelessWidget {
  final String text;
  final Color color;
  const Pill(this.text, this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
      );
}

class CardBox extends StatelessWidget {
  final Widget child;
  final Color? color;
  final Color? borderColor;
  const CardBox({super.key, required this.child, this.color, this.borderColor});
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color ?? kSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: borderColor ?? Colors.white.withValues(alpha: 0.06)),
        ),
        child: child,
      );
}

class ErrorBox extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorBox(this.message, this.onRetry, {super.key});
  @override
  Widget build(BuildContext context) => ListView(children: [
        const SizedBox(height: 100),
        Icon(Icons.cloud_off, size: 56, color: Colors.red.shade300),
        const SizedBox(height: 10),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 10),
        Center(child: OutlinedButton(onPressed: onRetry, child: const Text('إعادة المحاولة'))),
      ]);
}
