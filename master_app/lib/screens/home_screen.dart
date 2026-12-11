import 'package:flutter/material.dart';

import '../config.dart';
import '../main.dart' show navigatorKey;
import '../services/message_watcher.dart';
import '../services/update_service.dart';
import '../widgets/fault_banner.dart';
import 'account_tab.dart';
import 'dashboard_tab.dart';
import 'records_tab.dart';
import 'tickets_tab.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    MessageWatcher.instance.start(navigatorKey);
    WidgetsBinding.instance.addPostFrameCallback((_) => UpdateService.check(context));
  }

  @override
  void dispose() {
    MessageWatcher.instance.stop();
    super.dispose();
  }

  static const _titles = [AppConfig.appName, 'السجلات', 'الدعم الفني', 'حسابي'];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_titles[_index])),
      body: Column(children: [
        const FaultBanner(),
        Expanded(
          child: IndexedStack(
            index: _index,
            children: const [DashboardTab(), RecordsTab(), TicketsTab(), AccountTab()],
          ),
        ),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.speed_outlined), selectedIcon: Icon(Icons.speed), label: 'الرئيسية'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'السجلات'),
          NavigationDestination(icon: Icon(Icons.support_agent_outlined), selectedIcon: Icon(Icons.support_agent), label: 'الدعم'),
          NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: 'حسابي'),
        ],
      ),
    );
  }
}
