import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

/// Registers this device for "arrived / left" place alerts.
class Push {
  /// Web push needs a VAPID key: Firebase console → Cloud Messaging → Web Push certificates.
  static const _webVapidKey = 'YOUR_WEB_PUSH_VAPID_KEY';

  static Future<void> register(String uid) async {
    try {
      final fm = FirebaseMessaging.instance;
      final settings = await fm.requestPermission();
      if (settings.authorizationStatus == AuthorizationStatus.denied) return;
      final token = await fm.getToken(vapidKey: kIsWeb ? _webVapidKey : null);
      if (token != null) await _save(uid, token);
      fm.onTokenRefresh.listen((t) => _save(uid, t));
    } catch (e) {
      debugPrint('Push registration skipped: $e');
    }
  }

  // FCM tokens only use [A-Za-z0-9_:-], all valid RTDB keys; the server reads them back as-is.
  static Future<void> _save(String uid, String token) =>
      FirebaseDatabase.instance.ref('fcmTokens/$uid/$token').set(true);
}
