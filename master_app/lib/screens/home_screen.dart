import 'package:flutter/material.dart';

import '../config.dart';
import '../main.dart' show navigatorKey;
import '../services/message_watcher.dart';
import '../services/update_service.dart';
import '../widgets/fault_banner.dart';
import 'account_tab.dart';
import 'dashboard_tab.dart';
import 'packages_tab.dart';
import 'usage_tab.dart';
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

  static const _titles = [AppConfig.appName, 'الاستهلاك', 'الباقات', 'السجلات', 'حسابي'];

  static const _tabs = [
    (Icons.home_outlined, Icons.home_rounded, 'الرئيسية'),
    (Icons.bar_chart_outlined, Icons.bar_chart, 'الاستهلاك'),
    (Icons.shopping_bag_outlined, Icons.shopping_bag, 'الباقات'),
    (Icons.receipt_long_outlined, Icons.receipt_long, 'السجلات'),
    (Icons.person_outline, Icons.person, 'حسابي'),
  ];

  void _go(int i) => setState(() => _index = i);

  void _openSupport() => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => Scaffold(appBar: AppBar(title: const Text('الدعم الفني')), body: const TicketsTab()),
      ));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // الرئيسية ليها عنوانها جوه الصفحة نفسها
      appBar: _index == 0 ? null : AppBar(title: Text(_titles[_index])),
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          const FaultBanner(),
          Expanded(
            child: IndexedStack(
              index: _index,
              children: [
                DashboardTab(onOpenSupport: _openSupport, onOpenRecords: () => _go(3)),
                const UsageTab(),
                const PackagesTab(),
                const RecordsTab(),
                const AccountTab(),
              ],
            ),
          ),
        ]),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          margin: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          decoration: BoxDecoration(
            color: AppConfig.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
          ),
          child: Row(children: [
            for (var i = 0; i < _tabs.length; i++) Expanded(child: _navItem(i)),
          ]),
        ),
      ),
    );
  }

  /// كل أيقونة جوه مربع؛ المختارة مليانة بلون التطبيق
  Widget _navItem(int i) {
    final (icon, selectedIcon, label) = _tabs[i];
    final selected = i == _index;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _go(i),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              width: 46,
              height: 42,
              decoration: BoxDecoration(
                color: selected ? AppConfig.primary : AppConfig.surface2,
                borderRadius: BorderRadius.circular(15),
                boxShadow: selected
                    ? [BoxShadow(color: AppConfig.primary.withValues(alpha: 0.45), blurRadius: 14, offset: const Offset(0, 5))]
                    : null,
              ),
              child: Icon(selected ? selectedIcon : icon, size: 24, color: selected ? Colors.white : AppConfig.textMuted),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.fade,
              softWrap: false,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                color: selected ? AppConfig.accent : AppConfig.textMuted,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
