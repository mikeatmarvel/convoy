import 'package:flutter/material.dart';

import '../services/location_sharing.dart';
import '../state/app_state.dart';
import '../state/models.dart';
import 'activity_page.dart';
import 'add_car_page.dart';
import 'car_convoys.dart';
import 'circle_page.dart';
import 'detail_sheets.dart';
import 'map/fleet_map.dart';
import 'onboarding_pages.dart';
import 'sharing_consent.dart';
import 'theme.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _mapKey = GlobalKey<FleetMapState>();
  final _state = AppState.instance;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_state, LocationSharing.instance]),
      builder: (context, _) {
        final circle = _state.selectedCircle;
        final pins = _state.pinsForSelectedCircle();
        final sheetHeight = MediaQuery.of(context).size.height * 0.36;
        return Scaffold(
          body: Stack(children: [
            Positioned.fill(
              child: FleetMap(
                key: _mapKey,
                pins: pins,
                places: circle?.places.values.toList() ?? const [],
                bottomPadding: sheetHeight,
                onLongPress: (latLng) => _addPlace(latLng),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(children: [
                  Row(children: [
                    _RoundButton(
                      icon: Icons.settings_outlined,
                      onTap: circle == null ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => CirclePage(circleId: circle.id))),
                    ),
                    const Spacer(),
                    _CircleSwitcher(state: _state),
                    const Spacer(),
                    _RoundButton(
                      icon: Icons.notifications_none,
                      onTap: circle == null ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => ActivityPage(circleId: circle.id))),
                    ),
                  ]),
                  for (final r in _state.carRequests.take(2))
                    Padding(padding: const EdgeInsets.only(top: 10), child: CarShareRequestBanner(request: r)),
                  if (circle != null && !_state.sharingWith(circle.id))
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Material(
                        color: ConvoyColors.of(context).pausedBg,
                        borderRadius: BorderRadius.circular(Radii.md),
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.location_off_outlined),
                          title: Text("You're not sharing with ${circle.name}"),
                          trailing: TextButton(onPressed: () => _turnOnSharing(circle), child: const Text('Share')),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
            Positioned(
              right: 16,
              bottom: sheetHeight + 16,
              child: Column(children: [
                _RoundButton(icon: Icons.center_focus_strong, onTap: () => _mapKey.currentState?.fitAll()),
              ]),
            ),
            DraggableScrollableSheet(
              initialChildSize: 0.36,
              minChildSize: 0.14,
              maxChildSize: 0.85,
              builder: (context, scroll) => _PeopleSheet(
                scroll: scroll,
                state: _state,
                pins: pins,
                onTapPin: (id) => _mapKey.currentState?.follow(id),
                onAdd: () => _showAddMenu(circle),
              ),
            ),
          ]),
        );
      },
    );
  }

  Future<void> _turnOnSharing(Circle circle) async {
    final ok = await askToShareLocation(context, circleName: circle.name, memberCount: circle.members.length);
    if (ok) await _state.setSharing(circle.id, true);
  }

  void _showAddMenu(Circle? circle) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.directions_car_outlined),
            title: const Text('Add a car'),
            subtitle: const Text('Tap + in Convoy on the car, then scan'),
            onTap: () {
              Navigator.pop(ctx);
              openAddCar(context);
            },
          ),
          if (circle != null)
            ListTile(
              leading: const Icon(Icons.person_add_alt),
              title: Text('Invite to ${circle.name}'),
              onTap: () {
                Navigator.pop(ctx);
                showInviteCode(context, circle.name, circle.inviteCode);
              },
            ),
          if (circle != null)
            ListTile(
              leading: const Icon(Icons.add_location_alt_outlined),
              title: const Text('Add a place here'),
              subtitle: const Text('Or long-press anywhere on the map'),
              onTap: () async {
                Navigator.pop(ctx);
                final c = _mapKey.currentState?.center();
                if (c != null) _addPlace(c);
              },
            ),
          ListTile(
            leading: const Icon(Icons.group_add_outlined),
            title: const Text('Create or join another convoy'),
            onTap: () {
              Navigator.pop(ctx);
              _createOrJoin();
            },
          ),
        ]),
      ),
    );
  }

  void _createOrJoin() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.group_add), title: const Text('Create a convoy'), onTap: () {
            Navigator.pop(ctx);
            showCreateCircleDialog(context);
          }),
          ListTile(leading: const Icon(Icons.vpn_key_outlined), title: const Text('Join with invite code'), onTap: () {
            Navigator.pop(ctx);
            showJoinCircleDialog(context);
          }),
        ]),
      ),
    );
  }

  Future<void> _addPlace(GeoPoint at) async {
    final circle = _state.selectedCircle;
    if (circle == null) return;
    final name = TextEditingController();
    double radius = 150;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text('New place for ${circle.name}'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, autofocus: true, textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name', hintText: 'Home, School, Work…')),
            const SizedBox(height: 16),
            Text('Radius: ${radius.round()} m'),
            Slider(value: radius, min: 50, max: 1000, divisions: 19, onChanged: (v) => setD(() => radius = v)),
            const Text('Everyone in the convoy gets an alert when people or cars arrive or leave.', style: TextStyle(fontSize: 12)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok == true && name.text.trim().isNotEmpty) {
      await _state.addPlace(circle.id, name.text.trim(), at.lat, at.lng, radius);
    }
  }
}

class _CircleSwitcher extends StatelessWidget {
  const _CircleSwitcher({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final c = state.selectedCircle;
    return Material(
      elevation: 3,
      borderRadius: BorderRadius.circular(24),
      color: Theme.of(context).colorScheme.surface,
      child: PopupMenuButton<String>(
        onSelected: state.selectCircle,
        itemBuilder: (_) => [
          for (final circle in state.circles.values)
            PopupMenuItem(value: circle.id, child: Text(circle.name)),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(c?.name ?? 'Convoy', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
            const Icon(Icons.expand_more),
          ]),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, this.onTap});
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
        elevation: 3,
        shape: const CircleBorder(),
        color: Theme.of(context).colorScheme.surface,
        child: IconButton(icon: Icon(icon), onPressed: onTap),
      );
}

/// Life360-style member list: people first, then cars.
class _PeopleSheet extends StatelessWidget {
  const _PeopleSheet({required this.scroll, required this.state, required this.pins, required this.onTapPin, required this.onAdd});
  final ScrollController scroll;
  final AppState state;
  final List<Pin> pins;
  final void Function(String) onTapPin;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final circle = state.selectedCircle;
    final now = DateTime.now().millisecondsSinceEpoch;
    final pinById = {for (final p in pins) p.id: p};

    // Every member is listed, including those who paused sharing.
    final people = <Widget>[];
    final me = state.pins[state.uid];
    if (me != null) people.add(_personTile(context, me, now, sharing: circle != null && state.sharingWith(circle.id)));
    for (final m in circle?.members.values ?? const <Member>[]) {
      if (m.uid == state.uid) continue;
      final p = pinById[m.uid];
      people.add(p != null && m.sharing
          ? _personTile(context, p, now, sharing: true)
          : ListTile(
              leading: _Avatar(name: m.name, color: PinColors.paused),
              title: Text(m.name),
              subtitle: const Text('Location paused'),
              trailing: _hiddenIcon(context, m.uid),
              onTap: () => showPersonSheet(context, uid: m.uid, name: m.name),
            ));
    }
    final cars = pins.where((p) => p.kind == PinKind.car).toList()..sort((a, b) => a.label.compareTo(b.label));

    return Material(
      elevation: 8,
      color: scheme.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: ListView(
        controller: scroll,
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Center(child: Container(margin: const EdgeInsets.symmetric(vertical: 10), width: 40, height: 4,
              decoration: BoxDecoration(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(2)))),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 0),
            child: Row(children: [
              Text('People', style: Theme.of(context).textTheme.titleMedium),
              const Spacer(),
              FilledButton.tonalIcon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Add')),
            ]),
          ),
          ...people,
          if (cars.isNotEmpty)
            Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 4), child: Text('Cars', style: Theme.of(context).textTheme.titleMedium)),
          for (final car in cars)
            ListTile(
              leading: _Avatar(icon: Icons.directions_car, color: car.isMoving(now) ? PinColors.carMoving : PinColors.carParked),
              title: Text(car.label),
              subtitle: Text(_carStatus(car, now)),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (state.hiddenFrom.contains(car.id)) _hiddenIcon(context, car.id)!,
                const Icon(Icons.chevron_right),
              ]),
              onTap: () => showCarSheet(context, car: car, onShowOnMap: () => onTapPin(car.id)),
            ),
          if (state.mutedCarChoices.isNotEmpty)
            ListTile(
              dense: true,
              leading: const Icon(Icons.visibility_off_outlined),
              title: Text('${state.mutedCarChoices.length} removed from your list'),
              onTap: () => showHiddenCarsSheet(context),
            ),
          if (cars.isEmpty)
            const ListTile(
              leading: Icon(Icons.directions_car_outlined),
              title: Text('No cars yet'),
              subtitle: Text('Open Convoy on your car, tap +, and scan the code with this phone.'),
            ),
        ],
      ),
    );
  }

  Widget _personTile(BuildContext context, Pin p, int now, {required bool sharing}) {
    final place = state.placeFor(p);
    final String status;
    if (p.isMe && !sharing) {
      status = 'Not sharing with this convoy';
    } else if (!p.hasFix) {
      status = 'Waiting for location…';
    } else if (p.isMoving(now)) {
      status = 'Driving · ${speedText(p.speed)}';
    } else {
      status = '${place != null ? 'At $place' : 'Here'} · ${timeAgo(p.ts, now)}';
    }
    return ListTile(
      leading: _Avatar(name: p.name, color: p.isMe ? PinColors.me : PinColors.person),
      title: Text(p.isMe ? '${p.name} (you)' : p.name),
      subtitle: Text(status),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (!p.isMe && state.hiddenFrom.contains(p.id)) _hiddenIcon(context, p.id)!,
        if (p.battery != null) _Battery(level: p.battery!, charging: p.charging),
      ]),
      onTap: p.isMe
          ? () => onTapPin(p.id)
          : () => showPersonSheet(context, uid: p.id, name: p.name, onShowOnMap: () => onTapPin(p.id)),
    );
  }

  /// Shown next to anyone you've hidden your location from.
  Widget? _hiddenIcon(BuildContext context, String uid) => state.hiddenFrom.contains(uid)
      ? Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Tooltip(
            message: "Can't see you",
            child: Icon(Icons.location_off_outlined, size: 18, color: ConvoyColors.of(context).inkMuted),
          ),
        )
      : null;

  String _carStatus(Pin car, int now) {
    if (!car.hasFix) return 'Waiting for GPS…';
    if (car.isMoving(now)) return 'Driving · ${speedText(car.speed)}';
    final place = state.placeFor(car);
    return 'Parked${place != null ? ' at $place' : ''} · ${timeAgo(car.ts, now)}';
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({this.name, this.icon, required this.color});
  final String? name;
  final IconData? icon;
  final Color color;

  @override
  Widget build(BuildContext context) => CircleAvatar(
        backgroundColor: color,
        foregroundColor: PinColors.on(color),
        child: icon != null
            ? Icon(icon, size: 20)
            : Text((name == null || name!.isEmpty) ? '?' : name!.characters.first.toUpperCase(),
                style: const TextStyle(fontWeight: FontWeight.bold)),
      );
}

class _Battery extends StatelessWidget {
  const _Battery({required this.level, required this.charging});
  final int level;
  final bool charging;

  @override
  Widget build(BuildContext context) {
    final icon = charging
        ? Icons.battery_charging_full
        : level > 80
            ? Icons.battery_full
            : level > 50
                ? Icons.battery_5_bar
                : level > 20
                    ? Icons.battery_3_bar
                    : Icons.battery_alert;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 18, color: level <= 20 && !charging ? ConvoyColors.of(context).danger : ConvoyColors.of(context).inkMuted),
      Text('$level%', style: TextStyle(fontWeight: FontWeight.w600, color: level <= 20 && !charging ? ConvoyColors.of(context).danger : ConvoyColors.of(context).inkMuted)),
    ]);
  }
}
