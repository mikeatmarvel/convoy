import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../main.dart' show pendingCarCode;
import '../services/phone_auth.dart';

class SignInPage extends StatefulWidget {
  const SignInPage({super.key});
  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final _auth = PhoneAuth();
  final _phone = TextEditingController();
  final _code = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() fn, String failMsg) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await fn();
    } catch (e) {
      // Show Firebase's code (e.g. operation-not-allowed, invalid-app-credential) so setup problems are obvious.
      final code = e is FirebaseAuthException ? e.code : e.runtimeType.toString();
      setState(() => _error = '$failMsg ($code)');
      debugPrint('Phone sign-in failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              padding: const EdgeInsets.all(24),
              shrinkWrap: true,
              children: [
                const Icon(Icons.directions_car_filled, size: 56),
                const SizedBox(height: 12),
                Text('Convoy', style: t.headlineMedium, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(
                  pendingCarCode.value != null
                      ? 'Sign in with your phone number to add the car you scanned.'
                      : 'Your people and your cars, on one map.',
                  textAlign: TextAlign.center,
                  style: t.bodyLarge,
                ),
                const SizedBox(height: 32),
                if (!_codeSent) ...[
                  TextField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    autofillHints: const [AutofillHints.telephoneNumber],
                    decoration: const InputDecoration(labelText: 'Phone number', hintText: '+1 313 555 0123', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              await _auth.sendCode(_phone.text);
                              setState(() => _codeSent = true);
                            }, "Couldn't text that number. Check it and try again."),
                    child: const Padding(padding: EdgeInsets.all(14), child: Text('Text me a code')),
                  ),
                ] else ...[
                  TextField(
                    controller: _code,
                    keyboardType: TextInputType.number,
                    autofillHints: const [AutofillHints.oneTimeCode],
                    maxLength: 6,
                    decoration: const InputDecoration(labelText: '6-digit code', border: OutlineInputBorder()),
                  ),
                  FilledButton(
                    onPressed: _busy ? null : () => _run(() => _auth.confirm(_code.text.trim()), "That code didn't work."),
                    child: const Padding(padding: EdgeInsets.all(14), child: Text('Verify')),
                  ),
                  TextButton(onPressed: () => setState(() => _codeSent = false), child: const Text('Use a different number')),
                ],
                if (_error != null) Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
