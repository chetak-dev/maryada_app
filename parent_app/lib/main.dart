import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'firebase/firebase_bootstrap.dart';
import 'screens/auth/auth_gate.dart';
import 'services/app_version.dart';
import 'services/removal_watch.dart';
import 'services/safe_browsing_watch.dart';
import 'services/urgent_alerts.dart';
import 'theme/app_theme.dart';
import 'theme/theme_controller.dart';
import 'widgets/responsive.dart';
import 'widgets/safe_browsing_banner.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FirebaseBootstrap.init();
  await ThemeController.instance.load();
  await AppVersion.load();
  // Background checks and local notifications exist only in the Android app.
  final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  if (FirebaseBootstrap.isReady && android) await RemovalWatch.start();
  runApp(const GuardNestApp());
  if (FirebaseBootstrap.isReady) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SafeBrowsingWatch.instance.start();
      // Android notifies; the web app shows the same alerts as an in-app banner.
      if (android || kIsWeb) RemovalWatch.watchForeground();
    });
  }
}

/// GuardNest — the parent (guardian) app. Transparent, tamper-resistant family
/// safety. This is the fresh, from-scratch build.
class GuardNestApp extends StatelessWidget {
  const GuardNestApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeController.instance.mode,
      builder: (context, mode, _) {
        return MaterialApp(
          title: 'Maryada',
          debugShowCheckedModeBanner: false,
          scaffoldMessengerKey: UrgentAlerts.messengerKey,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: mode,
          builder: (context, child) => ResponsiveFrame(
            child: SafeBrowsingWarningHost(
              child: child ?? const SizedBox.shrink(),
            ),
          ),
          home: const AuthGate(),
        );
      },
    );
  }
}
