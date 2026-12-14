// Web map: MapLibre GL JS with OpenFreeMap tiles (no API key), the same basemap as the car.
// Compiled only for web (see the conditional import in fleet_map.dart), so the iPhone build
// doesn't carry a MapLibre SDK. MapLibre GL JS loads from jsDelivr the first time it's needed.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import '../../state/models.dart';
import '../theme.dart';
import 'fleet_map.dart';

const _maplibreVersion = '4.7.1';
const _js = 'https://cdn.jsdelivr.net/npm/maplibre-gl@$_maplibreVersion/dist/maplibre-gl.js';
const _css = 'https://cdn.jsdelivr.net/npm/maplibre-gl@$_maplibreVersion/dist/maplibre-gl.css';
const _lightStyle = 'https://tiles.openfreemap.org/styles/liberty';
const _darkStyle = 'https://tiles.openfreemap.org/styles/dark';
const _viewType = 'convoy-maplibre';

// ---- Minimal typed bindings for the parts of MapLibre GL JS we use ----------------------------

extension type _MlMap._(JSObject _) implements JSObject {
  external void on(String type, JSFunction listener);
  @JS('on')
  external void onLayer(String type, String layerId, JSFunction listener);
  external void addSource(String id, JSAny source);
  external void addLayer(JSAny layer);
  external _GeoJsonSource? getSource(String id);
  external void setStyle(String url);
  external void easeTo(JSAny options);
  external void fitBounds(JSAny bounds, JSAny options);
  external void resize();
  external void remove();
  external JSObject getCenter();
}

extension type _GeoJsonSource._(JSObject _) implements JSObject {
  external void setData(JSAny data);
}

Completer<void>? _loading;

Future<void> _ensureMapLibre() {
  if (globalContext.has('maplibregl')) return Future.value();
  if (_loading != null) return _loading!.future;
  final done = _loading = Completer<void>();
  web.document.head!.append(web.HTMLLinkElement()
    ..rel = 'stylesheet'
    ..href = _css);
  final script = web.HTMLScriptElement()..src = _js;
  script.onload = ((web.Event _) => done.complete()).toJS;
  script.onerror = ((web.Event _) {
    _loading = null;
    done.completeError(StateError('MapLibre GL JS failed to load'));
  }).toJS;
  web.document.head!.append(script);
  return done.future;
}

final _divs = <int, web.HTMLDivElement>{};
bool _registered = false;

void _registerViewFactory() {
  if (_registered) return;
  _registered = true;
  ui_web.platformViewRegistry.registerViewFactory(_viewType, (int viewId) {
    final div = web.HTMLDivElement()
      ..style.width = '100%'
      ..style.height = '100%';
    _divs[viewId] = div;
    return div;
  });
}

// ---- Widget ---------------------------------------------------------------------------------

class WebFleetMap extends StatefulWidget {
  const WebFleetMap({super.key, required this.config});
  final FleetMap config;

  @override
  State<WebFleetMap> createState() => _WebFleetMapState();
}

class _WebFleetMapState extends State<WebFleetMap> implements FleetMapHandle {
  _MlMap? _map;
  bool _styleReady = false;
  bool _fitted = false;
  bool? _dark;
  String? _followId;

  FleetMap get cfg => widget.config;

  @override
  void initState() {
    super.initState();
    _registerViewFactory();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (_dark != null && _dark != dark && _map != null) {
      _styleReady = false;
      _map!.setStyle(dark ? _darkStyle : _lightStyle); // 'style.load' re-adds our layers
    }
    _dark = dark;
  }

  @override
  void didUpdateWidget(covariant WebFleetMap old) {
    super.didUpdateWidget(old);
    _push();
  }

  @override
  void dispose() {
    _map?.remove();
    super.dispose();
  }

  Future<void> _create(int viewId) async {
    final div = _divs.remove(viewId);
    if (div == null) return;
    try {
      await _ensureMapLibre();
    } catch (e) {
      debugPrint('$e');
      return;
    }
    if (!mounted) return;

    final opts = {
      'style': _dark == true ? _darkStyle : _lightStyle,
      'center': [kDefaultCenter.lng, kDefaultCenter.lat],
      'zoom': kDefaultZoom,
      'attributionControl': {'compact': true},
      'dragRotate': false,
    }.jsify() as JSObject;
    opts['container'] = div;
    final ctor = (globalContext['maplibregl'] as JSObject)['Map'] as JSFunction;
    final map = _map = ctor.callAsConstructor<_MlMap>(opts);

    map.on('style.load', (() => _addLayers()).toJS);
    map.onLayer('click', 'pins-dot', ((JSObject e) {
      final features = e['features'] as JSArray<JSObject>?;
      final first = features?.toDart.firstOrNull;
      final id = ((first?['properties'] as JSObject?)?['id'] as JSString?)?.toDart;
      if (id != null) {
        follow(id);
        cfg.onPinTap?.call(id);
      }
    }).toJS);
    map.on('dragstart', (() { _followId = null; }).toJS);
    // Right-click on desktop, long-press on touch → "Add a place here".
    map.on('contextmenu', ((JSObject e) {
      final ll = e['lngLat'] as JSObject;
      cfg.onLongPress?.call(GeoPoint((ll['lat'] as JSNumber).toDartDouble, (ll['lng'] as JSNumber).toDartDouble));
    }).toJS);

    // The platform view may not have its final size yet.
    Timer(const Duration(milliseconds: 100), () => _map?.resize());
  }

  void _addLayers() {
    final map = _map;
    if (map == null) return;
    final t = _dark == true ? ConvoyColors.dark : ConvoyColors.light;
    final hex = PinColors.hex;
    const empty = {'type': 'FeatureCollection', 'features': <Object>[]};

    map.addSource('places', {'type': 'geojson', 'data': empty}.jsify()!);
    map.addLayer({'id': 'places-fill', 'type': 'fill', 'source': 'places',
      'paint': {'fill-color': hex(t.place), 'fill-opacity': 0.15}}.jsify()!);
    map.addLayer({'id': 'places-line', 'type': 'line', 'source': 'places',
      'paint': {'line-color': hex(t.place), 'line-width': 2}}.jsify()!);
    map.addSource('place-labels', {'type': 'geojson', 'data': empty}.jsify()!);
    map.addLayer({'id': 'place-labels', 'type': 'symbol', 'source': 'place-labels',
      'layout': {'text-field': ['get', 'name'], 'text-font': ['Noto Sans Bold'], 'text-size': 12},
      'paint': {'text-color': hex(t.placeInk), 'text-halo-color': hex(t.surface), 'text-halo-width': 1.5}}.jsify()!);

    final pinColor = [
      'case',
      ['get', 'me'], hex(PinColors.me),
      ['==', ['get', 'kind'], 'person'], hex(PinColors.person),
      ['get', 'moving'], hex(PinColors.carMoving),
      hex(PinColors.carParked),
    ];
    map.addSource('pins', {'type': 'geojson', 'data': empty}.jsify()!);
    map.addLayer({'id': 'pins-halo', 'type': 'circle', 'source': 'pins',
      'paint': {'circle-radius': 20, 'circle-color': pinColor, 'circle-opacity': 0.22}}.jsify()!);
    map.addLayer({'id': 'pins-dot', 'type': 'circle', 'source': 'pins',
      'paint': {'circle-radius': 11, 'circle-color': pinColor,
        'circle-stroke-color': hex(PinColors.ring), 'circle-stroke-width': 3}}.jsify()!);
    map.addLayer({'id': 'pins-initial', 'type': 'symbol', 'source': 'pins',
      'layout': {'text-field': ['get', 'initial'], 'text-font': ['Noto Sans Bold'], 'text-size': 11,
        'text-allow-overlap': true, 'text-ignore-placement': true},
      'paint': {'text-color': ['case', ['all', ['==', ['get', 'kind'], 'car'], ['!', ['get', 'moving']]],
        hex(PinColors.on(PinColors.carParked)), '#FFFFFF']}}.jsify()!);
    map.addLayer({'id': 'pins-label', 'type': 'symbol', 'source': 'pins',
      'layout': {'text-field': ['get', 'name'], 'text-font': ['Noto Sans Bold'], 'text-size': 13,
        'text-offset': [0, 1.5], 'text-anchor': 'top', 'text-allow-overlap': true},
      'paint': {'text-color': hex(t.ink), 'text-halo-color': hex(t.surface), 'text-halo-width': 2}}.jsify()!);

    _styleReady = true;
    _push();
  }

  void _push() {
    final map = _map;
    if (map == null || !_styleReady) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final withFix = cfg.pins.where((p) => p.hasFix).toList();

    map.getSource('pins')?.setData({
      'type': 'FeatureCollection',
      'features': [
        for (final p in withFix)
          {
            'type': 'Feature',
            'geometry': {'type': 'Point', 'coordinates': [p.lng, p.lat]},
            'properties': {
              'id': p.id,
              'name': p.label,
              'initial': p.name.isEmpty ? '?' : p.name.characters.first.toUpperCase(),
              'kind': p.kind == PinKind.car ? 'car' : 'person',
              'me': p.isMe,
              'moving': p.isMoving(now),
            },
          }
      ],
    }.jsify()!);
    map.getSource('places')?.setData({
      'type': 'FeatureCollection',
      'features': [
        for (final pl in cfg.places)
          {
            'type': 'Feature',
            'geometry': {'type': 'Polygon', 'coordinates': [_circle(pl.lat, pl.lng, pl.radius)]},
            'properties': {'name': pl.name},
          }
      ],
    }.jsify()!);
    map.getSource('place-labels')?.setData({
      'type': 'FeatureCollection',
      'features': [
        for (final pl in cfg.places)
          {'type': 'Feature', 'geometry': {'type': 'Point', 'coordinates': [pl.lng, pl.lat]}, 'properties': {'name': pl.name}}
      ],
    }.jsify()!);

    final followed = withFix.where((p) => p.id == _followId).firstOrNull;
    if (followed != null) {
      map.easeTo({'center': [followed.lng, followed.lat], 'duration': 800}.jsify()!);
    } else if (!_fitted && withFix.isNotEmpty) {
      fitAll();
    }
  }

  @override
  Future<void> fitAll() async {
    final map = _map;
    final pts = cfg.pins.where((p) => p.hasFix).toList();
    if (map == null || pts.isEmpty) return;
    _fitted = true;
    _followId = null;
    final padding = {'top': kTopOverlay, 'bottom': cfg.bottomPadding + 40, 'left': 48, 'right': 48};
    if (pts.length == 1) {
      map.easeTo({'center': [pts.first.lng, pts.first.lat], 'zoom': 14, 'padding': padding}.jsify()!);
      return;
    }
    final lats = pts.map((p) => p.lat!), lngs = pts.map((p) => p.lng!);
    map.fitBounds(
      [
        [lngs.reduce(math.min), lats.reduce(math.min)],
        [lngs.reduce(math.max), lats.reduce(math.max)],
      ].jsify()!,
      {'padding': padding, 'maxZoom': 16, 'duration': 600}.jsify()!,
    );
  }

  @override
  void follow(String pinId) {
    final p = cfg.pins.where((p) => p.id == pinId && p.hasFix).firstOrNull;
    if (p == null || _map == null) return;
    _followId = pinId;
    _map!.easeTo({'center': [p.lng, p.lat], 'zoom': kFollowZoom, 'duration': 700}.jsify()!);
  }

  @override
  GeoPoint? center() {
    final c = _map?.getCenter();
    if (c == null) return null;
    return GeoPoint((c['lat'] as JSNumber).toDartDouble, (c['lng'] as JSNumber).toDartDouble);
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType, onPlatformViewCreated: _create);

  static List<List<double>> _circle(double lat, double lng, double radiusM) {
    const steps = 48;
    final dLat = radiusM / 111320.0;
    final dLng = radiusM / (111320.0 * math.cos(lat * math.pi / 180));
    return [
      for (var i = 0; i <= steps; i++)
        [lng + dLng * math.cos(2 * math.pi * i / steps), lat + dLat * math.sin(2 * math.pi * i / steps)]
    ];
  }
}
