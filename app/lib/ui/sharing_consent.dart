import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/location_sharing.dart';

/// Explains exactly what gets shared and with whom *before* any system permission prompt.
/// Returns true if the user chose to share and location permission was granted.
Future<bool> askToShareLocation(BuildContext context, {required String circleName, int? memberCount}) async {
  final yes = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) {
      final t = Theme.of(ctx).textTheme;
      Widget row(IconData i, String title, String sub) => ListTile(
            leading: Icon(i),
            title: Text(title),
            subtitle: Text(sub),
            contentPadding: EdgeInsets.zero,
          );
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Share your location with $circleName?', style: t.headlineSmall),
              const SizedBox(height: 8),
              Text(
                memberCount == null
                    ? 'Only people in this convoy will see it.'
                    : 'Only the $memberCount people in this convoy will see it.',
                style: t.bodyMedium,
              ),
              const SizedBox(height: 12),
              row(Icons.place_outlined, 'Your live location', 'Where you are, updated as you move'),
              row(Icons.battery_5_bar_outlined, 'Battery and speed', 'So they know if your phone is about to die or you\'re driving'),
              row(Icons.notifications_outlined, 'Place alerts', 'Like "arrived at Home" for places the convoy saves'),
              if (!kIsWeb)
                row(Icons.lock_clock_outlined, 'Choose "Allow all the time"',
                    'That keeps your convoy up to date when the app is closed. You can pick "While using" instead.'),
              if (kIsWeb)
                row(Icons.web_outlined, 'On the web, sharing runs only while this page is open',
                    'Install the iPhone or Android app for sharing in the background.'),
              const SizedBox(height: 8),
              Text('You can stop sharing with any convoy at any time.', style: t.bodySmall),
              const SizedBox(height: 16),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Padding(padding: EdgeInsets.all(12), child: Text('Share my location'))),
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
            ],
          ),
        ),
      );
    },
  );
  if (yes != true) return false;
  final p = await LocationSharing.instance.request();
  if (p == SharingPermission.denied && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Location is off for Convoy. Turn it on in Settings to share.'),
    ));
  }
  return p != SharingPermission.denied;
}
