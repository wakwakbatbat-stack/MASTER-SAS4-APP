import 'package:flutter/material.dart';

import '../config.dart';
import '../services/server_resolver.dart';

/// شريط أحمر بيظهر أعلى التطبيق لما السيرفر مش متاح، وبيختفي لوحده أول ما الاتصال يرجع.
class FaultBanner extends StatefulWidget {
  const FaultBanner({super.key});
  @override
  State<FaultBanner> createState() => _FaultBannerState();
}

class _FaultBannerState extends State<FaultBanner> {
  bool _checking = false;

  Future<void> _retry() async {
    setState(() => _checking = true);
    try {
      await ServerResolver.resolve();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('تم الاتصال بالسيرفر (${ServerResolver.connectedVia.value}). اسحب الصفحة لتحت للتحديث'),
          backgroundColor: Colors.green.shade700,
        ));
      }
    } catch (_) {}
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: ServerResolver.fault,
      builder: (context, fault, _) {
        return AnimatedSize(
          duration: const Duration(milliseconds: 250),
          child: fault == null
              ? const SizedBox(width: double.infinity)
              : Container(
                  width: double.infinity,
                  color: Colors.red.shade700,
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                  child: Row(children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.white),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(fault, style: const TextStyle(color: Colors.white, fontSize: 13)),
                        if (AppConfig.supportPhone.isNotEmpty)
                          const Text('الدعم: ${AppConfig.supportPhone}',
                              style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ]),
                    ),
                    _checking
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                                width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                          )
                        : TextButton(
                            onPressed: _retry,
                            style: TextButton.styleFrom(foregroundColor: Colors.white),
                            child: const Text('إعادة المحاولة'),
                          ),
                  ]),
                ),
        );
      },
    );
  }
}
