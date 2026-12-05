import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/db.dart';
import '../../data/family_repository.dart';
import '../../data/geofence_repository.dart';
import '../../data/location_repository.dart';
import '../../models/child.dart';
import '../../models/geofence.dart';
import '../../theme/tokens.dart';

/// Reported locations, location history, and geofenced places.
class LocationScreen extends StatefulWidget {
  const LocationScreen({super.key, this.childName, this.familyId, this.childId});

  final String? childName;
  final String? familyId;
  final String? childId;

  @override
  State<LocationScreen> createState() => _LocationScreenState();
}

class _LocationScreenState extends State<LocationScreen> {
  final _geofences = demoGeofences();

  bool get _live => widget.familyId != null && Db.ready;

  @override
  Widget build(BuildContext context) {
    final title = widget.childName == null
        ? 'Location'
        : 'Location \u00b7 ${widget.childName}';
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.md, AppSpacing.md, AppSpacing.md, 100),
        children: [
          if (_live)
            StreamBuilder<List<Child>>(
              stream: FamilyRepository.instance.watchScopedChildren(
                widget.familyId!,
              ),
              builder: (context, snap) {
                final kids = snap.data ?? const <Child>[];
                Widget locationCard([Child? child]) => LocationMapCard(
                      key: child == null ? null : ValueKey(child.id),
                      child: child,
                      loading: !snap.hasData &&
                          snap.connectionState == ConnectionState.waiting,
                      hasError: snap.hasError,
                      onRetry: () => setState(() {}),
                    );

                // Per-child view: that child's location + history.
                if (widget.childId != null) {
                  Child? c;
                  for (final k in kids) {
                    if (k.id == widget.childId) {
                      c = k;
                      break;
                    }
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      locationCard(c),
                      if (c != null && c.hasLocation) ...[
                        const SizedBox(height: AppSpacing.lg),
                        Text('Location history',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: AppSpacing.sm),
                        _HistoryList(familyId: widget.familyId!, childId: c.id),
                      ],
                    ],
                  );
                }

                // Common view: every child's location, no history.
                final located = kids.where((k) => k.hasLocation).toList();
                if (located.isEmpty) return locationCard();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in located) ...[
                      locationCard(c),
                      const SizedBox(height: AppSpacing.md),
                    ],
                  ],
                );
              },
            )
          else
            const LocationMapCard(),
          const SizedBox(height: AppSpacing.lg),
          Text('Places', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          if (_live)
            StreamBuilder<List<Geofence>>(
              stream: GeofenceRepository.instance.watch(widget.familyId!),
              builder: (context, snap) {
                final places = snap.data ?? const <Geofence>[];
                if (places.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.only(top: AppSpacing.sm),
                    child: Text('No places yet.',
                        style: TextStyle(color: AppColors.textMuted)),
                  );
                }
                return Column(
                  children: places
                      .map((g) => Padding(
                            padding:
                                const EdgeInsets.only(bottom: AppSpacing.sm),
                            child: _GeofenceCard(geofence: g),
                          ))
                      .toList(),
                );
              },
            )
          else
            ..._geofences.map((g) => Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: _GeofenceCard(geofence: g),
                )),
        ],
      ),
    );
  }
}

class LocationMapCard extends StatefulWidget {
  const LocationMapCard({
    super.key,
    this.child,
    this.loading = false,
    this.hasError = false,
    this.onRetry,
    this.tileProvider,
  });

  final Child? child;
  final bool loading;
  final bool hasError;
  final VoidCallback? onRetry;
  final TileProvider? tileProvider;

  @override
  State<LocationMapCard> createState() => _LocationMapCardState();
}

class _LocationMapCardState extends State<LocationMapCard> {
  bool _expanded = false;

  Future<void> _openInMaps(Child child) async {
    final uri = Uri.parse(
        'https://www.google.com/maps/search/?api=1&query=${child.lat},${child.lng}');
    bool opened;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open Maps. Please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.child;
    final hasLoc = c != null &&
        c.hasLocation &&
        c.lat!.isFinite &&
        c.lng!.isFinite &&
        c.lat!.abs() <= 90 &&
        c.lng!.abs() <= 180;
    if (!hasLoc) {
      return Card(
        clipBehavior: Clip.antiAlias,
        child: CustomPaint(
          painter: _GridPainter(),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 240),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.loading && !widget.hasError)
                      const CircularProgressIndicator()
                    else
                      Icon(
                        widget.hasError
                            ? Icons.cloud_off_rounded
                            : Icons.location_searching_rounded,
                        color: AppColors.textSecondaryOf(context),
                        size: 40,
                      ),
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      widget.hasError
                          ? 'Could not load location'
                          : widget.loading
                              ? 'Loading reported location\u2026'
                              : 'Waiting for device location\u2026',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      widget.hasError
                          ? 'Check your connection, then try again.'
                          : 'A map will appear when a position is reported.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: AppColors.textSecondaryOf(context)),
                    ),
                    if (widget.hasError && widget.onRetry != null)
                      TextButton.icon(
                        onPressed: widget.onRetry,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Retry'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: c.avatarColor,
                  child: Text(c.initials,
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall),
                      Text('Last reported location',
                          style: TextStyle(
                              color: AppColors.textSecondaryOf(context),
                              fontSize: 12)),
                    ],
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: _expanded ? 'Collapse map' : 'Expand map',
                  onPressed: () => setState(() => _expanded = !_expanded),
                  icon: Icon(_expanded
                      ? Icons.unfold_less_rounded
                      : Icons.unfold_more_rounded),
                ),
              ],
            ),
          ),
          if (widget.hasError)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm, 0, AppSpacing.sm, AppSpacing.sm),
              child: _MapStatusBanner(
                message: 'Could not refresh location. Showing the last report.',
                onRetry: widget.onRetry,
              ),
            ),
          SizedBox(
            height: _expanded
                ? (MediaQuery.sizeOf(context).height * 0.72)
                    .clamp(420.0, 720.0)
                    .toDouble()
                : 300,
            child: _MapThumb(
              lat: c.lat!,
              lng: c.lng!,
              accuracy: c.locationAccuracy,
              markerColor: c.avatarColor,
              markerInitials: c.initials,
              tileProvider: widget.tileProvider,
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        c.address != null && c.address!.trim().isNotEmpty
                            ? c.address!
                            : '${c.lat!.toStringAsFixed(5)}, ${c.lng!.toStringAsFixed(5)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: AppColors.textPrimaryOf(context),
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                            height: 1.3),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    IconButton.filledTonal(
                      tooltip: 'Open in Maps',
                      onPressed: () => _openInMaps(c),
                      icon: const Icon(Icons.directions_rounded, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                LocationReportStatus(
                  reportedAt: c.locationUpdatedAt,
                  accuracy: c.locationAccuracy,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

({String label, bool isStale}) locationFreshness(
  DateTime? reportedAt, {
  required DateTime now,
}) {
  if (reportedAt == null) {
    return (label: 'Report time unavailable', isStale: true);
  }
  final age = now.difference(reportedAt);
  if (age.isNegative) {
    return (label: 'Report time is ahead of this device', isStale: true);
  }
  final isStale = age >= const Duration(minutes: 15);
  final ago = age.inMinutes < 1
      ? 'just now'
      : age.inMinutes < 60
          ? '${age.inMinutes} min ago'
          : age.inHours < 24
              ? '${age.inHours} h ago'
              : '${age.inDays} d ago';
  return (
    label: '${isStale ? 'Older report' : 'Reported'} \u00b7 $ago',
    isStale: isStale,
  );
}

class LocationReportStatus extends StatefulWidget {
  const LocationReportStatus({
    super.key,
    required this.reportedAt,
    this.accuracy,
    this.clock,
  });

  final DateTime? reportedAt;
  final double? accuracy;
  final DateTime Function()? clock;

  @override
  State<LocationReportStatus> createState() => _LocationReportStatusState();
}

class _LocationReportStatusState extends State<LocationReportStatus>
    with WidgetsBindingObserver {
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) setState(() {});
  }

  @override
  void dispose() {
    _ticker.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final freshness = locationFreshness(
      widget.reportedAt,
      now: (widget.clock ?? DateTime.now)(),
    );
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cautionColor = Color.lerp(
        AppColors.warning, isDark ? Colors.white : Colors.black, 0.25)!;
    final accuracy = widget.accuracy;
    final hasAccuracy = accuracy != null && accuracy.isFinite && accuracy > 0;
    final local = widget.reportedAt?.toLocal();
    final l10n = MaterialLocalizations.of(context);
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        Tooltip(
          message: local == null
              ? 'The device did not report a location time.'
              : '${l10n.formatFullDate(local)} \u00b7 '
                  '${l10n.formatTimeOfDay(TimeOfDay.fromDateTime(local))}',
          child: _LocationPill(
            icon: freshness.isStale
                ? Icons.history_rounded
                : Icons.schedule_rounded,
            label: freshness.label,
            color: freshness.isStale
                ? cautionColor
                : AppColors.textSecondaryOf(context),
          ),
        ),
        _LocationPill(
          icon: Icons.gps_fixed_rounded,
          label: hasAccuracy
              ? 'Accuracy \u00b1${accuracy.ceil()} m'
              : 'Accuracy unavailable',
          color: AppColors.textSecondaryOf(context),
        ),
      ],
    );
  }
}

class _LocationPill extends StatelessWidget {
  const _LocationPill({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        border: Border.all(color: color.withValues(alpha: 0.2)),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Flexible(
            child: Text(label,
                style: TextStyle(
                    color: color, fontSize: 11.5, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

class _MapStatusBanner extends StatelessWidget {
  const _MapStatusBanner({
    required this.message,
    this.loading = false,
    this.onRetry,
  });

  final String message;
  final bool loading;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surfaceOf(context),
      elevation: 2,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (loading)
                  const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(Icons.cloud_off_rounded,
                      size: 18, color: AppColors.textSecondaryOf(context)),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(message,
                      style: TextStyle(
                          color: AppColors.textPrimaryOf(context), fontSize: 12)),
                ),
              ],
            ),
            if (onRetry != null)
              TextButton.icon(
                style: TextButton.styleFrom(
                    foregroundColor: AppColors.textPrimaryOf(context)),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
          ],
        ),
      ),
    );
  }
}

/// An interactive map centred on the reported position.
class _MapThumb extends StatefulWidget {
  const _MapThumb({
    required this.lat,
    required this.lng,
    this.accuracy,
    this.markerColor = AppColors.primary,
    this.markerInitials = '',
    this.tileProvider,
  });

  final double lat;
  final double lng;
  final double? accuracy;
  final Color markerColor;
  final String markerInitials;
  final TileProvider? tileProvider;

  @override
  State<_MapThumb> createState() => _MapThumbState();
}

class _MapThumbState extends State<_MapThumb> {
  final _controller = MapController();
  final _tileReset = StreamController<void>.broadcast();
  final _tiles = <Object, TileImage>{};
  late final TileProvider _tileProvider;
  bool _ready = false;
  bool _loadingTiles = true;
  bool _tileError = false;
  bool _statusQueued = false;
  bool _disposing = false;
  double _zoom = 16;

  @override
  void initState() {
    super.initState();
    _tileProvider = widget.tileProvider ?? NetworkTileProvider();
  }

  @override
  void didUpdateWidget(_MapThumb old) {
    super.didUpdateWidget(old);
    if (old.lat != widget.lat || old.lng != widget.lng) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_ready) return;
        _controller.move(LatLng(widget.lat, widget.lng), _controller.camera.zoom);
      });
    }
  }

  @override
  void dispose() {
    _disposing = true;
    unawaited(_tileReset.close());
    _controller.dispose();
    super.dispose();
  }

  void _trackTile(Object key, TileImage? tile) {
    if (_disposing) return;
    if (tile == null) {
      _tiles.remove(key);
    } else {
      _tiles[key] = tile;
    }
    if (_statusQueued) return;
    _statusQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _statusQueued = false;
      if (!mounted) return;
      final active = _tiles.values
          .where((image) => !image.cancelLoading.isCompleted)
          .toList();
      final loading =
          active.isEmpty || active.any((image) => image.loadFinishedAt == null);
      final error = active.any((image) => image.loadError);
      if (loading == _loadingTiles && error == _tileError) return;
      setState(() {
        _loadingTiles = loading;
        _tileError = error;
      });
    });
  }

  void _retryTiles() {
    setState(() {
      _loadingTiles = true;
      _tileError = false;
    });
    _tileReset.add(null);
  }

  void _zoomBy(double delta) {
    if (!_ready) return;
    final camera = _controller.camera;
    _controller.move(camera.center, (camera.zoom + delta).clamp(2.0, 17.0));
  }

  // Invert the raster and rotate its hue, without filtering pins or controls.
  static const _darkBasemapFilter = ColorFilter.matrix(<double>[
    0.574, -1.430, -0.144, 0, 255,
    -0.426, -0.430, -0.144, 0, 255,
    -0.426, -1.430, 0.856, 0, 255,
    0, 0, 0, 1, 0,
  ]);

  Widget _basemap(BuildContext context, bool isDark) {
    final tiles = TileLayer(
      urlTemplate:
          'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}',
      // Keep Esri requests at z17 or below, including on high-density screens.
      maxNativeZoom: 17,
      retinaMode: false,
      userAgentPackageName: 'com.guardnest.guardnest_parent',
      tileProvider: _tileProvider,
      reset: _tileReset.stream,
      evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
      tileBuilder: (context, tileWidget, tile) => _MapTileProbe(
        tile: tile,
        onChanged: _trackTile,
        child: tileWidget,
      ),
    );
    // Keep the layer mounted so theme changes do not dispose its provider.
    return ColorFiltered(
      colorFilter: isDark
          ? _darkBasemapFilter
          : const ColorFilter.mode(Colors.white, BlendMode.modulate),
      child: tiles,
    );
  }

  @override
  Widget build(BuildContext context) {
    final here = LatLng(widget.lat, widget.lng);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accuracy = widget.accuracy;
    final ringColor = isDark
        ? Color.lerp(widget.markerColor, Colors.white, 0.45)!
        : widget.markerColor;
    return Stack(
      fit: StackFit.expand,
      children: [
        FlutterMap(
          mapController: _controller,
          options: MapOptions(
            initialCenter: here,
            initialZoom: 16,
            minZoom: 2,
            maxZoom: 17,
            backgroundColor: AppColors.surfaceMutedOf(context),
            keepAlive: true,
            onMapReady: () => setState(() => _ready = true),
            onPositionChanged: (camera, _) {
              if (_zoom != camera.zoom) setState(() => _zoom = camera.zoom);
            },
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.pinchZoom |
                  InteractiveFlag.drag |
                  InteractiveFlag.doubleTapZoom,
            ),
          ),
          children: [
            _basemap(context, isDark),
            if (accuracy != null && accuracy.isFinite && accuracy > 0)
              CircleLayer(
                circles: [
                  CircleMarker(
                    point: here,
                    radius: accuracy,
                    useRadiusInMeter: true,
                    color: ringColor.withValues(alpha: 0.15),
                    borderColor: ringColor.withValues(alpha: 0.7),
                    borderStrokeWidth: 1.5,
                  ),
                ],
              ),
            MarkerLayer(
              markers: [
                Marker(
                  point: here,
                  width: 44,
                  height: 54,
                  alignment: Alignment.topCenter,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: widget.markerColor,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x40000000),
                              blurRadius: 6,
                              offset: Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Text(
                          widget.markerInitials,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      CustomPaint(
                        size: const Size(12, 8),
                        painter: _PinTipPainter(widget.markerColor),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            RichAttributionWidget(
              alignment: AttributionAlignment.bottomLeft,
              popupBackgroundColor: AppColors.surfaceOf(context),
              openButton: (context, open) => IconButton.filledTonal(
                tooltip: 'Map attribution',
                onPressed: open,
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.surfaceOf(context),
                  foregroundColor: AppColors.textPrimaryOf(context),
                ),
                icon: const Icon(Icons.info_outline_rounded),
              ),
              closeButton: (context, close) => IconButton.filledTonal(
                tooltip: 'Close map attribution',
                onPressed: close,
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.surfaceOf(context),
                  foregroundColor: AppColors.textPrimaryOf(context),
                ),
                icon: const Icon(Icons.close_rounded),
              ),
              attributions: const [
                TextSourceAttribution('Esri, HERE, Garmin'),
                TextSourceAttribution('OpenStreetMap contributors'),
              ],
            ),
          ],
        ),
        Positioned(
          top: AppSpacing.sm,
          right: AppSpacing.sm,
          child: Material(
            color: AppColors.surfaceOf(context),
            borderRadius: BorderRadius.circular(AppRadius.md),
            clipBehavior: Clip.antiAlias,
            elevation: 2,
            child: SizedBox(
              width: 48,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Zoom in',
                    onPressed: _ready && _zoom < 17 ? () => _zoomBy(1) : null,
                    color: AppColors.textPrimaryOf(context),
                    icon: const Icon(Icons.add_rounded),
                  ),
                  const Divider(height: 1, indent: 8, endIndent: 8),
                  IconButton(
                    tooltip: 'Zoom out',
                    onPressed: _ready && _zoom > 2 ? () => _zoomBy(-1) : null,
                    color: AppColors.textPrimaryOf(context),
                    icon: const Icon(Icons.remove_rounded),
                  ),
                  const Divider(height: 1, indent: 8, endIndent: 8),
                  IconButton(
                    tooltip: 'Recenter on reported location',
                    onPressed: _ready ? () => _controller.move(here, 16) : null,
                    color: AppColors.textPrimaryOf(context),
                    icon: const Icon(Icons.my_location_rounded, size: 20),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_loadingTiles || _tileError)
          Positioned(
            top: AppSpacing.sm,
            left: AppSpacing.sm,
            right: 72,
            child: _MapStatusBanner(
              message: _tileError
                  ? 'Some map tiles could not load. Check your connection.'
                  : 'Loading map\u2026',
              loading: !_tileError,
              onRetry: _tileError ? _retryTiles : null,
            ),
          ),
      ],
    );
  }
}

class _MapTileProbe extends StatefulWidget {
  const _MapTileProbe({
    required this.tile,
    required this.onChanged,
    required this.child,
  });

  final TileImage tile;
  final void Function(Object key, TileImage? tile) onChanged;
  final Widget child;

  @override
  State<_MapTileProbe> createState() => _MapTileProbeState();
}

class _MapTileProbeState extends State<_MapTileProbe> {
  @override
  void initState() {
    super.initState();
    widget.onChanged(this, widget.tile);
  }

  @override
  void didUpdateWidget(_MapTileProbe oldWidget) {
    super.didUpdateWidget(oldWidget);
    widget.onChanged(this, widget.tile);
  }

  @override
  void dispose() {
    widget.onChanged(this, null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _PinTipPainter extends CustomPainter {
  _PinTipPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // latlong2 exports its own Path type, so the dart:ui one needs the prefix.
    final path = ui.Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PinTipPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.primary.withValues(alpha: 0.08)
      ..strokeWidth = 1;
    const step = 28.0;
    for (double x = 0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _GeofenceCard extends StatelessWidget {
  const _GeofenceCard({required this.geofence});
  final Geofence geofence;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: geofence.color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Icon(geofence.icon, color: geofence.color),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(geofence.name,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(
                    '${geofence.address} \u00b7 ${geofence.radiusMeters}m',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: AppColors.textMuted),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
          ],
        ),
      ),
    );
  }
}

class _HistoryList extends StatelessWidget {
  const _HistoryList({required this.familyId, required this.childId});
  final String familyId;
  final String childId;

  /// Bucket labels in display order; a point falls in the first that matches.
  static String _bucketOf(DateTime? t) {
    if (t == null) return 'Earlier';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final that = DateTime(t.year, t.month, t.day);
    final days = today.difference(that).inDays;
    if (days <= 0) return 'Today';
    if (days == 1) return 'Yesterday';
    if (days < 7) return 'This week';
    if (days < 31) return 'This month';
    return 'Earlier';
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<LocationPoint>>(
      stream: LocationRepository.instance.watchHistory(familyId, childId),
      builder: (context, snap) {
        final points = snap.data ?? const <LocationPoint>[];
        if (points.isEmpty) {
          return const Card(
            child: Padding(
              padding: EdgeInsets.all(AppSpacing.md),
              child: Text('No history yet.',
                  style: TextStyle(color: AppColors.textMuted)),
            ),
          );
        }

        // Keep the repository's newest-first order within each date bucket.
        final sections = <Widget>[];
        String? bucket;
        var group = <LocationPoint>[];
        void flush() {
          final label = bucket;
          if (label == null || group.isEmpty) return;
          sections
            ..add(_HistorySectionHeader(label: label, count: group.length))
            ..add(Card(
              margin: const EdgeInsets.only(bottom: AppSpacing.md),
              child: Column(
                children: [
                  for (var i = 0; i < group.length; i++) ...[
                    if (i > 0) const Divider(height: 1, indent: 56),
                    _HistoryTile(point: group[i]),
                  ],
                ],
              ),
            ));
          group = <LocationPoint>[];
        }

        for (final p in points) {
          final b = _bucketOf(p.at);
          if (b != bucket) {
            flush();
            bucket = b;
          }
          group.add(p);
        }
        flush();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: sections,
        );
      },
    );
  }
}

class _HistorySectionHeader extends StatelessWidget {
  const _HistorySectionHeader({required this.label, required this.count});
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.xs, 0, AppSpacing.xs, AppSpacing.sm),
      child: Row(
        children: [
          Text(
            label.toUpperCase(),
            style: TextStyle(
              color: AppColors.textSecondaryOf(context),
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
              child: Container(height: 1, color: AppColors.borderOf(context))),
          const SizedBox(width: AppSpacing.sm),
          Text(
            '$count',
            style: const TextStyle(
              color: AppColors.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.point});
  final LocationPoint point;

  /// Show the clock time, plus the date for entries older than yesterday.
  static String _when(DateTime? t) {
    if (t == null) return '';
    final now = DateTime.now();
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final ampm = t.hour < 12 ? 'AM' : 'PM';
    final time = '$h:${t.minute.toString().padLeft(2, '0')} $ampm';
    final today = DateTime(now.year, now.month, now.day);
    final that = DateTime(t.year, t.month, t.day);
    if (today.difference(that).inDays <= 1) return time;
    return '${t.day}/${t.month} $time';
  }

  @override
  Widget build(BuildContext context) {
    final title = (point.address != null && point.address!.isNotEmpty)
        ? point.address!
        : '${point.lat.toStringAsFixed(5)}, ${point.lng.toStringAsFixed(5)}';
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md, vertical: AppSpacing.xs),
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: const Icon(Icons.location_on_rounded,
            color: AppColors.primary, size: 20),
      ),
      title: Text(title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
      subtitle: Text(_when(point.at)),
    );
  }
}
