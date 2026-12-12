import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

String _d(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
dynamic _pick(Map m, List<String> keys) {
  for (final k in keys) {
    dynamic v = m;
    for (final p in k.split('.')) {
      v = v is Map ? v[p] : null;
    }
    if (v != null && '$v'.isNotEmpty) return v;
  }
  return null;
}

/// الكروت: السلاسل + البحث + القوالب + التوليد + مسح المنتهي (نفس لوحة SAS)
class CardsPage extends StatefulWidget {
  const CardsPage({super.key});
  @override
  State<CardsPage> createState() => _CardsPageState();
}

class _CardsPageState extends State<CardsPage> {
  final _seriesKey = GlobalKey<_SeriesTabState>();

  Future<void> _purge() async {
    try {
      final r = await Api.req('POST', '/api/manager/cards/purge-expired') as Map;
      final list = ((r['series'] as List?) ?? const []).whereType<Map>().toList();
      if (!mounted) return;
      if (list.isEmpty) {
        snack(context, 'مفيش سلاسل منتهية');
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.delete_sweep_outlined, color: Colors.red, size: 36),
          title: Text('مسح ${list.length} سلسلة منتهية'),
          content: SizedBox(
            width: 300,
            child: ListView(shrinkWrap: true, children: [
              for (final s in list)
                Text('• ${s['series']} — انتهت ${'${s['expiration'] ?? ''}'.split(' ').first}', style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 8),
              const Text('الكروت اللي فيها هتتحذف نهائيًا.', style: TextStyle(color: Colors.red)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('امسح'),
            ),
          ],
        ),
      );
      if (ok != true) return;
      await Api.req('POST', '/api/manager/cards/purge-expired?confirm=true');
      if (mounted) snack(context, 'تم مسح السلاسل المنتهية');
      _seriesKey.currentState?._load();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('الكروت'),
          actions: [IconButton(onPressed: _purge, icon: const Icon(Icons.delete_sweep_outlined), tooltip: 'مسح المنتهي')],
          bottom: const TabBar(
            indicatorColor: kAccent,
            labelColor: Colors.white,
            tabs: [Tab(text: 'السلاسل'), Tab(text: 'بحث'), Tab(text: 'القوالب')],
          ),
        ),
        body: TabBarView(children: [_SeriesTab(key: _seriesKey), const _SearchTab(), const _DesignsTab()]),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () async {
            final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => const GenerateCardsPage()));
            if (ok == true) _seriesKey.currentState?._load();
          },
          icon: const Icon(Icons.auto_awesome),
          label: const Text('توليد كروت'),
        ),
      ),
    );
  }
}

// ---------------- السلاسل
class _SeriesTab extends StatefulWidget {
  const _SeriesTab({super.key});
  @override
  State<_SeriesTab> createState() => _SeriesTabState();
}

class _SeriesTabState extends State<_SeriesTab> with AutomaticKeepAliveClientMixin {
  List<Map> _items = [];
  bool _loading = true;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _items = (await Api.list('/api/manager/cards/series')).whereType<Map>().toList();
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.only(top: 10, bottom: 90), children: [
        if (_loading && _items.isEmpty)
          const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
        else if (_error != null && _items.isEmpty)
          ErrorBox(_error!, _load)
        else if (_items.isEmpty)
          const Padding(
            padding: EdgeInsets.all(40),
            child: Text('مفيش كروت لسه — دوس «توليد كروت»', textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
          )
        else
          for (final s in _items) _tile(s),
      ]),
    );
  }

  Widget _tile(Map s) {
    final exp = '${_pick(s, ['expiration']) ?? ''}'.split(' ').first;
    final expired = exp.isNotEmpty && exp.compareTo(_d(DateTime.now())) < 0;
    final suspended = '${_pick(s, ['suspended', 'is_suspended']) ?? 0}' == '1';
    final type = '${_pick(s, ['type']) ?? ''}' == '1' ? 'مشتركين' : 'شحن رصيد';
    final c = expired ? kStRed : (suspended ? kStYellow : kStGreen);
    return CardBox(
      child: InkWell(
        onTap: () async {
          final changed = await Navigator.of(context)
              .push<bool>(MaterialPageRoute(builder: (_) => SeriesPage(series: '${s['series']}', row: s)));
          if (changed == true) _load();
        },
        child: Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(color: c.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
            child: Icon(Icons.style_outlined, color: c),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${s['series']}', style: const TextStyle(fontWeight: FontWeight.bold), textDirection: TextDirection.ltr),
              Text(
                [
                  type,
                  if (_pick(s, ['qty', 'count', 'cards_count']) != null) '${_pick(s, ['qty', 'count', 'cards_count'])} كارت',
                  if (_pick(s, ['value']) != null) money(_pick(s, ['value'])),
                  if (_pick(s, ['profile_details.name', 'profile_name', 'profile']) != null)
                    '${_pick(s, ['profile_details.name', 'profile_name', 'profile'])}',
                ].join(' • '),
                style: const TextStyle(color: kMuted, fontSize: 12),
              ),
              if (exp.isNotEmpty) Text('ينتهي $exp', style: TextStyle(color: expired ? kStRed : kMuted, fontSize: 11)),
            ]),
          ),
          Pill(expired ? 'منتهية' : (suspended ? 'موقوفة' : 'شغالة'), c),
        ]),
      ),
    );
  }
}

/// كروت سلسلة واحدة + إيقاف/تشغيل/تغيير الانتهاء/حذف
class SeriesPage extends StatefulWidget {
  final String series;
  final Map row;
  const SeriesPage({super.key, required this.series, required this.row});
  @override
  State<SeriesPage> createState() => _SeriesPageState();
}

class _SeriesPageState extends State<SeriesPage> {
  Map _info = {};
  List<Map> _cards = [];
  int? _total;
  bool _loading = true, _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/cards/series/${Uri.encodeComponent(widget.series)}') as Map;
      _info = r['series'] is Map ? r['series'] : {};
      _cards = ((r['data'] as List?) ?? const []).whereType<Map>().toList();
      _total = (r['total'] as num?)?.toInt();
      _error = null;
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _do(String method, String path, String done, [Map<String, dynamic>? body]) async {
    try {
      await Api.req(method, path, body);
      _changed = true;
      if (mounted) snack(context, done);
      _load();
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<void> _expiry() async {
    final d = await showDatePicker(
        context: context, initialDate: DateTime.now().add(const Duration(days: 30)), firstDate: DateTime.now(), lastDate: DateTime(2100));
    if (d == null) return;
    await _do('POST', '/api/manager/cards/expiry', 'تم تغيير تاريخ الانتهاء', {'series': [widget.series], 'new_expiry': _d(d)});
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف السلسلة'),
        content: Text('هتتحذف السلسلة ${widget.series} وكل كروتها نهائيًا. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red), onPressed: () => Navigator.pop(c, true), child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.req('DELETE', '/api/manager/cards/series/${Uri.encodeComponent(widget.series)}');
      if (mounted) Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = {...widget.row, ..._info};
    final enc = Uri.encodeComponent(widget.series);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(widget.series, textDirection: TextDirection.ltr), actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'suspend':
                  _do('POST', '/api/manager/cards/series/$enc/suspend', 'تم إيقاف السلسلة');
                case 'release':
                  _do('POST', '/api/manager/cards/series/$enc/release', 'تم تشغيل السلسلة');
                case 'expiry':
                  _expiry();
                case 'delete':
                  _delete();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'suspend', child: Text('إيقاف السلسلة')),
              PopupMenuItem(value: 'release', child: Text('تشغيل السلسلة')),
              PopupMenuItem(value: 'expiry', child: Text('تغيير تاريخ الانتهاء')),
              PopupMenuItem(value: 'delete', child: Text('حذف السلسلة', style: TextStyle(color: Colors.red))),
            ],
          ),
        ]),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? ErrorBox(_error!, _load)
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(padding: const EdgeInsets.only(top: 10, bottom: 24), children: [
                      CardBox(
                        child: Wrap(spacing: 18, runSpacing: 8, children: [
                          for (final (l, k) in const [
                            ('القيمة', 'value'),
                            ('الانتهاء', 'expiration'),
                            ('الباقة', 'profile'),
                            ('الخدمة', 'addon'),
                            ('المالك', 'owner'),
                            ('اتعملت', 'created_at'),
                          ])
                            if ((s[k] ?? '').toString().isNotEmpty)
                              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(l, style: const TextStyle(color: kMuted, fontSize: 11)),
                                Text('${s[k]}', style: const TextStyle(fontWeight: FontWeight.bold)),
                              ]),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                        child: Text('الكروت (${_total ?? _cards.length})', style: const TextStyle(fontWeight: FontWeight.bold)),
                      ),
                      for (final c in _cards) _card(c),
                      if (_total != null && _total! > _cards.length)
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text('ظاهر أول ${_cards.length} كارت — استخدم «بحث» للوصول لكارت معيّن',
                              textAlign: TextAlign.center, style: const TextStyle(color: kMuted, fontSize: 12)),
                        ),
                    ]),
                  ),
      ),
    );
  }

  Widget _card(Map c) {
    final used = (c['used_at'] ?? '').toString().isNotEmpty;
    final user = _pick(c, ['user_details.username']);
    return CardBox(
      child: Row(children: [
        Icon(used ? Icons.check_circle : Icons.credit_card, color: used ? kMuted : kStGreen, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SelectableText(
              [
                if (c['serialnumber'] != null) '#${c['serialnumber']}',
                if (c['pin'] != null) 'PIN ${c['pin']}',
                if (c['username'] != null) '${c['username']} / ${c['password'] ?? ''}',
              ].join('   '),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (used)
              Text('اتستخدم ${c['used_at']}${user != null ? ' — $user' : ''}', style: const TextStyle(color: kMuted, fontSize: 11)),
          ]),
        ),
      ]),
    );
  }
}

// ---------------- البحث
class _SearchTab extends StatefulWidget {
  const _SearchTab();
  @override
  State<_SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<_SearchTab> {
  final _q = TextEditingController();
  Map? _res;
  String? _error;
  bool _loading = false;

  Future<void> _go() async {
    if (_q.text.trim().isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
      _res = null;
    });
    try {
      final r = await Api.req('POST', '/api/manager/cards/search', {'keyword': _q.text.trim(), 'type': 'serial'}) as Map;
      _res = r['data'] is Map ? r['data'] : {'النتيجة': '${r['data']}'};
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(12), children: [
      TextField(
        controller: _q,
        textDirection: TextDirection.ltr,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: 'الرقم التسلسلي للكارت',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: IconButton(onPressed: _go, icon: const Icon(Icons.arrow_back)),
        ),
        onSubmitted: (_) => _go(),
      ),
      const SizedBox(height: 14),
      if (_loading) const Center(child: CircularProgressIndicator()),
      if (_error != null) Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.orange)),
      if (_res != null)
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final e in _res!.entries.where((e) => e.value != null && e.value is! Map && e.value is! List && '${e.value}'.isNotEmpty))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  SizedBox(width: 120, child: Text(_label('${e.key}'), style: const TextStyle(color: kMuted))),
                  Expanded(child: SelectableText('${e.value}')),
                ]),
              ),
          ]),
        ),
    ]);
  }

  String _label(String k) => const {
        'serialnumber': 'الرقم التسلسلي',
        'pin': 'PIN',
        'series': 'السلسلة',
        'value': 'القيمة',
        'expiration': 'الانتهاء',
        'used_at': 'اتستخدم',
        'username': 'اسم المستخدم',
        'password': 'كلمة السر',
        'created_at': 'اتعمل',
      }[k] ??
      k;
}

// ---------------- القوالب
class _DesignsTab extends StatefulWidget {
  const _DesignsTab();
  @override
  State<_DesignsTab> createState() => _DesignsTabState();
}

class _DesignsTabState extends State<_DesignsTab> with AutomaticKeepAliveClientMixin {
  List<Map> _items = [];
  bool _loading = true;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _items = (await Api.list('/api/manager/cards/designs')).whereType<Map>().toList();
      _error = null;
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(dynamic id) async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => DesignEditPage(id: id)));
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.only(top: 10, bottom: 90), children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: OutlinedButton.icon(onPressed: () => _open(null), icon: const Icon(Icons.add), label: const Text('قالب جديد')),
        ),
        if (_loading && _items.isEmpty)
          const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
        else if (_error != null && _items.isEmpty)
          ErrorBox(_error!, _load)
        else if (_items.isEmpty)
          const Padding(padding: EdgeInsets.all(30), child: Text('مفيش قوالب', textAlign: TextAlign.center, style: TextStyle(color: kMuted)))
        else
          for (final d in _items)
            CardBox(
              child: InkWell(
                onTap: () => _open(d['id']),
                child: Row(children: [
                  const Icon(Icons.dashboard_customize_outlined, color: kAccent),
                  const SizedBox(width: 12),
                  Expanded(child: Text('${d['name'] ?? 'قالب #${d['id']}'}', style: const TextStyle(fontWeight: FontWeight.bold))),
                  const Icon(Icons.chevron_left, color: kMuted),
                ]),
              ),
            ),
      ]),
    );
  }
}

/// تعديل القالب: الاسم، عام/خاص، مقاس الكارت، والنصوص وأماكنها (التصميم بالسحب من لوحة SAS)
class DesignEditPage extends StatefulWidget {
  final dynamic id;
  const DesignEditPage({super.key, this.id});
  @override
  State<DesignEditPage> createState() => _DesignEditPageState();
}

class _DesignEditPageState extends State<DesignEditPage> {
  final _name = TextEditingController();
  bool _public = false, _loading = true, _saving = false;
  List<Map<String, dynamic>> _items = [
    {'uuid': '0', 'name': 'canvas', 'width': 400, 'height': 300, 'backgroundImage': ''}
  ];
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.id == null) {
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/cards/designs/${widget.id}') as Map;
      final d = r['data'] as Map? ?? {};
      _name.text = '${d['name'] ?? ''}';
      _public = d['public'] == true || '${d['public']}' == '1';
      final items = d['design_data'];
      if (items is List && items.isNotEmpty) {
        _items = items.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      snack(context, 'اكتب اسم القالب', error: true);
      return;
    }
    setState(() => _saving = true);
    final body = {'name': _name.text.trim(), 'items': _items, 'is_public': _public};
    try {
      if (widget.id == null) {
        await Api.req('POST', '/api/manager/cards/designs', body);
      } else {
        await Api.req('PUT', '/api/manager/cards/designs/${widget.id}', body);
      }
      if (!mounted) return;
      snack(context, 'تم حفظ القالب');
      Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _delete() async {
    try {
      await Api.req('DELETE', '/api/manager/cards/designs/${widget.id}');
      if (mounted) Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Widget _num(Map<String, dynamic> m, String k, String label) => SizedBox(
        width: 80,
        child: TextFormField(
          initialValue: '${m[k] ?? ''}',
          keyboardType: TextInputType.number,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: label, isDense: true),
          onChanged: (v) => m[k] = num.tryParse(v) ?? m[k],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final canvas = _items.first;
    final rest = _items.skip(1).toList();
    return Scaffold(
      appBar: AppBar(title: Text(widget.id == null ? 'قالب جديد' : 'تعديل القالب'), actions: [
        if (widget.id != null) IconButton(onPressed: _delete, icon: const Icon(Icons.delete_outline), tooltip: 'حذف'),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorBox(_error!, _load)
              : ListView(padding: const EdgeInsets.all(12), children: [
                  CardBox(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      TextField(controller: _name, decoration: const InputDecoration(labelText: 'اسم القالب')),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('متاح لكل المديرين'),
                        value: _public,
                        onChanged: (v) => setState(() => _public = v),
                      ),
                      Row(children: [
                        const Text('مقاس الكارت'),
                        const Spacer(),
                        _num(canvas, 'width', 'العرض'),
                        const SizedBox(width: 8),
                        _num(canvas, 'height', 'الطول'),
                      ]),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                    child: Text('عناصر الكارت (${rest.length})', style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  if (rest.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('القالب فاضي — إضافة الصور وسحب العناصر بتتعمل من «مصمم الكروت» في لوحة SAS',
                          textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 12)),
                    ),
                  for (final it in rest)
                    CardBox(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Row(children: [
                          Expanded(child: Text('${it['name'] ?? it['type'] ?? 'عنصر'}', style: const TextStyle(fontWeight: FontWeight.bold))),
                          IconButton(
                            onPressed: () => setState(() => _items.remove(it)),
                            icon: const Icon(Icons.close, size: 18),
                            tooltip: 'شيل العنصر',
                          ),
                        ]),
                        if (it.containsKey('text'))
                          TextFormField(
                            initialValue: '${it['text'] ?? ''}',
                            decoration: const InputDecoration(labelText: 'النص', isDense: true),
                            onChanged: (v) => it['text'] = v,
                          ),
                        const SizedBox(height: 6),
                        Row(children: [
                          _num(it, 'X', 'X'),
                          const SizedBox(width: 8),
                          _num(it, 'Y', 'Y'),
                          if (it.containsKey('fontSize')) ...[const SizedBox(width: 8), _num(it, 'fontSize', 'الخط')],
                        ]),
                      ]),
                    ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('حفظ القالب'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  ),
                ]),
    );
  }
}

/// توليد كروت — نفس cards_generator_refill_form / cards_generator_user_form
class GenerateCardsPage extends StatefulWidget {
  const GenerateCardsPage({super.key});
  @override
  State<GenerateCardsPage> createState() => _GenerateCardsPageState();
}

class _GenerateCardsPageState extends State<GenerateCardsPage> {
  int _type = 0; // 0 كروت شحن رصيد، 1 مشتركين مسبقين الدفع
  final _qty = TextEditingController(text: '10');
  final _value = TextEditingController();
  final _prefix = TextEditingController();
  final _fixed = TextEditingController();
  final _sessions = TextEditingController(text: '1');
  DateTime _exp = DateTime.now().add(const Duration(days: 365));
  int _pin = 8, _uSize = 8, _pSize = 4;
  bool _autoActivate = false, _passIsUser = false, _useFixed = false, _saving = false;
  dynamic _profileId;
  List<Map> _profiles = [];

  @override
  void initState() {
    super.initState();
    Api.list('/api/manager/profiles').then((l) {
      if (mounted) setState(() => _profiles = l.whereType<Map>().toList());
    }).catchError((_) {});
  }

  Future<void> _go() async {
    final qty = int.tryParse(_qty.text.trim()) ?? 0;
    final value = double.tryParse(_value.text.trim());
    if (qty < 1 || value == null) {
      snack(context, 'اكتب العدد والقيمة', error: true);
      return;
    }
    if ((_type == 1 || _autoActivate) && _profileId == null) {
      snack(context, 'اختار الباقة', error: true);
      return;
    }
    setState(() => _saving = true);
    try {
      await Api.req('POST', '/api/manager/cards/generate', {
        'type': _type,
        'qty': qty,
        'value': value,
        'expiration': _d(_exp),
        'prefix': _prefix.text.trim(),
        'pin_size': _pin,
        'auto_activate': _autoActivate,
        'profile_id': _profileId,
        'username_size': _uSize,
        'password_size': _pSize,
        'sim_sessions': int.tryParse(_sessions.text.trim()) ?? 1,
        'password_username': _passIsUser,
        'use_fixed_password': _useFixed,
        'fixed_password': _fixed.text,
      });
      if (!mounted) return;
      snack(context, 'التوليد بدأ — الكروت هتظهر في السلاسل خلال لحظات');
      Navigator.of(context).pop(true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  Widget _sizes(String label, int value, List<int> opts, void Function(int) set) => Expanded(
        child: DropdownButtonFormField<int>(
          value: value,
          decoration: InputDecoration(labelText: label),
          items: [for (final o in opts) DropdownMenuItem(value: o, child: Text('$o'))],
          onChanged: (v) => setState(() => set(v ?? value)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final profileField = DropdownButtonFormField<dynamic>(
      value: _profileId,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'الباقة'),
      items: [for (final p in _profiles) DropdownMenuItem(value: p['id'], child: Text('${p['name']}', overflow: TextOverflow.ellipsis))],
      onChanged: (v) => setState(() => _profileId = v),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('توليد كروت')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('كروت شحن رصيد'), icon: Icon(Icons.payments_outlined)),
            ButtonSegment(value: 1, label: Text('كروت مشتركين'), icon: Icon(Icons.person_outline)),
          ],
          selected: {_type},
          onSelectionChanged: (s) => setState(() => _type = s.first),
        ),
        const SizedBox(height: 12),
        CardBox(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                  child: TextField(controller: _qty, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'العدد'))),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                    controller: _value,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'القيمة (ج.م)')),
              ),
            ]),
            const SizedBox(height: 10),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_outlined),
              title: const Text('تاريخ الانتهاء'),
              trailing: Text(_d(_exp), textDirection: TextDirection.ltr),
              onTap: () async {
                final d = await showDatePicker(context: context, initialDate: _exp, firstDate: DateTime.now(), lastDate: DateTime(2100));
                if (d != null) setState(() => _exp = d);
              },
            ),
            TextField(controller: _prefix, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'بادئة (اختياري)')),
            const SizedBox(height: 10),
            if (_type == 0) ...[
              Row(children: [_sizes('طول الـPIN', _pin, const [4, 6, 8, 10, 12, 14], (v) => _pin = v)]),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('تفعيل باقة تلقائي عند الشحن'),
                value: _autoActivate,
                onChanged: (v) => setState(() => _autoActivate = v),
              ),
              if (_autoActivate) profileField,
            ] else ...[
              profileField,
              const SizedBox(height: 10),
              Row(children: [
                _sizes('طول اسم المستخدم', _uSize, const [4, 6, 8, 10, 12], (v) => _uSize = v),
                const SizedBox(width: 10),
                if (!_passIsUser) _sizes('طول كلمة السر', _pSize, const [4, 6, 8, 10, 12, 14], (v) => _pSize = v),
              ]),
              TextField(controller: _sessions, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'عدد الأجهزة')),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('كلمة السر = اسم المستخدم'),
                value: _passIsUser,
                onChanged: (v) => setState(() => _passIsUser = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('كلمة سر ثابتة لكل الكروت'),
                value: _useFixed,
                onChanged: (v) => setState(() => _useFixed = v),
              ),
              if (_useFixed) TextField(controller: _fixed, decoration: const InputDecoration(labelText: 'كلمة السر الثابتة')),
            ],
          ]),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _saving ? null : _go,
          icon: const Icon(Icons.auto_awesome),
          label: const Text('توليد'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
        ),
      ]),
    );
  }
}
