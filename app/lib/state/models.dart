import 'dart:math' as math;

enum PinKind { person, car }

/// A map-library-neutral coordinate (Apple Maps and MapLibre each have their own LatLng).
class GeoPoint {
  const GeoPoint(this.lat, this.lng);
  final double lat;
  final double lng;
}

/// Anything with a live position on the map: a circle member's phone or a car.
class Pin {
  Pin({
    required this.id,
    required this.kind,
    this.name = '',
    this.lat,
    this.lng,
    this.acc,
    this.speed = 0,
    this.battery,
    this.charging = false,
    this.ts = 0,
    this.isMe = false,
    this.isMine = false,
    this.ownerName,
  });

  final String id;
  final PinKind kind;
  String name;
  double? lat;
  double? lng;
  double? acc;
  double speed; // m/s
  int? battery;
  bool charging;
  int ts; // ms since epoch
  final bool isMe;
  final bool isMine; // my own car
  String? ownerName; // first name of another person's car's owner
  String? color; // a car's chosen color, "#RRGGBB"

  /// "Angelo's Nissan Rogue" for someone else's car; just the name for yours and for people.
  String get label => kind == PinKind.car && !isMine && ownerName != null ? "$ownerName's $name" : name;

  bool get hasFix => lat != null && lng != null;

  bool isMoving([int? now]) =>
      speed > 2.0 && (now ?? DateTime.now().millisecondsSinceEpoch) - ts < 120000;

  void applyLocation(Map<dynamic, dynamic> v) {
    lat = (v['lat'] as num?)?.toDouble();
    lng = (v['lng'] as num?)?.toDouble();
    acc = (v['acc'] as num?)?.toDouble();
    speed = (v['speed'] as num?)?.toDouble() ?? 0;
    battery = (v['battery'] as num?)?.toInt();
    charging = v['charging'] == true;
    ts = (v['ts'] as num?)?.toInt() ?? 0;
  }
}

class Member {
  Member({required this.uid, required this.name, required this.role, required this.sharing, required this.notify});
  final String uid;
  final String name;
  final String role;
  final bool sharing;
  final bool notify;

  factory Member.fromMap(String uid, Map<dynamic, dynamic> m) => Member(
        uid: uid,
        name: (m['name'] as String?) ?? 'Member',
        role: (m['role'] as String?) ?? 'member',
        sharing: m['sharing'] == true,
        notify: m['notify'] != false,
      );
}

class Place {
  Place({required this.id, required this.name, required this.lat, required this.lng, required this.radius});
  final String id;
  final String name;
  final double lat;
  final double lng;
  final double radius; // meters

  factory Place.fromMap(String id, Map<dynamic, dynamic> m) => Place(
        id: id,
        name: (m['name'] as String?) ?? 'Place',
        lat: (m['lat'] as num).toDouble(),
        lng: (m['lng'] as num).toDouble(),
        radius: (m['radius'] as num?)?.toDouble() ?? 150,
      );

  bool contains(double lat2, double lng2) => metersBetween(lat, lng, lat2, lng2) <= radius;
}

class Circle {
  Circle({required this.id});
  final String id;
  String name = '';
  String inviteCode = '';
  Map<String, Member> members = {};
  Map<String, String> cars = {}; // carId -> addedBy uid
  Map<String, Place> places = {};
}

class ActivityItem {
  ActivityItem({required this.text, required this.ts, required this.kind});
  final String text;
  final int ts;
  final String kind; // 'p' or 'c'
}

double metersBetween(double lat1, double lng1, double lat2, double lng2) {
  const r = 6371000.0;
  final rad = math.pi / 180;
  final dLat = (lat2 - lat1) * rad, dLng = (lng2 - lng1) * rad;
  final h = math.pow(math.sin(dLat / 2), 2) +
      math.cos(lat1 * rad) * math.cos(lat2 * rad) * math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.sqrt(h));
}

String timeAgo(int ts, [int? now]) {
  if (ts <= 0) return '';
  final mins = (((now ?? DateTime.now().millisecondsSinceEpoch) - ts) / 60000).floor();
  if (mins < 1) return 'just now';
  if (mins < 60) return '$mins min ago';
  if (mins < 48 * 60) return '${mins ~/ 60} h ago';
  return '${mins ~/ (60 * 24)} d ago';
}

String speedText(double mps) => '${(mps * 2.23694).round()} mph';

/// "Sarah asked you to share Sedan with Hockey carpool."
class CarShareRequest {
  CarShareRequest({required this.id, required this.carName, required this.convoyName, required this.fromName, required this.at});
  final String id;
  final String carName;
  final String convoyName;
  final String fromName;
  final int at;

  factory CarShareRequest.fromMap(String id, Map m) => CarShareRequest(
        id: id,
        carName: (m['carName'] as String?) ?? 'Your car',
        convoyName: (m['convoyName'] as String?) ?? 'a convoy',
        fromName: (m['fromName'] as String?) ?? 'Someone',
        at: (m['at'] as num?)?.toInt() ?? 0,
      );
}
