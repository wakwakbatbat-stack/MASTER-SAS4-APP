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
