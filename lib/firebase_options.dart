// Firebase config for project fareenn-f29f3 — web, Android and iOS are all
// registered. Re-run `flutterfire configure --project=fareenn-f29f3` (or
// `firebase apps:sdkconfig <platform> <appId>`) if any of these ever need
// to be regenerated.
//
// ignore_for_file: type=lint
import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      default:
        return web;
    }
  }

  // Firebase project "fareenn-f29f3" — web app.

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: 'AIzaSyDz5KPtY3bDJWvouZ-orCmxcBAnacgo9BA',
    appId: '1:1051480531190:web:19ce857d09e0a12361ccd7',
    messagingSenderId: '1051480531190',
    projectId: 'fareenn-f29f3',
    authDomain: 'fareenn-f29f3.firebaseapp.com',
    storageBucket: 'fareenn-f29f3.firebasestorage.app',
    measurementId: 'G-FDK09J4Y7W',
  );
  // Android / iOS: still placeholders until the mobile apps are registered
  // in the Firebase console (run `flutterfire configure --project=fareenn-f29f3`).

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: 'AIzaSyBRHZ74yeRCGji4zgdvPubBTMPiPxqEO-Q',
    appId: '1:1051480531190:android:6ccef1994dbf421561ccd7',
    messagingSenderId: '1051480531190',
    projectId: 'fareenn-f29f3',
    storageBucket: 'fareenn-f29f3.firebasestorage.app',
  );
  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: 'AIzaSyAKTIr8VCxa8uhrtqThWljk2QVKrXQqqrk',
    appId: '1:1051480531190:ios:303ba9e537ea4bc961ccd7',
    messagingSenderId: '1051480531190',
    projectId: 'fareenn-f29f3',
    storageBucket: 'fareenn-f29f3.firebasestorage.app',
    iosBundleId: 'com.wayaki.app',
  );
}
