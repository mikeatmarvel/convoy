import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../state/models.dart';
import 'car_convoys.dart';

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

/// Tap a car in the list: see it on the map; for your own car, choose who sees it, rename or remove it.
Future<void> showCarSheet(BuildContext context, {required Pin car, VoidCallback? onShowOnMap}) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text(car.name, style: Theme.of(ctx).textTheme.titleLarge)),
        if (onShowOnMap != null)
          ListTile(
            leading: const Icon(Icons.my_location),
            title: const Text('Show on map'),
            onTap: () {
              Navigator.pop(ctx);
              onShowOnMap();
            },
          ),
        if (car.isMine) ...[
          ListTile(
            leading: const Icon(Icons.group_outlined),
            title: const Text('Who can see this car'),
            onTap: () {
              Navigator.pop(ctx);
              Navigator.push(context, MaterialPageRoute(builder: (_) => WhoCanSeeCarPage(carId: car.id, carName: car.name)));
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
            leading: Icon(Icons.delete_outline, color: Theme.of(ctx).colorScheme.error),
            title: Text('Remove car', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            onTap: () async {
              Navigator.pop(ctx);
              await _remove(context, car);
            },
          ),
        ],
        const SizedBox(height: 8),
      ]),
    ),
  );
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
      content: const Text('It leaves your account and every convoy. To add it back, scan its code again.'),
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
