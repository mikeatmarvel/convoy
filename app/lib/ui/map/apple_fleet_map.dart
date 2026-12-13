import 'package:apple_maps_flutter/apple_maps_flutter.dart';
import 'package:flutter/material.dart';

import '../../state/models.dart' hide Circle; // apple_maps_flutter has its own Circle (map overlay)
import '../theme.dart';
import 'fleet_map.dart';
import 'pin_icons.dart';

/// Apple Maps (MapKit) on iPhone. No API key; follows the system's light/dark mode.
/// Web uses MapLibre (web_fleet_map.dart); Android is deferred.
class AppleFleetMap extends StatefulWidget {
  const AppleFleetMap({super.key, required this.config});
  final FleetMap config;

  @override
  State<AppleFleetMap> createState() => _AppleFleetMapState();
}

class _AppleFleetMapState extends State<AppleFleetMap> implements FleetMapHandle {
  AppleMapController? _c;
  PinIcons? _icons;
  CameraPosition _camera = CameraPosition(target: LatLng(kDefaultCenter.lat, kDefaultCenter.lng), zoom: kDefaultZoom);
  Size _size = Size.zero;
  bool _fitted = false;
  String? _followId;

  FleetMap get cfg => widget.config;
  bool get _dark => Theme.of(context).brightness == Brightness.dark;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // apple_maps_flutter shows byte images at 1 px per point, so draw at 1x.
    _icons ??= PinIcons(1.0);
    _refreshIcons();
  }

  @override
  void didUpdateWidget(covariant AppleFleetMap old) {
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
    } else if (!_fitted && _c != null && _size != Size.zero && cfg.pins.any((p) => p.hasFix)) {
      fitAll();
    }
  }

  @override
  Future<void> fitAll() async {
    final pts = cfg.pins.where((p) => p.hasFix).map((p) => GeoPoint(p.lat!, p.lng!)).toList();
    final c = _c;
    if (c == null || pts.isEmpty || _size == Size.zero) return;
    _fitted = true;
    _followId = null;
    final fit = fitCamera(pts, _size, bottom: cfg.bottomPadding, maxZoom: pts.length == 1 ? 14 : 16);
    await c.animateCamera(CameraUpdate.newLatLngZoom(LatLng(fit.center.lat, fit.center.lng), fit.zoom));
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

    final annotations = <Annotation>{
      for (final p in cfg.pins.where((p) => p.hasFix))
        if (_icons!.pin(p, now, _dark) case final bytes?)
          Annotation(
            annotationId: AnnotationId(p.id),
            position: LatLng(p.lat!, p.lng!),
            icon: BitmapDescriptor.fromBytes(bytes),
            onTap: () {
              follow(p.id);
              cfg.onPinTap?.call(p.id);
            },
          ),
      for (final pl in cfg.places)
        if (_icons!.place(pl, _dark) case final bytes?)
          Annotation(
            annotationId: AnnotationId('place-${pl.id}'),
            position: LatLng(pl.lat, pl.lng),
            icon: BitmapDescriptor.fromBytes(bytes),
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

    return LayoutBuilder(builder: (context, box) {
      final newSize = Size(box.maxWidth, box.maxHeight);
      if (newSize != _size) {
        _size = newSize;
        WidgetsBinding.instance.addPostFrameCallback((_) => _afterData());
      }
      return AppleMap(
        initialCameraPosition: _camera,
        annotations: annotations,
        circles: circles,
        compassEnabled: false,
        myLocationButtonEnabled: false,
        onMapCreated: (c) {
          _c = c;
          _afterData();
        },
        onCameraMove: (pos) => _camera = pos,
        onTap: (_) => _followId = null,
        onLongPress: (at) => cfg.onLongPress?.call(GeoPoint(at.latitude, at.longitude)),
      );
    });
  }
}
