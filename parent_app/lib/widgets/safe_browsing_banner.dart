import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../services/safe_browsing_watch.dart';
import '../theme/tokens.dart';

class SafeBrowsingWarningHost extends StatelessWidget {
  const SafeBrowsingWarningHost({super.key, required this.child, this.warning});

  final Widget child;
  final ValueListenable<bool>? warning;

  // Outside the Navigator: navigation, dialogs and alert filters cannot hide it.
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: warning ?? SafeBrowsingWatch.instance.disabled,
        child: child,
        builder: (context, disabled, child) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (disabled) const Material(child: SafeBrowsingOffBanner()),
            Expanded(child: child!),
          ],
        ),
      );
}

class SafeBrowsingOffBanner extends StatelessWidget {
  const SafeBrowsingOffBanner({super.key});
  @override
  Widget build(BuildContext context) => Container(
    color: AppColors.danger,
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
    child: const SafeArea(bottom: false, child: Row(children: [
      Icon(Icons.gpp_bad_rounded, color: Colors.white),
      SizedBox(width: AppSpacing.sm),
      Expanded(child: Text('NOT PROTECTED: Safe Browsing is OFF\nDisabled by site admin; automatic website protection is unavailable.',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12))),
    ])),
  );
}