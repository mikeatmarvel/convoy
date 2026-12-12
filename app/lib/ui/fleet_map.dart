import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../state/models.dart';
import 'theme.dart';

/// MapLibre map (open source, same OpenFreeMap tiles as the car) showing people, cars and places.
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
  final void Function(LatLng latLng)? onLongPress;
  final double bottomPadding;

  @override
  State<FleetMap> createState() => FleetMapState();
}

class FleetMapState extends State<FleetMap> {
  static const _lightStyle = 'https://tiles.openfreemap.org/styles/liberty';
  static const _darkStyle = 'https://tiles.openfreemap.org/styles/dark';

  MapLibreMapController? _c;
  bool _styleReady = false;
  bool _fitted = false;
  String? _followId;

  @override
  void didUpdateWidget(covariant FleetMap old) {
    super.didUpdateWidget(old);
    _push();
  }

  Future<void> _onStyleLoaded() async {
    final c = _c!;
    final t = ConvoyColors.of(context);
    String hex(Color x) => PinColors.hex(x);
    await c.addGeoJsonSource('places', _empty);
    await c.addFillLayer('places', 'places-fill', FillLayerProperties(fillColor: hex(t.place), fillOpacity: 0.15));
    await c.addLineLayer('places', 'places-line', LineLayerProperties(lineColor: hex(t.place), lineWidth: 2));
    await c.addGeoJsonSource('place-labels', _empty);
    await c.addSymbolLayer('place-labels', 'place-labels', SymbolLayerProperties(
      textField: [Expressions.get, 'name'],
      textFont: ['Noto Sans Bold'],
      textSize: 12,
      textColor: hex(t.placeInk),
      textHaloColor: hex(t.surface),
      textHaloWidth: 1.5,
    ));

    await c.addGeoJsonSource('pins', _empty);
    // me = purple, people = blue, cars = amber (green while driving)
    final color = [
      'case',
      ['get', 'me'], hex(PinColors.me),
      ['==', ['get', 'kind'], 'person'], hex(PinColors.person),
      ['get', 'moving'], hex(PinColors.carMoving),
      hex(PinColors.carParked),
    ];
    // Parked amber takes ink initials; white fails there (2.2:1).
    final initialColor = [
      'case',
      ['all', ['==', ['get', 'kind'], 'car'], ['!', ['get', 'moving']]], hex(PinColors.on(PinColors.carParked)),
      '#FFFFFF',
    ];
    await c.addCircleLayer('pins', 'pins-halo', CircleLayerProperties(circleRadius: 20, circleColor: color, circleOpacity: 0.22));
    await c.addCircleLayer('pins', 'pins-dot', CircleLayerProperties(
      circleRadius: 11, circleColor: color, circleStrokeColor: hex(PinColors.ring), circleStrokeWidth: 3,
    ));
    await c.addSymbolLayer('pins', 'pins-initial', SymbolLayerProperties(
      textField: [Expressions.get, 'initial'],
      textFont: ['Noto Sans Bold'],
      textSize: 11,
      textColor: initialColor,
      textAllowOverlap: true,
      textIgnorePlacement: true,
    ));
    await c.addSymbolLayer('pins', 'pins-label', SymbolLayerProperties(
      textField: [Expressions.get, 'name'],
      textFont: ['Noto Sans Bold'],
      textSize: 13,
      textOffset: [Expressions.literal, [0, 1.5]],
      textAnchor: 'top',
      textColor: hex(t.ink),
      textHaloColor: hex(t.surface),
      textHaloWidth: 2,
      textAllowOverlap: true,
    ));
    _styleReady = true;
    await _push();
  }

  Future<void> _push() async {
    final c = _c;
    if (c == null || !_styleReady) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final withFix = widget.pins.where((p) => p.hasFix).toList();

    await c.setGeoJsonSource('pins', {
      'type': 'FeatureCollection',
      'features': [
        for (final p in withFix)
          {
            'type': 'Feature',
            'geometry': {'type': 'Point', 'coordinates': [p.lng, p.lat]},
            'properties': {
              'id': p.id,
              'name': p.name,
              'initial': p.name.isEmpty ? '?' : p.name.characters.first.toUpperCase(),
              'kind': p.kind == PinKind.car ? 'car' : 'person',
              'me': p.isMe,
              'moving': p.isMoving(now),
            },
          }
      ],
    });
    await c.setGeoJsonSource('places', {
      'type': 'FeatureCollection',
      'features': [
        for (final pl in widget.places)
          {
            'type': 'Feature',
            'geometry': {'type': 'Polygon', 'coordinates': [_circlePolygon(pl.lat, pl.lng, pl.radius)]},
            'properties': {'name': pl.name},
          }
      ],
    });
    await c.setGeoJsonSource('place-labels', {
      'type': 'FeatureCollection',
      'features': [
        for (final pl in widget.places)
          {'type': 'Feature', 'geometry': {'type': 'Point', 'coordinates': [pl.lng, pl.lat]}, 'properties': {'name': pl.name}}
      ],
    });

    final followed = withFix.where((p) => p.id == _followId).firstOrNull;
    if (followed != null) {
      await c.animateCamera(CameraUpdate.newLatLng(LatLng(followed.lat!, followed.lng!)));
    } else if (!_fitted && withFix.isNotEmpty) {
      _fitted = true;
      await fitAll(withFix);
    }
  }

  Future<void> fitAll([List<Pin>? list]) async {
    final c = _c;
    final pts = (list ?? widget.pins).where((p) => p.hasFix).toList();
    if (c == null || pts.isEmpty) return;
    _followId = null;
    if (pts.length == 1) {
      await c.animateCamera(CameraUpdate.newLatLngZoom(LatLng(pts.first.lat!, pts.first.lng!), 14));
      return;
    }
    final lats = pts.map((p) => p.lat!), lngs = pts.map((p) => p.lng!);
    await c.animateCamera(CameraUpdate.newLatLngBounds(
      LatLngBounds(
        southwest: LatLng(lats.reduce(math.min), lngs.reduce(math.min)),
        northeast: LatLng(lats.reduce(math.max), lngs.reduce(math.max)),
      ),
      left: 60, top: 140, right: 60, bottom: widget.bottomPadding + 60,
    ));
  }

  void follow(String id) {
    final p = widget.pins.where((p) => p.id == id && p.hasFix).firstOrNull;
    if (p == null) return;
    _followId = id;
    _c?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(p.lat!, p.lng!), 15.5));
  }

  Future<LatLng?> center() async => (_c?.cameraPosition)?.target;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return MapLibreMap(
      styleString: dark ? _darkStyle : _lightStyle,
      initialCameraPosition: const CameraPosition(target: LatLng(42.3314, -83.0458), zoom: 9),
      trackCameraPosition: true,
      compassEnabled: false,
      myLocationEnabled: false,
      attributionButtonPosition: AttributionButtonPosition.topLeft,
      onMapCreated: (c) => _c = c,
      onStyleLoadedCallback: _onStyleLoaded,
      onMapClick: (point, latLng) async {
        final c = _c;
        if (c == null) return;
        final hits = await c.queryRenderedFeatures(point, ['pins-dot', 'pins-halo'], null);
        if (hits.isEmpty) {
          _followId = null;
          return;
        }
        final id = (hits.first as Map)['properties']?['id'] as String?;
        if (id != null) {
          follow(id);
          widget.onPinTap?.call(id);
        }
      },
      onMapLongClick: (point, latLng) => widget.onLongPress?.call(latLng),
    );
  }

  static const _empty = {'type': 'FeatureCollection', 'features': []};

  static List<List<double>> _circlePolygon(double lat, double lng, double radiusM) {
    const steps = 48;
    final dLat = radiusM / 111320.0;
    final dLng = radiusM / (111320.0 * math.cos(lat * math.pi / 180));
    return [
      for (var i = 0; i <= steps; i++)
        [lng + dLng * math.cos(2 * math.pi * i / steps), lat + dLat * math.sin(2 * math.pi * i / steps)]
    ];
  }
}
