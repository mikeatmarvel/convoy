# Convoy – Family Locator

Package: `com.marvelapps.convoy`

Your people and your cars on one map, in the car (Android Automotive OS, Google built-in) and on your phone (Flutter on iOS, Android and web). It works like Life360 with cars added in: circles, opt-in location sharing for each circle, battery level, and arrival/departure alerts at places.

```
convoy/
├── automotive/   AAOS car app (Kotlin, Car App Library + MapLibre). No login in the car.
├── app/          Flutter: iPhone app (Apple Maps) and web app (MapLibre). Android is deferred.
├── design/       Design system tokens and brand book
└── firebase/     Realtime Database rules + Cloud Functions (shared by both)
```

## How it fits together

| | Car (AAOS) | Phone / web (Flutter) |
|---|---|---|
| Sign-in | Anonymous, automatic | Phone number (SMS code) |
| Shares | Its GNSS position, always | The phone's location, **only to convoys the user turns sharing on for** |
| Sees | Its owner's cars + everything the owner can see through circles (people and cars) | Members sharing with them, cars in their circles, and their own cars |
| Adds cars | Shows a QR code (tap **+**) | Scans it (or types the code). The web app opens straight to it when the QR is scanned with the camera |

**Circles (Life360-style).** Create a circle ("Family") and share the 6-character invite code. For each circle you belong to, you choose:
- whether to share your location (members see "Location paused" when you don't), and
- whether to get place alerts.

(In the app these groups are called **convoys**; the database still calls them `circles`.)

**Cars in convoys.** A car belongs to one person, and only that person decides which convoys see it. The car itself never makes a choice:
- **On the car:** the list starts with **Showing: Family**. Tapping it switches which convoy the car's map shows; it doesn't change who can see the car. **+** shows a QR code (straight away if the car isn't on an account yet; otherwise from a menu: *Choose who can see this car*, *Add another car*, *Sold this car or changed hands?*).
- **On the phone, scanning that code leads to exactly one screen:**
  - **Your car** → "Who can see Equinox EV?": tick convoys, Save. Also reachable from the group icon next to any of your cars.
  - **A car owned by someone in one of your convoys** → "Ask Sarah to share Blazer?" She gets a request on her phone and approves or declines.
  - **A car on a stranger's account** → "Move to my account?" needs an explicit confirmation; the previous owner is told it moved and it leaves their convoys. Cars are never moved silently.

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
visibleTo/{viewer}/{target}      { t: p|c, name, in: {c: true} }   ← maintained by functions; rules check this
convoyNames/{uid}/{c}            name                ← for the car's "Showing:" switcher
carRequests/{owner}/{id}         { carId, carName, convoyId, convoyName, from, fromName, at }
```
Database rules can't loop over circles, so the Cloud Functions keep `visibleTo` up to date whenever membership, sharing or circle cars change. A viewer, and the viewer's cars, can read a person's `presence` or a car's `locations` only if that target is in their `visibleTo`.

## Setup

Firebase project: **`convoy-c1dbd`** (project number 1088157819672) in the carrotwellness.com Google Cloud organization. The project ID is already set in the code; the steps below fill in the per-app keys.

1. **Firebase** (Blaze plan, needed for Functions). Use one project for everything:
   - Auth: enable **Anonymous** (for cars) and **Phone** (for people).
   - Create a Realtime Database. Turn on Cloud Messaging.
   - Android car app: add the app `com.marvelapps.convoy` and put `google-services.json` in `automotive/`.
2. **Flutter app**
   ```bash
   cd app
   flutter create . --org com.marvelapps --project-name convoy --platforms=ios,web
   flutter pub get
   flutterfire configure      # replaces lib/firebase_options.dart
   ```
   - Merge `platform_setup/Info.plist.additions.xml` into the iOS `Info.plist` and apply `Podfile.additions.rb`.
   - **Maps:** no keys needed. The iPhone uses Apple Maps (MapKit). The web app uses MapLibre GL JS with OpenFreeMap tiles, the same basemap as the car, loaded from jsDelivr at runtime, so `web/index.html` needs no changes.
   - **Android (later):** run `flutter create . --platforms=android` and merge `platform_setup/AndroidManifest.additions.xml`. It builds, but shows no map until a map is chosen for Android.
   - iOS push: upload an APNs key in Firebase. Web push: paste the VAPID key into `lib/services/push.dart`.
3. **Backend + web hosting**
   ```bash
   cd firebase/functions && npm install && cd ..
   firebase deploy --only database,functions,hosting   # hosting builds the Flutter web app first
   ```
   Hosting serves the Flutter web build, so the car's QR link (`https://<project>.web.app/c/CODE`) opens the web app ready to add that car.
4. Set `convoy.claimBaseUrl` in the root `gradle.properties` to your hosting URL, then run the car app on an Automotive (Google built-in) emulator.

## Things to know

- **Background tracking.** The app uses `geolocator` with an Android foreground service and iOS background location mode. That keeps sharing going while the app is in the background. If the user force-quits the app on iOS, though, updates stop until they open it again. Life360 survives that by using iOS significant-location-change relaunching. For that level of reliability, swap `LocationSharing` for `flutter_background_geolocation` (a paid license for Android release builds) or a small native iOS plugin. The rest of the app doesn't change.
- **Web shares only while the tab is open.** Browsers don't allow background location, and the consent sheet says so.
- **App store review.** Apple and Google both look closely at "Always" location. The in-app consent sheet, the per-circle opt-in and the permission strings are written for that review. You'll still need a privacy policy and Google Play's background-location declaration video.
- **Cost.** Each person or car position write runs one place-check function. That's fine at family scale. At larger scale, batch it, or move the geofence checks onto the devices.
- **Maps.** The car uses MapLibre with OpenFreeMap tiles (Car App Library templates can't host Google Maps, and it needs no key). The iPhone uses Apple Maps, with pins drawn as images in the design system's style. The web uses MapLibre GL JS through Dart JS interop (no Flutter map plugin), so nothing map-related is added to the iPhone build. `apple_maps_flutter` shows those images at 1x, so pins can look slightly soft on Retina screens; `mapkit_flutter` (iOS 17+) is the newer alternative if that matters.
- **Not compiled here.** Google Maven and pub.dev weren't reachable from the environment this was written in. The Functions code and rules passed syntax checks. Expect a few small fixes on the first `flutter pub get` or Gradle sync. Run `flutter pub upgrade --major-versions` to pick up the newest packages.
