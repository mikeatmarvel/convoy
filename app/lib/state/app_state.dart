import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';

import 'models.dart';

/// Single source of truth for the signed-in user: profile, circles, and every live pin
/// (people sharing with me, cars in my circles, my own cars, and me).
class AppState extends ChangeNotifier {
  AppState._();
  static final AppState instance = AppState._();

  final _db = FirebaseDatabase.instance;
  final _fns = FirebaseFunctions.instance;

  String? uid;
  String? myName;
  bool profileLoaded = false;

  final Map<String, Circle> circles = {};
  bool circlesLoaded = false;
  String? selectedCircleId;

  /// People/cars I'm allowed to see (from visibleTo) + my cars + me.
  final Map<String, Pin> pins = {};
  final Set<String> myCarIds = {};
  /// People I've hidden my location from (across every convoy).
  final Set<String> hiddenFrom = {};
  /// Cars I've removed from my own list and map. Only changes what I see.
  final Set<String> mutedCars = {};
  /// My car whose location my phone fills in when the car can't report (null: none).
  String? phoneFallbackCar;

  /// People asking me to share one of my cars with a convoy.
  List<CarShareRequest> carRequests = [];

  final List<StreamSubscription> _rootSubs = [];
  final Map<String, List<StreamSubscription>> _circleSubs = {};
  final Map<String, List<StreamSubscription>> _pinSubs = {};
  Set<String> _visibleIds = {};
  Map<String, Map> _visibleMeta = {};

  Circle? get selectedCircle => circles[selectedCircleId];

  /// Am I sharing my phone's location with at least one circle?
  bool get sharingAnywhere => circles.values.any((c) => c.members[uid]?.sharing == true);

  bool sharingWith(String circleId) => circles[circleId]?.members[uid]?.sharing == true;

  // ---- Lifecycle -------------------------------------------------------------------------

  void start(User user) {
    if (uid == user.uid) return;
    stop();
    uid = user.uid;
    pins[uid!] = Pin(id: uid!, kind: PinKind.person, name: 'Me', isMe: true);

    _rootSubs.add(_db.ref('users/$uid/name').onValue.listen((e) {
      myName = e.snapshot.value as String?;
      if (myName != null) pins[uid!]!.name = myName!;
      profileLoaded = true;
      notifyListeners();
    }));

    _rootSubs.add(_db.ref('userCircles/$uid').onValue.listen((e) {
      final ids = ((e.snapshot.value as Map?) ?? {}).keys.cast<String>().toSet();
      for (final gone in circles.keys.toSet().difference(ids)) {
        _circleSubs.remove(gone)?.forEach((s) => s.cancel());
        circles.remove(gone);
      }
      for (final id in ids.difference(circles.keys.toSet())) {
        _watchCircle(id);
      }
      if (selectedCircleId == null || !circles.containsKey(selectedCircleId)) {
        selectedCircleId = ids.isEmpty ? null : ids.first;
      }
      circlesLoaded = true;
      notifyListeners();
    }));

    _rootSubs.add(_db.ref('visibleTo/$uid').onValue.listen((e) {
      final map = (e.snapshot.value as Map?) ?? {};
      _visibleMeta = map.map((k, v) => MapEntry(k as String, (v as Map?) ?? {}));
      _visibleIds = _visibleMeta.keys.where((k) => k != uid).toSet();
      _syncPins();
    }));

    _rootSubs.add(_db.ref('owners/$uid/cars').onValue.listen((e) {
      myCarIds
        ..clear()
        ..addAll(((e.snapshot.value as Map?) ?? {}).keys.cast<String>());
      _syncPins();
    }));

    _rootSubs.add(_db.ref('hiddenFrom/$uid').onValue.listen((e) {
      hiddenFrom
        ..clear()
        ..addAll(((e.snapshot.value as Map?) ?? {}).keys.cast<String>());
      notifyListeners();
    }, onError: (_) {}));

    _rootSubs.add(_db.ref('prefs/$uid/phoneFallbackCar').onValue.listen((e) {
      phoneFallbackCar = e.snapshot.value as String?;
      notifyListeners();
    }, onError: (_) {}));

    _rootSubs.add(_db.ref('prefs/$uid/mutedCars').onValue.listen((e) {
      mutedCars
        ..clear()
        ..addAll(((e.snapshot.value as Map?) ?? {}).keys.cast<String>());
      _syncPins();
    }, onError: (_) {}));

    _rootSubs.add(_db.ref('carRequests/$uid').onValue.listen((e) {
      final v = (e.snapshot.value as Map?) ?? {};
      carRequests = v.entries.map((r) => CarShareRequest.fromMap(r.key as String, r.value as Map)).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      notifyListeners();
    }, onError: (_) {}));

    _rootSubs.add(_db.ref('presence/$uid').onValue.listen((e) {
      final v = e.snapshot.value as Map?;
      if (v != null) pins[uid!]!.applyLocation(v);
      notifyListeners();
    }));
  }

  void stop() {
    if (uid == null && _rootSubs.isEmpty) return;
    for (final s in _rootSubs) {
      s.cancel();
    }
    _rootSubs.clear();
    for (final l in [..._circleSubs.values, ..._pinSubs.values]) {
      for (final s in l) {
        s.cancel();
      }
    }
    _circleSubs.clear();
    _pinSubs.clear();
    circles.clear();
    pins.clear();
    myCarIds.clear();
    mutedCars.clear();
    hiddenFrom.clear();
    carRequests = [];
    uid = null;
    myName = null;
    profileLoaded = false;
    circlesLoaded = false;
    selectedCircleId = null;
    notifyListeners();
  }

  void selectCircle(String id) {
    selectedCircleId = id;
    notifyListeners();
  }

  // ---- Watchers --------------------------------------------------------------------------

  void _watchCircle(String id) {
    final c = circles[id] = Circle(id: id);
    _circleSubs[id] = [
      _db.ref('circles/$id').onValue.listen((e) {
        final v = (e.snapshot.value as Map?) ?? {};
        c.name = (v['name'] as String?) ?? 'Convoy';
        c.inviteCode = (v['inviteCode'] as String?) ?? '';
        notifyListeners();
      }),
      _db.ref('circleMembers/$id').onValue.listen((e) {
        final v = (e.snapshot.value as Map?) ?? {};
        c.members = v.map((k, m) => MapEntry(k as String, Member.fromMap(k, m as Map)));
        notifyListeners();
      }),
      _db.ref('circleCars/$id').onValue.listen((e) {
        final v = (e.snapshot.value as Map?) ?? {};
        c.cars = v.map((k, m) => MapEntry(k as String, ((m as Map?)?['addedBy'] as String?) ?? ''));
        notifyListeners();
      }),
      _db.ref('places/$id').onValue.listen((e) {
        final v = (e.snapshot.value as Map?) ?? {};
        c.places = v.map((k, p) => MapEntry(k as String, Place.fromMap(k, p as Map)));
        notifyListeners();
      }),
    ];
  }

  void _syncPins() {
    final wanted = {..._visibleIds.difference(mutedCars), ...myCarIds};
    for (final gone in _pinSubs.keys.toSet().difference(wanted)) {
      _pinSubs.remove(gone)?.forEach((s) => s.cancel());
      pins.remove(gone);
    }
    for (final id in wanted) {
      final isCar = myCarIds.contains(id) || _visibleMeta[id]?['t'] == 'c';
      final existing = pins[id];
      if (existing != null && !isCar) existing.name = (_visibleMeta[id]?['name'] as String?) ?? existing.name;
      if (existing != null && isCar) existing.ownerName = _visibleMeta[id]?['ownerName'] as String?;
      if (_pinSubs.containsKey(id)) continue;

      if (isCar) {
        final pin = pins[id] = Pin(id: id, kind: PinKind.car, name: 'Car', isMine: myCarIds.contains(id),
            ownerName: _visibleMeta[id]?['ownerName'] as String?);
        _pinSubs[id] = [
          _db.ref('cars/$id/name').onValue.listen((e) {
            pin.name = (e.snapshot.value as String?) ?? pin.name;
            notifyListeners();
          }, onError: (_) {}),
          _db.ref('cars/$id/color').onValue.listen((e) {
            pin.color = e.snapshot.value as String?;
            notifyListeners();
          }, onError: (_) {}),
          _db.ref('locations/$id').onValue.listen((e) {
            final v = e.snapshot.value as Map?;
            if (v != null) pin.applyLocation(v);
            notifyListeners();
          }, onError: (_) {}),
        ];
      } else {
        final pin = pins[id] = Pin(id: id, kind: PinKind.person, name: (_visibleMeta[id]?['name'] as String?) ?? 'Member');
        _pinSubs[id] = [
          _db.ref('presence/$id').onValue.listen((e) {
            final v = e.snapshot.value as Map?;
            if (v != null) pin.applyLocation(v);
            notifyListeners();
          }, onError: (_) {}),
        ];
      }
    }
    notifyListeners();
  }

  /// Pins to draw for the selected circle: members sharing with it, its cars, my cars, and me.
  List<Pin> pinsForSelectedCircle() {
    final c = selectedCircle;
    return pins.values.where((p) {
      if (p.isMe || p.isMine) return true;
      if (c == null) return false;
      if (p.kind == PinKind.car) return c.cars.containsKey(p.id);
      return c.members[p.id]?.sharing == true;
    }).toList();
  }

  /// "At Home" if the pin is inside one of the selected circle's places.
  String? placeFor(Pin p) {
    if (!p.hasFix) return null;
    for (final place in selectedCircle?.places.values ?? const <Place>[]) {
      if (place.contains(p.lat!, p.lng!)) return place.name;
    }
    return null;
  }

  // ---- Actions ---------------------------------------------------------------------------

  Future<dynamic> _call(String name, Map<String, dynamic> data) async =>
      (await _fns.httpsCallable(name).call(data)).data;

  Future<void> setName(String name) => _call('setProfile', {'name': name});

  Future<String> createCircle(String name, {required bool sharing}) async {
    final res = await _call('createCircle', {'name': name, 'sharing': sharing});
    selectedCircleId = res['circleId'] as String;
    return res['inviteCode'] as String;
  }

  /// Cars I follow (scanned their code), from visibleTo.
  bool isFollowed(String carId) => _visibleMeta[carId]?['followed'] == true;

  /// A car I follow also shows me on its screen ("Show me on this car"). Off by default.
  bool showsMeOnCar(String carId) => _visibleMeta[carId]?['showOnCar'] == true;

  /// Am I in a convoy with this car (not just following it)?
  bool inConvoyWithCar(String carId) => ((_visibleMeta[carId]?['in'] as Map?) ?? {}).isNotEmpty;

  Future<void> setShowOnCar(String carId, bool on) async {
    (_visibleMeta[carId] ??= {})['showOnCar'] = on; // show the change right away
    notifyListeners();
    await _call('setShowOnCar', {'carId': carId, 'on': on});
  }

  /// Stop seeing a car I follow.
  Future<void> unfollowCar(String carId) => _call('unfollowCar', {'carId': carId});

  /// Become the owner of a car I follow (only if it has no owner yet).
  Future<Map> ownCar(String carId) async => Map.from(await _call('ownCar', {'carId': carId}) as Map);

  /// A fresh invite code for a convoy. It works for 1 hour; the previous one stops working.
  Future<String> newInvite(String circleId) async {
    final res = await _call('newInvite', {'circleId': circleId});
    return res['inviteCode'] as String;
  }

  Future<String> joinCircle(String code, {required bool sharing}) async {
    final res = await _call('joinCircle', {'code': code, 'sharing': sharing});
    selectedCircleId = res['circleId'] as String;
    return (res['name'] as String?) ?? 'convoy';
  }

  Future<void> leaveCircle(String circleId) => _call('leaveCircle', {'circleId': circleId});

  Future<void> setSharing(String circleId, bool on) =>
      _db.ref('circleMembers/$circleId/$uid/sharing').set(on);

  /// Show or hide my location from one person. Updates right away here; the server follows.
  Future<void> setHiddenFrom(String otherUid, bool hidden) async {
    hidden ? hiddenFrom.add(otherUid) : hiddenFrom.remove(otherUid);
    notifyListeners();
    try {
      await _call('setHiddenFrom', {'uid': otherUid, 'hidden': hidden});
    } catch (e) {
      hidden ? hiddenFrom.remove(otherUid) : hiddenFrom.add(otherUid);
      notifyListeners();
      rethrow;
    }
  }

  /// Let my phone fill in this car's location when the car can't (one car at a time), or stop.
  Future<void> setPhoneFallbackCar(String? carId) => _db.ref('prefs/$uid/phoneFallbackCar').set(carId);

  /// Set one of my cars' color for everyone ("#RRGGBB"), or null for the default.
  Future<void> setCarColor(String carId, String? hex) => _db.ref('cars/$carId/color').set(hex);

  /// Remove someone else's car from my list and map, or bring it back.
  Future<void> setCarMuted(String carId, bool muted) =>
      _db.ref('prefs/$uid/mutedCars/$carId').set(muted ? true : null);

  /// Names of muted cars I could bring back (they're still in my convoys).
  List<MapEntry<String, String>> get mutedCarChoices => [
        for (final id in mutedCars)
          if (_visibleIds.contains(id)) MapEntry(id, (_visibleMeta[id]?['ownerName'] as String?) != null ? "${_visibleMeta[id]!['ownerName']}'s car" : 'A car'),
      ];

  Future<void> setNotify(String circleId, bool on) =>
      _db.ref('circleMembers/$circleId/$uid/notify').set(on);

  /// Scanning a car's code shares the car with me: the result's `status` is "following".
  /// (Owning it is a separate, optional step: [ownCar].)
  /// [ensureCircle]: if the person has no convoy yet, the server starts "Family".
  Future<Map> claimCar(String code, {String? name, bool ensureCircle = false, bool confirmMove = false}) async {
    final res = (await _call('claimCar', {
      'code': code,
      'name': name,
      'ensureCircle': ensureCircle,
      'confirmMove': confirmMove,
    })) as Map;
    if (res['status'] == 'mine') {
      for (final c in ((res['convoys'] as List?) ?? const []).cast<Map>()) {
        if (c['checked'] == true) {
          selectedCircleId = c['id'] as String;
          break;
        }
      }
    }
    return res;
  }

  Future<List> carConvoys(String carId) async => ((await _call('carConvoys', {'carId': carId})) as Map)['convoys'] as List;

  Future<void> setCarConvoys(String carId, List<String> convoyIds) =>
      _call('setCarConvoys', {'carId': carId, 'convoyIds': convoyIds});

  Future<void> requestCarShare(String carId, String convoyId) =>
      _call('requestCarShare', {'carId': carId, 'convoyId': convoyId});

  Future<void> answerCarShare(String requestId, bool approve) =>
      _call('answerCarShare', {'requestId': requestId, 'approve': approve});

  Future<void> shareCar(String circleId, String carId, bool share) =>
      _call('shareCar', {'circleId': circleId, 'carId': carId, 'share': share});

  Future<void> removeCar(String carId) => _call('removeCar', {'carId': carId});

  Future<void> renameCar(String carId, String name) => _db.ref('cars/$carId/name').set(name);

  Future<void> addPlace(String circleId, String name, double lat, double lng, double radius) =>
      _db.ref('places/$circleId').push().set({'name': name, 'lat': lat, 'lng': lng, 'radius': radius});

  Future<void> deletePlace(String circleId, String placeId) => _db.ref('places/$circleId/$placeId').remove();

  Stream<List<ActivityItem>> activity(String circleId) =>
      _db.ref('activity/$circleId').orderByChild('ts').limitToLast(50).onValue.map((e) {
        final v = (e.snapshot.value as Map?) ?? {};
        final items = v.values.map((a) {
          final m = a as Map;
          final verb = m['type'] == 'arrived' ? 'arrived at' : 'left';
          return ActivityItem(
            text: '${m['subjectName']} $verb ${m['placeName']}',
            ts: (m['ts'] as num?)?.toInt() ?? 0,
            kind: (m['kind'] as String?) ?? 'p',
          );
        }).toList()
          ..sort((a, b) => b.ts.compareTo(a.ts));
        return items;
      });
}
