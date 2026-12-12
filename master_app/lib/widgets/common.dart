import 'package:flutter/material.dart';

import '../config.dart';

class LoadingView extends StatelessWidget {
  const LoadingView({super.key});
  @override
  Widget build(BuildContext context) => const Center(child: CircularProgressIndicator());
}

class ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorView({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 56, color: Colors.red.shade300),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15)),
            const SizedBox(height: 16),
            OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('إعادة المحاولة')),
          ],
        ),
      ),
    );
  }
}

class EmptyView extends StatelessWidget {
  final String text;
  const EmptyView({super.key, this.text = 'لا توجد بيانات'});
  @override
  Widget build(BuildContext context) => ListView(children: [
        const SizedBox(height: 120),
        Icon(Icons.inbox_outlined, size: 56, color: AppConfig.textMuted),
        const SizedBox(height: 8),
        Text(text, textAlign: TextAlign.center, style: TextStyle(color: AppConfig.textMuted)),
      ]);
}

class SectionCard extends StatelessWidget {
  final String? title;
  final IconData? icon;
  final Widget child;
  const SectionCard({super.key, this.title, this.icon, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppConfig.surface,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null) ...[
            Row(children: [
              if (icon != null) Icon(icon, color: AppConfig.primary, size: 20),
              if (icon != null) const SizedBox(width: 8),
              Text(title!, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ]),
            const SizedBox(height: 12),
          ],
          child,
        ],
      ),
    );
  }
}

class InfoRow extends StatelessWidget {
  final String label;
  final String value;
  final IconData? icon;
  const InfoRow(this.label, this.value, {super.key, this.icon});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[Icon(icon, size: 18, color: AppConfig.textMuted), const SizedBox(width: 8)],
          Text(label, style: TextStyle(color: AppConfig.textMuted)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(value,
                textAlign: TextAlign.left,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

void showSnack(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
    behavior: SnackBarBehavior.floating,
  ));
}

Future<bool> confirm(BuildContext context, String title, String body) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('تأكيد')),
      ],
    ),
  );
  return r ?? false;
}


/// تسميات عربية لأشهر حقول SAS في شاشة التفاصيل
const Map<String, String> fieldLabels = {
  'acctstarttime': 'البداية', 'acctstoptime': 'النهاية', 'acctsessiontime': 'المدة (ثانية)',
  'acctsessiontime_human': 'المدة', 'framedipaddress': 'IP', 'callingstationid': 'MAC',
  'acctoutputoctets': 'التنزيل', 'acctinputoctets': 'الرفع', 'nasipaddress': 'السيرفر (NAS)',
  'acctterminatecause': 'سبب الإنهاء', 'invoice_number': 'رقم الفاتورة', 'amount': 'المبلغ',
  'created_at': 'التاريخ', 'description': 'البيان', 'comment': 'ملاحظات', 'paid': 'مدفوعة',
  'balance': 'الرصيد', 'cr': 'دائن', 'dr': 'مدين', 'type': 'النوع', 'operation': 'العملية',
  'due_date': 'تاريخ الاستحقاق', 'status': 'الحالة', 'username': 'اليوزر',
};

/// تفاصيل أي عنصر (جلسة / فاتورة / عملية) في شيت من تحت
void showDetailsSheet(BuildContext context, String title, Map item) {
  String fmtVal(String k, dynamic v) {
    if (v == null) return '-';
    if (k.endsWith('octets')) return fmtBytesShared(v);
    return '$v';
  }

  final entries = item.entries.where((e) => e.value != null && '${e.value}'.isNotEmpty && e.value is! Map && e.value is! List).toList();
  showModalBottomSheet(
    context: context,
    showDragHandle: true,
    backgroundColor: AppConfig.surface,
    isScrollControlled: true,
    builder: (c) => Directionality(
      textDirection: TextDirection.rtl,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.75),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
            const SizedBox(height: 10),
            ...entries.map((e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(
                      width: 120,
                      child: Text(fieldLabels['${e.key}'] ?? '${e.key}', style: const TextStyle(color: AppConfig.textMuted)),
                    ),
                    Expanded(
                      child: Text(fmtVal('${e.key}', e.value),
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  ]),
                )),
          ],
        ),
      ),
    ),
  );
}

String fmtBytesShared(dynamic v) {
  final n = num.tryParse('$v');
  if (n == null) return '$v';
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  double x = n.toDouble();
  var i = 0;
  while (x >= 1024 && i < u.length - 1) {
    x /= 1024;
    i++;
  }
  return '${i == 0 ? x.toStringAsFixed(0) : x.toStringAsFixed(2)} ${u[i]}';
}
