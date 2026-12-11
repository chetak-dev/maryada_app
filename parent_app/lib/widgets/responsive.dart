import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// Screen-size breakpoints shared by the responsive layouts.
class Breakpoints {
  Breakpoints._();
  static const double medium = 720;
  static const double expanded = 1100;

  /// Widest the app itself grows; beyond this it sits centred like a page.
  static const double maxAppWidth = 1000;

  static bool isMedium(BuildContext context) => MediaQuery.sizeOf(context).width >= medium;
  static bool isExpanded(BuildContext context) => MediaQuery.sizeOf(context).width >= expanded;
}

/// On wide windows (laptops, desktop browsers) the phone-first screens sit in
/// a centred frame instead of stretching edge to edge. Phones are untouched.
class ResponsiveFrame extends StatelessWidget {
  const ResponsiveFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    if (media.size.width <= Breakpoints.maxAppWidth + 48) return child;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ColoredBox(
      color: dark ? const Color(0xFF0E0C18) : const Color(0xFFEFEBE4),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Breakpoints.maxAppWidth),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                boxShadow: const [
                  BoxShadow(color: Color(0x1A000000), blurRadius: 32, offset: Offset(0, 12)),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                // Screens measure the frame, not the whole window.
                child: LayoutBuilder(
                  builder: (context, box) => MediaQuery(
                    data: media.copyWith(size: Size(box.maxWidth, box.maxHeight)),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Centres a page's content at a readable width on wide screens.
class ReadableWidth extends StatelessWidget {
  const ReadableWidth({super.key, required this.child, this.maxWidth = 760});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      );
}
