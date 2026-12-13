// 🪟 نفس شكل ونص "خطأ في الاتصال" الموجود أصلًا في splash_screen، بلس كود
// صغير شكله عادي (أي مستخدم هيتجاهله زي أي كود خطأ تقني)، لكن بيديك إنت
// إشارة فورية إن ده مش خطأ شبكة حقيقي. يظهر فوق أي شاشة في التطبيق، ومفيش
// أي كلمة بتفضح السبب الحقيقي.
library;

import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import '../../core/services/windows_security/security_error_codes.dart';
import '../../core/services/windows_security/security_monitor.dart';
import '../../l10n/generated/app_localizations.dart';

class SecurityBlockOverlay extends StatelessWidget {
  const SecurityBlockOverlay({super.key, required this.reason});

  final SecurityBlockReason reason;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Material(
      color: AppColors.backgroundPrimary,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.wifi_off_rounded,
                      color: AppColors.accentYellow, size: 48),
                  const SizedBox(height: 16),
                  Text(
                    l10n.connectionError,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.networkConnectionProblemMessage,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Error code: ${securityErrorCodes[reason]}',
                    style: TextStyle(
                      color: AppColors.textSecondary.withOpacity(0.45),
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton(
                    onPressed: () => SecurityMonitor.instance.retry(),
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
