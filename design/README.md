# Convoy

**Convoy: Family & Friend Locator.** Your family, friends and cars on one map, on the go: on the phone (iOS, Android, web) and on the car's own screen (Android Automotive with Google built-in). Package `com.marvelapps.convoy`, by Marvel Apps LLC.

This system covers the Flutter app (`app/`), the AAOS car app (`automotive/`) and anything else that carries the brand: store listings, the web landing page, screenshots.

## Principles

1. **The map is the product.** Everything else is a sheet, a pill or a round button over it. If a screen can be a sheet over the map, it is.
2. **Consent before permission.** No system location prompt appears until the ConsentSheet has said what's shared, with whom, and how to stop. Sharing is chosen per circle and can be undone at any moment.
3. **Colour means who and what state.** Purple is you, blue is people, green is a car driving, amber is a car parked, violet is a place. Nothing else on the map uses those colours.
4. **Calm, not surveillance.** Show where people are, never a trail of where they've been. No speed alerts, no "last seen 3 days ago" shaming, no red badges on people.
5. **Readable at arm's length.** The car screen is read while parked or glanced at by a passenger. Labels go up to `map-label-car`, touch targets stay at `touch` (48px) or bigger, and nothing animates for attention.

## Voice

Plain and warm, like a family member texting, not a security product.

- Sentence case everywhere: "Share my location", "Add a car".
- Name people and places: "Sarah arrived at School", not "A member entered a geofence".
- Say what will happen before it happens: "They will stop seeing you and any cars you added."
- Short status lines with a middle dot: `Driving · 34 mph`, `At Home · 5 min ago`, `Parked · 2 h ago`.
- Never use: track, monitor, spy, stalk, geofence, GPS coordinates, "member entity". Say "see where", "share", "place".
- Errors say what to do next: "That code expired. Tap "New code" on the car."

| Instead of | Write |
| --- | --- |
| Location tracking enabled | You're sharing with Family |
| Geofence breach | Jordan left School |
| Invalid OTP | That code didn't work |
| Device registration | Add a car |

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

- **Phone home:** full-bleed Apple Maps on iPhone. Top row: settings · CircleSwitcher · activity. SharingBanner under it when needed. People sheet docked at 36% height (min 14%, max 85%), with People then Cars. Fit-everyone button above the sheet on the right.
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
