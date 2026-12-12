import '../config.dart';

/// يقرا قيمة من Map بمسار زي "profile.name"
dynamic dig(dynamic m, String path) {
  dynamic cur = m;
  for (final part in path.split('.')) {
    if (cur is Map && cur.containsKey(part)) {
      cur = cur[part];
    } else {
      return null;
    }
  }
  return cur;
}

/// أول قيمة موجودة ومش فاضية من كذا مسار محتمل
dynamic pick(dynamic m, List<String> paths) {
  for (final p in paths) {
    final v = dig(m, p);
    if (v != null && v.toString().trim().isNotEmpty) return v;
  }
  return null;
}

Map<String, dynamic> asMap(dynamic v) {
  if (v is Map) {
    if (v['data'] is Map) return Map<String, dynamic>.from(v['data'] as Map);
    return Map<String, dynamic>.from(v);
  }
  return <String, dynamic>{};
}

List<dynamic> asList(dynamic v) {
  if (v is List) return v;
  if (v is Map) {
    final d = v['data'];
    if (d is List) return d;
    if (d is Map && d['data'] is List) return d['data'] as List;
    if (v['rows'] is List) return v['rows'] as List;
  }
  return const [];
}

int? asTotal(dynamic v) {
  final t = pick(v, ['total', 'data.total', 'recordsTotal']);
  if (t == null) return null;
  return int.tryParse(t.toString());
}

num? asNum(dynamic v) {
  if (v == null) return null;
  if (v is num) return v;
  return num.tryParse(v.toString().replaceAll(',', '').trim());
}

String fmtBytes(dynamic v) {
  final n = asNum(v);
  if (n == null) return v?.toString() ?? '-';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  double x = n.toDouble().abs();
  var i = 0;
  while (x >= 1024 && i < units.length - 1) {
    x /= 1024;
    i++;
  }
  final s = x >= 100 || i == 0 ? x.toStringAsFixed(0) : x.toStringAsFixed(2);
  return '${n < 0 ? '-' : ''}$s ${units[i]}';
}

String fmtMoney(dynamic v) {
  final n = asNum(v);
  if (n == null) return v?.toString() ?? '-';
  final s = n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(2);
  return '$s ${AppConfig.currency}';
}

String fmtDate(dynamic v) {
  if (v == null) return '-';
  final s = v.toString();
  // "2026-12-11 22:00:00" → "2026-12-11 22:00"
  if (RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}').hasMatch(s)) return s.substring(0, 16);
  return s;
}

/// كل الحقول البسيطة (مش Map ولا List) — بتستخدم لعرض "كل البيانات"
Map<String, String> flatScalars(Map<String, dynamic> m, [String prefix = '']) {
  final out = <String, String>{};
  m.forEach((k, v) {
    final key = prefix.isEmpty ? k : '$prefix.$k';
    if (v is Map) {
      out.addAll(flatScalars(Map<String, dynamic>.from(v), key));
    } else if (v is! List && v != null && v.toString().isNotEmpty) {
      out[key] = v.toString();
    }
  });
  return out;
}


/// حالة الاشتراك ككلمة واحدة (SAS ساعات بيرجّعها Map زي {status: true, traffic: true, ...})
String? statusLabel(dynamic s) {
  if (s == null) return null;
  bool off(dynamic v) => v == false || v == 0 || '$v' == 'false' || '$v' == '0';
  if (s is Map) {
    if (off(s['status'])) return 'موقوف';
    if (off(s['expiration'])) return 'منتهي';
    if (off(s['traffic'])) return 'الرصيد خلص';
    if (off(s['uptime'])) return 'الوقت خلص';
    return 'نشط';
  }
  if (s is bool) return s ? 'نشط' : 'موقوف';
  final t = '$s'.trim();
  if (t.isEmpty || t.length > 20 || t.startsWith('{')) return null;
  return t;
}

/// تقرير الاستهلاك: (تنزيل، رفع). التنزيل غالبًا الأكبر، فبنحدده بالمجموع
(List<double>, List<double>, List<String>?) parseTraffic(dynamic res) {
  final body = res is Map && res['data'] != null ? res['data'] : res;
  List<double> toD(dynamic l) =>
      l is List ? l.map((e) => (asNum(e is Map ? pick(e, ['value', 'total', 'bytes']) : e) ?? 0).toDouble()).toList() : <double>[];
  List<double> a = [], b = [];
  List<String>? labels;
  if (body is Map && (body['rx'] is List || body['tx'] is List)) {
    a = toD(body['tx']);
    b = toD(body['rx']);
    if (body['labels'] is List) labels = (body['labels'] as List).map((e) => '$e').toList();
  } else if (body is List) {
    a = body.map((e) => (asNum(pick(e, ['download', 'tx', 'acctoutputoctets'])) ?? 0).toDouble()).toList();
    b = body.map((e) => (asNum(pick(e, ['upload', 'rx', 'acctinputoctets'])) ?? 0).toDouble()).toList();
    final l = body.map((e) => pick(e, ['day', 'month', 'year', 'date', 'label'])).toList();
    if (l.every((x) => x != null)) labels = l.map((e) => '$e').toList();
  }
  final sa = a.fold<double>(0, (x, y) => x + y), sb = b.fold<double>(0, (x, y) => x + y);
  return sa >= sb ? (a, b, labels) : (b, a, labels);
}


/// يدوّر جوه أي رد على أول قايمة عناصر شكلها "باقات" (فيها name أو price)
List<Map> findItemList(dynamic v, [int depth = 0]) {
  if (depth > 4 || v == null) return const [];
  if (v is List) {
    final maps = v.whereType<Map>().toList();
    if (maps.isNotEmpty && maps.any((m) => m.containsKey('name') || m.containsKey('price') || m.containsKey('title'))) {
      return maps;
    }
    for (final e in v) {
      final r = findItemList(e, depth + 1);
      if (r.isNotEmpty) return r;
    }
  } else if (v is Map) {
    // المفاتيح الأقرب للمعنى الأول
    for (final k in ['extensions', 'extension', 'extend', 'addons', 'data', 'items', 'packages', 'profiles']) {
      if (v.containsKey(k)) {
        final r = findItemList(v[k], depth + 1);
        if (r.isNotEmpty) return r;
      }
    }
    for (final e in v.values) {
      final r = findItemList(e, depth + 1);
      if (r.isNotEmpty) return r;
    }
  }
  return const [];
}


/// تعريب وصف العملية اللي SAS بيرجعه بالإنجليزي (سجل الحساب)
String arOperation(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return 'سحب';
  if (RegExp(r'[\u0600-\u06FF]').hasMatch(t)) return t; // عربي أصلًا
  final l = t.toLowerCase().replaceAll('_', ' ');
  const map = <String, String>{
    'extend': 'باقة إضافية',
    'extension': 'باقة إضافية',
    'addon': 'خدمة إضافية',
    'activat': 'تجديد الباقة',
    'renew': 'تجديد الباقة',
    'withdraw': 'سحب من الرصيد',
    'deduct': 'خصم من الرصيد',
    'deposit': 'إيداع في الرصيد',
    'refund': 'استرجاع',
    'change profile': 'تغيير الباقة',
    'profile change': 'تغيير الباقة',
    'changeprofile': 'تغيير الباقة',
    'traffic': 'إضافة رصيد بيانات',
    'debt': 'سداد مديونية',
    'loan': 'سلفة',
    'invoice': 'فاتورة',
    'card': 'كارت شحن',
    'voucher': 'كارت شحن',
    'transfer': 'تحويل رصيد',
    'payment': 'دفع',
    'compensat': 'تعويض',
    'reward': 'نقاط المكافآت',
  };
  for (final e in map.entries) {
    if (l.contains(e.key)) return e.value;
  }
  return t;
}
