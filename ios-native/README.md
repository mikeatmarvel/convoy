# Convoy for iPhone and CarPlay

A native app (Swift, SwiftUI, MapKit, Core Location) on Convoy's existing Firebase backend. It uses
the same accounts, rules and functions as the Android Automotive app
(`firebase/functions/convoy/core.js`). The words follow [design/README.md](../design/README.md).

People name their iPhone, add each other, and share their location person by person until they pause. CarPlay shows the people sharing with you, starts and stops your share, and hands directions
to Apple Maps. Convoy does not navigate. [docs/CARPLAY.md](docs/CARPLAY.md) covers Apple's approval.

| iPhone | Dark | CarPlay |
|---|---|---|
| ![Home](docs/screenshots/iphone-home.png) | ![Dark](docs/screenshots/iphone-home-dark.png) | ![CarPlay](docs/screenshots/carplay-people.png) |

## Build

Needs Xcode 26 or later and iOS 17 or later. Built and tested with Xcode 27 on an iOS 26.5
simulator.

Open `Convoy.xcodeproj`. Xcode fetches Firebase (13.3.0) by itself. Pick a scheme:

- **Convoy Local**: the Firebase emulators on this Mac. Use this for development and tests.
- **Convoy**: the real Firebase project. Running it creates a real account.

To check that it compiles for real iPhones without signing:

```bash
xcodebuild build -project Convoy.xcodeproj -scheme Convoy -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

To run on your own iPhone, pick it in Xcode and let Xcode sign with your team. CarPlay is
included.

The project file is generated from `project.yml`. After adding a file, run `xcodegen` here.

## Run locally

The emulators need Node 22 and Java. They load the repo's real rules and functions under the
project ID `demo-convoy`, which Firebase never connects to a real project.

1. Start the backend and leave it running: `tools/emulators.sh`
2. Run the **Convoy Local** scheme and sign up, for example as @michael.
3. Add people who drive around and share with you: `node tools/friends.js drive michael`

| Command | What it does |
|---|---|
| `node tools/friends.js phone-codes` | shows the text-message codes, for "Keep @michael yours" and getting a name back |
| `node tools/friends.js secure michael` | marks the @name as kept with a number |
| `node tools/friends.js expire michael` | makes every share run out now (shares with an end, from older builds) |
| `node tools/friends.js clear` | empties the local database (stop the app and the friends first) |
| `xcrun simctl location booted start --speed=20 42.3314,-83.0458 42.3480,-83.0560` | drives the simulated phone |

The scheme only sets the local backend for launches from Xcode. Before opening the app from its icon
or from CarPlay, save the setting on the simulator. **Otherwise those launches use the real server.**

```bash
xcrun simctl spawn booted defaults write com.marvelapps.convoy CONVOY_EMULATOR 127.0.0.1
```

Replace `write` with `delete` (and drop the address) to undo it. Release builds ignore both settings.

## Test

With the emulators running:

```bash
xcodebuild test -project Convoy.xcodeproj -scheme "Convoy Local" -destination 'platform=iOS Simulator,name=iPhone 17'
```

The tests cover freshness, distances and CarPlay content. They also cover these against the real
rules and functions: sharing, moving, stopping, stopping for one person, invites, sharing
that stays on until it's stopped, going offline and back, reading someone's location without
permission, search, blocking, keeping an @name with a phone number, getting it back after a
reinstall, and deleting an account.

Or let fastlane start the emulators, run the tests and stop them: `bundle exec fastlane ios test`.

## Release with fastlane

Run these from `ios-native/`. The gems are the repo root's: run `bundle install` once.

| Command | What it does |
|---|---|
| `bundle exec fastlane ios test` | runs the tests against its own local emulators |
| `bundle exec fastlane ios check` | checks the App Store Connect key, changing nothing |
| `bundle exec fastlane ios build` | makes a signed App Store build in `build/fastlane/`, not uploaded |
| `bundle exec fastlane ios version number:1.0.2` | sets the version for the next release |
| `bundle exec fastlane ios beta` | makes the build and uploads it to TestFlight |
| `bundle exec fastlane ios listing_check` | checks the App Store text, links and screenshots, sending nothing |
| `bundle exec fastlane ios listing` | shows a preview, asks, then sends them to App Store Connect, making the new version if needed. Never submits for review |
| `bundle exec fastlane ios free_everywhere` | sets the price to free and turns on every country |
| `bundle exec fastlane ios privacy` | sends the App Privacy answers in `fastlane/app_privacy.json`. Asks for your Apple ID and a code |
| `bundle exec fastlane ios submit` | submits the newest build for review, released when approved. Shows a preview and asks first |

`build` and `beta` use the next free TestFlight build number. They also accept `version:1.0.1`.

All but `test` need an App Store Connect API key for the Marvel Apps team, with the App Manager role
(App Store Connect > Users and Access > Integrations). Put its IDs in `fastlane/.env`, which git ignores:

```
ASC_KEY_ID=XXXXXXXXXX
ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
```

The key file is read from `~/.appstoreconnect/private_keys/AuthKey_<key ID>.p8`, or from `ASC_KEY_PATH`.
The app `com.marvelapps.convoy` must exist in App Store Connect before the first upload.

### App Store listing

- Text: `fastlane/metadata/`, in the voice of `design/README.md`. Age rating answers: `fastlane/age_rating.json`.
- Screenshots: `fastlane/screenshots/`, made by `python3 store/screenshots.py` from the app screens in
  `store/screens/` and `docs/screenshots/`. Apple has no separate place for CarPlay pictures.
- App Review's contact is a real person, so it goes in `fastlane/.env`, never in the repo:
  `REVIEW_FIRST_NAME`, `REVIEW_LAST_NAME`, `REVIEW_PHONE`, `REVIEW_EMAIL`. The notes are `fastlane/review_notes.txt`.
- The privacy and support pages are `store/web/`, live at `marvelapps.com/convoy/privacy/` and `/convoy/support/`.
  That site's own repo (`marvelapps`) has a copy in `public/convoy/`. Change both together.

## Siri

"Where is Sarah in Convoy?" and "Who's sharing with me in Convoy?" (`Convoy/Siri`). They're App
Shortcuts, so they work as soon as the app is installed. Siri asks for the iPhone to be unlocked
first, and reads from the server each time, so someone who paused is never placed.

## How it's put together

- `Convoy/Core`: one `ConvoyStore` (account, people, shares) and one `LocationService`, used by both
  the iPhone and the CarPlay screens.
- `Convoy/UI`: the iPhone screens.
- `Convoy/CarPlay`: `CarPlayModel` decides what the car shows, `CarPlayCoordinator` puts it on
  Apple's templates.

**Home.** The map fills the screen. Over it are settings, where you are, Share and +. One line appears
at the top only when something needs you: a request, no internet, location off, a name not kept yet.

**Share and pause.** One button. ▶ Share reaches everyone switched on under "Sees you", and ⏸ pauses
for all of them. With nobody switched on it opens People, so nobody is ever included by surprise.

**People, behind +.** Requests to approve, your people with a "Sees you" switch each, and search to
add someone. Add and Approve are the same step from either side (`ConvoyStore.connect`): follow,
answer a waiting share offer, switch them on. On the server that's still `follow`, `acceptInvite`
and `startShare`, so the car app and older builds work with it. "No thanks" also removes their
follow, so the next Share doesn't ask again.

**Background sharing.** Onboarding asks for "While Using the App". A share you started continues with
the phone locked, with the system's location indicator on. After the first share the app explains and
asks for "Always", which lets iOS bring sharing back if it closed the app or the phone restarted.
Nothing runs in the background when you aren't sharing. Sharing stays on until it's stopped, so
without "Always" a closed app sends nothing and people see your last position get older.

**Battery.** While sharing in the background, precise positions come from `CLLocationUpdate.liveUpdates`,
which iOS rests when the phone lies still. The location manager only keeps Convoy running, at 100 m
(Wi-Fi and cell towers). After five minutes within 50 m the phone rests: GPS stays off, and the last
position is confirmed about every 90 seconds, so people still see it as live. Leaving by more than 100 m
turns precise positions back on. With no screen showing Convoy, other people's positions aren't fetched
(`watchFeeds`), the map isn't redrawn, and someone on foot sends every 20 seconds. Compare builds on a real iPhone: Settings > Battery > Convoy, over a
day of sharing.

**Notifications.** One kind: someone wants to connect. Onboarding asks last, and People and Settings
offer it to anyone who wasn't asked. `RequestAlerts` registers with Firebase Messaging by installation
ID and saves it in `fcmTokens/{uid}`; `alertRequest` in `core.js` sends, at most once per person in 30
days. A tap opens People. Its buttons, Approve and No thanks, answer without opening Convoy once the
iPhone is unlocked (`answerRequest` in `ConvoyStore`); an answer that fails puts the notification back. It needs Apple's push key in the Firebase console (Project settings > Cloud
Messaging), and the local emulators never send. To try it on a simulator, save
`{"aps":{"alert":{"title":"Sam wants to connect"},"category":"request"},"type":"request","acct":"<Sam's account ID>"}` as `request.apns` and run
`xcrun simctl push booted com.marvelapps.convoy request.apns`.

**Getting a name back.** This phone's anonymous sign-in is lost with a reinstall. A name kept with a
phone number comes back from onboarding ("@michael is mine"): `findNames` checks the number and gives
a one-time code, and `reclaimName` moves the name, its people included, to this install. The old
install lets go of it and its sharing stops. Names that live in a car aren't offered to a phone.

## Known limits

- **The server goes first.** Sharing until stopped, getting a name back and deleting a name need this
  repo's functions and database rules deployed before a build that uses them is released.
- **Cars can't get a name back yet.** The server only moves names between iPhones.
- **One notification.** Only "wants to connect" is sent. A yes, or someone starting to share, shows only while Convoy is running.
- **A phone and a car are separate accounts.** The backend has no way to add an iPhone to a car's
  existing @name.
- **The Flutter app uses the older circles and convoys data**, so its users and this app's users don't
  see each other.
