import 'package:flutter/material.dart';

import '../../services/auth_service.dart';
import '../../theme/tokens.dart';
import '../../widgets/brand_mark.dart';
import '../home/home_shell.dart';

/// Sign-in for guardians. There is no self-service sign-up and no access code:
/// the site admin grants access to an email address, and that address signs in
/// with Google.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _busy = false;

  Future<void> _signInWithGoogle() async {
    final messenger = ScaffoldMessenger.of(context);
    // No Firebase (demo mode): go straight to the sample dashboard.
    if (!AuthService.instance.isConfigured) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const HomeShell()),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      // A false result means the user dismissed the picker, which isn't a
      // failure worth reporting.
      await AuthService.instance.signInWithGoogle();
      // AuthGate reacts to the sign-in automatically.
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(AuthService.friendlyError(e))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final form = _SignInPanel(busy: _busy, onGoogle: _signInWithGoogle);
    if (wide) {
      return Scaffold(
        body: Row(
          children: [
            const Expanded(flex: 5, child: _BrandPanel(expanded: true)),
            Expanded(
              flex: 4,
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: form),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Scaffold(
      body: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _BrandPanel(expanded: false),
            Transform.translate(
              offset: const Offset(0, -36),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                child: Center(
                  child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440), child: form),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The gradient brand side: logo, name, promise and what Maryada covers.
class _BrandPanel extends StatelessWidget {
  const _BrandPanel({required this.expanded});
  final bool expanded;

  static const _points = [
    (Icons.verified_user_rounded, 'Safe browsing', 'Adult and gambling sites blocked'),
    (Icons.insights_rounded, 'Clear insight', 'Screen time, apps and activity'),
    (Icons.notifications_active_rounded, 'Timely alerts', 'Know when something needs you'),
  ];

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Container(
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: expanded
            ? null
            : const BorderRadius.vertical(bottom: Radius.circular(AppRadius.xl)),
      ),
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        top + (expanded ? AppSpacing.xxl : AppSpacing.xl),
        AppSpacing.lg,
        expanded ? AppSpacing.xxl : AppSpacing.xl + 36,
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            right: -40,
            top: -30,
            child: Icon(Icons.shield_rounded, size: 200, color: Colors.white.withValues(alpha: 0.06)),
          ),
          Column(
            crossAxisAlignment: expanded ? CrossAxisAlignment.start : CrossAxisAlignment.center,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 20, offset: const Offset(0, 8)),
                  ],
                ),
                child: BrandMark(size: expanded ? 72 : 60, showGlow: false),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                'Maryada',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: expanded ? 40 : 30,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.8,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Family safety, made transparent',
                textAlign: expanded ? TextAlign.start : TextAlign.center,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: expanded ? 17 : 14.5),
              ),
              if (!expanded) ...[
                const SizedBox(height: AppSpacing.lg),
                Row(
                  children: [
                    for (final (icon, title, _) in _points)
                      Expanded(
                        child: Column(
                          children: [
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.15),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(icon, color: Colors.white, size: 19),
                            ),
                            const SizedBox(height: 6),
                            Text(title,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
              if (expanded) ...[
                const SizedBox(height: AppSpacing.xl),
                for (final (icon, title, text) in _points)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.md),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                          child: Icon(icon, color: Colors.white, size: 20),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title,
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                            Text(text, style: TextStyle(color: Colors.white.withValues(alpha: 0.75), fontSize: 13)),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// The sign-in card: greeting, Google button and how access works.
class _SignInPanel extends StatelessWidget {
  const _SignInPanel({required this.busy, required this.onGoogle});
  final bool busy;
  final VoidCallback onGoogle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = AppColors.textSecondaryOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.md),
          decoration: BoxDecoration(
            color: AppColors.surfaceOf(context),
            borderRadius: BorderRadius.circular(AppRadius.xl),
            border: Border.all(color: AppColors.borderOf(context)),
            boxShadow: AppShadow.card,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Welcome back', style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('Sign in to look after your family\u2019s devices.', style: TextStyle(color: muted)),
              const SizedBox(height: AppSpacing.lg),
              _GoogleButton(busy: busy, onPressed: onGoogle),
              const SizedBox(height: AppSpacing.md),
              Container(
                padding: const EdgeInsets.all(AppSpacing.sm + 4),
                decoration: BoxDecoration(
                  color: AppColors.surfaceMutedOf(context),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.lock_person_rounded, size: 18, color: AppColors.primary),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        'Access is by invitation. Use the Google account your administrator granted access to.',
                        style: TextStyle(fontSize: 12.5, color: muted, height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.shield_outlined, size: 14, color: muted),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text('Secured by Google sign-in',
                        overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: muted)),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'Made with \u2764\ufe0f by ISKCON Brahmapur',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(color: AppColors.textMuted),
        ),
        const SizedBox(height: AppSpacing.md),
      ],
    );
  }
}

/// Google's standard light sign-in button: white, outlined, four-colour "G".
class _GoogleButton extends StatelessWidget {
  const _GoogleButton({required this.busy, required this.onPressed});
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: busy ? null : onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF1F1F1F),
        side: const BorderSide(color: Color(0xFFDADCE0)),
        minimumSize: const Size.fromHeight(54),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          busy
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : ShaderMask(
                  shaderCallback: (r) => const SweepGradient(
                    colors: [Color(0xFF4285F4), Color(0xFF34A853), Color(0xFFFBBC05), Color(0xFFEA4335), Color(0xFF4285F4)],
                    stops: [0.0, 0.3, 0.55, 0.8, 1.0],
                  ).createShader(r),
                  child: const Text('G',
                      style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900, height: 1)),
                ),
          const SizedBox(width: AppSpacing.sm + 4),
          const Flexible(
            child: Text('Continue with Google',
                overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}
