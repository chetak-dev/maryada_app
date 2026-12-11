import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/site_policy_repository.dart';
import '../../data/website_input.dart';
import '../../models/relaxation.dart';
import '../../theme/tokens.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/feedback.dart';
import '../../widgets/relax_duration_dialog.dart';
import '../../widgets/typed_danger_dialog.dart';

/// Site-admin exceptions override website rules for an exact domain and its subdomains.
class AllowedDomainsScreen extends StatefulWidget {
  const AllowedDomainsScreen({super.key});

  @override
  State<AllowedDomainsScreen> createState() => _AllowedDomainsScreenState();
}

class _AllowedDomainsScreenState extends State<AllowedDomainsScreen> {
  final _controller = TextEditingController();
  late final _sites = SitePolicyRepository.instance.watchTrustedSites();
  bool _saving = false;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _controller.dispose();
    super.dispose();
  }

  /// Reduces whatever was pasted — a full URL, a www host — to a bare domain.
  static String _normalise(String raw) {
    return normalizeVisitedDomain(raw);
  }

  static bool _looksLikeDomain(String s) =>
      RegExp(r'^[a-z0-9-]+(\.[a-z0-9-]+)+$').hasMatch(s);

  Future<void> _add(List<TrustedSite> sites) async {
    final messenger = ScaffoldMessenger.of(context);
    final current = [for (final s in sites) s.domain];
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
    final choice = await askRelaxDuration(context,
        title: 'Trust ${fresh.length == 1 ? fresh.first : '${fresh.length} sites'}?',
        message: 'Trusted sites bypass every website check on all child devices, '
            'including category lists, keywords and DNS checks.',
        action: 'Trust');
    if (choice == null || !mounted) return;
    setState(() => _saving = true);
    try {
      await SitePolicyRepository.instance.setTrustedSites(
          [...sites, for (final d in fresh) TrustedSite(d, choice.until)]);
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

  Future<void> _remove(String domain, List<TrustedSite> sites) async {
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
          .setTrustedSites([for (final s in sites) if (s.domain != domain) s]);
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
      body: StreamBuilder<List<TrustedSite>>(
        stream: _sites,
        builder: (context, snap) {
          final domains = snap.data ?? const <TrustedSite>[];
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
                        'These domains and their subdomains bypass all Maryada '
                        'website blocks, including category lists, keywords and DNS checks. '
                        'Add only sites you trust. App blocks and pause/bedtime still apply. '
                        'Children must install the new release for this override.',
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
                for (final site in domains)
                  Card(
                    margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: ListTile(
                      leading: const Icon(Icons.language_rounded,
                          color: AppColors.primary),
                      title: Text(site.domain,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(
                          site.until == null
                              ? 'Subdomains included'
                              : 'Subdomains included · ${relaxationRemaining(site.until)}',
                          style: TextStyle(
                              fontSize: 11.5,
                              color: site.until == null ? null : AppColors.warning)),
                      trailing: IconButton(
                        tooltip: 'Remove',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => _remove(site.domain, domains),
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
