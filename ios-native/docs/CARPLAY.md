# CarPlay: what Apple allows and how to get it

Based on Apple's CarPlay Developer Guide, October 2026 edition, and the iOS 27.3 SDK.

## The short version

- Apple has **no location-sharing category**. The closest fit is **driving task**.
- Entitlement: **`com.apple.developer.carplay-driving-task`** (iOS 16 or later).
- Apple has to approve it for this app. **Approval is not guaranteed.**
- Convoy can't draw its own map in CarPlay. `CPMapTemplate` is only for navigation apps, which must
  give turn-by-turn directions. Convoy uses Apple's point of interest map and opens Apple Maps for
  directions.

## Why driving task

An app gets one category.

| Category | Fit |
|---|---|
| **Driving task** | Things people need to do while driving. Convoy's are seeing how far away the others in the group are and starting or stopping a share. |
| Navigation | No. It requires turn-by-turn guidance, which Convoy doesn't do. |
| Communication | No. It requires messaging or calling through SiriKit or CallKit. |
| Audio, video, voice conversation, EV charging, fueling, parking, food ordering, public safety | No. |

## Where Apple may object

- The guide says driving task apps must not be point of interest apps "focused on finding locations
  on a map". Convoy opens on the list, and the map is the second tab. If Apple objects to the map,
  remove it: delete `map` from the tab bar in `CarPlayCoordinator.start()`.
- It also rules out social networking. Finding people, following, profiles and settings stay on the
  iPhone, and the request should leave them out.

## How Convoy meets the rules

| Rule | In Convoy |
|---|---|
| Apple's templates only | Tab bar, list, information, point of interest, action sheet, alert |
| At most 2 templates deep (3 from iOS 26.4) | 2 |
| List data refreshed at most every 10 seconds | 10 seconds. Someone starting or stopping shows at once. |
| Points of interest refreshed at most every 60 seconds, 12 at most | 60 seconds, the 12 nearest |
| No account setup or settings in the car | Both are on the iPhone |
| Never tell people to pick up their iPhone | No text does |

## Apply

You need to be the Account Holder of the Apple Developer team.

1. Open <https://developer.apple.com/contact/carplay/> and sign in.
2. Choose **driving task** and enter the bundle ID `com.marvelapps.convoy`.
3. Agree to the CarPlay Entitlement Addendum and describe the app. A starting point:

   > Convoy helps people who are driving somewhere together stay together. In CarPlay, the driver
   > sees a short list of the people in their group who are sharing the drive, how far away each one
   > is and how recent that is. They can start or stop sharing their own drive with one confirmation,
   > accept a share, or open directions to someone in Apple Maps. Convoy does not provide navigation.
   > Sharing is always chosen by the person, limited in time, and can be stopped from the car. Account
   > setup, finding people and settings are only on iPhone. The app uses only CarPlay templates.

4. Attach `screenshots/carplay-people.png`, `carplay-person.png` and `carplay-share.png`.

## After Apple approves

1. In Certificates, Identifiers & Profiles, open Identifiers, then `com.marvelapps.convoy`, and turn
   on the CarPlay driving task capability.
2. Create a new provisioning profile for the app and download it.
3. In Xcode, turn off automatic signing for the Convoy target and import that profile.
4. In `project.yml`, set `CONVOY_CARPLAY_APPROVED: "YES"` and run `xcodegen`. Device builds then use
   `Convoy/Convoy-CarPlay.entitlements`.

Before that, a device build that claims the entitlement won't sign, which is why it's off.

## Test CarPlay

**With an iPhone.** Apple's CarPlay Simulator needs an iPhone connected by USB. In Xcode 27 open
Device Hub, select the iPhone, then choose CarPlay Simulator from the Device menu. Earlier versions
come in Additional Tools for Xcode. Convoy appears there only once Apple has approved the
entitlement, because it runs from a signed device build.

**Without approval.** Simulator builds carry the entitlement already, and an iOS simulator can show a
CarPlay screen. Save the local backend setting first (see the [README](../README.md#run-locally)),
because opening Convoy from the car screen launches it without Xcode.

The screenshots here were made this way on an iOS 26.5 simulator. The CarPlay screen was switched on
and tapped through the Simulator's private interfaces, not a documented menu, so those scripts aren't
in the repo. Checked: opening from the car with the iPhone app closed, the list, the map, a person,
accepting an invite, starting for this drive and for one hour, stopping, and unplugging in the middle
of a share.

## Needs Apple or real hardware

| What | Why |
|---|---|
| CarPlay on any real car | Apple's entitlement approval |
| Directions on the car screen | Apple Maps opens from Convoy but stays blank on the simulator's car screen: its log says "CarPlay is not available". Check the route in a car. |
| Location with the phone locked for a long drive, and battery use | Simulators don't suspend apps or use battery like a phone |
| Weak signal and tunnels | Going offline and back is tested, but real coverage isn't |
| Text-message codes | Tested with the emulator's codes only. On a real iPhone, people see a web check first unless you add the Push Notifications capability and upload an APNs key to Firebase. |
| Knobs, touchpads, other screen sizes | Only an 800 × 480 touchscreen was tested |
| TestFlight and the App Store | Signing, app review and the privacy answers in App Store Connect |
