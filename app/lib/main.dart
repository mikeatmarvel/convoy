import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';
import 'services/location_sharing.dart';
import 'services/push.dart';
import 'state/app_state.dart';
import 'ui/claim_car_page.dart';
import 'ui/home_page.dart';
import 'ui/onboarding_pages.dart';
import 'ui/sign_in_page.dart';
import 'ui/theme.dart';

/// Car pairing code from a scanned QR opened in the browser: https://host/c/ABCD2345.
/// Set at startup, cleared once the car is claimed.
final pendingCarCode = ValueNotifier<String?>(null);

final authReady = ValueNotifier<bool>(false);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  final m = RegExp(r'/c/([A-Za-z0-9-]{8,9})').firstMatch(Uri.base.path);
  pendingCarCode.value = m?.group(1)?.replaceAll('-', '').toUpperCase();

  AppState.instance.addListener(LocationSharing.instance.sync);
  FirebaseAuth.instance.authStateChanges().listen((user) {
    final isPhoneUser = user != null && user.providerData.any((p) => p.providerId == 'phone');
    if (isPhoneUser) {
      AppState.instance.start(user);
      Push.register(user.uid);
    } else {
      AppState.instance.stop();
    }
    authReady.value = true;
  });
  runApp(const ConvoyApp());
}

class ConvoyApp extends StatelessWidget {
  const ConvoyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Convoy',
      debugShowCheckedModeBanner: false,
      theme: convoyTheme(Brightness.light),
      darkTheme: convoyTheme(Brightness.dark),
      home: const _Root(),
    );
  }
}

/// Signed out → phone sign-in. Signed in → name → first circle → map.
class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([authReady, AppState.instance, pendingCarCode]),
      builder: (context, _) {
        final s = AppState.instance;
        if (!authReady.value) return const _Splash();
        if (s.uid == null) return const SignInPage();
        if (!s.profileLoaded || !s.circlesLoaded) return const _Splash();
        if (s.myName == null) return const NamePage();
        // Arrived by scanning a car: add it straight away, no second scan, no circle setup.
        if (pendingCarCode.value != null) return ClaimCarPage(code: pendingCarCode.value!);
        if (s.circles.isEmpty) return const FirstCirclePage();
        return const HomePage();
      },
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: CircularProgressIndicator()));
}
