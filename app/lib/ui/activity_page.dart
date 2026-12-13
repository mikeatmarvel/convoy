import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../state/models.dart';

/// Arrivals and departures at the circle's places, newest first.
class ActivityPage extends StatelessWidget {
  const ActivityPage({super.key, required this.circleId});
  final String circleId;

  @override
  Widget build(BuildContext context) {
    final circle = AppState.instance.circles[circleId];
    return Scaffold(
      appBar: AppBar(title: Text('${circle?.name ?? 'Convoy'} activity')),
      body: StreamBuilder<List<ActivityItem>>(
        stream: AppState.instance.activity(circleId),
        builder: (context, snap) {
          final items = snap.data ?? const [];
          if (snap.connectionState == ConnectionState.waiting && items.isEmpty) {
            return const Center(child: CircularProgressIndicator());
          }
          if (items.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text('No activity yet.\nAdd places like Home or School to get arrival and departure alerts.',
                    textAlign: TextAlign.center),
              ),
            );
          }
          return ListView.separated(
            itemCount: items.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, i) => ListTile(
              leading: Icon(items[i].kind == 'c' ? Icons.directions_car : Icons.person_pin_circle_outlined),
              title: Text(items[i].text),
              subtitle: Text(timeAgo(items[i].ts)),
            ),
          );
        },
      ),
    );
  }
}
