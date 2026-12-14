import 'package:flutter/material.dart';

import '../main.dart' show pendingCarCode;
import '../services/url_cleanup.dart';
import '../state/app_state.dart';
import 'car_convoys.dart';
import 'sharing_consent.dart';
import 'theme.dart';

/// Shown right after sign-in when the person arrived by scanning the QR on a car.
/// Runs the scan flow (who can see this car / ask the owner / move it to me), then one
/// optional question: share your own location too?
class ClaimCarPage extends StatefulWidget {
  const ClaimCarPage({super.key, required this.code});
  final String code;

  @override
  State<ClaimCarPage> createState() => _ClaimCarPageState();
}

enum _Step { flow, done }

class _ClaimCarPageState extends State<ClaimCarPage> {
  _Step _step = _Step.flow;
  String _carName = 'Your car';
  bool _madeConvoy = false;

  void _flowFinished(Map? res) {
    clearCarCodeFromUrl();
    if (res?['status'] != 'mine') return _finish();
    if (res!['isNew'] == false && res['movedFromAnotherAccount'] != true) return _finish(); // nothing new to celebrate
    setState(() {
      _carName = (res!['name'] as String?) ?? 'Your car';
      _madeConvoy = res['createdCircle'] != null;
      _step = _Step.done;
    });
  }

  void _finish() {
    clearCarCodeFromUrl();
    pendingCarCode.value = null; // Root moves on to the map (or convoy setup if nothing was added)
  }

  Future<void> _shareToo() async {
    final s = AppState.instance;
    final convoy = s.selectedCircle;
    if (convoy != null) {
      final ok = await askToShareLocation(context, circleName: convoy.name, memberCount: convoy.members.length);
      if (ok) await s.setSharing(convoy.id, true);
    }
    _finish();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = ConvoyColors.of(context);
    if (_step == _Step.flow) {
      return Scaffold(body: SafeArea(child: CarScanFlow(code: widget.code, ensureConvoy: true, onFinished: _flowFinished)));
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(Space.s6),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                CircleAvatar(
                  radius: 40,
                  backgroundColor: c.success.withValues(alpha: 0.15),
                  child: Icon(Icons.directions_car, size: 40, color: c.success),
                ),
                const SizedBox(height: Space.s5),
                Text('$_carName is on your map', style: t.headlineSmall, textAlign: TextAlign.center),
                const SizedBox(height: Space.s2),
                Text(
                  _madeConvoy
                      ? 'We made a Family convoy for you. Invite people anytime.'
                      : 'Tap the car anytime to choose who sees it.',
                  style: t.bodyLarge?.copyWith(color: c.inkMuted),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: Space.s8),
                FilledButton(onPressed: _finish, child: const Text('See the map')),
                TextButton(onPressed: _shareToo, child: const Text('Share my location too')),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
