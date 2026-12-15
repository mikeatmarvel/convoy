import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../state/models.dart';
import 'car_convoys.dart';
import 'map/pin_icons.dart';

/// Tap a person in the list: see them on the map, or stop sharing your location with just them.
Future<void> showPersonSheet(
  BuildContext context, {
  required String uid,
  required String name,
  VoidCallback? onShowOnMap,
}) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: AppState.instance,
      builder: (ctx, _) {
        final s = AppState.instance;
        final sharing = !s.hiddenFrom.contains(uid);
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              title: Text(name, style: Theme.of(ctx).textTheme.titleLarge),
            ),
            if (onShowOnMap != null)
              ListTile(
                leading: const Icon(Icons.my_location),
                title: const Text('Show on map'),
                onTap: () {
                  Navigator.pop(ctx);
                  onShowOnMap();
                },
              ),
            SwitchListTile(
              secondary: Icon(sharing ? Icons.location_on_outlined : Icons.location_off_outlined),
              title: Text('Share my location with $name'),
              subtitle: Text(sharing ? 'In every convoy you share' : '$name can\'t see you'),
              value: sharing,
              onChanged: (on) => _run(ctx, () => s.setHiddenFrom(uid, !on)),
            ),
            const SizedBox(height: 8),
          ]),
        );
      },
    ),
  );
}

/// Tap a car in the list. Someone else's car: stop sharing your location with it, or remove it from
/// your list. Your own car: who sees it, rename, remove.
Future<void> showCarSheet(BuildContext context, {required Pin car, VoidCallback? onShowOnMap}) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: AppState.instance,
      builder: (ctx, _) {
        final s = AppState.instance;
        final sharing = !s.hiddenFrom.contains(car.id);
        final danger = Theme.of(ctx).colorScheme.error;
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(title: Text(car.label, style: Theme.of(ctx).textTheme.titleLarge)),
            if (onShowOnMap != null)
              ListTile(
                leading: const Icon(Icons.my_location),
                title: const Text('Show on map'),
                onTap: () {
                  Navigator.pop(ctx);
                  onShowOnMap();
                },
              ),
            if (!car.isMine && s.isFollowed(car.id) && !s.inConvoyWithCar(car.id))
              SwitchListTile(
                secondary: Icon(s.showsMeOnCar(car.id) ? Icons.location_on_outlined : Icons.location_off_outlined),
                title: const Text('Show me on this car'),
                subtitle: Text(s.showsMeOnCar(car.id) ? 'You show up on its screen' : "You don't show up on its screen"),
                value: s.showsMeOnCar(car.id),
                onChanged: (on) => _run(ctx, () => s.setShowOnCar(car.id, on)),
              ),
            if (!car.isMine) ...[
              if (!s.isFollowed(car.id) || s.inConvoyWithCar(car.id)) SwitchListTile(
                secondary: Icon(sharing ? Icons.location_on_outlined : Icons.location_off_outlined),
                title: const Text('Share my location with this car'),
                subtitle: Text(sharing ? 'You show up on its screen' : "You don't show up on its screen"),
                value: sharing,
                onChanged: (on) => _run(ctx, () => s.setHiddenFrom(car.id, !on)),
              ),
              if (s.isFollowed(car.id) && car.ownerName == null)
                ListTile(
                  leading: const Icon(Icons.key_outlined),
                  title: const Text('This is my car'),
                  subtitle: const Text('Name it, color it, share it with your convoys'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _run(context, () => s.ownCar(car.id));
                  },
                ),
              if (s.isFollowed(car.id))
                ListTile(
                  leading: Icon(Icons.visibility_off_outlined, color: danger),
                  title: Text('Stop following', style: TextStyle(color: danger)),
                  subtitle: const Text('It leaves your map. Scan its code again to get it back'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _run(context, () => s.unfollowCar(car.id));
                  },
                )
              else
                ListTile(
                  leading: Icon(Icons.visibility_off_outlined, color: danger),
                  title: Text('Remove from my list', style: TextStyle(color: danger)),
                  subtitle: const Text('Only changes what you see'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _run(context, () => s.setCarMuted(car.id, true));
                  },
                ),
            ],
            if (car.isMine) ...[
              ListTile(
                leading: const Icon(Icons.group_outlined),
                title: const Text('Who can see this car'),
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => WhoCanSeeCarPage(carId: car.id, carName: car.name)));
                },
              ),
              SwitchListTile(
                secondary: const Icon(Icons.phone_iphone),
                title: const Text('Fill in with my phone'),
                subtitle: const Text("When the car has no signal, your phone updates it while you drive"),
                value: s.phoneFallbackCar == car.id,
                onChanged: (on) => _run(ctx, () => s.setPhoneFallbackCar(on ? car.id : null)),
              ),
              ListTile(
                leading: Icon(Icons.circle, color: PinIcons.carColor(car.color) ?? Theme.of(ctx).disabledColor),
                title: const Text('Color'),
                subtitle: const Text('Everyone sees this color'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickColor(context, car);
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Rename'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _rename(context, car);
                },
              ),
              ListTile(
                leading: Icon(Icons.delete_outline, color: danger),
                title: Text('Remove car', style: TextStyle(color: danger)),
                subtitle: const Text('Sold it? It leaves every map'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await _remove(context, car);
                },
              ),
            ],
            const SizedBox(height: 8),
          ]),
        );
      },
    ),
  );
}

/// Bring back cars you removed from your list.
Future<void> showHiddenCarsSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: AppState.instance,
      builder: (ctx, _) {
        final s = AppState.instance;
        final cars = s.mutedCarChoices;
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(title: Text('Removed cars', style: Theme.of(ctx).textTheme.titleLarge)),
            if (cars.isEmpty) const ListTile(title: Text('None')),
            for (final c in cars)
              ListTile(
                leading: const Icon(Icons.directions_car_outlined),
                title: Text(c.value),
                trailing: TextButton(onPressed: () => _run(ctx, () => s.setCarMuted(c.key, false)), child: const Text('Show')),
              ),
            const SizedBox(height: 8),
          ]),
        );
      },
    ),
  );
}

/// Same palette as the car app (PinColors.PALETTE).
const carPalette = {
  'Blue': '#1A73E8',
  'Red': '#D93025',
  'Green': '#188038',
  'Orange': '#F29900',
  'Purple': '#9334E6',
  'Teal': '#12B5CB',
  'Pink': '#E52592',
  'Gray': '#5F6368',
};

Future<void> _pickColor(BuildContext context, Pin car) async {
  final picked = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${car.name} color', style: Theme.of(ctx).textTheme.titleLarge),
          const SizedBox(height: 16),
          Wrap(spacing: 16, runSpacing: 16, children: [
            for (final e in carPalette.entries)
              Tooltip(
                message: e.key,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => Navigator.pop(ctx, e.value),
                  child: CircleAvatar(
                    radius: 22,
                    backgroundColor: PinIcons.carColor(e.value),
                    child: car.color == e.value ? const Icon(Icons.check, color: Colors.white) : null,
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 8),
          TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('Default')),
        ]),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  await _run(context, () => AppState.instance.setCarColor(car.id, picked.isEmpty ? null : picked));
}

Future<void> _rename(BuildContext context, Pin car) async {
  final ctrl = TextEditingController(text: car.name);
  final name = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Rename car'),
      content: TextField(controller: ctrl, maxLength: 40, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
      ],
    ),
  );
  if (name != null && name.isNotEmpty && context.mounted) {
    await _run(context, () => AppState.instance.renameCar(car.id, name));
  }
}

Future<void> _remove(BuildContext context, Pin car) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Remove ${car.name}?'),
      content: const Text('It disappears from your account and from every phone and car in your convoys. To add it back, scan its code again.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Remove'),
        ),
      ],
    ),
  );
  if (ok == true && context.mounted) await _run(context, () => AppState.instance.removeCar(car.id));
}

Future<void> _run(BuildContext context, Future<void> Function() action) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await action();
  } catch (_) {
    messenger?.showSnackBar(const SnackBar(content: Text("Couldn't save. Try again.")));
  }
}
