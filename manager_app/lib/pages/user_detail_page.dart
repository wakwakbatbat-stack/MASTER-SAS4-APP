import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import 'messages_page.dart';
import 'journal_page.dart';
import 'user_usage_page.dart';

String gb(dynamic bytes) {
  final n = bytes is num ? bytes : num.tryParse('$bytes');
  if (n == null) return '-';
  final g = n / (1024 * 1024 * 1024);
  if (g.abs() >= 1) return '${g.toStringAsFixed(2)} GB';
  return '${(n / (1024 * 1024)).toStringAsFixed(0)} MB';
}

/// كل بيانات المشترك + كل العمليات اللي في لوحة SAS
class UserDetailPage extends StatefulWidget {
  final Map user;
  const UserDetailPage({super.key, required this.user});
  @override
  State<UserDetailPage> createState() => _UserDetailPageState();
}

class _UserDetailPageState extends State<UserDetailPage> {
  Map? _ov;
  String? _error;
  bool _loading = true;
  bool _changed = false;

  dynamic get _id => widget.user['id'];
  String get _username => '${_ov?['username'] ?? widget.user['username']}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    try {
      final r = await Api.req('GET', '/api/manager/users/$_id/overview${refresh ? '?refresh=true' : ''}');
      if (mounted) {
        setState(() {
          _ov = r as Map;
          _error = null;
          _loading = false;
        });
      }
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _act(Map<String, dynamic> body, String done) async {
    try {
      await Api.req('POST', '/api/manager/users/$_id/action', body);
      if (!mounted) return;
      snack(context, done);
      _changed = true;
      _load(refresh: true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  // ---------------- العمليات ----------------
  Future<void> _activate() async {
    final bal = num.tryParse('${_ov?['balance'] ?? ''}');
    final method = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('تفعيل / تجديد الباقة', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 14),
            _choice(c, 'manager', Icons.account_balance_wallet_outlined, kAccent, 'من رصيد المدير',
                'بيتسجل مدفوع على طول'),
            const SizedBox(height: 10),
            _choice(c, 'user', Icons.person_outline, Colors.indigo, 'من رصيد المشترك',
                'رصيده الحالي ${bal == null ? '-' : money(bal)} — لو مش مكفي الباقي بيتخصم بالسالب'),
          ]),
        ),
      ),
    );
    if (method != null) await _act({'action': 'activate', 'method': method}, 'تم التفعيل');
  }

  Widget _choice(BuildContext c, String v, IconData icon, Color color, String title, String sub) => Material(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        child: ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          leading: Icon(icon, color: color),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text(sub),
          onTap: () => Navigator.pop(c, v),
        ),
      );

  Future<void> _changeProfile() async {
    List<dynamic> profiles = [];
    try {
      profiles = await Api.list('/api/manager/profiles');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
      return;
    }
    if (!mounted) return;
    var immediate = true;
    final picked = await showModalBottomSheet<Map>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Directionality(
          textDirection: TextDirection.rtl,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.7),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('اختار الباقة الجديدة', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              SwitchListTile(
                value: immediate,
                onChanged: (v) => set(() => immediate = v),
                title: const Text('تطبيق فوري'),
                subtitle: Text(immediate ? 'الباقة تتغير دلوقتي' : 'الباقة تتغير مع التجديد الجاي'),
              ),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final p in profiles.whereType<Map>())
                    ListTile(
                      leading: Icon(Icons.speed,
                          color: '${p['id']}' == '${_ov?['profile_id']}' ? kAccent : Colors.grey),
                      title: Text('${p['name']}'),
                      subtitle: p['price'] != null ? Text(money(p['price'])) : null,
                      trailing: '${p['id']}' == '${_ov?['profile_id']}' ? const Pill('الحالية', kAccent) : null,
                      onTap: () => Navigator.pop(c, {...p, '_immediate': immediate}),
                    ),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
    if (picked == null) return;
    await _act({'action': 'change_profile', 'profile_id': picked['id'], 'immediate': picked['_immediate'] == true},
        'تم تغيير الباقة إلى ${picked['name']}');
  }

  Future<void> _money(String action) async {
    final amount = TextEditingController();
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(action == 'deposit' ? 'إيداع في حساب المشترك' : 'سحب من حساب المشترك'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'المبلغ (ج.م)'),
          ),
          const SizedBox(height: 10),
          TextField(controller: note, decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(action == 'deposit' ? 'إيداع' : 'سحب')),
        ],
      ),
    );
    final v = double.tryParse(amount.text.trim());
    if (ok == true && v != null && v > 0) {
      await _act({'action': action, 'amount': v, 'comment': note.text.trim()},
          action == 'deposit' ? 'تم إيداع ${money(v)}' : 'تم سحب ${money(v)}');
    }
  }

  Future<void> _addTraffic() async {
    final amount = TextEditingController();
    var unit = 'GB';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('إضافة / خصم رصيد بيانات'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              controller: amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: const InputDecoration(labelText: 'الكمية', helperText: 'اكتب بالسالب للخصم، مثال: -2'),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'GB', label: Text('جيجا')),
                ButtonSegment(value: 'MB', label: Text('ميجا')),
              ],
              selected: {unit},
              onSelectionChanged: (s) => set(() => unit = s.first),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('تنفيذ')),
          ],
        ),
      ),
    );
    final v = double.tryParse(amount.text.trim().replaceAll('−', '-'));
    if (ok == true && v != null && v != 0) {
      await _act({'action': 'add_traffic', 'amount': v, 'unit': unit},
          v > 0 ? 'تم إضافة $v $unit' : 'تم خصم ${v.abs()} $unit');
    }
  }

  Future<void> _extension() async {
    List<dynamic> items = [];
    try {
      items = await Api.list('/api/manager/users/$_id/extensions');
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
      return;
    }
    if (!mounted) return;
    if (items.isEmpty) {
      snack(context, 'مفيش خدمات إضافية متاحة لباقة المشترك ده', error: true);
      return;
    }
    final bal = num.tryParse('${_ov?['balance'] ?? ''}');
    final picked = await showModalBottomSheet<Map>(
      context: context,
      showDragHandle: true,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: ListView(shrinkWrap: true, children: [
          const Text('شراء خدمة إضافية', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text('بتتخصم من رصيد المشترك: ${bal == null ? '-' : money(bal)}',
                textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
          ),
          for (final e in items.whereType<Map>())
            Builder(builder: (_) {
              final price = num.tryParse('${e['price'] ?? ''}');
              final short = price != null && bal != null && bal < price;
              return ListTile(
                leading: Icon(Icons.add_chart, color: short ? Colors.grey : kAccent),
                title: Text('${e['name']}'),
                subtitle: short ? const Text('الرصيد مش كفاية', style: TextStyle(color: Colors.red)) : null,
                trailing: price != null ? Text(money(price), style: const TextStyle(fontWeight: FontWeight.bold)) : null,
                onTap: () {
                  if (short) {
                    snack(context, 'رصيد المشترك ${money(bal)} مش كفاية للخدمة دي (${money(price)})', error: true);
                    return;
                  }
                  Navigator.pop(c, e);
                },
              );
            }),
        ]),
      ),
    );
    if (picked != null) await _act({'action': 'extend', 'extension_id': picked['id']}, 'تم إضافة ${picked['name']} وخصمها من رصيد المشترك');
  }

  Future<void> _payDebt() async {
    final debt = num.tryParse('${_ov?['debt'] ?? ''}');
    final amount = TextEditingController(text: debt != null && debt > 0 ? '$debt' : '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('دفع الدين'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(debt != null ? 'الدين الحالي: ${money(debt)}' : 'الدين الحالي غير معروف'),
          const SizedBox(height: 10),
          TextField(
            controller: amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'المبلغ المدفوع (فاضي = الدين كله)'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('تسجيل الدفع')),
        ],
      ),
    );
    if (ok == true) {
      await _act({'action': 'pay_debt', if (double.tryParse(amount.text.trim()) != null) 'amount': double.parse(amount.text.trim())},
          'تم تسجيل دفع الدين');
    }
  }

  bool get _stopped {
    final en = _ov?['enabled'] ?? widget.user['enabled'];
    return en != null && !(en == 1 || en == true || '$en' == '1');
  }

  Future<void> _toggleStop() async {
    if (_stopped) {
      final ok = await _confirm('تشغيل المشترك', 'هيرجع $_username يشتغل بنفس باقته ورصيده. متأكد؟', 'تشغيل');
      if (ok) await _act({'action': 'enable'}, 'تم تشغيل المشترك');
    } else {
      final ok = await _confirm('إيقاف المشترك',
          'هيتوقف $_username ويتطرد من الجلسة الحالية فورًا.\nالباقة والأيام والرصيد مش هيتغيروا. متأكد؟', 'إيقاف');
      if (ok) await _act({'action': 'disable'}, 'تم إيقاف المشترك وطرده من الجلسة');
    }
  }

  Future<void> _kick() async {
    final ok = await _confirm('طرد من الجلسة', 'هيتقطع اتصال $_username الحالي ويقدر يتصل تاني. متأكد؟', 'طرد');
    if (ok) await _act({'action': 'disconnect'}, 'تم طرد المشترك من الجلسة');
  }

  Future<void> _days() async {
    DateTime? cur;
    try {
      cur = DateTime.parse('${_ov?['expiration'] ?? widget.user['expiration']}'.replaceFirst(' ', 'T'));
    } catch (_) {}
    int delta = 0;
    final ctl = TextEditingController(text: '0');
    String fmt(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    DateTime preview() {
      final now = DateTime.now();
      final base = (cur != null && (cur.isAfter(now) || delta < 0)) ? cur : now;
      final n = base.add(Duration(days: delta));
      return n.isBefore(now) ? now : n;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        void put(int v) => set(() {
              delta = v;
              ctl.text = '$v';
            });
        final p = preview();
        return AlertDialog(
          title: const Text('تعديل الأيام المتبقية'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('الانتهاء الحالي: ${cur == null ? '-' : fmt(cur)}', style: TextStyle(color: kMuted, fontSize: 13)),
            const SizedBox(height: 14),
            Row(children: [
              IconButton.filledTonal(onPressed: () => put(delta - 1), icon: const Icon(Icons.remove)),
              Expanded(
                child: TextField(
                  controller: ctl,
                  textAlign: TextAlign.center,
                  keyboardType: const TextInputType.numberWithOptions(signed: true),
                  style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                  decoration: const InputDecoration(suffixText: 'يوم'),
                  onChanged: (v) => set(() => delta = int.tryParse(v.trim()) ?? 0),
                ),
              ),
              IconButton.filledTonal(onPressed: () => put(delta + 1), icon: const Icon(Icons.add)),
            ]),
            const SizedBox(height: 10),
            Wrap(spacing: 6, alignment: WrapAlignment.center, children: [
              for (final v in const [-7, -3, 3, 7, 30])
                ActionChip(label: Text(v > 0 ? '+$v' : '$v'), onPressed: () => put(delta + v)),
            ]),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: (delta < 0 ? Colors.red : kAccent).withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
              child: Text(
                delta == 0 ? 'اكتب عدد الأيام (بالسالب للنقصان)' : 'الانتهاء الجديد: ${fmt(p)}',
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            FilledButton(onPressed: delta == 0 ? null : () => Navigator.pop(c, true), child: const Text('حفظ')),
          ],
        );
      }),
    );
    if (ok == true && delta != 0) {
      await _act({'action': 'set_days', 'days': delta}, delta > 0 ? 'تم زيادة $delta يوم' : 'تم نقص ${-delta} يوم');
    }
  }

  Future<void> _end() async {
    final ok = await _confirm('إنهاء الباقة', 'الباقة الحالية لـ $_username هتنتهي دلوقتي ويفصل الإنترنت. متأكد؟', 'إنهاء');
    if (ok) await _act({'action': 'end'}, 'تم إنهاء الباقة');
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 40),
        title: const Text('حذف المشترك نهائيًا'),
        content: Text('هيتم حذف $_username وكل بياناته من SAS، والحذف مش بيترجع. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('أيوه، احذف'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Api.req('DELETE', '/api/manager/users/$_id');
      if (!mounted) return;
      snack(context, 'تم حذف $_username');
      Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Future<bool> _confirm(String title, String body, String yes) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _edit() async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => EditUserPage(id: _id)));
    if (changed == true) {
      _changed = true;
      _load(refresh: true);
    }
  }

  // ---------------- الواجهة ----------------
  @override
  Widget build(BuildContext context) {
    final ov = _ov ?? {};
    final percent = num.tryParse('${ov['percent'] ?? ''}');
    final days = ov['remaining_days'];
    final actions = <(IconData, String, Color, VoidCallback)>[
      (Icons.autorenew, 'تفعيل / تجديد', kAccent, _activate),
      (Icons.swap_vert_circle_outlined, 'تغيير الباقة', Colors.indigo, _changeProfile),
      (Icons.add_card, 'إيداع', Colors.green, () => _money('deposit')),
      (Icons.money_off, 'سحب', Colors.orange, () => _money('withdraw')),
      (Icons.data_saver_on, 'إضافة جيجا', Colors.teal, _addTraffic),
      (Icons.add_chart, 'خدمة إضافية', Colors.purple, _extension),
      (Icons.request_quote_outlined, 'دفع الدين', Colors.brown, _payDebt),
      (Icons.insights_outlined, 'الاستهلاك والجلسات', Colors.cyan,
          () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => UserUsagePage(id: _id, username: _username)))),
      (Icons.edit_calendar_outlined, 'تعديل الأيام', Colors.lightBlue, _days),
      (Icons.account_balance_wallet_outlined, 'سجل الرصيد', Colors.lime,
          () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => JournalPage(uid: _id, username: _username)))),
      _stopped
          ? (Icons.play_circle_outline, 'تشغيل المشترك', kStGreen, _toggleStop)
          : (Icons.pause_circle_outline, 'إيقاف المشترك', kStStopped, _toggleStop),
      (Icons.link_off, 'طرد من الجلسة', Colors.amber, _kick),
      (Icons.edit_note, 'تعديل البيانات', Colors.blueGrey, _edit),
      (Icons.message_outlined, 'رسالة', Colors.blue,
          () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ComposeMessagePage(username: _username)))),
      (Icons.stop_circle_outlined, 'إنهاء الباقة', Colors.deepOrange, _end),
      (Icons.delete_forever_outlined, 'حذف المشترك', Colors.red, _delete),
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(_username)),
        body: RefreshIndicator(
          onRefresh: () => _load(refresh: true),
          child: ListView(padding: const EdgeInsets.only(top: 12, bottom: 24), children: [
            CardBox(
              child: _loading
                  ? const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator()))
                  : _error != null
                      ? Text(_error!, style: TextStyle(color: Colors.red.shade700))
                      : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Row(children: [
                            Expanded(
                              child: Text('${ov['profile_name'] ?? widget.user['profile_name'] ?? '-'}',
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
                            ),
                            if (_stopped) ...[const Pill('موقوف', kStStopped), const SizedBox(width: 6)],
                            Pill(
                              (ov['online'] == 1 || '${ov['online']}' == '1' || ov['online'] == true) ? 'متصل' : 'غير متصل',
                              (ov['online'] == 1 || '${ov['online']}' == '1' || ov['online'] == true) ? Colors.green : Colors.grey,
                            ),
                          ]),
                          const SizedBox(height: 14),
                          Row(children: [
                            const Text('المتبقي من الباقة'),
                            const Spacer(),
                            Text(
                              ov['remaining_traffic'] == null
                                  ? 'غير محدود'
                                  : '${gb(ov['remaining_traffic'])}${ov['traffic_limit'] != null ? ' / ${gb(ov['traffic_limit'])}' : ''}',
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ]),
                          if (percent != null) ...[
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: (percent / 100).clamp(0, 1).toDouble(),
                                minHeight: 9,
                                color: percent < 15 ? const Color(0xFFF87171) : (percent < 40 ? const Color(0xFFFBBF24) : kAccent),
                                backgroundColor: Colors.white12,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text('${percent.toStringAsFixed(0)}% متبقي', style: TextStyle(color: kMuted, fontSize: 12)),
                          ],
                          const Divider(height: 26),
                          Row(children: [
                            _stat('الأيام المتبقية', days == null ? '-' : '$days يوم'),
                            _stat('رصيد المشترك', ov['balance'] == null ? '-' : money(ov['balance'])),
                            if ((num.tryParse('${ov['debt'] ?? ''}') ?? 0) > 0)
                              _stat('مديونية', money(ov['debt']), color: Colors.red),
                          ]),
                        ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: GridView.count(
                crossAxisCount: 3,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.05,
                children: [
                  for (final (icon, label, color, onTap) in actions)
                    Material(
                      color: kSurface,
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: onTap,
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(color: color.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(13)),
                            child: Icon(icon, color: Color.lerp(color, Colors.white, 0.35)),
                          ),
                          const SizedBox(height: 8),
                          Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                        ]),
                      ),
                    ),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _stat(String label, String value, {Color? color}) => Expanded(
        child: Column(children: [
          Text(value, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: color)),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(color: kMuted, fontSize: 11)),
        ]),
      );
}

/// تعديل بيانات المشترك — كل الحقول المتاحة في لوحة SAS
class EditUserPage extends StatefulWidget {
  final dynamic id;
  const EditUserPage({super.key, required this.id});
  @override
  State<EditUserPage> createState() => _EditUserPageState();
}

class _EditUserPageState extends State<EditUserPage> {
  static const _known = <String, String>{
    'username': 'اسم المستخدم',
    'password': 'كلمة السر الجديدة (فاضي = بدون تغيير)',
    'firstname': 'الاسم الأول',
    'lastname': 'اسم العائلة',
    'phone': 'الموبايل',
    'email': 'البريد الإلكتروني',
    'address': 'العنوان',
    'city': 'المدينة',
    'company': 'الشركة',
    'national_id': 'الرقم القومي',
    'mac': 'MAC',
    'static_ip': 'IP ثابت',
    'notes': 'ملاحظات',
  };
  // حقول بيديرها SAS لوحده — مابنعرضهاش للتعديل
  static const _skip = {
    'id', 'created_at', 'updated_at', 'balance', 'expiration', 'profile_id', 'parent_id', 'created_by',
    'last_online', 'online_status', 'remaining_days', 'loan_balance', 'password_hash', 'uuid', 'group_id',
  };
  Map<String, dynamic> _orig = {};
  final Map<String, TextEditingController> _c = {};
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/users/${widget.id}') as Map;
      _orig = Map<String, dynamic>.from(r['data'] as Map? ?? {});
      for (final k in _known.keys) {
        _c[k] = TextEditingController(text: k == 'password' ? '' : '${_orig[k] ?? ''}');
      }
      // باقي الحقول النصية/الرقمية من لوحة SAS
      _orig.forEach((k, v) {
        if (!_c.containsKey(k) && !_skip.contains(k) && (v is String || v is num || v == null) && !k.contains('password')) {
          _c[k] = TextEditingController(text: '${v ?? ''}');
        }
      });
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    final fields = <String, dynamic>{};
    _c.forEach((k, ctrl) {
      final t = ctrl.text.trim();
      if (k == 'password') {
        if (t.isNotEmpty) fields[k] = t;
      } else if (t != '${_orig[k] ?? ''}') {
        fields[k] = t;
      }
    });
    if (fields.isEmpty) {
      Navigator.pop(context, false);
      return;
    }
    setState(() => _saving = true);
    try {
      await Api.req('PUT', '/api/manager/users/${widget.id}', {'fields': fields});
      if (!mounted) return;
      snack(context, 'تم حفظ البيانات');
      Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final extra = _c.keys.where((k) => !_known.containsKey(k)).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('تعديل بيانات المشترك')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorBox(_error!, () {
                  setState(() => _loading = true);
                  _load();
                })
              : ListView(padding: const EdgeInsets.all(14), children: [
                  for (final k in _known.keys)
                    if (_c[k] != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TextField(
                          controller: _c[k],
                          obscureText: k == 'password',
                          maxLines: k == 'notes' || k == 'address' ? 3 : 1,
                          minLines: 1,
                          textDirection: const {'username', 'password', 'email', 'mac', 'static_ip', 'phone'}.contains(k)
                              ? TextDirection.ltr
                              : null,
                          decoration: InputDecoration(labelText: _known[k]),
                        ),
                      ),
                  if (extra.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('حقول تانية من SAS', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    for (final k in extra)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TextField(controller: _c[k], decoration: InputDecoration(labelText: k)),
                      ),
                  ],
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                    child: Text(_saving ? 'جاري الحفظ...' : 'حفظ'),
                  ),
                ]),
    );
  }
}
