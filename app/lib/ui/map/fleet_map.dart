import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../state/models.dart';
import 'apple_fleet_map.dart';
import 'web_fleet_map_stub.dart' if (dart.library.js_interop) 'web_fleet_map.dart';

/// The map, per surface:
///  - iPhone → Apple Maps (MapKit)
///  - web → MapLibre GL JS + OpenFreeMap, loaded only in the web build
///  - Android → deferred (placeholder)
/// The car (AAOS) has its own MapLibre renderer.
class FleetMap extends StatefulWidget {
  const FleetMap({
    super.key,
    required this.pins,
    required this.places,
    this.onPinTap,
    this.onLongPress,
    this.bottomPadding = 0,
  });

  final List<Pin> pins;
  final List<Place> places;
  final void Function(String pinId)? onPinTap;
  final void Function(GeoPoint at)? onLongPress;

  /// Height of the people sheet covering the bottom of the map.
  final double bottomPadding;

  @override
  State<FleetMap> createState() => FleetMapState();
}

/// What the home screen can ask any map implementation to do.
abstract class FleetMapHandle {
  Future<void> fitAll();
  void follow(String pinId);
  GeoPoint? center();
}

class FleetMapState extends State<FleetMap> implements FleetMapHandle {
  final _inner = GlobalKey();

  FleetMapHandle? get _impl => _inner.currentState as FleetMapHandle?;

  @override
  Future<void> fitAll() async => _impl?.fitAll();

  @override
  void follow(String pinId) => _impl?.follow(pinId);

  @override
  GeoPoint? center() => _impl?.center();

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return WebFleetMap(key: _inner, config: widget);
    if (defaultTargetPlatform == TargetPlatform.iOS) return AppleFleetMap(key: _inner, config: widget);
    return _NoMap(key: _inner);
  }
}

/// Shown where there's no map yet (Android): the people sheet still lists everyone.
class _NoMap extends StatefulWidget {
  const _NoMap({super.key});
  @override
  State<_NoMap> createState() => _NoMapState();
}

class _NoMapState extends State<_NoMap> implements FleetMapHandle {
  @override
  Future<void> fitAll() async {}
  @override
  void follow(String pinId) {}
  @override
  GeoPoint? center() => null;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surfaceContainer,
      child: Align(
        alignment: const Alignment(0, -0.45),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.map_outlined, size: 48, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('The map is on iPhone and the web for now',
                style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
            const SizedBox(height: 4),
            Text('You can still add cars, manage circles and see everyone\'s status below.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                textAlign: TextAlign.center),
          ]),
        ),
      ),
    );
  }
}

/// Default camera before any pin has a fix (Detroit).
const kDefaultCenter = GeoPoint(42.3314, -83.0458);
const kDefaultZoom = 9.0;
const kFollowZoom = 15.5;

/// Top inset for the switcher row and banner over the map.
const kTopOverlay = 140.0;

/// Center and zoom that fit [points] inside [size] minus the given insets
/// (Web Mercator, 256-px tiles — the zoom scale apple_maps_flutter uses).
({GeoPoint center, double zoom}) fitCamera(
  List<GeoPoint> points,
  Size size, {
  double top = kTopOverlay,
  double bottom = 0,
  double side = 48,
  double maxZoom = 16,
}) {
  double x(double lng) => (lng + 180) / 360;
  double y(double lat) {
    final s = math.sin(lat * math.pi / 180).clamp(-0.9999, 0.9999);
    return 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
  }

  double lngOf(double x) => x * 360 - 180;
  double latOf(double y) => 90 - 360 * math.atan(math.exp((y - 0.5) * 2 * math.pi)) / math.pi;

  final xs = points.map((p) => x(p.lng)).toList();
  final ys = points.map((p) => y(p.lat)).toList();
  final minX = xs.reduce(math.min), maxX = xs.reduce(math.max);
  final minY = ys.reduce(math.min), maxY = ys.reduce(math.max);

  final availW = math.max(64.0, size.width - side * 2);
  final availH = math.max(64.0, size.height - top - bottom - 48);
  final spanX = math.max(maxX - minX, 1e-9), spanY = math.max(maxY - minY, 1e-9);
  final zoom = math.min(maxZoom, math.min(math.log(availW / (spanX * 256)) / math.ln2, math.log(availH / (spanY * 256)) / math.ln2));

  // Shift the camera so the points sit centered in the area the sheet doesn't cover.
  final worldPx = 256 * math.pow(2, zoom);
  final cx = (minX + maxX) / 2;
  final cy = (minY + maxY) / 2 + ((bottom - top) / 2) / worldPx;
  return (center: GeoPoint(latOf(cy), lngOf(cx)), zoom: zoom);
}
