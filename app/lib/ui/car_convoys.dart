import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../state/models.dart' show CarShareRequest;
import 'theme.dart';

/// One row in "Who can see this car?".
class ConvoyOption {
  ConvoyOption(this.id, this.name, {this.people = 0, this.cars = 0, this.checked = false, this.member = true});
  final String id;
  final String name;
  final int people;
  final int cars;
  bool checked;

  /// False when the car joined this convoy through someone's request and the owner isn't in it.
  final bool member;

  static List<ConvoyOption> listFrom(dynamic raw) => ((raw as List?) ?? const [])
      .map((e) => e as Map)
      .map((m) => ConvoyOption(
            m['id'] as String,
            (m['name'] as String?) ?? 'Convoy',
            people: (m['people'] as num?)?.toInt() ?? 0,
            cars: (m['cars'] as num?)?.toInt() ?? 0,
            checked: m['checked'] == true,
            member: m['member'] != false,
          ))
      .toList();

  String get subtitle {
    if (!member) return 'Shared when someone asked';
    final p = '$people ${people == 1 ? 'person' : 'people'}';
    if (cars == 0) return p;
    return '$p · $cars other ${cars == 1 ? 'car' : 'cars'}';
  }
}

// ---------------------------------------------------------------------------------------------
// The whole "scanned a car's code" flow. The server answers with one of three outcomes and each
// gets exactly one screen:
//   mine   → Who can see this car?
//   member → it's on Sarah's account → ask Sarah to share it
//   other  → it's on a stranger's account → Move to my account? (explicit)

class CarScanFlow extends StatefulWidget {
  const CarScanFlow({super.key, required this.code, this.name, this.ensureConvoy = false, required this.onFinished});
  final String code;
  final String? name;

  /// First run from a car's QR: if the person has no convoy yet, the server starts "Family".
  final bool ensureConvoy;

  /// Called with the last server result (null if the person backed out).
  final void Function(Map? result) onFinished;

  @override
  State<CarScanFlow> createState() => _CarScanFlowState();
}

enum _Stage { working, following, pick, already, ask, move, failed }

class _CarScanFlowState extends State<CarScanFlow> {
  _Stage _stage = _Stage.working;
  Map? _res;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _claim();
  }

  Future<void> _claim({bool confirmMove = false}) async {
    setState(() => _stage = _Stage.working);
    try {
      final res = await AppState.instance.claimCar(widget.code,
          name: widget.name, ensureCircle: widget.ensureConvoy, confirmMove: confirmMove);
      setState(() {
        _res = res;
        _stage = switch (res['status']) {
          'following' => _Stage.following,
          'member' => _Stage.ask,
          'other' => _Stage.move,
          _ when res['isNew'] == false && res['movedFromAnotherAccount'] != true => _Stage.already,
          _ => _Stage.pick,
        };
      });
    } on FirebaseFunctionsException catch (e) {
      setState(() {
        _error = switch (e.code) {
          'deadline-exceeded' => 'That code expired. Tap + on the car and scan the new code.',
          'not-found' => 'That code was already used or has expired. Tap + on the car and scan the new code.',
          _ => "Couldn't reach Convoy (${e.code}). Check your connection and try again.",
        };
        _stage = _Stage.failed;
      });
    } catch (_) {
      setState(() {
        _error = "Couldn't reach Convoy. Check your connection and try again.";
        _stage = _Stage.failed;
      });
    }
  }

  /// "This is my car": become its owner, then choose which convoys see it.
  Future<void> _own() async {
    final carId = _res?['carId'] as String?;
    if (carId == null) return;
    setState(() => _stage = _Stage.working);
    try {
      final r = await AppState.instance.ownCar(carId);
      setState(() {
        _res = {..._res!, 'status': 'mine', 'convoys': r['convoys'], 'owned': true};
        _stage = _Stage.pick;
      });
    } catch (_) {
      setState(() {
        _error = "Couldn't make you the owner. Someone else may own this car.";
        _stage = _Stage.failed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = ConvoyColors.of(context);
    final res = _res ?? const {};
    final carName = (res['name'] as String?) ?? 'This car';
    return switch (_stage) {
      _Stage.working => Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            const SizedBox(height: Space.s5),
            Text('Checking the car…', style: t.titleMedium),
          ]),
        ),
      _Stage.failed => _Centered(children: [
          Icon(Icons.error_outline, size: 48, color: c.danger),
          const SizedBox(height: Space.s4),
          Text(_error, style: t.bodyLarge, textAlign: TextAlign.center),
          const SizedBox(height: Space.s6),
          FilledButton(onPressed: _claim, child: const Text('Try again')),
          TextButton(onPressed: () => widget.onFinished(null), child: const Text('Not now')),
        ]),
      _Stage.pick => WhoCanSeeCar(
          carId: res['carId'] as String,
          carName: carName,
          initial: ConvoyOption.listFrom(res['convoys']),
          onDone: (_) => widget.onFinished(res),
        ),
      // Scanning shares the car with you. Owning it is optional.
      _Stage.following => _Centered(children: [
          Icon(Icons.check_circle_outline, size: 48, color: c.brand),
          const SizedBox(height: Space.s4),
          Text(res['isNew'] == false ? '$carName is already on your map' : '$carName is on your map',
              style: t.headlineSmall, textAlign: TextAlign.center),
          const SizedBox(height: Space.s2),
          Text('You see where it is. Nobody owns it through you.', style: t.bodyMedium, textAlign: TextAlign.center),
          const SizedBox(height: Space.s6),
          FilledButton(onPressed: () => widget.onFinished(res), child: const Text('Done')),
          if (res['owned'] != true)
            TextButton(onPressed: _own, child: const Text('This is my car')),
        ]),
      _Stage.already => _Centered(children: [
          Icon(Icons.check_circle_outline, size: 48, color: c.brand),
          const SizedBox(height: Space.s4),
          Text('$carName is already on your account', style: t.headlineSmall, textAlign: TextAlign.center),
          const SizedBox(height: Space.s6),
          FilledButton(onPressed: () => widget.onFinished(res), child: const Text('Done')),
          TextButton(
            onPressed: () => setState(() => _stage = _Stage.pick),
            child: const Text('Choose who can see it'),
          ),
        ]),
      _Stage.ask => AskOwnerToShare(
          carId: res['carId'] as String,
          carName: carName,
          ownerName: (res['ownerName'] as String?) ?? 'The owner',
          convoys: ConvoyOption.listFrom(res['convoys']),
          onDone: () => widget.onFinished(res),
        ),
      _Stage.move => MoveCarToMe(
          carName: carName,
          onMove: () => _claim(confirmMove: true),
          onCancel: () => widget.onFinished(null),
        ),
    };
  }
}

/// A full screen around [CarScanFlow], for scans started inside the app.
class CarScanPage extends StatelessWidget {
  const CarScanPage({super.key, required this.code, this.name});
  final String code;
  final String? name;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: SafeArea(
          child: CarScanFlow(
            code: code,
            name: name,
            onFinished: (res) {
              Navigator.pop(context);
              if (res?['movedFromAnotherAccount'] == true) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${res!['name']} is on your account now')));
              }
            },
          ),
        ),
      );
}

// ---------------------------------------------------------------------------------------------
// Who can see this car?

/// Opened from a car in the list: loads the convoys first.
class WhoCanSeeCarPage extends StatefulWidget {
  const WhoCanSeeCarPage({super.key, required this.carId, required this.carName});
  final String carId;
  final String carName;
  @override
  State<WhoCanSeeCarPage> createState() => _WhoCanSeeCarPageState();
}

class _WhoCanSeeCarPageState extends State<WhoCanSeeCarPage> {
  List<ConvoyOption>? _convoys;
  String? _error;

  @override
  void initState() {
    super.initState();
    AppState.instance.carConvoys(widget.carId).then(
          (raw) {
            if (mounted) setState(() => _convoys = ConvoyOption.listFrom(raw));
          },
          onError: (Object _) {
            if (mounted) setState(() => _error = "Couldn't load your convoys. Check your connection.");
          },
        );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: SafeArea(
          child: _convoys == null
              ? Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!))
              : WhoCanSeeCar(
                  carId: widget.carId,
                  carName: widget.carName,
                  initial: _convoys!,
                  onDone: (_) => Navigator.pop(context),
                ),
        ),
      );
}

class WhoCanSeeCar extends StatefulWidget {
  const WhoCanSeeCar({super.key, required this.carId, required this.carName, required this.initial, required this.onDone});
  final String carId;
  final String carName;
  final List<ConvoyOption> initial;
  final void Function(bool saved) onDone;
  @override
  State<WhoCanSeeCar> createState() => _WhoCanSeeCarState();
}

class _WhoCanSeeCarState extends State<WhoCanSeeCar> {
  late final List<ConvoyOption> _convoys = widget.initial;
  bool _busy = false;
  String? _error;

  Future<void> _newConvoy() async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New convoy'),
        content: TextField(
          controller: name,
          autofocus: true,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'e.g. Hockey carpool'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Create')),
        ],
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final s = AppState.instance;
      await s.createCircle(name.text.trim(), sharing: false);
      final id = s.selectedCircleId!;
      setState(() => _convoys.add(ConvoyOption(id, name.text.trim(), people: 1, checked: true)));
    } catch (_) {
      setState(() => _error = "Couldn't create that convoy. Try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AppState.instance.setCarConvoys(widget.carId, [for (final c in _convoys) if (c.checked) c.id]);
      widget.onDone(true);
    } catch (_) {
      setState(() {
        _busy = false;
        _error = "Couldn't save. Check your connection and try again.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = ConvoyColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: ListView(padding: const EdgeInsets.symmetric(vertical: Space.s4), children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.s6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              CircleAvatar(
                radius: 32,
                backgroundColor: PinColors.carParked.withValues(alpha: 0.18),
                child: const Icon(Icons.directions_car, size: 32, color: Color(0xFFB06000)),
              ),
              const SizedBox(height: Space.s4),
              Text('Who can see ${widget.carName}?', style: t.headlineSmall),
              const SizedBox(height: Space.s2),
              Text(
                "Everyone in a checked convoy sees where this car is and whether it's driving. You can change this any time.",
                style: t.bodyMedium?.copyWith(color: c.inkMuted),
              ),
              const SizedBox(height: Space.s4),
              Text('Your convoys', style: t.labelLarge?.copyWith(color: c.inkMuted)),
            ]),
          ),
          for (final o in _convoys)
            CheckboxListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: Space.s6),
              controlAffinity: ListTileControlAffinity.leading,
              value: o.checked,
              onChanged: _busy ? null : (v) => setState(() => o.checked = v ?? false),
              title: Text(o.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(o.subtitle),
            ),
          if (_convoys.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.s6, vertical: Space.s3),
              child: Text('No convoys yet. Start one, then invite people to it.', style: t.bodyMedium),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.s4),
              child: TextButton.icon(onPressed: _busy ? null : _newConvoy, icon: const Icon(Icons.add), label: const Text('Start a new convoy')),
            ),
          ),
        ]),
      ),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.fromLTRB(Space.s6, Space.s4, Space.s6, Space.s6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Only you can change who sees this car. It stays on your account either way.',
              style: t.bodySmall?.copyWith(color: c.inkMuted)),
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: Space.s2), child: Text(_error!, style: TextStyle(color: c.danger))),
          const SizedBox(height: Space.s3),
          FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
        ]),
      ),
    ]);
  }
}

// ---------------------------------------------------------------------------------------------
// The car is on the account of someone in one of your convoys

class AskOwnerToShare extends StatefulWidget {
  const AskOwnerToShare({
    super.key,
    required this.carId,
    required this.carName,
    required this.ownerName,
    required this.convoys,
    required this.onDone,
  });
  final String carId;
  final String carName;
  final String ownerName;
  final List<ConvoyOption> convoys;
  final VoidCallback onDone;
  @override
  State<AskOwnerToShare> createState() => _AskOwnerToShareState();
}

class _AskOwnerToShareState extends State<AskOwnerToShare> {
  late final _askable = widget.convoys.where((c) => !c.checked).toList();
  late final _already = widget.convoys.where((c) => c.checked).toList();
  late String? _pick = _askable.isEmpty ? null : _askable.first.id;
  bool _busy = false;
  bool _sent = false;
  String? _error;

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AppState.instance.requestCarShare(widget.carId, _pick!);
      setState(() => _sent = true);
    } catch (_) {
      setState(() => _error = "Couldn't send the request. Try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = ConvoyColors.of(context);
    final owner = widget.ownerName;
    final initial = owner.isEmpty ? '?' : owner.substring(0, 1).toUpperCase();

    if (_sent) {
      final convoy = _askable.firstWhere((o) => o.id == _pick).name;
      return _Centered(children: [
        CircleAvatar(radius: 40, backgroundColor: c.success.withValues(alpha: 0.15), child: Icon(Icons.send, size: 36, color: c.success)),
        const SizedBox(height: Space.s5),
        Text('Request sent', style: t.headlineSmall, textAlign: TextAlign.center),
        const SizedBox(height: Space.s2),
        Text("We'll tell you when $owner shares ${widget.carName} with $convoy.",
            style: t.bodyLarge?.copyWith(color: c.inkMuted), textAlign: TextAlign.center),
        const SizedBox(height: Space.s8),
        FilledButton(onPressed: widget.onDone, child: const Text('Done')),
      ]);
    }

    return Padding(
      padding: const EdgeInsets.all(Space.s6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          CircleAvatar(radius: 28, backgroundColor: PinColors.person, child: Text(initial, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700))),
          const SizedBox(width: Space.s3),
          Text('${widget.carName} is on\n$owner\'s account', style: t.bodySmall?.copyWith(color: c.inkMuted)),
        ]),
        const SizedBox(height: Space.s5),
        Text(_askable.isEmpty ? 'You can already see ${widget.carName}' : 'Ask $owner to share ${widget.carName}?', style: t.headlineSmall),
        const SizedBox(height: Space.s2),
        Text(
          _askable.isEmpty
              ? "It's in all of your convoys. Only $owner can change who sees it."
              : 'Only the owner decides who sees a car. $owner is in a convoy with you, so we can send a request.',
          style: t.bodyMedium?.copyWith(color: c.inkMuted),
        ),
        const SizedBox(height: Space.s5),
        if (_askable.isNotEmpty) ...[
          Text('Share it with', style: t.labelLarge?.copyWith(color: c.inkMuted)),
          for (final o in _askable)
            ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: () => setState(() => _pick = o.id),
              leading: Icon(o.id == _pick ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  color: o.id == _pick ? Theme.of(context).colorScheme.primary : c.inkMuted),
              title: Text(o.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
        ],
        if (_already.isNotEmpty)
          Text('Already in ${_already.map((o) => o.name).join(', ')}: you can see it there now.',
              style: t.bodySmall?.copyWith(color: c.inkMuted)),
        const Spacer(),
        if (_error != null) Padding(padding: const EdgeInsets.only(bottom: Space.s2), child: Text(_error!, style: TextStyle(color: c.danger))),
        if (_askable.isNotEmpty)
          FilledButton(onPressed: _busy || _pick == null ? null : _send, child: Text('Send request to $owner')),
        TextButton(onPressed: widget.onDone, child: Text(_askable.isEmpty ? 'Done' : 'Not now')),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// The car is on a stranger's account

class MoveCarToMe extends StatelessWidget {
  const MoveCarToMe({super.key, required this.carName, required this.onMove, required this.onCancel});
  final String carName;
  final VoidCallback onMove;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = ConvoyColors.of(context);
    Widget point(String s) => Padding(
          padding: const EdgeInsets.only(bottom: Space.s2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('•  '),
            Expanded(child: Text(s, style: t.bodySmall)),
          ]),
        );
    return Padding(
      padding: const EdgeInsets.all(Space.s6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Align(
          alignment: Alignment.centerLeft,
          child: CircleAvatar(
            radius: 32,
            backgroundColor: PinColors.carParked.withValues(alpha: 0.18),
            child: const Icon(Icons.warning_amber_rounded, size: 34, color: Color(0xFFB06000)),
          ),
        ),
        const SizedBox(height: Space.s4),
        Text("$carName is on someone else's account", style: t.headlineSmall),
        const SizedBox(height: Space.s2),
        Text(
          "If you bought it or it's now yours, you can move it to your account. The previous owner stops seeing it, and it leaves their convoys.",
          style: t.bodyMedium?.copyWith(color: c.inkMuted),
        ),
        const SizedBox(height: Space.s4),
        Container(
          padding: const EdgeInsets.all(Space.s4),
          decoration: BoxDecoration(color: c.inkMuted.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(Radii.md)),
          child: Column(children: [
            point('Only works with the car in front of you: the code expires in 10 minutes.'),
            point('The previous owner gets a notice that the car moved.'),
            point('Nothing about their trips or places comes with it.'),
          ]),
        ),
        const Spacer(),
        FilledButton(onPressed: onMove, child: const Text('Move to my account')),
        TextButton(onPressed: onCancel, child: const Text('Cancel')),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Requests to share one of my cars

class CarShareRequestBanner extends StatelessWidget {
  const CarShareRequestBanner({super.key, required this.request});
  final CarShareRequest request;

  @override
  Widget build(BuildContext context) {
    final s = AppState.instance;
    final r = request;
    return Material(
      color: Theme.of(context).colorScheme.primaryContainer,
      borderRadius: BorderRadius.circular(Radii.md),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.s4, Space.s3, Space.s2, Space.s2),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${r.fromName} asked you to share ${r.carName} with ${r.convoyName}'),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(onPressed: () => s.answerCarShare(r.id, false), child: const Text('Not now')),
            FilledButton(onPressed: () => s.answerCarShare(r.id, true), child: const Text('Share')),
          ]),
        ]),
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Space.s6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ),
      );
}
