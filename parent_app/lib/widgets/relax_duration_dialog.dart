import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'dialog_buttons.dart';

enum RelaxDuration { hour, today, week, untilOff }

/// When a choice ends; null for [RelaxDuration.untilOff].
DateTime? relaxDurationEnd(RelaxDuration d, DateTime now) => switch (d) {
      RelaxDuration.hour => now.add(const Duration(hours: 1)),
      RelaxDuration.today => DateTime(now.year, now.month, now.day + 1),
      RelaxDuration.week => now.add(const Duration(days: 7)),
      RelaxDuration.untilOff => null,
    };

/// Asks how long a risky setting should stay on. Returns null when cancelled,
/// otherwise a record whose `until` is null for "until I turn it off".
Future<({DateTime? until})?> askRelaxDuration(
  BuildContext context, {
  required String title,
  required String message,
  String action = 'Allow',
}) =>
    showDialog<({DateTime? until})>(
      context: context,
      builder: (_) => _RelaxDurationDialog(title: title, message: message, action: action),
    );

class _RelaxDurationDialog extends StatefulWidget {
  const _RelaxDurationDialog({required this.title, required this.message, required this.action});

  final String title;
  final String message;
  final String action;

  @override
  State<_RelaxDurationDialog> createState() => _RelaxDurationDialogState();
}

class _RelaxDurationDialogState extends State<_RelaxDurationDialog> {
  RelaxDuration _choice = RelaxDuration.hour;

  static String _time(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'am' : 'pm'}';
  }

  static String _day(DateTime t) {
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${days[t.weekday - 1]} ${t.day} ${months[t.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final secondary = AppColors.textSecondaryOf(context);
    final options = <(RelaxDuration, String, String)>[
      (RelaxDuration.hour, '1 hour', 'Ends at ${_time(relaxDurationEnd(RelaxDuration.hour, now)!)}'),
      (RelaxDuration.today, 'Rest of today', 'Ends at midnight'),
      (RelaxDuration.week, '1 week', 'Ends ${_day(relaxDurationEnd(RelaxDuration.week, now)!)}'),
      (RelaxDuration.untilOff, 'Until I turn it off', 'Stays on; the Android app reminds you daily'),
    ];
    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.message, style: TextStyle(color: secondary, fontSize: 14)),
              const SizedBox(height: AppSpacing.md),
              Text('KEEP IT ON FOR', style: TextStyle(
                color: secondary, fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 1.1)),
              const SizedBox(height: AppSpacing.sm),
              for (final (value, label, hint) in options)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _Option(
                    label: label,
                    hint: hint,
                    selected: _choice == value,
                    onTap: () => setState(() => _choice = value),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        DialogCancelButton(onPressed: () => Navigator.pop(context)),
        DialogConfirmButton(
          label: widget.action,
          onPressed: () => Navigator.pop(context, (until: relaxDurationEnd(_choice, DateTime.now()))),
        ),
      ],
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({required this.label, required this.hint, required this.selected, required this.onTap});

  final String label;
  final String hint;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.primary : AppColors.borderOf(context);
    return Material(
      color: selected ? AppColors.primary.withValues(alpha: 0.08) : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        side: BorderSide(color: color, width: selected ? 1.5 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                size: 20, color: selected ? AppColors.primary : AppColors.textMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(hint, style: TextStyle(color: AppColors.textSecondaryOf(context), fontSize: 12)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
