import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/app_state.dart';
import '../state/models.dart';
import 'onboarding_pages.dart';
import 'sharing_consent.dart';

/// Per-circle settings: my sharing switch, members, which of my cars this circle sees, places.
class CirclePage extends StatelessWidget {
  const CirclePage({super.key, required this.circleId});
  final String circleId;

  @override
  Widget build(BuildContext context) {
    final s = AppState.instance;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final c = s.circles[circleId];
        if (c == null) return const Scaffold(body: Center(child: Text('You left this circle.')));
        final me = c.members[s.uid];
        final myCars = s.pins.values.where((p) => p.isMine).toList()..sort((a, b) => a.name.compareTo(b.name));
        final otherCars = c.cars.keys.where((id) => !s.myCarIds.contains(id)).map((id) => s.pins[id]).whereType<Pin>().toList();

        return Scaffold(
          appBar: AppBar(title: Text(c.name)),
          body: ListView(children: [
            _Header('My location'),
            SwitchListTile(
              secondary: const Icon(Icons.share_location),
              title: Text('Share my location with ${c.name}'),
              subtitle: Text(me?.sharing == true ? 'People in this circle can see you' : 'Paused — they see "Location paused"'),
              value: me?.sharing == true,
              onChanged: (on) async {
                if (on) {
                  final ok = await askToShareLocation(context, circleName: c.name, memberCount: c.members.length);
                  if (!ok) return;
                }
                await s.setSharing(c.id, on);
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('Place alerts'),
              subtitle: const Text('Arrivals and departures for this circle'),
              value: me?.notify ?? true,
              onChanged: (on) => s.setNotify(c.id, on),
            ),

            _Header('Members'),
            for (final m in c.members.values)
              ListTile(
                leading: CircleAvatar(child: Text(m.name.isEmpty ? '?' : m.name.characters.first.toUpperCase())),
                title: Text(m.uid == s.uid ? '${m.name} (you)' : m.name),
                subtitle: Text([if (m.role == 'admin') 'Admin', m.sharing ? 'Sharing location' : 'Location paused'].join(' · ')),
              ),
            ListTile(
              leading: const Icon(Icons.person_add_alt),
              title: const Text('Invite someone'),
              subtitle: Text('Invite code ${c.inviteCode}'),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: c.inviteCode));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invite code copied')));
                },
              ),
              onTap: () => showInviteCode(context, c.name, c.inviteCode),
            ),

            _Header('Cars in this circle'),
            if (myCars.isEmpty && otherCars.isEmpty)
              const ListTile(title: Text('No cars yet'), subtitle: Text('Add a car from the map with the + button.')),
            for (final car in myCars)
              SwitchListTile(
                secondary: const Icon(Icons.directions_car),
                title: Text(car.name),
                subtitle: const Text('Your car'),
                value: c.cars.containsKey(car.id),
                onChanged: (on) => s.shareCar(c.id, car.id, on),
              ),
            for (final car in otherCars)
              ListTile(
                leading: const Icon(Icons.directions_car_outlined),
                title: Text(car.name),
                subtitle: Text('Shared by ${c.members[c.cars[car.id]]?.name ?? 'a member'}'),
              ),
            for (final car in myCars)
              ListTile(
                dense: true,
                leading: const SizedBox(width: 24),
                title: Text('Manage ${car.name}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _manageCar(context, car),
              ),

            _Header('Places'),
            if (c.places.isEmpty)
              const ListTile(title: Text('No places yet'), subtitle: Text('Long-press the map to add Home, School, Work…')),
            for (final p in c.places.values)
              ListTile(
                leading: const Icon(Icons.place_outlined),
                title: Text(p.name),
                subtitle: Text('${p.radius.round()} m radius'),
                trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => s.deletePlace(c.id, p.id)),
              ),

            const SizedBox(height: 24),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.logout),
                label: const Text('Leave circle'),
                style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                onPressed: () async {
                  final ok = await _confirm(context, 'Leave ${c.name}?',
                      'They will stop seeing you and any cars you added. You can rejoin with the invite code.');
                  if (ok) {
                    await s.leaveCircle(c.id);
                    if (context.mounted) Navigator.pop(context);
                  }
                },
              ),
            ),
            const SizedBox(height: 32),
          ]),
        );
      },
    );
  }

  Future<void> _manageCar(BuildContext context, Pin car) async {
    final s = AppState.instance;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.edit), title: const Text('Rename'), onTap: () => Navigator.pop(ctx, 'rename')),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('Remove from my account'),
            onTap: () => Navigator.pop(ctx, 'remove'),
          ),
        ]),
      ),
    );
    if (!context.mounted) return;
    if (action == 'rename') {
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
      if (name != null && name.isNotEmpty) await s.renameCar(car.id, name);
    } else if (action == 'remove') {
      final ok = await _confirm(context, 'Remove ${car.name}?',
          'It will stop sharing its location with you and your circles. Re-add it by scanning its code again.');
      if (ok) await s.removeCar(car.id);
    }
  }

  Future<bool> _confirm(BuildContext context, String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Yes')),
          ],
        ),
      ) ==
      true;
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}
