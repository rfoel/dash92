# CLAUDE.md

Context and gotchas for this repo. Read before making changes.

## What this is

Dash92: iOS app (SwiftUI, iOS 26) that reads a **Honda OBD1 ECU (1992–1995)**
over Bluetooth and shows a live cluster. Developed on a Civic EG with a D16Y8;
other OBD1 ECUs are experimental.

```
OBD1 ECU (K-line) → BLE adapter → iPhone (Dash92/)
```

- `Dash92/` — the app (Xcode project `Dash92.xcodeproj`)
- `Dash92Widget/` — WidgetKit extension
- `Shared/` — code compiled into both targets

## Build & install (do this to verify changes)

```sh
# Device
xcodebuild -project Dash92.xcodeproj -scheme Dash92 \
  -destination 'platform=iOS,id=<device-udid>' -allowProvisioningUpdates build
xcrun devicectl device install app --device <device-udid> \
  "$(echo ~/Library/Developer/Xcode/DerivedData/Dash92-*/Build/Products/Debug-iphoneos/Dash92.app)"

# Simulator (auto-starts Demo mode — no Bluetooth there)
xcodebuild -project Dash92.xcodeproj -scheme Dash92 \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
xcrun simctl install <sim-id> <path>/Debug-iphonesimulator/Dash92.app
xcrun simctl launch <sim-id> com.1e3.dash92
```

Screenshots via `xcrun simctl io <id> screenshot out.png`. In DEBUG,
`-screen trips|health|fuel|device|dtc|log|performance` opens a screen on launch
and `-landscape YES` rotates; `-screenshots YES` skips the warmup and hides banners. Demo warmup screen lasts ~40s (ECT climbs to
80 °C) before the dashboard shows.

## Tests

`Tests/run.sh` — compiles the pure `Dash92/KLineParser.swift` and
`Dash92/ECUDecoder.swift` with `Tests/*/main.swift` via plain `swiftc` (no
Xcode test target) and replays K-line RX captured from a car
(`Tests/fixtures/`), incl. the ignition-off 0x00 flood. Run it after touching
the parser or any formula/DTC/freeze-frame decoding.

## OBD1 protocol — the critical gotchas

Formulas, DTC and freeze-frame decoding live in `Dash92/ECUDecoder.swift`
(pure, tested); polling and the RAM snapshot in `Dash92/ECUManager.swift`.

- **K-line is half-duplex — ONE command in flight at a time.** Firing commands
  without waiting makes the second collide with the in-flight response and
  corrupts both (data freezes, tiles stay empty). `ECUManager` sends the next
  command only on response completion or a 400ms timeout, with a priority
  `extraQueue` for one-shots (DTC clear, freeze frame, ECU id).
  **Never go back to fire-and-forget polling.**
- Command: `[0x20, 0x05, addr, count, checksum]`, `checksum = -(sum) & 0xFF`.
  A block read must not cross a 16-byte RAM page. Reply = command echo, then
  `[0x00, count+3, data..., checksum]`. Parser pairs echo→response to know the
  address. Ignition off floods the line with `0x00`; the parser drops one byte
  at a time on any frame that fails the checksum (all valid frames sum to 0 mod
  256) instead of blocking.
- **RPM = word_BE(0x00) / 4** — NOT ×4; confirmed against live idle (~900 rpm).
- Key addresses: VSS `0x02` (km/h, identity), ECT `0x10`/IAT `0x11` (thermistor
  polynomial, see code), MAP `0x12` (`raw*7.5-75` **mbar** — WOT ≈ atmosphere;
  not mmHg), TPS `0x14` (`clamp((raw-25)/2.09,0,100)`), O2 `0x15` (`raw/51`),
  BAT `0x17` (`raw*26/270`), STFT `0x20`/LTFT `0x22` (`raw/1.28-100`), INJ
  `0x24` (word BE `/312.5` ms), IGN adv `0x26` (`raw/4-6`), knock `0x3C`
  (`raw/51`), misfire `0xB6` (bit i = cyl i+1), closed-loop flag = `0x0F` bit
  0, VTEC = `0x0C` bit 0x08, MIL = `0x0B` bit 0x20.
- DTCs: `0x40-0x5F`, one code per nibble, `code# = (addr-0x40)*2 + nibble`.
  Per-address ignore masks strip bits set on healthy ECUs (see `dtcIgnoreMasks`).
  Clear = `[0x21, 0x04, 0x01, 0xDA]` (checksum 0xDA, not 0xD6), reply `01 03 FC`.
- Freeze frame (read once when DTC count>0): FF1 `0x61-0x6F`, FF2 `0xE0-0xE6`,
  same formulas as live channels. **OBD1 stores no RPM in the freeze frame.**
- D16Y8 specifics (the reference car): VTEC crossover ~5,500 rpm; BARO (0x13)
  reads raw 0, ELD reads constant and LTFT (0x22) stays 0x80 — no data, not a
  healthy reading. Other ECUs may differ.

## BLE adapter

Cheap OBD1 BT adapter with a **DX-BT04-E module** (BK3432, BLE 4.2 + SPP). iOS
talks to the BLE side only: service **FFE0**, notify **FFE1**, write **FFE2**
(split characteristics). Discovery is open (`discoverServices(nil)`) with a
fallback to any writable characteristic. Auto-connect: the peripheral id is
saved in UserDefaults and a pending connect is issued on launch/disconnect, so
it reconnects when the ignition returns. Classic-BT-only adapters won't work.

## SwiftUI gotchas (the dashboard is the tricky part)

- **The cluster updates ~7-10 Hz. High-frequency `body` re-renders BREAK
  gestures and reset UIKit-backed views.** Mitigations in place — keep them:
  - Published data is **coalesced to ~7 Hz** in `ECUManager.flushData`.
  - `TabView` MUST have a `selection: $page` binding or it loses the page on
    re-render. Two pages: cluster (0) and cards (1).
  - The cards `ScrollView` eats the horizontal paging swipe, so **tappable page
    dots** (`pageDots`) are the reliable nav.
- **Notice banners must be in the ZStack, NOT `.overlay` on the TabView** (the
  UIKit page controller swallows taps). Siblings in `dashboardView` with `.zIndex(1)`.
- **Landscape corner controls live in the top-level ZStack**, not inside the
  TabView pages. Native toolbar is hidden when `vSizeClass == .compact`.
- **Safe area:** landscape uses `.ignoresSafeArea(edges: .leading)`. Content
  that clears the fixed corner buttons needs manual top padding (~44-60pt).
- The dials (`DialGauge`) are a single parameterized `Canvas`. `Canvas` `Text`
  has no width limit — shrink the font for long values.
- `DashboardBackground` is a flat system background
  (`.dashboardBackground()` on pushed lists). Groups of
  glass shapes sit in a `GlassEffectContainer`. Short sheets use
  `.presentationDetents([.medium, .large])`; dismiss with `Button(role: .close)`.
- Speed digits sit in a fixed-width slot so 3 digits never shove the CEL icon.

## Fuel / odometer / trips (persisted to Documents/)

- `FuelTracker`: burn = injectorPW(ms) × RPM/2 × cylinders × flow. Defaults
  match the D16Y8: 45 L tank, 240 cc/min injectors. Publishes at 1 Hz.
  Odometer is virtual: seeded once, integrated from VSS.
- First real connection opens `FuelSetupView` (odometer + current level in
  eighths of the tank) when there's no odometer or no open tank; "Later" sets
  `fuel.setupDeferred`. Also reachable from Fuel when no tank is open.
- Fill-ups close a `TankSession`; `full` = topped to the brim. km/L is only
  shown per group between full fills (`groupKmPerL`). On a full fill with ≥80%
  of the group's km logged, `injectorFlowCcMin` is nudged halfway toward the
  real value (auto-calibration, toggle in Combustível › Ajustes).
- `TripLogger`: per-trip JSONL in `Documents/trips/`, index `trips.json`.
  Auto-records connect→disconnect; sub-30s stationary trips are discarded;
  `demo` trips are flagged. 5 Hz, schema v2: all channels + `raw` ECU RAM hex
  (`0x00-5F|0x70-7F|0x90-9F|B6`) + `age` — re-decode from `raw` if a formula is
  wrong. DTC pages are polled every 20 rotations.
- `DebugLog`: one file per session in `Documents/logs/` (keeps 15), survives
  crashes. **When debugging real-car behavior, pull and read the log first** —
  it records every TX/RX frame:
  `xcrun devicectl device copy from --device <id> --domain-type appDataContainer
  --domain-identifier com.1e3.dash92 --source "Documents/logs/<file>"`.

## Background recording

- `Dash92-Info.plist` (repo root, outside the synced folder so it isn't copied
  as a resource; merged via `INFOPLIST_FILE`) adds `UIBackgroundModes`
  `bluetooth-central` + `location`.
- `CBCentralManager` uses restore id `dash92.central`; iOS relaunches the app
  in the background when the adapter powers up. That's why `ECUManager.shared`
  is built in `Dash92App.init` — background launches create no scene/view.
  A force-quit disables relaunch until the app is opened again.
- GPS uses `allowsBackgroundLocationUpdates` (crashes without the `location`
  mode!) and asks for Always authorization.

## Widget

`Dash92Widget/` shows the **last known state**, not live data. The app writes a
`CarSnapshot` (`Shared/`) to the App Group `group.com.1e3.dash92` via
`WidgetBridge`. Background reloads count against a ~40-70/day budget, so they
happen on engine on/off and DTC changes, at most every 5 min while driving, and
on foreground/background transitions. Demo never writes the snapshot. An
"engine on" snapshot older than 15 min is treated as off.

## Live Activity & notifications

- `DriveAttributes` (`Shared/DriveActivity.swift`) is the Lock Screen /
  Dynamic Island activity, drawn by `Dash92Widget/DriveLiveActivity.swift`.
  `LiveActivityBridge` keeps it in step with the recording trip (updates ≥2 s
  apart unless an alert/DTC count changes) and ends it with the trip. iOS only
  lets activities **start in the foreground**: a trip that began in the
  background gets its activity on the next `scenePhase == .active`. Demo mode
  drives it too. `NSSupportsLiveActivities` is in `Dash92-Info.plist`.
- Dashboard notices also go out as local notifications (`NoticeNotifier` in
  `Alerts.swift`) when the app isn't active, one per kind (replaced, not
  stacked). Not `.timeSensitive`: personal dev teams can't get that entitlement.

## Simulator sample data

`DemoData` seeds ~4 weeks of commutes (São Paulo grid route, both directions)
plus weekend runs at 1 Hz, and four full-to-full tanks, **only in the
simulator and only into empty stores** — so Trips, Engine health, Fuel and the
same-route card have data for screenshots. To reseed, delete `trips/`,
`trips.json`, `fuel_history.json` and `Caches/trip-thumbs` from the sim's
data container. On a device Demo Mode touches no stored data.

## Vehicle & ECU profiles

`Dash92/VehicleProfile.swift`: `VehicleStore.shared.profile` (UserDefaults
JSON) has cylinders, redline (sets the tach scale), shift light, VTEC, and the
`ECUProfile`. `ECUProfile` carries DTC ignore masks and `unsupported` channels
(LTFT tile hidden when unsupported). `generic` drops DTC numbers missing from
`dtcNames`. Tank and injector flow stay in `FuelTracker`.

## Same route

`SameRouteCard` (trip detail) matches other trips whose route thumbnail starts
and ends within 400 m of this one (same direction, distance within ±25-33%)
and compares duration and km/L with their average.

## Check-up, replay, backup, ECU report

- `CheckupView`: guided warm-idle test. Samples `ecu.data` at 5 Hz only while
  connected, ECT ≥ 80, idling and stopped (pauses otherwise) until 150 samples;
  `Checkup.evaluate` is pure. Entry: Engine health. DEBUG `-checkupStart YES`.
- Replay: `ECUManager.startReplay` feeds a trip's samples to `data` through the
  demo timer (`isDemo` = persist nothing, blocks auto-connect); refused while a
  real ECU is connected. `ReplayBar` sits in the dashboard ZStack. Started from
  the trip detail toolbar; DEBUG `-screen replay` plays the latest trip.
- `Backup`: AppleArchive (.aar, LZFSE) of `trips/`, `trips.json`,
  `fuel_history.json` + `settings.plist` (fuel.* and vehicle.profile defaults),
  via fileExporter/fileImporter (iCloud Drive through Files; no CloudKit on a
  personal team). Restore replaces in place, then `ecu.reloadStores()`.
- `ECUReport`: Vehicle › Report my ECU opens a prefilled issue on
  rfoel/dash92 (ECU ID, profile, `rawRAMHex`, codes) and shares the latest log.

## Trip export

`TripExport` turns the JSONL into CSV (every channel but `raw`) or GPX (GPS
only), written to a temp folder when a trip opens; `TripDetailView` shares them.

## Look

Flat colours, no gradients (app, widget, icon). The only theme is Granada
Black: accent `Color.brand` (`Shared/Accent.swift`, dynamic steel: light on
dark, dark on light; text on a `brand` fill uses `Color.brandLabel`), widget
background `0x1A1B1F`. The app icon is a white Civic EG
silhouette centered on that black; there are no paint variants.

## Conventions

- UI strings: English in code, pt-BR and es in `Localizable.xcstrings` (one
  per target, plus `Dash92-InfoPlist.xcstrings`). Write new UI text in English; `String(localized:)` for any text
  stored in a `String` (Text/Label/Button literals are extracted already).
  Add the pt-BR and es translations in the catalog. Don't re-sort or reformat
  the catalogs when editing them by script (app: `json.dumps(indent=2)`;
  widget/InfoPlist: Xcode's `" : "` style). Numbers use `Fmt` (current locale).
- Code, commits, comments in English.
- Commit messages: Conventional Commits, terse.
