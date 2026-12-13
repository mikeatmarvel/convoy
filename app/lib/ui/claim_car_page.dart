import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../main.dart' show pendingCarCode;
import '../services/url_cleanup.dart';
import '../state/app_state.dart';
import 'sharing_consent.dart';
import 'theme.dart';

/// Shown right after sign-in when the person arrived by scanning the QR on a car.
/// Adds the car on its own (and a "Family" circle if they have none), then one optional
/// question: share your own location too?
class ClaimCarPage extends StatefulWidget {
  const ClaimCarPage({super.key, required this.code});
  final String code;

  @override
  State<ClaimCarPage> createState() => _ClaimCarPageState();
}

enum _Step { working, done, failed }

class _ClaimCarPageState extends State<ClaimCarPage> {
  _Step _step = _Step.working;
  String _carName = 'Your car';
  String? _circleName;
  bool _madeCircle = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _claim();
  }

  Future<void> _claim() async {
    setState(() => _step = _Step.working);
    try {
      final s = AppState.instance;
      final res = await s.claimCar(widget.code, ensureCircle: true);
      clearCarCodeFromUrl();
      final created = res['createdCircle'] as Map?;
      setState(() {
        _carName = (res['name'] as String?) ?? 'Your car';
        _madeCircle = created != null;
        _circleName = created?['name'] as String? ?? s.selectedCircle?.name;
        _step = _Step.done;
      });
    } on FirebaseFunctionsException catch (e) {
      setState(() {
        _error = switch (e.code) {
          'deadline-exceeded' => 'That code expired. Tap "New code" on the car and scan again.',
          'not-found' => 'That code was already used or has expired. Tap "New code" on the car and scan again.',
          _ => "Couldn't add the car (${e.code}). Check your connection and try again.",
        };
        _step = _Step.failed;
      });
    } catch (e) {
      setState(() {
        _error = "Couldn't add the car. Check your connection and try again.";
        _step = _Step.failed;
      });
    }
  }

  void _finish() {
    clearCarCodeFromUrl();
    pendingCarCode.value = null; // Root moves on to the map (or circle setup if the claim failed)
  }

  Future<void> _shareToo() async {
    final s = AppState.instance;
    final circle = s.selectedCircle;
    if (circle != null) {
      final ok = await askToShareLocation(context, circleName: circle.name, memberCount: circle.members.length);
      if (ok) await s.setSharing(circle.id, true);
    }
    _finish();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = ConvoyColors.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(Space.s6),
              child: switch (_step) {
                _Step.working => Column(mainAxisSize: MainAxisSize.min, children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: Space.s5),
                    Text('Adding your car…', style: t.titleMedium),
                  ]),
                _Step.failed => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Icon(Icons.error_outline, size: 48, color: c.danger),
                    const SizedBox(height: Space.s4),
                    Text(_error, style: t.bodyLarge, textAlign: TextAlign.center),
                    const SizedBox(height: Space.s6),
                    FilledButton(onPressed: _claim, child: const Text('Try again')),
                    TextButton(onPressed: _finish, child: const Text('Skip for now')),
                  ]),
                _Step.done => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    CircleAvatar(
                      radius: 40,
                      backgroundColor: c.success.withValues(alpha: 0.15),
                      child: Icon(Icons.directions_car, size: 40, color: c.success),
                    ),
                    const SizedBox(height: Space.s5),
                    Text('$_carName is on your map', style: t.headlineSmall, textAlign: TextAlign.center),
                    const SizedBox(height: Space.s2),
                    Text(
                      _madeCircle
                          ? 'We started a circle called ${_circleName ?? 'Family'} for you. Invite people to it any time.'
                          : 'It shows up for everyone in ${_circleName ?? 'your circle'}.',
                      style: t.bodyLarge?.copyWith(color: c.inkMuted),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: Space.s8),
                    FilledButton(onPressed: _finish, child: const Text('See the map')),
                    TextButton(onPressed: _shareToo, child: const Text('Share my location too')),
                  ]),
              },
            ),
          ),
        ),
      ),
    );
  }
}
