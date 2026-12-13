import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import 'profile_edit_page.dart';
import 'users_page.dart';

/// كل البروفيلات المتاحة في SAS مع عدد المشتركين في كل بروفيل
class ProfilesPage extends StatefulWidget {
  const ProfilesPage({super.key});
  @override
  State<ProfilesPage> createState() => _ProfilesPageState();
}

class _ProfilesPageState extends State<ProfilesPage> with AutomaticKeepAliveClientMixin {
  List<Map> _items = [];
  String? _error;
  bool _loading = true;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    try {
      final list = await Api.list('/api/manager/profiles${refresh ? '?refresh=true' : ''}');
      if (!mounted) return;
      setState(() {
        _items = list.whereType<Map>().toList();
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

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _items.isEmpty) return ErrorBox(_error!, () => _load(refresh: true));
    final total = _items.fold<int>(0, (s, p) => s + ((p['users_count'] as num?)?.toInt() ?? 0));

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'new_profile',
        onPressed: () => _open(null, 0),
        icon: const Icon(Icons.add),
        label: const Text('باقة جديدة'),
      ),
      body: RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 90), children: [
        CardBox(
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            _stat('بروفيل', '${_items.length}'),
            _stat('مشترك', '$total'),
          ]),
        ),
        ..._items.map(_card),
      ]),
      ),
    );
  }

  Future<void> _open(dynamic id, int count) async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => ProfileEditPage(id: id == null ? null : int.tryParse('$id'), usersCount: count)));
    if (changed == true) _load(refresh: true);
  }

  Widget _stat(String label, String v) => Column(children: [
        Text(v, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: kAccent)),
        Text(label, style: const TextStyle(fontSize: 12)),
      ]);

  Widget _card(Map p) {
    final details = <String>[
      if (p['price'] != null) money(p['price']),
      if (p['speed'] != null) 'السرعة: ${p['speed']}',
      if (p['traffic'] != null && '${p['traffic']}' != '0') 'الحجم: ${p['traffic']}',
      if (p['duration'] != null) 'المدة: ${p['duration']}',
      if (p['visible'] == false) '🙈 مخفية عن العميل',
    ];
    final count = (p['users_count'] as num?)?.toInt() ?? 0;
    return CardBox(
      child: InkWell(
        onTap: () => _open(p['id'], count),
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: kAccent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.speed, color: kAccent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${p['name']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              if (details.isNotEmpty)
                Text(details.join('  •  '), style: TextStyle(color: kMuted, fontSize: 13)),
              Text('ID: ${p['id']}', style: TextStyle(color: kMuted, fontSize: 11)),
            ]),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => UsersPage(initialProfile: '${p['name']}')),
            ),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(children: [
                Text('$count', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const Text('مشترك', style: TextStyle(fontSize: 11, color: kAccent)),
              ]),
            ),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.edit_outlined, size: 20, color: kMuted),
        ]),
      ),
    );
  }
}
