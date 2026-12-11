import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/site_policy_repository.dart';
import '../../models/relaxation.dart';
import '../../theme/tokens.dart';
import '../../widgets/dialog_buttons.dart';
import '../../widgets/feedback.dart';
import '../../widgets/relax_duration_dialog.dart';
import '../../widgets/status_pill.dart';

/// Site-admin editor for the global browser / safe-browsing policy. These apply
/// to every child device and cannot be changed by org admins. The protective
/// content categories are always on and deliberately not listed here.
class WebPolicyScreen extends StatefulWidget {
  const WebPolicyScreen({super.key});

  @override
  State<WebPolicyScreen> createState() => _WebPolicyScreenState();
}

class _WebPolicyScreenState extends State<WebPolicyScreen> {
  late final _policy = SitePolicyRepository.instance.watchPolicy();
  late final _browsers = SitePolicyRepository.instance.watchKnownBrowsers();
  bool _saving = false;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    // Keeps "Ends in…" current and drops settings the moment they end.
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  Future<bool> _confirm(String title, String content, String action) async =>
      await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          DialogCancelButton(onPressed: () => Navigator.pop(ctx, false)),
          DialogConfirmButton(onPressed: () => Navigator.pop(ctx, true), label: action),
        ],
      )) == true && mounted;

  Future<void> _save(WebPolicy next, String error) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await SitePolicyRepository.instance.savePolicy(next);
    } catch (e) {
      if (mounted) context.showError(error, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Asks how long, then saves [apply] with that end time on [keys].
  Future<void> _relax(WebPolicy p, {
    required String title,
    required String message,
    required Iterable<String> keys,
    required WebPolicy Function(WebPolicy) apply,
    String action = 'Allow',
  }) async {
    if (_saving) return;
    final choice = await askRelaxDuration(context, title: title, message: message, action: action);
    if (choice == null || !mounted) return;
    await _save(apply(p.normalized()).withEnds(keys, choice.until), 'Could not save the change');
  }

  Future<void> _turnOff(WebPolicy p, String key) =>
      _save(p.turnedOff(key), 'Could not turn it off');

  Future<void> _turnOffAll(WebPolicy p) async {
    if (!await _confirm('Turn off all exceptions?',
        'Every setting listed here goes back to its protected default on all child devices.', 'Turn off all')) {
      return;
    }
    await _save(p.allTurnedOff(), 'Could not turn them off');
  }

  Future<void> _setEnabled(WebPolicy p, bool enabled) => enabled
      ? _turnOff(p, RelaxKey.safeBrowsingOff)
      : _relax(p,
          title: 'Turn off Safe Browsing?',
          message: 'Automatic website protection will be disabled on updated Android devices. '
              'Parents will see a red protection warning. Explicit website blocks, browser rules '
              'and pause/bedtime remain active.',
          action: 'Turn off',
          keys: [RelaxKey.safeBrowsingOff],
          apply: (b) => b.copyWith(safeBrowsing: false));

  Future<void> _setYoutube(WebPolicy p, bool allowed) => allowed
      ? _relax(p,
          title: 'Allow YouTube in Chrome?',
          message: 'youtube.com will open in Chrome. Watched video titles and watch time are recorded in '
              'the YouTube history (channel names are not available from the browser). '
              'Restricted Mode is not enforced by Maryada in the browser.',
          keys: [RelaxKey.youtubeInBrowser],
          apply: (b) => b.copyWith(youtubeInBrowser: true))
      : _turnOff(p, RelaxKey.youtubeInBrowser);

  Future<void> _setIncognito(WebPolicy p, bool allowed) => allowed
      ? _relax(p,
          title: 'Allow incognito mode?',
          message: 'Private browsing in Chrome keeps no history, so visited sites are not recorded.',
          keys: [RelaxKey.incognito],
          apply: (b) => b.copyWith(incognito: true))
      : _turnOff(p, RelaxKey.incognito);

  static const _unfilteredWarning = 'Website filtering and history work only in Chrome, so other '
      'browsers and their private modes are not filtered.';

  Future<void> _setNewBrowsersBlocked(WebPolicy p, bool blocked) => blocked
      ? _turnOff(p, RelaxKey.newBrowsers)
      : _relax(p,
          title: 'Allow newly found browsers?',
          message: 'Browsers not set below, and any found on new devices, will open. $_unfilteredWarning',
          keys: [RelaxKey.newBrowsers],
          apply: (b) => b.copyWith(otherBrowsersBlocked: false));

  Future<void> _setBrowserAllowed(WebPolicy p, KnownBrowser b, bool allowed) async {
    final pkg = b.packageName;
    if (allowed && pkg != WebPolicy.chrome) {
      return _relax(p,
          title: 'Allow ${b.name}?',
          message: _unfilteredWarning,
          keys: [RelaxKey.browser(pkg)],
          apply: (base) => base.copyWith(
                allowedBrowsers: {...base.allowedBrowsersSetting, pkg},
                blockedBrowsers: {...base.blockedBrowsers}..remove(pkg),
              ));
    }
    if (!allowed && pkg == WebPolicy.chrome &&
        !await _confirm('Block Chrome?', 'Chrome is the only filtered browser. Children may be '
            'left with no browser, and apps that open web pages in Chrome may stop working.', 'Block')) {
      return;
    }
    final base = p.normalized().withEnds([RelaxKey.browser(pkg)], null);
    await _save(
        base.copyWith(
          allowedBrowsers: allowed ? {...base.allowedBrowsersSetting, pkg} : ({...base.allowedBrowsersSetting}..remove(pkg)),
          blockedBrowsers: allowed ? ({...base.blockedBrowsers}..remove(pkg)) : {...base.blockedBrowsers, pkg},
        ),
        'Could not change ${b.name}');
  }

  Future<void> _setAll(WebPolicy p, List<KnownBrowser> browsers, bool allowed) async {
    final all = {for (final b in browsers) b.packageName};
    if (allowed) {
      return _relax(p,
          title: 'Allow all browsers?',
          message: 'Every browser, including ones found later, will open. $_unfilteredWarning',
          action: 'Allow all',
          keys: [RelaxKey.newBrowsers, for (final pkg in all) if (pkg != WebPolicy.chrome) RelaxKey.browser(pkg)],
          apply: (b) => b.copyWith(otherBrowsersBlocked: false, allowedBrowsers: all, blockedBrowsers: const {}));
    }
    if (!await _confirm('Block all browsers?',
        'Every browser, including Chrome and ones found later, will be blocked on updated Android '
            'devices. Children will not be able to browse the web.', 'Block all')) {
      return;
    }
    final base = p.normalized();
    await _save(
        base.copyWith(
          otherBrowsersBlocked: true,
          allowedBrowsers: const {},
          blockedBrowsers: all,
          expiresAt: {
            for (final e in base.expiresAt.entries)
              if (e.key != RelaxKey.newBrowsers && !e.key.startsWith(RelaxKey.browserPrefix)) e.key: e.value,
          },
        ),
        'Could not change browser access');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Browser & safe browsing')),
      body: StreamBuilder<List<KnownBrowser>>(
        stream: _browsers,
        builder: (context, browserSnap) => StreamBuilder<WebPolicy>(
        stream: _policy,
        builder: (context, snap) {
          final p = snap.data ?? const WebPolicy();
          final ready = snap.hasData && !snap.hasError && !_saving;
          final names = {for (final b in browserSnap.data ?? const <KnownBrowser>[]) b.packageName: b.name};
          final active = p.activeRelaxations(names);
          return ListView(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.md, AppSpacing.md, AppSpacing.md, AppSpacing.xxl),
            children: [
              if (active.isNotEmpty) ...[
                _activePanel(p, active, ready),
                const SizedBox(height: AppSpacing.lg),
              ],
              _sectionLabel('WEBSITE PROTECTION'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                      secondary: _icon(Icons.shield_rounded, p.safeBrowsingEnabled ? AppColors.success : AppColors.danger),
                      title: const Text('Safe browsing',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: _subtitle(
                          'Controls automatic website protection. Only site admins can change this; '
                          'parents are warned when it is off.',
                          p.safeBrowsingEnabled ? null : p.endOf(RelaxKey.safeBrowsingOff),
                          relaxed: !p.safeBrowsingEnabled),
                      value: p.safeBrowsingEnabled,
                      onChanged: ready ? (v) => _setEnabled(p, v) : null,
                    ),
                    const Divider(height: 1, indent: 56),
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                      secondary: _icon(Icons.smart_display_rounded,
                          p.youtubeInBrowserAllowed ? AppColors.warning : AppColors.primary),
                      title: const Text('Allow YouTube in Chrome',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: _subtitle(p.youtubeInBrowserAllowed
                          ? 'youtube.com opens in Chrome; watched titles and watch time go to YouTube history.'
                          : 'youtube.com is blocked in the browser; children use the YouTube app.',
                          p.endOf(RelaxKey.youtubeInBrowser), relaxed: p.youtubeInBrowserAllowed),
                      value: p.youtubeInBrowserAllowed,
                      onChanged: ready ? (v) => _setYoutube(p, v) : null,
                    ),
                    const Divider(height: 1, indent: 56),
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                      secondary:
                          _icon(Icons.visibility_off_rounded, AppColors.warning),
                      title: const Text('Allow incognito mode',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: _subtitle(
                          'When off, incognito / private browsing is disabled in '
                          'Chrome so the filter can’t be bypassed.',
                          p.endOf(RelaxKey.incognito), relaxed: p.allowIncognito),
                      value: p.allowIncognito,
                      onChanged: ready ? (v) => _setIncognito(p, v) : null,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              _sectionLabel('BROWSER ACCESS'),
              _browsersCard(p, snap.hasData && !snap.hasError, browserSnap),
              const SizedBox(height: AppSpacing.md),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                child: Text(
                  'New controls require child v1.0.1(1) or later; browser choices and YouTube in Chrome '
                  'need v1.0.1(5). Older Android builds keep their '
                  'previous behavior. Turning off Safe Browsing does not remove app blocks or pause/bedtime. '
                  'Trusted sites override website filtering; choose exceptions carefully.',
                  style: TextStyle(
                      color: AppColors.textSecondaryOf(context),
                      fontSize: 13),
                ),
              ),
            ],
          );
        },
      ),
      ),
    );
  }

  /// Description plus, while a risky setting is on, how long it has left.
  Widget _subtitle(String text, DateTime? until, {required bool relaxed}) {
    if (!relaxed) return Text(text);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(text),
      const SizedBox(height: 4),
      _endChip(until),
    ]);
  }

  Widget _endChip(DateTime? until) {
    final color = until == null ? AppColors.danger : AppColors.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(until == null ? Icons.all_inclusive_rounded : Icons.schedule_rounded, size: 13, color: color),
        const SizedBox(width: 4),
        Text(relaxationRemaining(until),
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  static IconData _relaxIcon(String key) => switch (key) {
        RelaxKey.safeBrowsingOff => Icons.gpp_bad_rounded,
        RelaxKey.youtubeInBrowser => Icons.smart_display_rounded,
        RelaxKey.incognito => Icons.visibility_off_rounded,
        RelaxKey.newBrowsers => Icons.new_releases_outlined,
        _ => Icons.public_rounded,
      };

  /// Everything risky that is on right now, each with a one-tap way back.
  Widget _activePanel(WebPolicy p, List<ActiveRelaxation> active, bool ready) {
    final secondary = AppColors.textSecondaryOf(context);
    final border = AppColors.borderOf(context);
    // The app theme makes buttons full width; these sit inside rows.
    const compact = Size(0, 40);
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: AppColors.warning.withValues(alpha: 0.45)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          color: AppColors.warning.withValues(alpha: 0.08),
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(children: [
            _icon(Icons.gpp_maybe_rounded, AppColors.warning),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Exceptions on', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                const SizedBox(height: 2),
                Text('These relax protection on every child device. Timed ones end automatically.',
                    style: TextStyle(color: secondary, fontSize: 13)),
              ]),
            ),
            const SizedBox(width: AppSpacing.sm),
            Container(
              constraints: const BoxConstraints(minWidth: 28),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.warning,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text('${active.length}', textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
            ),
          ]),
        ),
        Divider(height: 1, color: border),
        for (var i = 0; i < active.length; i++) ...[
          if (i > 0) Divider(height: 1, indent: 72, color: border),
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.md, 12, AppSpacing.sm, 12),
            child: Row(children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.surfaceMutedOf(context),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Icon(_relaxIcon(active[i].key), size: 20, color: secondary),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(active[i].label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                  const SizedBox(height: 4),
                  _endChip(active[i].until),
                ]),
              ),
              const SizedBox(width: AppSpacing.sm),
              TextButton(
                onPressed: ready ? () => _turnOff(p, active[i].key) : null,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.danger,
                  minimumSize: compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                child: const Text('Turn off', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ]),
          ),
        ],
        if (active.length > 1) ...[
          Divider(height: 1, color: border),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: OutlinedButton.icon(
              onPressed: ready ? () => _turnOffAll(p) : null,
              icon: const Icon(Icons.restart_alt_rounded),
              label: const Text('Turn off all exceptions'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.danger,
                side: BorderSide(color: AppColors.danger.withValues(alpha: 0.5)),
                minimumSize: const Size.fromHeight(44),
              ),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.xs, 0, AppSpacing.xs, AppSpacing.sm),
        child: Text(text, style: TextStyle(
          color: AppColors.textSecondaryOf(context),
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
        )),
      );

  Widget _browsersCard(WebPolicy p, bool ready, AsyncSnapshot<List<KnownBrowser>> snap) => Builder(
        builder: (context) {
          final found = snap.data ?? const <KnownBrowser>[];
          final chrome = found.firstWhere((b) => b.packageName == WebPolicy.chrome,
              orElse: () => const KnownBrowser(WebPolicy.chrome, 'Chrome', 0));
          final browsers = [chrome, ...found.where((b) => b.packageName != WebPolicy.chrome)];
          final blocked = browsers.where((b) => p.blocksBrowser(b.packageName)).length;
          final enabled = ready && !_saving;
          final secondary = AppColors.textSecondaryOf(context);
          return Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.md, AppSpacing.xs, 0),
                  child: Row(children: [
                    _icon(Icons.travel_explore_rounded, AppColors.primary),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('Browsers on Android',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                        const SizedBox(height: 2),
                        Text('Choose which browsers children can open.',
                            style: TextStyle(color: secondary, fontSize: 13)),
                      ]),
                    ),
                    PopupMenuButton<bool>(
                      enabled: enabled,
                      tooltip: 'Bulk actions',
                      icon: const Icon(Icons.more_vert_rounded),
                      onSelected: (allow) => _setAll(p, browsers, allow),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: true, child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.check_circle_outline_rounded, color: AppColors.success),
                          title: Text('Allow all browsers'),
                        )),
                        PopupMenuItem(value: false, child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.block_rounded, color: AppColors.danger),
                          title: Text('Block all browsers'),
                        )),
                      ],
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Row(children: [
                    Expanded(child: _stat('Allowed', browsers.length - blocked, AppColors.success,
                        Icons.check_circle_rounded)),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(child: _stat('Blocked', blocked, AppColors.danger, Icons.block_rounded)),
                  ]),
                ),
                if (snap.connectionState == ConnectionState.waiting && !snap.hasData)
                  const LinearProgressIndicator(minHeight: 2),
                Divider(height: 1, color: AppColors.borderOf(context)),
                if (snap.hasError)
                  ListTile(
                    leading: const Icon(Icons.error_outline_rounded, color: AppColors.warning),
                    title: const Text('Could not load browsers from devices'),
                    subtitle: Text('Only Chrome is shown until the list loads.',
                        style: TextStyle(color: secondary)),
                  ),
                for (var i = 0; i < browsers.length; i++) ...[
                  if (i > 0) Divider(height: 1, indent: 72, color: AppColors.borderOf(context)),
                  _browserRow(p, browsers[i], enabled),
                ],
                Container(
                  color: AppColors.surfaceMutedOf(context),
                  padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.sm, AppSpacing.sm, AppSpacing.sm),
                  child: Row(children: [
                    Icon(Icons.new_releases_outlined, size: 20, color: secondary),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('Block new browsers automatically',
                            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                        Text('Browsers found later stay blocked until you allow them.',
                            style: TextStyle(color: secondary, fontSize: 12)),
                        if (!p.otherBrowsersBlocked) _endChip(p.endOf(RelaxKey.newBrowsers)),
                      ]),
                    ),
                    Switch(
                      value: p.otherBrowsersBlocked,
                      onChanged: enabled ? (v) => _setNewBrowsersBlocked(p, v) : null,
                    ),
                  ]),
                ),
              ],
            ),
          );
        },
      );

  Widget _stat(String label, int count, Color color, IconData icon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: color.withValues(alpha: 0.18)),
        ),
        child: Row(children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: AppSpacing.sm),
          Text('$count', style: TextStyle(color: color, fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: AppColors.textSecondaryOf(context), fontWeight: FontWeight.w600)),
        ]),
      );

  Widget _browserRow(WebPolicy p, KnownBrowser b, bool enabled) {
    final allowed = !p.blocksBrowser(b.packageName);
    final secondary = AppColors.textSecondaryOf(context);
    final tint = AppColors.avatarFor(b.packageName);
    final isChrome = b.packageName == WebPolicy.chrome;
    return InkWell(
      onTap: enabled ? () => _setBrowserAllowed(p, b, !allowed) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.md, 12, AppSpacing.sm, 12),
        child: Row(children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Text(b.name.isEmpty ? '?' : b.name.characters.first.toUpperCase(),
                style: TextStyle(color: tint, fontWeight: FontWeight.w800, fontSize: 18)),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(child: Text(b.name, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
                if (isChrome) ...[
                  const SizedBox(width: AppSpacing.sm),
                  const StatusPill(label: 'Filtered', color: AppColors.info, icon: Icons.shield_rounded),
                ],
              ]),
              const SizedBox(height: 4),
              Row(children: [
                Icon(allowed ? Icons.check_circle_rounded : Icons.block_rounded, size: 14,
                    color: allowed ? AppColors.success : AppColors.danger),
                const SizedBox(width: 4),
                Text(allowed ? 'Allowed' : 'Blocked', style: TextStyle(
                  color: allowed ? AppColors.success : AppColors.danger,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                )),
                Flexible(child: Text(
                  [
                    if (b.deviceCount > 0) '${b.deviceCount} device${b.deviceCount == 1 ? '' : 's'}',
                    b.packageName,
                  ].map((s) => '  \u00b7  $s').join(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: secondary, fontSize: 12),
                )),
              ]),
              if (allowed && !isChrome)
                _endChip(p.allowedBrowsers.contains(b.packageName)
                    ? p.endOf(RelaxKey.browser(b.packageName))
                    : p.endOf(RelaxKey.newBrowsers)),
            ]),
          ),
          const SizedBox(width: AppSpacing.sm),
          Switch(
            value: allowed,
            onChanged: enabled ? (v) => _setBrowserAllowed(p, b, v) : null,
          ),
        ]),
      ),
    );
  }

  Widget _icon(IconData icon, Color color) => Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Icon(icon, color: color),
      );
}
