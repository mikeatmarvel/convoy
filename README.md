# Convoy: Family & Car Locator

Package: `com.marvelapps.convoy`

Your people and your cars on one map, in the car (Android Automotive OS, Google built-in) and on your phone (Flutter on iOS, Android and web). It works like Life360 with cars added in: circles, opt-in location sharing for each circle, battery level, and arrival/departure alerts at places.

```
convoy/
├── automotive/   AAOS car app (Kotlin, Car App Library + MapLibre). No login in the car.
├── app/          Phone + web app (Flutter: Apple Maps on iPhone, Google Maps on Android and web)
├── design/       Design system tokens and brand book
└── firebase/     Realtime Database rules + Cloud Functions (shared by both)
```

## How it fits together

| | Car (AAOS) | Phone / web (Flutter) |
|---|---|---|
| Sign-in | Anonymous, automatic | Phone number (SMS code) |
| Shares | Its GNSS position, always | The phone's location, **only to circles the user turns sharing on for** |
| Sees | Its owner's cars + everything the owner can see through circles (people and cars) | Members sharing with them, cars in their circles, and their own cars |
| Adds cars | Shows a QR code (tap **+**) | Scans it (or types the code). The web app opens straight to it when the QR is scanned with the camera |

**Circles (Life360-style).** Create a circle ("Family") and share the 6-character invite code. For each circle you belong to, you choose:
- whether to share your location (members see "Location paused" when you don't), and
- whether to get place alerts.

Car owners decide which circles see each car.

**Consent before permission.** The app never shows a system location prompt until the user has seen what's shared (location, battery, speed, place alerts), who sees it (the circle and its member count), and has tapped **Share my location**. After that the system prompts appear: "While using" first, then "Allow all the time". Turning sharing off in every circle stops the location stream and deletes the user's last position.

**Places and alerts.** Long-press the map to add a place (Home, School…) with a radius. The server checks every person and car position that comes in against the circle's places and writes activity like "Mom arrived at Home" or "Blazer left School". It also pushes that alert to the other members' devices.

### Data model
```
users/{uid}                      { name }
circles/{c}                      { name, inviteCode, createdBy }
circleMembers/{c}/{uid}          { name, role, sharing, notify }
circleCars/{c}/{carId}           { addedBy }
places/{c}/{placeId}             { name, lat, lng, radius }
activity/{c}/{id}                { type: arrived|left, kind: p|c, subjectName, placeName, ts }
presence/{uid}                   { lat, lng, acc, speed, battery, charging, ts }   ← phones
locations/{carId}                { lat, lng, bearing, speed, acc, ts }             ← cars
cars/{carId}                     { owner, name }
owners/{uid}/cars/{carId}        true
visibleTo/{viewer}/{target}      { t: p|c, name }   ← maintained by functions; rules check this
```
Database rules can't loop over circles, so the Cloud Functions keep `visibleTo` up to date whenever membership, sharing or circle cars change. A viewer, and the viewer's cars, can read a person's `presence` or a car's `locations` only if that target is in their `visibleTo`.

## Setup

1. **Firebase** (Blaze plan, needed for Functions). Use one project for everything:
   - Auth: enable **Anonymous** (for cars) and **Phone** (for people).
   - Create a Realtime Database. Turn on Cloud Messaging.
   - Android car app: add the app `com.marvelapps.convoy` and put `google-services.json` in `automotive/`.
2. **Flutter app**
   ```bash
   cd app
   flutter create . --org com.marvelapps --project-name convoy --platforms=android,ios,web
   flutter pub get
   flutterfire configure      # replaces lib/firebase_options.dart
   ```
   - Merge `platform_setup/AndroidManifest.additions.xml` into the Android manifest and set `minSdk = 23`.
   - Merge `platform_setup/Info.plist.additions.xml` into the iOS `Info.plist` and apply `Podfile.additions.rb`.
   - **Maps:** iPhone uses Apple Maps, which needs no key. Android and web use Google Maps: create keys in Google Cloud (Maps SDK for Android, Maps JavaScript API). Put the Android key in the manifest (see `AndroidManifest.additions.xml`) and add the script tag from `platform_setup/web.index.additions.html` to `web/index.html`.
   - iOS push: upload an APNs key in Firebase. Web push: paste the VAPID key into `lib/services/push.dart`.
3. **Backend + web hosting**
   ```bash
   cd app && flutter build web && cd ../firebase/functions && npm install && cd ..
   firebase deploy --only database,functions,hosting
   ```
   Hosting serves the Flutter web build, so the car's QR link (`https://<project>.web.app/c/CODE`) opens the web app ready to add that car.
4. Set `convoy.claimBaseUrl` in the root `gradle.properties` to your hosting URL, then run the car app on an Automotive (Google built-in) emulator.

## Things to know

- **Background tracking.** The app uses `geolocator` with an Android foreground service and iOS background location mode. That keeps sharing going while the app is in the background. If the user force-quits the app on iOS, though, updates stop until they open it again. Life360 survives that by using iOS significant-location-change relaunching. For that level of reliability, swap `LocationSharing` for `flutter_background_geolocation` (a paid license for Android release builds) or a small native iOS plugin. The rest of the app doesn't change.
- **Web shares only while the tab is open.** Browsers don't allow background location, and the consent sheet says so.
- **App store review.** Apple and Google both look closely at "Always" location. The in-app consent sheet, the per-circle opt-in and the permission strings are written for that review. You'll still need a privacy policy and Google Play's background-location declaration video.
- **Cost.** Each person or car position write runs one place-check function. That's fine at family scale. At larger scale, batch it, or move the geofence checks onto the devices.
- **Maps.** Each surface uses its native map. The car uses MapLibre with OpenFreeMap tiles (Car App Library templates can't host Google Maps, and it needs no key). The iPhone uses Apple Maps (MapKit). Android and web use Google Maps. Pins are drawn as images in the design system's style, so they look the same on all three. Trade-off: Flutter can't pick packages per platform, so the iOS build still links the Google Maps iOS SDK even though it never uses it. If app size matters, depend on `google_maps_flutter_android` and `google_maps_flutter_web` directly instead of the umbrella package.
- **Not compiled here.** Google Maven and pub.dev weren't reachable from the environment this was written in. The Functions code and rules passed syntax checks. Expect a few small fixes on the first `flutter pub get` or Gradle sync. Run `flutter pub upgrade --major-versions` to pick up the newest packages.
