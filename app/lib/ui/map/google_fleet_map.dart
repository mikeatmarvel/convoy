import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../state/models.dart';
import '../theme.dart';
import 'fleet_map.dart';
import 'pin_icons.dart';

/// Google Maps (Android and web). Needs a Maps API key: see platform_setup/.
class GoogleFleetMap extends StatefulWidget {
  const GoogleFleetMap({super.key, required this.config});
  final FleetMap config;

  @override
  State<GoogleFleetMap> createState() => _GoogleFleetMapState();
}

class _GoogleFleetMapState extends State<GoogleFleetMap> implements FleetMapHandle {
  GoogleMapController? _c;
  PinIcons? _icons;
  CameraPosition _camera = CameraPosition(target: LatLng(kDefaultCenter.lat, kDefaultCenter.lng), zoom: kDefaultZoom);
  bool _fitted = false;
  String? _followId;

  FleetMap get cfg => widget.config;
  bool get _dark => Theme.of(context).brightness == Brightness.dark;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _icons ??= PinIcons(MediaQuery.of(context).devicePixelRatio);
    _refreshIcons();
  }

  @override
  void didUpdateWidget(covariant GoogleFleetMap old) {
    super.didUpdateWidget(old);
    _refreshIcons();
    _afterData();
  }

  void _refreshIcons() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _icons!.ensurePins(cfg.pins, now, _dark, () => mounted ? setState(() {}) : null);
    _icons!.ensurePlaces(cfg.places, _dark, () => mounted ? setState(() {}) : null);
  }

  void _afterData() {
    final followed = cfg.pins.where((p) => p.id == _followId && p.hasFix).firstOrNull;
    if (followed != null) {
      _c?.animateCamera(CameraUpdate.newLatLng(LatLng(followed.lat!, followed.lng!)));
    } else if (!_fitted && _c != null && cfg.pins.any((p) => p.hasFix)) {
      fitAll();
    }
  }

  @override
  Future<void> fitAll() async {
    final pts = cfg.pins.where((p) => p.hasFix).toList();
    final c = _c;
    if (c == null || pts.isEmpty) return;
    _fitted = true;
    _followId = null;
    if (pts.length == 1) {
      await c.animateCamera(CameraUpdate.newLatLngZoom(LatLng(pts.first.lat!, pts.first.lng!), 14));
      return;
    }
    double minLat = 90, maxLat = -90, minLng = 180, maxLng = -180;
    for (final p in pts) {
      if (p.lat! < minLat) minLat = p.lat!;
      if (p.lat! > maxLat) maxLat = p.lat!;
      if (p.lng! < minLng) minLng = p.lng!;
      if (p.lng! > maxLng) maxLng = p.lng!;
    }
    // GoogleMap.padding already keeps the sheet and top bar out of the fit.
    await c.animateCamera(CameraUpdate.newLatLngBounds(
      LatLngBounds(southwest: LatLng(minLat, minLng), northeast: LatLng(maxLat, maxLng)),
      56,
    ));
  }

  @override
  void follow(String pinId) {
    final p = cfg.pins.where((p) => p.id == pinId && p.hasFix).firstOrNull;
    if (p == null) return;
    _followId = pinId;
    _c?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(p.lat!, p.lng!), kFollowZoom));
  }

  @override
  GeoPoint? center() => GeoPoint(_camera.target.latitude, _camera.target.longitude);

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final t = ConvoyColors.of(context);

    final markers = <Marker>{
      for (final p in cfg.pins.where((p) => p.hasFix))
        if (_icons!.pin(p, now, _dark) case final bytes?)
          Marker(
            markerId: MarkerId(p.id),
            position: LatLng(p.lat!, p.lng!),
            icon: BitmapDescriptor.bytes(bytes, imagePixelRatio: _icons!.pixelRatio),
            anchor: const Offset(0.5, 0.5),
            zIndexInt: p.isMe ? 3 : (p.kind == PinKind.person ? 2 : 1),
            onTap: () {
              follow(p.id);
              cfg.onPinTap?.call(p.id);
            },
          ),
      for (final pl in cfg.places)
        if (_icons!.place(pl, _dark) case final bytes?)
          Marker(
            markerId: MarkerId('place-${pl.id}'),
            position: LatLng(pl.lat, pl.lng),
            icon: BitmapDescriptor.bytes(bytes, imagePixelRatio: _icons!.pixelRatio),
            anchor: const Offset(0.5, 0.5),
            consumeTapEvents: true,
          ),
    };

    final circles = <Circle>{
      for (final pl in cfg.places)
        Circle(
          circleId: CircleId(pl.id),
          center: LatLng(pl.lat, pl.lng),
          radius: pl.radius,
          fillColor: t.place.withValues(alpha: 0.15),
          strokeColor: t.place,
          strokeWidth: 2,
        ),
    };

    return GoogleMap(
      initialCameraPosition: _camera,
      markers: markers,
      circles: circles,
      style: _dark ? _darkStyle : null,
      padding: EdgeInsets.only(top: kTopOverlay, bottom: cfg.bottomPadding),
      myLocationButtonEnabled: false,
      zoomControlsEnabled: false,
      mapToolbarEnabled: false,
      compassEnabled: false,
      onMapCreated: (c) {
        _c = c;
        _afterData();
      },
      onCameraMove: (pos) => _camera = pos,
      onTap: (_) => _followId = null,
      onLongPress: (at) => cfg.onLongPress?.call(GeoPoint(at.latitude, at.longitude)),
    );
  }

  /// Dark basemap matching the design system's dark surfaces.
  static const _darkStyle = '''
[
  {"elementType":"geometry","stylers":[{"color":"#1e2125"}]},
  {"elementType":"labels.text.fill","stylers":[{"color":"#9aa0a6"}]},
  {"elementType":"labels.text.stroke","stylers":[{"color":"#121417"}]},
  {"featureType":"poi","stylers":[{"visibility":"off"}]},
  {"featureType":"road","elementType":"geometry","stylers":[{"color":"#3c4043"}]},
  {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#4a4f55"}]},
  {"featureType":"transit","stylers":[{"visibility":"off"}]},
  {"featureType":"water","elementType":"geometry","stylers":[{"color":"#121417"}]}
]
''';
}
