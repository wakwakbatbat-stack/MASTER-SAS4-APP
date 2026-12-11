import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import 'messages_page.dart';

/// كل المشتركين: بحث بالاسم/اليوزر/الموبايل + فلترة بالبروفيل والحالة
class UsersPage extends StatefulWidget {
  /// لو اتفتحت من صفحة البروفيلات، بتبدأ مفلترة على البروفيل ده
  final String? initialProfile;
  const UsersPage({super.key, this.initialProfile});
  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> with AutomaticKeepAliveClientMixin {
  List<Map> _all = [];
  String? _error;
  bool _loading = true;
  String _search = '';
  String? _profile;
  String _state = 'all'; // all | online | offline | disabled
  final _searchCtrl = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _profile = widget.initialProfile;
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    try {
      final list = await Api.list('/api/manager/users${refresh ? '?refresh=true' : ''}');
      if (!mounted) return;
      setState(() {
        _all = list.whereType<Map>().toList();
        _error = null;
        _loading = false;
      });
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  static bool _truthy(dynamic v) => v == true || v == 1 || '$v' == '1' || '$v'.toLowerCase() == 'true';

  List<Map> get _filtered {
    final q = _search.trim().toLowerCase();
    return _all.where((u) {
      if (_profile != null && '${u['profile_name']}' != _profile) return false;
      if (_state == 'online' && !_truthy(u['online'])) return false;
      if (_state == 'offline' && _truthy(u['online'])) return false;
      if (_state == 'disabled' && (u['enabled'] == null || _truthy(u['enabled']))) return false;
      if (q.isEmpty) return true;
      return '${u['username']} ${u['name'] ?? ''} ${u['phone'] ?? ''}'.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _all.isEmpty) return ErrorBox(_error!, () => _load(refresh: true));

    final profiles = _all.map((u) => '${u['profile_name']}').toSet().toList()..sort();
    final items = _filtered;
    final online = _all.where((u) => _truthy(u['online'])).length;

    final body = Column(children: [
      Container(
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
        child: Column(children: [
          TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _search = v),
            decoration: InputDecoration(
              hintText: 'بحث باليوزر أو الاسم أو الموبايل',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              suffixIcon: _search.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() {
                        _searchCtrl.clear();
                        _search = '';
                      }),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 38,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              _chip('الكل (${_all.length})', _state == 'all', () => setState(() => _state = 'all')),
              _chip('متصل ($online)', _state == 'online', () => setState(() => _state = 'online')),
              _chip('غير متصل', _state == 'offline', () => setState(() => _state = 'offline')),
              _chip('معطّل', _state == 'disabled', () => setState(() => _state = 'disabled')),
              const VerticalDivider(),
              _chip('كل البروفيلات', _profile == null, () => setState(() => _profile = null)),
              ...profiles.map((p) => _chip(p, _profile == p, () => setState(() => _profile = p))),
            ]),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(children: [
          Text('${items.length} مشترك', style: TextStyle(color: Colors.grey.shade700)),
          const Spacer(),
          if (_error != null) Icon(Icons.warning_amber, color: Colors.orange.shade700, size: 18),
        ]),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: () => _load(refresh: true),
          child: items.isEmpty
              ? ListView(children: const [SizedBox(height: 80), Center(child: Text('مفيش نتايج'))])
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: items.length,
                  itemBuilder: (c, i) => _tile(items[i]),
                ),
        ),
      ),
    ]);

    // لو اتفتحت كصفحة مستقلة (من البروفيلات) محتاجة AppBar
    if (widget.initialProfile != null) {
      return Scaffold(appBar: AppBar(title: Text('مشتركين ${widget.initialProfile}')), body: body);
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: body,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ComposeMessagePage())),
        icon: const Icon(Icons.campaign_outlined),
        label: const Text('رسالة للكل'),
      ),
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
        padding: const EdgeInsetsDirectional.only(end: 6),
        child: ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap()),
      );

  Widget _tile(Map u) {
    final on = _truthy(u['online']);
    final disabled = u['enabled'] != null && !_truthy(u['enabled']);
    return CardBox(
      child: InkWell(
        onTap: () => _details(u),
        child: Row(children: [
          Stack(children: [
            CircleAvatar(
              backgroundColor: kAccent.withValues(alpha: 0.12),
              child: Text('${u['username']}'.characters.first.toUpperCase(), style: const TextStyle(color: kAccent)),
            ),
            Positioned(
              bottom: 0,
              right: 0,
              child: Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: on ? Colors.green : Colors.grey,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
              ),
            ),
          ]),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${u['username']}', style: const TextStyle(fontWeight: FontWeight.bold), textDirection: TextDirection.ltr),
              if ((u['name'] ?? '').toString().isNotEmpty)
                Text('${u['name']}', style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
              Text('ينتهي: ${_date(u['expiration'])}', style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Pill('${u['profile_name']}', kAccent),
            if (disabled) ...[const SizedBox(height: 4), Pill('معطّل', Colors.red)],
          ]),
        ]),
      ),
    );
  }

  String _date(dynamic v) {
    final s = '${v ?? '-'}';
    return s.length >= 16 ? s.substring(0, 16) : s;
  }

  void _details(Map u) {
    String v(dynamic x) => x == null || '$x'.isEmpty ? '-' : '$x';
    final rows = <(String, String)>[
      ('اليوزر', v(u['username'])),
      ('الاسم', v(u['name'])),
      ('البروفيل', v(u['profile_name'])),
      ('الانتهاء', v(u['expiration'])),
      ('الأيام المتبقية', v(u['remaining_days'])),
      ('الرصيد', u['balance'] == null ? '-' : money(u['balance'])),
      ('الموبايل', v(u['phone'])),
      ('الحالة', _truthy(u['online']) ? 'متصل' : 'غير متصل'),
      ('MAC', v(u['mac'])),
      ('IP', v(u['ip'])),
      ('تابع لـ', v(u['parent'])),
    ];
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            ...rows.map((r) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    SizedBox(width: 110, child: Text(r.$1, style: TextStyle(color: Colors.grey.shade700))),
                    Expanded(child: Text(r.$2, style: const TextStyle(fontWeight: FontWeight.w600))),
                  ]),
                )),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(c);
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ComposeMessagePage(username: '${u['username']}'),
                ));
              },
              icon: const Icon(Icons.message_outlined),
              label: Text('إرسال رسالة لـ ${u['username']}'),
            ),
          ],
        ),
      ),
    );
  }
}
