import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';

/// إضافة / تعديل / حذف باقة في SAS
class ProfileEditPage extends StatefulWidget {
  final int? id; // null = باقة جديدة
  final int usersCount;
  const ProfileEditPage({super.key, this.id, this.usersCount = 0});
  @override
  State<ProfileEditPage> createState() => _ProfileEditPageState();
}

class _ProfileEditPageState extends State<ProfileEditPage> {
  final _name = TextEditingController();
  final _price = TextEditingController();
  final _traffic = TextEditingController(); // جيجا، فاضي = غير محدود
  final _duration = TextEditingController(text: '1');
  final _down = TextEditingController();
  final _up = TextEditingController();
  int _unit = 1; // SAS: 0 يوم، 1 شهر، 2 ساعة
  int _trafficUnit = 1; // 0 ميجا، 1 جيجا، 2 تيرا (SAS بيخزن بالميجا)
  final _daily = TextEditingController(); // الحد اليومي، فاضي = مفيش
  int _dailyUnit = 1;
  int? _dailyNext, _quotaNext, _expiredNext; // الباقة اللي العميل يتحول لها
  bool _carry = false; // احتساب الكوتا المتبقية من التفعيل السابق (carry_over)
  bool _resetExp = true; // إعادة تحديد تاريخ الانتهاء عند التفعيل (reset_expiration_on_activation)
  List<Map> _fup = []; // باقات السرعة المخفضة من SAS (list/profile/2)
  bool _enabled = true;
  bool _visible = true; // available_ucp: ظاهرة للعميل في برنامجه
  int _type = 0; // 3 = باقة إضافية
  List<Map> _exts = []; // الخدمات الإضافية وهل مسموحة للباقة دي
  bool _extsLoaded = false;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  bool get _isNew => widget.id == null;

  @override
  void initState() {
    super.initState();
    _loadFup();
    if (_isNew) {
      _loading = false;
    } else {
      _load();
    }
  }

  String _s(dynamic v) => v == null ? '' : '$v';

  static const _mult = [1, 1024, 1024 * 1024];
  static const _unitNames = ['ميجا', 'جيجا', 'تيرا'];

  /// ميجا من SAS → رقم + أنسب وحدة
  (String, int) _fromMb(num? mb) {
    if (mb == null || mb <= 0) return ('', 1);
    final u = mb >= _mult[2] && mb % _mult[2] == 0 ? 2 : (mb >= 1024 && mb % 1024 == 0 ? 1 : (mb >= 1024 ? 1 : 0));
    return (_fmt(mb / _mult[u]), u);
  }

  int _toMb(String text, int unit) {
    final v = double.tryParse(text.trim());
    return v == null || v <= 0 ? 0 : (v * _mult[unit]).round();
  }

  int? _id(dynamic v) {
    final n = int.tryParse(_s(v));
    return n == null || n <= 0 ? null : n;
  }

  Future<void> _loadFup() async {
    try {
      final r = await Api.req('GET', '/api/manager/profile-fup') as Map;
      final l = ((r['data'] as List?) ?? const []).whereType<Map>().toList();
      if (mounted) setState(() => _fup = l);
    } on ApiError catch (_) {}
  }

  Future<void> _load() async {
    try {
      final r = await Api.req('GET', '/api/manager/profiles/${widget.id}') as Map;
      final d = (r['data'] as Map?) ?? {};
      _name.text = _s(d['name']);
      final price = num.tryParse(_s(d['price']));
      _price.text = price == null ? '' : (price == price.roundToDouble() ? price.toStringAsFixed(0) : '$price');
      final mb = num.tryParse(_s(d['traffic_amount']));
      final limited = '${d['limit_traffic']}' != '0';
      final t = _fromMb(limited ? mb : null);
      _traffic.text = t.$1;
      _trafficUnit = t.$2;
      final dl = _fromMb(num.tryParse(_s(d['daily_traffic_limit'])));
      _daily.text = dl.$1;
      _dailyUnit = dl.$2;
      _dailyNext = _id(d['daily_next_profile_id']);
      _quotaNext = _id(d['quota_next_profile_id']);
      _expiredNext = _id(d['expired_next_profile_id']);
      _carry = '${d['carry_over']}' == '1';
      _resetExp = '${d['reset_expiration_on_activation']}' != '0';
      _duration.text = _s(d['expiration_amount']).isEmpty ? '1' : _s(d['expiration_amount']);
      _unit = int.tryParse(_s(d['expiration_unit'])) ?? 1;
      if (_unit < 0 || _unit > 2) _unit = 1;
      _down.text = _s(d['downrate']);
      _up.text = _s(d['uprate']);
      _enabled = '${d['enabled']}' != '0';
      _visible = '${d['available_ucp']}' == '1';
      _type = int.tryParse(_s(d['type'])) ?? 0;
      if (_type != 3) {
        try {
          final e = await Api.req('GET', '/api/manager/profiles/${widget.id}/extensions') as Map;
          _exts = ((e['data'] as List?) ?? const []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
          _extsLoaded = true;
        } on ApiError catch (_) {}
      }
    } on ApiError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  String _fmt(num n) => n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(2);

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      snack(context, 'اكتب اسم الباقة', error: true);
      return;
    }
    final mbTotal = _toMb(_traffic.text, _trafficUnit);
    final fields = <String, dynamic>{
      'name': name,
      'price': double.tryParse(_price.text.trim()) ?? 0,
      'traffic_amount': mbTotal,
      'limit_traffic': mbTotal > 0 ? 1 : 0,
      'daily_traffic_limit': _toMb(_daily.text, _dailyUnit),
      'daily_next_profile_id': _dailyNext,
      'quota_next_profile_id': _quotaNext,
      'expired_next_profile_id': _expiredNext,
      'carry_over': _carry ? 1 : 0,
      'reset_expiration_on_activation': _resetExp ? 1 : 0,
      'expiration_amount': int.tryParse(_duration.text.trim()) ?? 1,
      'expiration_unit': _unit,
      'enabled': _enabled ? 1 : 0,
      'available_ucp': _visible ? 1 : 0,
      if (_down.text.trim().isNotEmpty) 'downrate': int.tryParse(_down.text.trim()) ?? 0,
      if (_up.text.trim().isNotEmpty) 'uprate': int.tryParse(_up.text.trim()) ?? 0,
    };
    setState(() => _saving = true);
    try {
      if (_isNew) {
        await Api.req('POST', '/api/manager/profiles', {'fields': fields});
      } else {
        await Api.req('PUT', '/api/manager/profiles/${widget.id}', {'fields': fields});
        if (_extsLoaded) {
          await Api.req('PUT', '/api/manager/profiles/${widget.id}/extras', {
            'extensions': [for (final e in _exts) if (e['allowed'] == true) e['id']],
          });
        }
      }
      if (!mounted) return;
      snack(context, _isNew ? 'تمت إضافة الباقة' : 'تم حفظ الباقة');
      Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 40),
        title: const Text('حذف الباقة'),
        content: Text('هيتم حذف باقة «${_name.text}» من SAS نهائيًا. متأكد؟'),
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
      await Api.req('DELETE', '/api/manager/profiles/${widget.id}');
      if (!mounted) return;
      snack(context, 'تم حذف الباقة');
      Navigator.pop(context, true);
    } on ApiError catch (e) {
      if (mounted) snack(context, e.message, error: true);
    }
  }

  Widget _field(TextEditingController c, String label, {String? hint, bool number = true, String? suffix}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
          decoration: InputDecoration(labelText: label, helperText: hint, suffixText: suffix),
        ),
      );

  /// حقل رقم + اختيار الوحدة (ميجا/جيجا/تيرا)
  Widget _sized(TextEditingController c, String label, String hint, int unit, ValueChanged<int> onUnit) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 3, child: _field(c, label, hint: hint)),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: DropdownButtonFormField<int>(
              initialValue: unit,
              decoration: const InputDecoration(labelText: 'الوحدة'),
              items: [for (var i = 0; i < 3; i++) DropdownMenuItem(value: i, child: Text(_unitNames[i]))],
              onChanged: (v) => onUnit(v ?? 1),
            ),
          ),
        ],
      );

  /// اختيار باقة التحويل (من باقات SAS السرعة المخفضة) أو «بدون»
  Widget _next(String label, int? value, ValueChanged<int?> onChanged) {
    final ids = {for (final p in _fup) int.tryParse('${p['id']}')};
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<int?>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem<int?>(value: null, child: Text('بدون')),
          for (final p in _fup) DropdownMenuItem<int?>(value: int.tryParse('${p['id']}'), child: Text('${p['name']}')),
          if (value != null && !ids.contains(value)) DropdownMenuItem<int?>(value: value, child: Text('باقة رقم $value')),
        ],
        onChanged: onChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? 'باقة جديدة' : 'تعديل الباقة')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorBox(_error!, () {
                  setState(() {
                    _loading = true;
                    _error = null;
                  });
                  _load();
                })
              : ListView(padding: const EdgeInsets.all(14), children: [
                  _field(_name, 'اسم الباقة', number: false),
                  _field(_price, 'السعر', suffix: 'ج.م'),
                  _sized(_traffic, 'حجم الباقة', 'سيبه فاضي لو الباقة غير محدودة', _trafficUnit, (u) => setState(() => _trafficUnit = u)),
                  Row(children: [
                    Expanded(child: _field(_duration, 'المدة')),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: DropdownButtonFormField<int>(
                          initialValue: _unit,
                          decoration: const InputDecoration(labelText: 'الوحدة'),
                          items: const [
                            DropdownMenuItem(value: 0, child: Text('يوم')),
                            DropdownMenuItem(value: 1, child: Text('شهر')),
                            DropdownMenuItem(value: 2, child: Text('ساعة')),
                          ],
                          onChanged: (v) => setState(() => _unit = v ?? 1),
                        ),
                      ),
                    ),
                  ]),
                  Row(children: [
                    Expanded(child: _field(_down, 'سرعة التحميل', hint: 'نفس رقم SAS')),
                    const SizedBox(width: 10),
                    Expanded(child: _field(_up, 'سرعة الرفع', hint: 'نفس رقم SAS')),
                  ]),
                  _next('الباقة بعد خلوص حجم الباقة', _quotaNext, (v) => setState(() => _quotaNext = v)),
                  _next('الباقة بعد انتهاء المدة', _expiredNext, (v) => setState(() => _expiredNext = v)),
                  const Padding(
                    padding: EdgeInsets.only(top: 6, bottom: 8),
                    child: Text('الحد اليومي', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  _sized(_daily, 'الحد اليومي للاستهلاك', 'سيبه فاضي لو مفيش حد يومي', _dailyUnit, (u) => setState(() => _dailyUnit = u)),
                  _next('الباقة بعد استهلاك الحد اليومي', _dailyNext, (v) => setState(() => _dailyNext = v)),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _carry,
                    onChanged: (v) => setState(() => _carry = v),
                    title: const Text('احتساب الكوتا المتبقية من التفعيل السابق'),
                    subtitle: const Text('الجيجات اللي فاضلة من الشهر اللي فات تتضاف على التفعيل الجديد', style: TextStyle(fontSize: 12)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _resetExp,
                    onChanged: (v) => setState(() => _resetExp = v),
                    title: const Text('إعادة تحديد تاريخ التفعيل'),
                    subtitle: Text(_resetExp ? 'المدة تتحسب من يوم التجديد' : 'المدة تتضاف على تاريخ الانتهاء القديم',
                        style: const TextStyle(fontSize: 12)),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _enabled,
                    onChanged: (v) => setState(() => _enabled = v),
                    title: const Text('الباقة مفعّلة'),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _visible,
                    onChanged: (v) => setState(() => _visible = v),
                    title: const Text('ظاهرة للعميل'),
                    subtitle: Text(_visible ? 'العميل يشوفها ويقدر يختارها من برنامجه' : 'مخفية عن العميل — إنت بس اللي تقدر تفعّلها له',
                        style: const TextStyle(fontSize: 12)),
                  ),
                  if (_extsLoaded) ...[
                    const SizedBox(height: 6),
                    const Text('الخدمات الإضافية المسموحة للباقة دي', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    if (_exts.isEmpty)
                      Text('مفيش باقات إضافية في SAS — اعمل باقة نوعها «إضافية» الأول', style: TextStyle(color: kMuted, fontSize: 12))
                    else
                      for (final e in _exts)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          value: e['allowed'] == true,
                          onChanged: (v) => setState(() => e['allowed'] = v == true),
                          title: Text('${e['name']}'),
                          subtitle: Text([
                            if (e['traffic_mb'] != null && (e['traffic_mb'] as num) > 0)
                              (e['traffic_mb'] as num) >= 1024 ? '${_fmt((e['traffic_mb'] as num) / 1024)} جيجا' : '${_fmt(e['traffic_mb'] as num)} ميجا',
                            if (e['price'] != null) money(e['price']),
                          ].join(' • ')),
                        ),
                  ],
                  if (_isNew)
                    Text('باقي إعدادات SAS (الـ IP Pool، الحدود اليومية...) بتتنسخ من أول باقة موجودة.',
                        style: TextStyle(color: kMuted, fontSize: 12)),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                    child: Text(_saving ? 'جاري الحفظ...' : (_isNew ? 'إضافة الباقة' : 'حفظ')),
                  ),
                  if (!_isNew) ...[
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: widget.usersCount > 0 ? null : _delete,
                      icon: const Icon(Icons.delete_outline),
                      label: Text(widget.usersCount > 0
                          ? 'مينفعش تتمسح — عليها ${widget.usersCount} مشترك'
                          : 'حذف الباقة'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        foregroundColor: Colors.red.shade300,
                      ),
                    ),
                  ],
                ]),
    );
  }
}
