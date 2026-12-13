// PLACEHOLDER — regenerate with:
//   dart pub global activate flutterfire_cli
//   flutterfire configure --project=<your-firebase-project> --platforms=android,ios,web
// Use the same Firebase project as the AAOS car app.

import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      default:
        throw UnsupportedError('Convoy supports iOS, Android and web.');
    }
  }

  static const web = FirebaseOptions(
    apiKey: 'YOUR_WEB_API_KEY',
    appId: 'YOUR_WEB_APP_ID',
    messagingSenderId: '1088157819672',
    projectId: 'convoy-c1dbd',
    authDomain: 'convoy-c1dbd.firebaseapp.com',
    databaseURL: 'https://convoy-c1dbd-default-rtdb.firebaseio.com',
  );

  static const android = FirebaseOptions(
    apiKey: 'YOUR_ANDROID_API_KEY',
    appId: 'YOUR_ANDROID_APP_ID',
    messagingSenderId: '1088157819672',
    projectId: 'convoy-c1dbd',
    databaseURL: 'https://convoy-c1dbd-default-rtdb.firebaseio.com',
  );

  static const ios = FirebaseOptions(
    apiKey: 'YOUR_IOS_API_KEY',
    appId: 'YOUR_IOS_APP_ID',
    messagingSenderId: '1088157819672',
    projectId: 'convoy-c1dbd',
    databaseURL: 'https://convoy-c1dbd-default-rtdb.firebaseio.com',
    iosBundleId: 'com.marvelapps.convoy',
  );
}
