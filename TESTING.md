# Testing Convoy

Five layers, fastest first. Run the first two on every change; the rest before a release or when a car misbehaves.

| Layer | What it proves | Command | Time |
|---|---|---|---|
| 1. Backend unit | Sharing, following, search, secure, release, clock rules (in-memory DB) | `cd firebase/functions && npm test` | ~1 s |
| 2. Car app unit | Freshness, search tokens match the server | `./gradlew :automotive:testDebugUnitTest` | ~30 s |
| 3. End to end (emulators) | Real rules, triggers and callables, driven the way the car drives them | `cd firebase/functions && npm run test:e2e` | ~1 min |
| 4. Production check | The functions the app calls are deployed; database answers | `firebase/tools/prod-check.sh` | ~10 s |
| 5. Device check | One car: clock, network and DNS, app version, permissions, connection, crashes, GPS, screenshot | `tools/device-check.sh <adb serial>` | ~40 s |

Plus, for a car that can't be plugged in: `firebase/tools/diag.sh <@name>` shows its own health report and everything the server holds about it.

## 3. End to end, in detail

Starts the Auth, Database and Functions emulators and runs `firebase/functions/e2e/`. Three simulated cars:

- create an @name (checked, can't be taken twice), 10-minute window to keep it set
- change the name; only the first name is public, the last name can't be read
- pick a pin color; colors outside the palette are refused
- search straight on the index by @name, by the part after a dot, by first name; unbounded queries refused
- follow both ways makes a connection
- play: share request answered, drive starts, another car can't start someone else's share
- a position from a car whose clock is 2 hours fast reaches the viewer with server time; nobody else can read it
- health report: writable by the car, readable only by the server
- stop: drive ends, every copy of the position is deleted
- keep the @name with a verified phone (Auth emulator SMS code)

It prints timings (play → answer, position → viewer, search) so slowdowns show up as regressions too. Needs Java 21+ for the emulators.

## Manual checklist (on a car, before a release)

Template screens are drawn by the car's host, so they're checked by hand. Run `tools/device-check.sh` first.

1. **Fresh install:** Welcome, then "Name this car"; a too-short or taken @name is refused with a reason; skip first/last name; car details shown read-only; QR code to keep the name appears.
2. **Keep the name:** scan the QR with a phone, add the number by text → the car says the name is kept and the countdown row disappears.
3. **Name:** Settings › Your name → change first name → shows in the title "@name · First".
4. **Pin color:** Settings › Pin color → pick Pink → badge in Settings is pink; on another car the pin is pink.
5. **Search:** tap the search bar, type one letter → results at once; first name finds people; follow → button flips at once.
6. **Share:** ▶ → flips to ■ at once, then "Sharing with N"; the other car shows your pin with a green ring within seconds; ■ → pin disappears there. Sharing is still on after the car restarts.
7. **Freshness:** stop the sharing car's GPS (or park the emulator) → after 2 min the ring turns grey; after 10 min the pin leaves the map.
8. **Offline:** turn off the network → red "No internet" row and notification within ~15 s; ▶ says "Will share when connected"; network back → sharing starts.
9. **Car without Google Maps:** Settings › Map › Convoy map → same badges and @names on Convoy's map; zoom, pan and the my-car button work.
10. **Notification:** pull down the shade → "Share" when not sharing; "Stop" while sharing.
