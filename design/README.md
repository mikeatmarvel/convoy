# Convoy

**Convoy – Family Locator.** Your family, friends and cars on one map, on the go: on the phone (iOS, Android, web) and on the car's own screen (Android Automotive with Google built-in). Package `com.marvelapps.convoy`, by Marvel Apps LLC.

This system covers the Flutter app (`app/`), the AAOS car app (`automotive/`) and anything else that carries the brand: store listings, the web landing page, screenshots.

## Principles

1. **The map is the product.** Everything else is a sheet, a pill or a round button over it. If a screen can be a sheet over the map, it is.
2. **Consent before permission.** No system location prompt appears until the ConsentSheet has said what's shared, with whom, and how to stop. Sharing is chosen person by person, stays on until you stop it, and can be stopped at any moment.
3. **Colour means who and what state.** Purple is you, blue is people, green is a car driving, amber is a car parked, violet is a place. Nothing else on the map uses those colours.
4. **Calm, not surveillance.** Show where people are, never a trail of where they've been. No speed alerts, no "last seen 3 days ago" shaming, no red badges on people.
5. **Readable at arm's length.** The car screen is read while parked or glanced at by a passenger. Labels go up to `map-label-car`, touch targets stay at `touch` (48px) or bigger, and nothing animates for attention.

## Voice

Convoy is a way to see your people on the road, only when they choose to share. Tagline: **Your people, on the road.** App Store subtitle: "See your people on the road". Personality: calm, clever, warm, straightforward, like the person in the family who's good with tech and never makes you feel slow.

Full proposal, approved 2026-12-20: [Convoy brand and app language](https://claude.ai/artifact/WQUSDHtunDuqQr386rdTu5).

### Three balances

| Balance | Write | Never write |
| --- | --- | --- |
| Smart, not pompous | "Only people you pick can see you." | "Leverage granular, permission-based location controls." |
| Family friendly, not spying | "Sarah is on the way." | "Track Sarah's location." |
| Secure, not overreaching | "Your number keeps @mja13 yours. Nobody sees it." | "For your security, we require phone verification." |

- The user is the subject: "You're sharing with 2 people", not "Location sharing is active".
- Say what happens before it happens: "Sarah will stop seeing you."
- One clear state at a time, in words, not only a colour.
- No time pressure. Nothing expires, counts down or nags.
- Sentence case, no exclamation marks, no emoji.
- Errors say what to do next: "That code didn't work. Check the text and try again."

### Naming: the vehicle, not an account

- In the car (Google built-in) the @name is the car: "Name this car".
- On iPhone the @name is this iPhone: "Name this iPhone". When it's connected with CarPlay, that name is the car on everyone's map.
- Your own pin says **Me**. Everyone else sees "@mja13 · Michael".
- The phone number keeps the name yours: "Keep @mja13 yours". It's never shown or searchable. One number can keep up to 5 names.

### Sharing: on or off

Sharing is chosen person by person and stays on until you turn it off. No "this drive", no "1 hour", no end times.

| Where | Not sharing | Sharing |
| --- | --- | --- |
| iPhone map button | ▶ Share | ⏸ Sharing with 2 (a tap pauses) |
| Car map button | ▶ | ■ |
| Button with words, car and CarPlay | Share | Stop sharing |
| Person on iPhone | "Sees you" switch off | "Sees you" switch on |
| Toast | Sarah can see you now | Sarah no longer sees you |
| CarPlay | Not sharing | Sharing with 2 |

On iPhone, people **add** and **approve** each other; never "follow", "invite" or "share back". Adding someone never shares location by itself: they see you only while you're sharing.

### Words

| Instead of | Write |
| --- | --- |
| Account | This iPhone, this car, or @mja13 |
| Secure your @name | Keep @mja13 yours |
| Delete account | Delete @mja13 |
| For this drive / For 1 hour | (nothing: sharing has no end time) |
| Invite sent · Waiting for 1 to accept | Waiting for Sarah to say yes |
| Location tracking enabled | You're sharing with Sarah |
| Geofence breach | Jordan left School |
| Invalid OTP | That code didn't work |

Never use: account, track, monitor, locate, spy, check in, device, session, verify, expire, geofence, GPS.

## Colour

Tokens come in light and dark themes. The basemap follows the theme: Apple Maps on the iPhone follows the system appearance; the web and the car use OpenFreeMap Liberty/Dark. **Pins keep the same colours in both themes** because they always sit on a white `pin-ring`.

- **Brand**: `brand` for the one main action per screen, links and focus. `brand-tint` with `brand-strong` text for tonal buttons (brand text on the tint is only 3.9:1).
- **Ground**: `surface` for sheets and pages, `surface-raised` for controls floating on the map, `ink` and `ink-muted` for text, `border` for dividers.
- **Map semantics**: `pin-me`, `pin-person`, `pin-car-moving`, `pin-car-parked`, `pin-paused` (list only), `place` (outline and fill), `place-ink` (place names).
- **Signals**: `danger` for low battery and destructive actions, `success` for confirmations, `paused-bg` for the not-sharing banner.
- Parked-car amber takes **ink** text and icons; white on it is 2.2:1. Driving green is `#188038`, a step darker than the code's `#1E8E3E`, so white initials pass (5.0:1).

## Type

- **Plus Jakarta Sans** (Google Fonts) for the app UI: rounded and friendly, with clear numerals for speeds and codes. Fallback is Roboto on Android and AAOS, SF Pro on iOS.
- **Map labels:** on the iPhone, pins and place names are drawn as images in Plus Jakarta Sans Bold, so they match the design system exactly. On the web and the car, labels are MapLibre text in **Noto Sans Bold**, the face the OpenFreeMap glyph server provides.
- On the car screen the Car App Library host sets list and header type. Convoy only controls the map layer, so labels there use `map-label-car` (18px).
- Styles: `display` (onboarding only), `title-lg`, `title`, `body`, `status`, `label`, `code`, `map-label`, `map-label-car`, `pin-initial`.

## Space, shape and depth

- 4px base: `space-1` to `space-8`. List rows are 64px tall with `space-4` sides. Floating controls sit `space-3` from the screen edge.
- Shapes are round because the product is about people: `radius-pill` for the switcher, chips and buttons, circles for avatars, pins and round buttons, `radius-lg` for the sheet's top corners, `radius-md` for banners.
- Only two shadows: `shadow-float` for anything over the map, `shadow-sheet` for the people sheet. Content inside a sheet is flat.

## Iconography

- **Material Symbols, outlined, 24px**, in `ink` on controls and white or ink inside coloured avatars. Use the same glyphs on phone and car (the car app ships vector copies in `res/drawable`).
- Core set: `directions_car`, `person`, `share_location`, `location_off`, `notifications`, `settings`, `add`, `place`, `qr_code_scanner`, `battery_*`.
- No emoji in the UI, notifications or map labels. The map glyph server can't draw them, and they read as unserious next to a family's whereabouts.

## Logo

There's no logo mark yet. Until there is, the wordmark is "Convoy" in Plus Jakarta Sans ExtraBold (800) with −3px tracking at display sizes, in `ink`. For an app icon, put the six-pill lane from the cover on `brand`.

## Layout recipes

- **Native iPhone home (`ios-native/`):** full-bleed Apple Maps, no bottom sheet. Settings top left; one alert pill at the top only when something needs you; at the bottom where you are, Share/pause in the middle and + (People) on the right, with a count when requests wait.
- **Phone home (Flutter):** full-bleed Apple Maps on iPhone. Top row: settings · CircleSwitcher · activity. SharingBanner under it when needed. People sheet docked at 36% height (min 14%, max 85%), with People then Cars. Fit-everyone button above the sheet on the right.
- **Car home:** the Car App Library MapWithContentTemplate. The vehicle list (this car first, then cars, then people) is on the left. The MapLibre map fills the rest. The only top action is +, and the map action strip holds pan, zoom in, zoom out and fit.
- **Add car (car screen):** PaneTemplate with the QR as the large image, "Scan with your phone camera", then "Or open {host}/c" with the PairingCode.
- **Web:** the same Flutter UI over a MapLibre map (OpenFreeMap). Right-click or long-press adds a place. The ConsentSheet adds that sharing runs only while the tab is open. Android phone support is deferred.

## Status lines

| State | Person | Car |
| --- | --- | --- |
| Moving | Driving · 34 mph | Driving · 41 mph |
| Still, in a place | At Home · 5 min ago | Parked at Home · 2 h ago |
| Still, elsewhere | Here · 5 min ago | Parked · 2 h ago |
| No fix yet | Waiting for location… | Waiting for GPS… |
| Not sharing | Location paused | n/a |

Moving means a speed above 2 m/s with a fix in the last 2 minutes. Use mph in the US and UK, km/h elsewhere.
