# Convoy for iPhone and CarPlay

A native app (Swift, SwiftUI, MapKit, Core Location) on Convoy's existing Firebase backend. It uses
the same accounts, rules and functions as the Android Automotive app
(`firebase/functions/convoy/core.js`) and changes nothing outside `ios-native/`.

People pick an @name, find and follow each other, and share their location for this drive or one
hour. CarPlay shows the people sharing with you, starts and stops your share, and hands directions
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

To run on your own iPhone, pick it in Xcode and let Xcode sign with your team. CarPlay is left out
of device builds until Apple approves it.

The project file is generated from `project.yml`. After adding a file, run `xcodegen` here.

## Run locally

The emulators need Node 22 and Java. They load the repo's real rules and functions under the
project ID `demo-convoy`, which Firebase never connects to a real project.

1. Start the backend and leave it running: `tools/emulators.sh`
2. Run the **Convoy Local** scheme and sign up, for example as @michael.
3. Add people who drive around and share with you: `node tools/friends.js drive michael`

| Command | What it does |
|---|---|
| `node tools/friends.js phone-codes` | shows the text-message codes, for "Secure your @name" |
| `node tools/friends.js secure michael` | marks the @name as secured |
| `node tools/friends.js expire michael` | makes every share run out now |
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
rules and functions: sharing, moving, stopping, stopping for one person, invites, a one-hour share
running out and being extended, going offline and back, reading someone's location without
permission, search, blocking, securing an @name by phone, and deleting an account.

Or let fastlane start the emulators, run the tests and stop them: `bundle exec fastlane ios test`.

## Release with fastlane

Run these from `ios-native/`. The gems are the repo root's: run `bundle install` once.

| Command | What it does |
|---|---|
| `bundle exec fastlane ios test` | runs the tests against its own local emulators |
| `bundle exec fastlane ios check` | checks the App Store Connect key, changing nothing |
| `bundle exec fastlane ios build` | makes a signed App Store build in `build/fastlane/`, not uploaded |
| `bundle exec fastlane ios beta` | makes the build and uploads it to TestFlight |

`build` and `beta` use the next free TestFlight build number. They also accept `version:1.0.1`, and
`carplay:true` once Apple has approved CarPlay.

All but `test` need an App Store Connect API key for the Marvel Apps team, with the App Manager role
(App Store Connect > Users and Access > Integrations). Put its IDs in `fastlane/.env`, which git ignores:

```
ASC_KEY_ID=XXXXXXXXXX
ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
```

The key file is read from `~/.appstoreconnect/private_keys/AuthKey_<key ID>.p8`, or from `ASC_KEY_PATH`.
The app `com.marvelapps.convoy` must exist in App Store Connect before the first upload.

## How it's put together

- `Convoy/Core`: one `ConvoyStore` (account, people, shares) and one `LocationService`, used by both
  the iPhone and the CarPlay screens.
- `Convoy/UI`: the iPhone screens.
- `Convoy/CarPlay`: `CarPlayModel` decides what the car shows, `CarPlayCoordinator` puts it on
  Apple's templates.

**Background sharing.** Convoy asks only for "While Using the App". A share you started continues
with the phone locked, with the system's location indicator on. Nothing runs in the background when
you aren't sharing. If you force-quit the app, updates stop and the server ends the share after 10
minutes.

## Known limits

- **Account deletion needs a deploy.** Settings > Delete account calls the `deleteAccount` function.
  Until that is deployed, it says the account wasn't deleted. Deploy it before releasing the app.
- **No push notifications.** The backend sends none, so an invite shows only while Convoy is running.
- **A phone and a car are separate accounts.** The backend has no way to add an iPhone to a car's
  existing @name.
- **The Flutter app uses the older circles and convoys data**, so its users and this app's users don't
  see each other.
