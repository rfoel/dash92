# Dash92

A live digital dashboard for **1992–1995 Honda OBD1 cars**, on your iPhone.
Dash92 reads the ECU over the K-line through a cheap Bluetooth adapter and shows
a gauge cluster, sensor tiles, check-engine codes, fuel use and trip logs.

```
OBD1 ECU (K-line) → BLE adapter → iPhone (Dash92)
```

<p align="center">
  <img src="docs/dashboard-portrait.png" alt="Dash92 dashboard in portrait" width="280">
  <br>
  <img src="docs/dashboard-landscape.png" alt="Dash92 dashboard in landscape" width="640">
</p>

> Not affiliated with or endorsed by Honda Motor Co. "Honda" and "VTEC" are
> trademarks of their respective owners and are used here only to describe
> compatibility.

## Status

Developed and tested on a **Civic EG with a D16Y8 engine**. Other OBD1 ECUs use the
same protocol, but RAM maps and quirks differ, so treat them as **experimental**.
If you try it on another car, please open an issue with your debug log
(menu › Debug Log › share); it records every frame sent and received.

## Hardware

- A Honda OBD1 ECU (1992–1995) with a K-line on the diagnostic connector
- An OBD1 Bluetooth adapter with a **BLE** module, e.g. DX-BT04-E (BLE 4.2 +
  SPP). iOS can only talk to BLE: Classic-only (SPP) adapters won't work.
  Dash92 looks for service `FFE0` (notify `FFE1`, write `FFE2`) and falls back
  to any writable characteristic.

## Features

- **Cluster**: tachometer with redline, speed, and side meters
- **12 sensors**: ECT, IAT, MAP, TPS, battery, O2, injector pulse, ignition
  advance, fuel trims, knock and per-cylinder misfire, with normal ranges and alerts
- **Check engine**: read and clear DTCs with component names and freeze frame
- **VTEC / closed-loop** indicators
- **Virtual odometer** integrated from vehicle speed
- **Fuel**: estimated consumption from injector pulse width × RPM, fill-up
  history, km/L between full tanks, and automatic injector-flow calibration
- **Trips**: recorded automatically (including in the background) at 5 Hz with
  GPS, route map and charts, and JSONL export
- **Performance**: 0–100 km/h, 100–0 braking and a G-meter
- **Audible alerts**: overheating, shift light, low fuel; warnings also arrive
  as notifications when the phone is locked
- **Live Activity**: speed, temperature, fuel and trip time on the Lock Screen
  and in the Dynamic Island while a trip records
- **Widget**: last known state on the home and lock screens
- **Vehicle & ECU profiles**: cylinders, redline, shift light, VTEC, tank,
  injectors, and per-ECU quirks (DTC masks, channels the ECU doesn't fill)
- **Export**: trips as CSV (all channels), GPX (route) or raw JSON Lines
- **Auto-connect**: reconnects when the ignition comes back on
- **Same route**: each trip compared with your other drives on the same route
  (time and economy)
- **Demo mode**: synthetic data (automatic in the simulator, with sample trip
  and fuel history)
- **Check-up**: a guided 30-second warm-idle test (idle speed and stability,
  vacuum, fuel trims, O2 switching, charging, misfires, codes)
- **Trip replay**: play a recorded trip back on the dashboard (1×–64×, scrub)
- **Backup**: trips, fuel history and settings in one file, saved anywhere in
  Files (iCloud Drive included) and restored on another phone
- **Report my ECU**: opens a prefilled GitHub issue with the ECU ID and a raw
  RAM dump, to help support other OBD1 ECUs
- **Languages**: English, Brazilian Portuguese and Spanish (follows the
  device; English otherwise)

Everything stays on the phone: no account, no server, no analytics.

## Building

Requires Xcode 26 and iOS 26.

1. Open `Dash92.xcodeproj`.
2. Set your own team, and change the bundle ids (`com.1e3.dash92`,
   `com.1e3.dash92.widget`) and the App Group (`group.com.1e3.dash92`, in both
   `.entitlements` files and `Shared/CarSnapshot.swift`) to ones you own.
3. Run on a device. Running on the simulator starts demo mode.

Parser tests (no Xcode needed): `Tests/run.sh`.

## Supporting another ECU

`Dash92/VehicleProfile.swift` holds the ECU profiles. If your ECU shows bogus
trouble codes or channels stuck at a constant, record a drive, share the debug
log in an issue, and a profile can be added with the right masks.

## License

MIT, see [LICENSE](LICENSE).

## Protocol

- Read: `[0x20, 0x05, addr, count, checksum]` reads `count` bytes of ECU RAM.
  `checksum = -(sum) & 0xFF`, and a block must not cross a 16-byte page.
- Reply: command echo, then `[0x00, count+3, data..., checksum]`.
- The K-line is half-duplex, so send one command at a time.
- RPM = word BE at `0x00` ÷ 4 · VSS km/h at `0x02` · sensors at `0x10+` ·
  flags at `0x08+` · trims at `0x20/0x22` · DTCs at `0x40–0x5F` (one code per
  nibble) · freeze frame at `0x61+`/`0xE0+` · knock `0x3C` · misfire `0xB6`
- Clear DTCs: `[0x21, 0x04, 0x01, 0xDA]`

The full RAM map and formulas are in `Dash92/ECUManager.swift`.
