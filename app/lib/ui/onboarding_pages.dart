import 'package:flutter/material.dart';

import '../state/app_state.dart';
import 'sharing_consent.dart';

class NamePage extends StatefulWidget {
  const NamePage({super.key});
  @override
  State<NamePage> createState() => _NamePageState();
}

class _NamePageState extends State<NamePage> {
  final _name = TextEditingController();
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    return _OnboardingScaffold(
      title: "What's your name?",
      subtitle: 'This is how you show up to people in your circles.',
      children: [
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          maxLength: 40,
          decoration: const InputDecoration(labelText: 'First name', border: OutlineInputBorder()),
        ),
        FilledButton(
          onPressed: _busy
              ? null
              : () async {
                  if (_name.text.trim().isEmpty) return;
                  setState(() => _busy = true);
                  try {
                    await AppState.instance.setName(_name.text.trim());
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
          child: const Padding(padding: EdgeInsets.all(14), child: Text('Continue')),
        ),
      ],
    );
  }
}

/// Create a circle (e.g. "Family") or join one with an invite code.
class FirstCirclePage extends StatelessWidget {
  const FirstCirclePage({super.key});

  @override
  Widget build(BuildContext context) {
    return _OnboardingScaffold(
      title: 'Set up your circle',
      subtitle: 'A circle is the group that can see each other and share cars. Most people start with "Family".',
      children: [
        FilledButton.icon(
          icon: const Icon(Icons.group_add),
          label: const Padding(padding: EdgeInsets.all(14), child: Text('Create a circle')),
          onPressed: () => showCreateCircleDialog(context),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          icon: const Icon(Icons.vpn_key_outlined),
          label: const Padding(padding: EdgeInsets.all(14), child: Text('I have an invite code')),
          onPressed: () => showJoinCircleDialog(context),
        ),
      ],
    );
  }
}

Future<void> showCreateCircleDialog(BuildContext context) async {
  final name = await _prompt(context, title: 'Name your circle', label: 'Circle name', initial: 'Family');
  if (name == null || name.isEmpty || !context.mounted) return;
  final share = await askToShareLocation(context, circleName: name);
  try {
    final code = await AppState.instance.createCircle(name, sharing: share);
    if (context.mounted) await showInviteCode(context, name, code);
  } catch (e) {
    if (context.mounted) _snack(context, 'Could not create the circle.');
  }
}

Future<void> showJoinCircleDialog(BuildContext context) async {
  final code = await _prompt(context, title: 'Join a circle', label: 'Invite code', caps: true);
  if (code == null || code.isEmpty || !context.mounted) return;
  // Ask about sharing after we know which circle it is.
  try {
    final name = await AppState.instance.joinCircle(code, sharing: false);
    if (!context.mounted) return;
    final share = await askToShareLocation(context, circleName: name);
    final id = AppState.instance.selectedCircleId;
    if (share && id != null) await AppState.instance.setSharing(id, true);
  } catch (e) {
    if (context.mounted) _snack(context, "That invite code didn't work.");
  }
}

Future<void> showInviteCode(BuildContext context, String circleName, String code) {
  return showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Invite people to $circleName'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Have them install Convoy, sign in, and tap "I have an invite code".'),
        const SizedBox(height: 16),
        SelectableText(code, style: Theme.of(ctx).textTheme.displaySmall?.copyWith(letterSpacing: 6, fontWeight: FontWeight.bold)),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
    ),
  );
}

Future<String?> _prompt(BuildContext context,
    {required String title, required String label, String initial = '', bool caps = false}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        textCapitalization: caps ? TextCapitalization.characters : TextCapitalization.words,
        decoration: InputDecoration(labelText: label),
        onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('OK')),
      ],
    ),
  );
}

void _snack(BuildContext context, String msg) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

class _OnboardingScaffold extends StatelessWidget {
  const _OnboardingScaffold({required this.title, required this.subtitle, required this.children});
  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                Text(title, style: t.headlineMedium),
                const SizedBox(height: 8),
                Text(subtitle, style: t.bodyLarge),
                const SizedBox(height: 28),
                ...children,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
