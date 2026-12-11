import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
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

    return RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
        CardBox(
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
            _stat('بروفيل', '${_items.length}'),
            _stat('مشترك', '$total'),
          ]),
        ),
        ..._items.map(_card),
      ]),
    );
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
    ];
    final count = (p['users_count'] as num?)?.toInt() ?? 0;
    return CardBox(
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => UsersPage(initialProfile: '${p['name']}')),
        ),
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
                Text(details.join('  •  '), style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
              Text('ID: ${p['id']}', style: TextStyle(color: Colors.grey.shade500, fontSize: 11)),
            ]),
          ),
          Column(children: [
            Text('$count', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const Text('مشترك', style: TextStyle(fontSize: 11)),
          ]),
          const Icon(Icons.chevron_left),
        ]),
      ),
    );
  }
}
