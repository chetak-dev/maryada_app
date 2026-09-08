import 'package:flutter/material.dart';

import '../../data/site_policy_repository.dart';
import '../../theme/tokens.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/feedback.dart';
import '../../widgets/typed_danger_dialog.dart';

/// Site-admin list of domains the content filter leaves alone.
///
/// Reference and scripture sites discuss the very things the filter looks for —
/// an encyclopedia entry naming a betting company, or a text explaining why
/// something is harmful — and were being blocked for saying the word. Vouching
/// for a domain skips content and keyword matching on it; the category
/// blocklists still apply, so this can't open a known bad site.
class AllowedDomainsScreen extends StatefulWidget {
  const AllowedDomainsScreen({super.key});

  @override
  State<AllowedDomainsScreen> createState() => _AllowedDomainsScreenState();
}

class _AllowedDomainsScreenState extends State<AllowedDomainsScreen> {
  final _controller = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Reduces whatever was pasted — a full URL, a www host — to a bare domain.
  static String _normalise(String raw) {
    var s = raw.trim().toLowerCase();
    if (s.isEmpty) return '';
    s = s.replaceFirst(RegExp(r'^[a-z]+://'), '');
    s = s.split('/').first.split('?').first;
    s = s.replaceFirst(RegExp(r'^www\.'), '');
    return s;
  }

  static bool _looksLikeDomain(String s) =>
      RegExp(r'^[a-z0-9-]+(\.[a-z0-9-]+)+$').hasMatch(s);

  Future<void> _add(List<String> current) async {
    final messenger = ScaffoldMessenger.of(context);
    final typed = _controller.text
        .split(',')
        .map(_normalise)
        .where((d) => d.isNotEmpty)
        .toList();
    if (typed.isEmpty) return;

    final invalid = <String>[];
    final fresh = <String>[];
    for (final d in typed) {
      if (!_looksLikeDomain(d)) {
        invalid.add(d);
      } else if (!current.contains(d) && !fresh.contains(d)) {
        fresh.add(d);
      }
    }
    if (fresh.isEmpty) {
      messenger.showSnackBar(SnackBar(
        content: Text(invalid.isNotEmpty
            ? 'Enter domains like example.org'
            : 'Already on the list.'),
      ));
      return;
    }
    setState(() => _saving = true);
    try {
      await SitePolicyRepository.instance
          .setAllowedDomains([...current, ...fresh]..sort());
      _controller.clear();
      messenger.showSnackBar(SnackBar(
        content: Text(invalid.isEmpty
            ? 'Added ${fresh.length} domain${fresh.length == 1 ? '' : 's'}.'
            : 'Added ${fresh.length}, skipped ${invalid.length}.'),
      ));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Couldn\u2019t save: ${friendlyError(e)}')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _remove(String domain, List<String> current) async {
    final messenger = ScaffoldMessenger.of(context);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => TypedDangerDialog(
        title: 'Stop trusting this domain?',
        warning:
            '$domain will be scanned for unsafe content again, on every child '
            'device.',
        prompt: 'Type the domain to confirm:',
        expected: domain,
        actionLabel: 'Remove',
      ),
    );
    if (go != true) return;
    try {
      await SitePolicyRepository.instance
          .setAllowedDomains([...current]..remove(domain));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Couldn\u2019t remove it: ${friendlyError(e)}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Trusted sites')),
      body: StreamBuilder<List<String>>(
        stream: SitePolicyRepository.instance.watchAllowedDomains(),
        builder: (context, snap) {
          final domains = snap.data ?? const <String>[];
          return ListView(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.md, AppSpacing.md, AppSpacing.md, AppSpacing.xxl),
            children: [
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border:
                      Border.all(color: AppColors.primary.withValues(alpha: 0.20)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.verified_user_outlined,
                        color: AppColors.primary, size: 20),
                    SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        'Keyword and page-content checks are skipped on these '
                        'sites, so a scripture or reference page is not blocked '
                        'for explaining something. Blocked categories still '
                        'apply — this cannot open a known bad site.',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      onSubmitted: (_) => _add(domains),
                      decoration: const InputDecoration(
                        hintText: 'vaniquotes.org, wikipedia.org',
                        prefixIcon: Icon(Icons.language_rounded),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  IconButton.filled(
                    onPressed: _saving ? null : () => _add(domains),
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              if (domains.isEmpty)
                const EmptyState(
                  icon: Icons.verified_user_outlined,
                  title: 'No trusted sites yet',
                  message:
                      'Add the reference and scripture sites your families use, '
                      'so their wording never blocks them.',
                  color: AppColors.primary,
                )
              else
                for (final d in domains)
                  Card(
                    margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: ListTile(
                      leading: const Icon(Icons.language_rounded,
                          color: AppColors.primary),
                      title: Text(d,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: const Text('Subdomains included',
                          style: TextStyle(fontSize: 11.5)),
                      trailing: IconButton(
                        tooltip: 'Remove',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => _remove(d, domains),
                      ),
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }
}
