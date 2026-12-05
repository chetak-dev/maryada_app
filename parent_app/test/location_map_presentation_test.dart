import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/models/child.dart';
import 'package:guardnest_parent/screens/location/location_screen.dart';
import 'package:latlong2/latlong.dart';

class _TestTileCompleter extends ImageStreamCompleter {
  void succeed(ui.Image image) {
    if (hasListeners) setImage(ImageInfo(image: image.clone()));
  }

  void fail() {
    if (!hasListeners) return;
    reportError(
      exception: StateError('Test tile unavailable'),
      context: ErrorDescription('loading an in-memory test tile'),
      silent: true,
    );
  }
}

class _TestTileImage extends ImageProvider<_TestTileImage> {
  final completer = _TestTileCompleter();

  @override
  Future<_TestTileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          _TestTileImage key, ImageDecoderCallback decode) =>
      completer;
}

class _TestTileProvider extends TileProvider {
  final images = <_TestTileImage>[];
  final coordinates = <TileCoordinates>[];
  int disposals = 0;

  @override
  ImageProvider getImage(TileCoordinates coordinate, TileLayer options) {
    coordinates.add(coordinate);
    final image = _TestTileImage();
    images.add(image);
    return image;
  }

  void succeed() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.grey, BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(1, 1);
    for (final pending in images) {
      pending.completer.succeed(image);
    }
    image.dispose();
    picture.dispose();
  }

  void fail() {
    for (final pending in images) {
      pending.completer.fail();
    }
  }

  @override
  void dispose() => disposals++;
}

Child _child({double? lat = 18.52, double? lng = 73.85}) => Child(
      id: 'test-child',
      name: 'Riya',
      deviceModel: 'Test device',
      avatarColor: Colors.indigo,
      status: ChildStatus.online,
      lat: lat,
      lng: lng,
      locationAccuracy: 12,
      locationUpdatedAt: DateTime(2026, 9, 21, 10),
      address: 'Reported address',
    );

Widget _host(Widget child, {Brightness brightness = Brightness.light}) {
  return MaterialApp(
    theme: ThemeData(brightness: brightness, useMaterial3: true),
    home: Scaffold(
      body: SingleChildScrollView(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 360, child: child),
        ),
      ),
    ),
  );
}

Future<void> _pumpMap(
  WidgetTester tester,
  _TestTileProvider provider, {
  Child? child,
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(_host(
    LocationMapCard(child: child ?? _child(), tileProvider: provider),
    brightness: brightness,
  ));
  await tester.pump();
}

Future<void> _flushMap(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void _cleanUp(WidgetTester tester) {
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });
}

void main() {
  final now = DateTime(2026, 9, 21, 12);

  test('location age distinguishes recent, old, missing and future reports', () {
    expect(locationFreshness(now, now: now),
        (label: 'Reported \u00b7 just now', isStale: false));
    expect(
      locationFreshness(
          now.subtract(const Duration(minutes: 14, seconds: 59)),
          now: now),
      (label: 'Reported \u00b7 14 min ago', isStale: false),
    );
    expect(
      locationFreshness(now.subtract(const Duration(minutes: 15)), now: now),
      (label: 'Older report \u00b7 15 min ago', isStale: true),
    );
    expect(
      locationFreshness(now.subtract(const Duration(days: 2)), now: now),
      (label: 'Older report \u00b7 2 d ago', isStale: true),
    );
    expect(locationFreshness(null, now: now),
        (label: 'Report time unavailable', isStale: true));
    expect(
      locationFreshness(now.add(const Duration(minutes: 1)), now: now),
      (label: 'Report time is ahead of this device', isStale: true),
    );
  });

  testWidgets('freshness ages without a new device report', (tester) async {
    _cleanUp(tester);
    var clock = now.add(const Duration(minutes: 14, seconds: 59));
    await tester.pumpWidget(_host(LocationReportStatus(
      reportedAt: now,
      accuracy: 11.2,
      clock: () => clock,
    )));

    expect(find.text('Reported \u00b7 14 min ago'), findsOneWidget);
    expect(find.text('Accuracy \u00b112 m'), findsOneWidget);
    clock = clock.add(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('Older report \u00b7 15 min ago'), findsOneWidget);
    expect(find.textContaining('just now'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing or invalid accuracy is not presented as precision',
      (tester) async {
    _cleanUp(tester);
    for (final accuracy in <double?>[null, 0, -5, double.nan, double.infinity]) {
      await tester.pumpWidget(_host(
        LocationReportStatus(reportedAt: null, accuracy: accuracy),
        brightness: Brightness.dark,
      ));
      expect(find.text('Report time unavailable'), findsOneWidget);
      expect(find.text('Accuracy unavailable'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('loading, no report and retry states need no Firebase or tiles',
      (tester) async {
    _cleanUp(tester);
    await tester.pumpWidget(_host(const LocationMapCard(loading: true)));
    expect(find.text('Loading reported location\u2026'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(FlutterMap), findsNothing);

    await tester.pumpWidget(_host(const LocationMapCard()));
    expect(find.text('Waiting for device location\u2026'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    var retries = 0;
    await tester.pumpWidget(_host(LocationMapCard(
      hasError: true,
      onRetry: () => retries++,
    )));
    expect(find.text('Could not load location'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(retries, 1);
    expect(find.byType(FlutterMap), findsNothing);
  });

  testWidgets('Esri settings, controls and expansion preserve the same map',
      (tester) async {
    _cleanUp(tester);
    final provider = _TestTileProvider();
    await _pumpMap(tester, provider);
    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    final controller = map.mapController!;
    final layer = tester.widget<TileLayer>(find.byType(TileLayer));
    expect(layer.urlTemplate,
        'https://server.arcgisonline.com/ArcGIS/rest/services/World_Street_Map/MapServer/tile/{z}/{y}/{x}');
    expect(layer.maxNativeZoom, 17);
    expect(layer.resolvedRetinaMode, RetinaMode.disabled);
    expect(map.options.maxZoom, 17);
    expect(find.text('Last reported location'), findsOneWidget);

    await tester.tap(find.byTooltip('Zoom in'));
    await _flushMap(tester);
    expect(controller.camera.zoom, 17);
    expect(
        tester.widget<IconButton>(find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == 'Zoom in',
        )).onPressed,
        isNull);
    expect(provider.coordinates.every((coordinate) => coordinate.z <= 17),
        isTrue);

    await tester.tap(find.byTooltip('Zoom out'));
    await _flushMap(tester);
    expect(controller.camera.zoom, 16);

    final height = tester.getSize(find.byType(FlutterMap)).height;
    await tester.tap(find.byTooltip('Expand map'));
    await _flushMap(tester);
    expect(tester.getSize(find.byType(FlutterMap)).height, greaterThan(height));
    expect(tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController,
        same(controller));
    expect(find.byTooltip('Collapse map'), findsOneWidget);
    await tester.tap(find.byTooltip('Collapse map'));
    await _flushMap(tester);
    expect(tester.getSize(find.byType(FlutterMap)).height, height);

    controller.move(const LatLng(18.6, 73.9), 13);
    await _flushMap(tester);
    await tester.tap(find.byTooltip('Recenter on reported location'));
    await _flushMap(tester);
    expect(controller.camera.center.latitude, closeTo(18.52, 0.00001));
    expect(controller.camera.center.longitude, closeTo(73.85, 0.00001));
    expect(controller.camera.zoom, 16);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tile failure can retry without losing the reported marker',
      (tester) async {
    _cleanUp(tester);
    final provider = _TestTileProvider();
    await _pumpMap(tester, provider);
    expect(find.text('Loading map\u2026'), findsOneWidget);
    provider.fail();
    await _flushMap(tester);
    expect(find.text('Some map tiles could not load. Check your connection.'),
        findsOneWidget);
    expect(find.byType(MarkerLayer), findsOneWidget);
    expect(find.text('Reported address'), findsOneWidget);

    final attempts = provider.coordinates.length;
    await tester.tap(find.text('Retry'));
    await _flushMap(tester);
    expect(provider.coordinates.length, greaterThan(attempts));
    provider.succeed();
    await _flushMap(tester);
    expect(find.text('Loading map\u2026'), findsNothing);
    expect(find.text('Some map tiles could not load. Check your connection.'),
        findsNothing);
    expect(provider.disposals, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark mode keeps attribution, controls and report updates usable',
      (tester) async {
    _cleanUp(tester);
    final provider = _TestTileProvider();
    await _pumpMap(tester, provider, brightness: Brightness.dark);
    provider.succeed();
    await _flushMap(tester);
    final controller =
        tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
    final filter = find.ancestor(
        of: find.byType(TileLayer), matching: find.byType(ColorFiltered));
    expect(filter, findsOneWidget);
    expect(
        find.ancestor(
            of: find.byType(MarkerLayer), matching: find.byType(ColorFiltered)),
        findsNothing);

    await tester.tap(find.byTooltip('Map attribution'));
    await _flushMap(tester);
    expect(find.text('\u00a9 Esri, HERE, Garmin'), findsOneWidget);
    expect(find.text('\u00a9 OpenStreetMap contributors'), findsOneWidget);

    await _pumpMap(tester, provider, child: _child(lat: 18.54, lng: 73.87));
    await _flushMap(tester);
    expect(provider.disposals, 0);
    expect(tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController,
        same(controller));
    expect(controller.camera.center.latitude, closeTo(18.54, 0.00001));
    expect(controller.camera.center.longitude, closeTo(73.87, 0.00001));
    final pin = tester.widget<MarkerLayer>(find.byType(MarkerLayer));
    expect(pin.markers.single.point.latitude, 18.54);
    expect(pin.markers.single.point.longitude, 73.87);
    expect(tester.takeException(), isNull);
  });
}