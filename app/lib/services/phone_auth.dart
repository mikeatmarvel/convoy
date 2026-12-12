import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Phone-number sign-in that works the same way on web, iOS and Android.
class PhoneAuth {
  final _auth = FirebaseAuth.instance;
  ConfirmationResult? _webConfirmation;
  String? _verificationId;

  /// Normalizes "313 555 0123" → "+13135550123" (US default; anything with + is kept).
  static String normalize(String input) {
    var p = input.replaceAll(RegExp(r'[^\d+]'), '');
    if (!p.startsWith('+')) p = (p.length == 10 ? '+1' : '+') + p;
    return p;
  }

  /// Sends the SMS. Completes when the code has been sent (or the device auto-verified).
  Future<void> sendCode(String phone) async {
    final number = normalize(phone);
    if (kIsWeb) {
      _webConfirmation = await _auth.signInWithPhoneNumber(number); // invisible reCAPTCHA
      return;
    }
    final sent = Completer<void>();
    await _auth.verifyPhoneNumber(
      phoneNumber: number,
      verificationCompleted: (cred) async {
        await _auth.signInWithCredential(cred); // Android auto-retrieval
        if (!sent.isCompleted) sent.complete();
      },
      verificationFailed: (e) {
        if (!sent.isCompleted) sent.completeError(e);
      },
      codeSent: (verificationId, _) {
        _verificationId = verificationId;
        if (!sent.isCompleted) sent.complete();
      },
      codeAutoRetrievalTimeout: (verificationId) => _verificationId = verificationId,
    );
    return sent.future;
  }

  Future<void> confirm(String smsCode) async {
    if (kIsWeb) {
      await _webConfirmation!.confirm(smsCode);
    } else {
      await _auth.signInWithCredential(
        PhoneAuthProvider.credential(verificationId: _verificationId!, smsCode: smsCode),
      );
    }
  }
}
