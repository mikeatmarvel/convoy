import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

import '../state/app_state.dart';

enum SharingPermission { denied, whileUsing, always }

/// Streams this phone's location to `presence/{uid}` while the user shares with any circle.
///
/// Who can see it is decided server-side: only members of circles where this user turned
/// sharing on (see visibleTo in the Cloud Functions). Turning sharing off everywhere stops the
/// stream and deletes the last position.
class LocationSharing extends ChangeNotifier {
  LocationSharing._();
  static final LocationSharing instance = LocationSharing._();

  final _battery = Battery();
  StreamSubscription<Position>? _sub;
  Timer? _heartbeat;
  Position? _lastSent;
  DateTime _lastSentAt = DateTime.fromMillisecondsSinceEpoch(0);
  SharingPermission permission = SharingPermission.denied;
  bool get running => _sub != null;

  /// Call whenever AppState changes. Starts/stops to match the user's per-circle choices.
  Future<void> sync() async {
    final state = AppState.instance;
    final want = state.uid != null && state.sharingAnywhere;
    if (want && !running) {
      permission = await currentPermission();
      if (permission != SharingPermission.denied) _start(state.uid!);
    } else if (!want && running) {
      await _stop(state.uid);
    }
    notifyListeners();
  }

  Future<SharingPermission> currentPermission() async {
    final p = await Geolocator.checkPermission();
    return switch (p) {
      LocationPermission.always => SharingPermission.always,
      LocationPermission.whileInUse => SharingPermission.whileUsing,
      _ => SharingPermission.denied,
    };
  }

  /// Ask for location: first "while using", then "always" so the circle sees you when the app
  /// is closed. Call this only after the consent sheet.
  Future<SharingPermission> request() async {
    if (!await Geolocator.isLocationServiceEnabled() && !kIsWeb) {
      await Geolocator.openLocationSettings();
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.deniedForever) {
      if (!kIsWeb) await openAppSettings();
      return permission = SharingPermission.denied;
    }
    if (p == LocationPermission.whileInUse && !kIsWeb) {
      // Android 11+/iOS: background ("Allow all the time") is a second, separate prompt.
      await Permission.locationAlways.request();
      p = await Geolocator.checkPermission();
    }
    permission = await currentPermission();
    notifyListeners();
    return permission;
  }

  void _start(String uid) {
    final settings = switch (defaultTargetPlatform) {
      _ when kIsWeb => WebSettings(accuracy: LocationAccuracy.high, distanceFilter: 25, maximumAge: const Duration(seconds: 10)),
      TargetPlatform.android => AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 25,
          intervalDuration: const Duration(seconds: 15),
          foregroundNotificationConfig: const ForegroundNotificationConfig(
            notificationTitle: 'Sharing your location',
            notificationText: 'Your convoy can see where you are. Turn off any time in Convoy.',
            enableWakeLock: true,
          ),
        ),
      TargetPlatform.iOS => AppleSettings(
          accuracy: LocationAccuracy.high,
          activityType: ActivityType.otherNavigation,
          distanceFilter: 25,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: true,
          allowBackgroundLocationUpdates: permission == SharingPermission.always,
        ),
      _ => const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 25),
    };

    _sub = Geolocator.getPositionStream(locationSettings: settings).listen(
      (pos) => _maybeSend(uid, pos),
      onError: (Object e) => debugPrint('Location stream error: $e'),
    );
    // Keep "updated x min ago" and battery fresh while standing still.
    _heartbeat = Timer.periodic(const Duration(minutes: 5), (_) {
      final last = _lastSent;
      if (last != null) _send(uid, last);
    });
  }

  Future<void> _stop(String? uid) async {
    await _sub?.cancel();
    _sub = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _lastSent = null;
    if (uid != null) await FirebaseDatabase.instance.ref('presence/$uid').remove();
  }

  void _maybeSend(String uid, Position pos) {
    final prev = _lastSent;
    final since = DateTime.now().difference(_lastSentAt);
    final moved = prev == null
        ? double.infinity
        : Geolocator.distanceBetween(prev.latitude, prev.longitude, pos.latitude, pos.longitude);
    if (since.inSeconds >= 10 && (moved >= 25 || since.inMinutes >= 3)) _send(uid, pos);
  }

  /// About 25 km/h: fast enough that I'm probably in a car, not walking.
  static const _drivingSpeed = 7.0;

  Future<void> _send(String uid, Position pos) async {
    _lastSent = pos;
    _lastSentAt = DateTime.now();
    int? level;
    bool charging = false;
    try {
      level = await _battery.batteryLevel;
      final s = await _battery.batteryState;
      charging = s == BatteryState.charging || s == BatteryState.full;
    } catch (_) {/* not available on some browsers */}
    // Last resort for a car that can't report itself (no data plan, no signal): while I'm
    // driving, my phone's fix goes to the car I chose. The server only uses it if the car has
    // been silent for a while; the car's own GPS always wins.
    final fallbackCar = AppState.instance.phoneFallbackCar;
    if (fallbackCar != null && pos.speed >= _drivingSpeed) {
      FirebaseDatabase.instance.ref('carFixFromPhone/$fallbackCar').set({
        'lat': pos.latitude,
        'lng': pos.longitude,
        'acc': pos.accuracy,
        'speed': pos.speed,
        'ts': DateTime.now().millisecondsSinceEpoch,
      }).catchError((_) {});
    }
    await FirebaseDatabase.instance.ref('presence/$uid').set({
      'lat': pos.latitude,
      'lng': pos.longitude,
      'acc': pos.accuracy,
      'speed': pos.speed < 0 ? 0 : pos.speed,
      'ts': DateTime.now().millisecondsSinceEpoch,
      if (level != null && level >= 0) 'battery': level,
      'charging': charging,
    });
  }
}
