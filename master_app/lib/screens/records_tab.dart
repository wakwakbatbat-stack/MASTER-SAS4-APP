import 'package:flutter/material.dart';

import '../api/sas_api.dart';
import '../config.dart';
import '../main.dart' show goToLogin;
import '../utils/data.dart';
import '../widgets/common.dart';

enum FieldType { text, date, bytes, money }

class RecordField {
  final String key;
  final String label;
  final FieldType type;
  const RecordField(this.key, this.label, [this.type = FieldType.text]);
}

class RecordsTab extends StatelessWidget {
  const RecordsTab({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Column(children: [
        Material(
          color: AppConfig.surface,
          child: const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: 'الجلسات'),
              Tab(text: 'المدفوعات'),
              Tab(text: 'الفواتير'),
              Tab(text: 'كشف الحساب'),
            ],
          ),
        ),
        const Expanded(
          child: TabBarView(children: [
            RecordList(
              endpoint: Endpoints.sessions,
              sortBy: 'acctstarttime',
              icon: Icons.lan,
              titleKey: 'acctstarttime',
              fields: [
                RecordField('acctstarttime', 'البداية', FieldType.date),
                RecordField('acctstoptime', 'النهاية', FieldType.date),
                RecordField('acctsessiontime_human', 'المدة'),
                RecordField('framedipaddress', 'IP'),
                RecordField('acctoutputoctets', 'تحميل', FieldType.bytes),
                RecordField('acctinputoctets', 'رفع', FieldType.bytes),
                RecordField('callingstationid', 'MAC'),
              ],
            ),
            RecordList(
              endpoint: Endpoints.payments,
              sortBy: 'created_at',
              icon: Icons.payments_outlined,
              titleKey: 'amount',
              titleType: FieldType.money,
              fields: [
                RecordField('created_at', 'التاريخ', FieldType.date),
                RecordField('type', 'النوع'),
                RecordField('description', 'البيان'),
                RecordField('comment', 'ملاحظات'),
              ],
            ),
            RecordList(
              endpoint: Endpoints.invoices,
              sortBy: 'created_at',
              icon: Icons.receipt_outlined,
              titleKey: 'invoice_number',
              fields: [
                RecordField('created_at', 'التاريخ', FieldType.date),
                RecordField('amount', 'المبلغ', FieldType.money),
                RecordField('description', 'البيان'),
                RecordField('paid', 'مدفوعة'),
              ],
            ),
            RecordList(
              endpoint: Endpoints.journal,
              sortBy: 'created_at',
              icon: Icons.account_balance_outlined,
              titleKey: 'description',
              fields: [
                RecordField('created_at', 'التاريخ', FieldType.date),
                RecordField('cr', 'دائن', FieldType.money),
                RecordField('dr', 'مدين', FieldType.money),
                RecordField('amount', 'المبلغ', FieldType.money),
                RecordField('balance', 'الرصيد', FieldType.money),
              ],
            ),
          ]),
        ),
      ]),
    );
  }
}

class RecordList extends StatefulWidget {
  final String endpoint;
  final String sortBy;
  final IconData icon;
  final String titleKey;
  final FieldType titleType;
  final List<RecordField> fields;

  const RecordList({
    super.key,
    required this.endpoint,
    required this.sortBy,
    required this.icon,
    required this.titleKey,
    required this.fields,
    this.titleType = FieldType.text,
  });

  @override
  State<RecordList> createState() => _RecordListState();
}

class _RecordListState extends State<RecordList> with AutomaticKeepAliveClientMixin {
  final List<dynamic> _items = [];
  int _page = 1;
  int? _total;
  bool _loading = false;
  String? _error;
  static const _count = 25;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _page = 1;
        _items.clear();
        _total = null;
      }
    });
    try {
      final res = await SasApi.instance.post(widget.endpoint, {
        'page': _page,
        'count': _count,
        'sortBy': widget.sortBy,
        'direction': 'desc',
        'search': '',
        'columns': [widget.titleKey, ...widget.fields.map((f) => f.key)],
      });
      final list = asList(res);
      _items.addAll(list);
      _total = asTotal(res) ?? (list.length < _count ? _items.length : null);
      _page++;
    } on SasException catch (e) {
      if (e.unauthorized) {
        goToLogin();
        return;
      }
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  String _fmt(dynamic v, FieldType t) {
    switch (t) {
      case FieldType.date:
        return fmtDate(v);
      case FieldType.bytes:
        return fmtBytes(v);
      case FieldType.money:
        return fmtMoney(v);
      case FieldType.text:
        return v.toString();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_items.isEmpty && _loading) return const LoadingView();
    if (_items.isEmpty && _error != null) return ErrorView(message: _error!, onRetry: () => _load(reset: true));

    final hasMore = _total == null || _items.length < _total!;
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: _items.isEmpty
          ? const EmptyView()
          : ListView.builder(
              padding: const EdgeInsets.only(top: 14, bottom: 24),
              itemCount: _items.length + (hasMore ? 1 : 0),
              itemBuilder: (context, i) {
                if (i == _items.length) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: _loading
                        ? const Center(child: CircularProgressIndicator())
                        : OutlinedButton(onPressed: _load, child: const Text('تحميل المزيد')),
                  );
                }
                return _card(_items[i]);
              },
            ),
    );
  }

  Widget _card(dynamic item) {
    final m = item is Map ? Map<String, dynamic>.from(item) : <String, dynamic>{'value': item};
    final titleVal = m[widget.titleKey];
    final rows = <Widget>[];
    for (final f in widget.fields) {
      final v = m[f.key];
      if (v == null || v.toString().trim().isEmpty) continue;
      rows.add(InfoRow(f.label, _fmt(v, f.type)));
    }
    // لو الحقول المتوقعة مش موجودة، اعرض كل اللي جاي من السيرفر
    if (rows.isEmpty) {
      flatScalars(m).forEach((k, v) => rows.add(InfoRow(k, v)));
    }
    return SectionCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: AppConfig.primary.withValues(alpha: 0.1),
            child: Icon(widget.icon, size: 18, color: AppConfig.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              titleVal == null ? '-' : _fmt(titleVal, widget.titleType),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
          ),
        ]),
        const Divider(height: 20),
        ...rows,
      ]),
    );
  }
}
