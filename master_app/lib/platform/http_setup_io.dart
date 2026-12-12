import 'dart:io';

import '../config.dart';

void setupHttp() => HttpOverrides.global = _OwnServersCerts();

/// سيرفر الساس ممكن تكون شهادته self-signed على https — بنقبلها لعناويننا بس
class _OwnServersCerts extends HttpOverrides {
  static final _hosts = {
    for (final u in [...AppConfig.localServers, ...AppConfig.externalServers, ...AppConfig.topupServers])
      Uri.tryParse(u)?.host ?? '',
  }..remove('');

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..badCertificateCallback = (cert, host, port) => _hosts.contains(host);
}
