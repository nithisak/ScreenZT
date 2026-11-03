# ScreenZT — iPhone navigation and music on Zontes (EasyConn) dashes

**Status: experimental source code, NOT a verified working Zontes app.**

This repository is the first implementation milestone toward an iOS counterpart of
[RideScreen AA](https://github.com/mgb1982/ridescreen-aa): a *native iPhone* app that
attempts to talk to an EasyConn / Carbit motorcycle TFT over Wi-Fi.

The goal of version 0.1 is deliberately narrow:

1. Parse the Carbit pairing QR containing `ssid`, `pwd`, `action`, `modelid`.
2. Request that iOS joins the motorcycle's Wi-Fi network (AP mode only).
3. Listen for incoming PXC and media connections on TCP ports **10922, 10921, 10920**.
4. Discover `_EasyConn._tcp` or use an operator-entered bike IP at port **10930**.
5. Probe, handshake (including ephemeral RSA), acknowledge capture configuration.
6. Generate a moving test image, encode H.264, deliver Annex-B access units when
   the motorcycle sends `REQ_RV_DATA_NEXT (114)`.
7. Show diagnostic logs for actual on-bike testing.

**This does NOT yet include:** Android Auto, CarPlay, MapKit navigation, music,
real turn-by-turn directions, automatic reconnection, touch injection, and locked-screen
streaming. It does not modify the bike's ECU, firmware, or original instrument cluster.

## What has been tested

- ✅ `Core` Swift package: four local tests passed on Linux Swift 6.2.1.
- 🟡 Native iOS code authored, **not compiled using Xcode in this environment**.
- ⬜ CI macOS compilation: must run GitHub Actions on your repository.
- ⬜ Actual iPhone → Zontes 150X handshake: untested.
- ⬜ Actual bike H.264 output: untested.
- ⬜ Locked-screen use: not expected with this foreground-only implementation.

## Windows workflow (no personal Mac required)

1. Extract this archive and open the folder in VS Code (Swift code, XcodeGen config).
2. Create a private GitHub repository; upload **all files** keeping `.github/workflows` intact.
3. Go to **Actions → Build ScreenZT → Run workflow**.
4. CI installs XcodeGen on a GitHub-hosted macOS runner, generates the Xcode project,
   executes the pure Swift tests and makes an **unsigned iPhone build** (device only — on a
   private repository macOS minutes count 10x, so there is no separate simulator build).
5. If the build succeeds, download the `ScreenZT-iphone-ipa` artifact (see below).
6. To sign, distribute and install on a physical iPhone for actual vehicle tests,
   set up Apple Developer signing and a macOS Xcode build environment (owned/rented
   or suitable cloud signing service). Provisioning and certificates are not included.

### Install on an iPhone without a Mac (free Apple ID + Sideloadly)

1. After a green CI run, download the `ScreenZT-iphone-ipa` artifact and unzip it
   to get `ScreenZT-unsigned.ipa`.
2. On Windows install iTunes and iCloud (the apple.com installers, not the Microsoft Store
   versions), then [Sideloadly](https://sideloadly.io).
3. Connect the iPhone by USB, drop the IPA into Sideloadly, sign in with your Apple ID, Start.
4. On the iPhone enable Settings → Privacy & Security → Developer Mode, then trust your
   Apple ID under Settings → General → VPN & Device Management.

Limits of a free Apple ID: the app expires after 7 days (re-sideload), and the Hotspot
Configuration entitlement is not granted, so **Join bike Wi-Fi** will fail. Join the bike's
Wi-Fi manually in Settings (use **Copy Wi-Fi password**), then continue with step 3 in the app.

### Optional local testing

From a terminal with Swift >= 5.9:

```bash
cd Core
swift test
```

You can edit the iOS Swift files on Windows, but full iOS SDK compilation requires
Xcode on macOS. Without the bike, use Settings → Testing without riding (simulated ride,
locked-phone map, on-phone dash preview).

## How to run on an actual bike (only once device signing is configured)

1. Put the Zontes dashboard on the official EasyConn/MotoPlay pairing QR screen.
2. In ScreenZT, scan the bike's Carbit QR or paste the QR URL.
3. Tap **Join bike Wi-Fi** and approve iOS's permission prompt.
   - `action=128` (bike joins phone hotspot) is **NOT supported yet**.
   - Pure Wi-Fi Direct pairing is **NOT supported** by this build.
4. Tap **Start PXC + video test**. Leave bike IP blank for Bonjour discovery;
   if Bonjour does not find the bike, enter its **actual** Wi-Fi gateway IP.
5. Expect logs in sequence:
   `Listening :10922/21/20`, `Probe accepted`, `Bike connected :10922`,
   `CAR_CTRL`, `CLIENT_INFO`, `CHECK_SN`, `Capture config`, `Media start`, `H264`.
6. If the bike displays the moving stripes, **the initial PXC/H.264 objective passed**.
7. Record a sanitized log and the bike model/firmware version. **Do not share raw
   QR codes, SSID passwords, serial numbers, HUID, or personal network details.**

Background: while a test is running the app holds location updates (UIBackgroundModes: location)
so iOS keeps it alive when you switch apps or lock the screen; allow Location when asked.
The screen auto-lock is disabled while streaming.

Safety: Test while parked. The app does not read true vehicle speed, RPM, warnings,
or use the bike firmware. Do not depend on this test app for navigation or safety.

## Dash features (v0.2)

- **Navigation:** search a destination (Apple Maps), heading-up dark map with the route,
  next-turn arrow, distance to the turn, remaining distance and ETA, speed. Reroutes when off route.
- **Music:** Apple Music / library now playing (title, artist, artwork) with play/pause/skip
  in the app. iOS does not expose other apps' now-playing info (e.g. Spotify).
- **Auto-connect:** toggle in step 3. On launch the app starts listening and retries Bonjour
  (or the saved bike IP) every 5 s, so it reconnects when the bike is switched on and the
  iPhone rejoins its Wi-Fi. Join the bike Wi-Fi once in Settings so iOS remembers it.
- **Fit to dash:** arrows and size buttons move/scale the picture live on the dash; the yellow
  frame shows the picture edges. Saved on the phone.
- **Background / locked screen:** location background mode keeps the app alive. iOS denies the
  hardware H.264 encoder in the background, so the app switches to a built-in software
  encoder (uncompressed I_PCM frames, 2 fps) until it is foregrounded again.

## Architecture

```
SwiftUI app
   ├── QRScannerView (AVFoundation)
   ├── BikeWiFi (NEHotspotConfigurationManager)
   └── CarbitBridge (Network.framework)
          ├── Bonjour `_EasyConn._tcp` → bike :10930 probe
          ├── NWListener :10922 → PXC handshake & RSA
          ├── NWListener :10921 → media control
          ├── NWListener :10920 → media frame pull
          └── H264TestEncoder (VideoToolbox)
                └── moving BGRA test pattern → H.264 Annex-B frames
```

`Core` is a standalone Swift package with byte-framing, TCP stream parsers, media
request codecs, classic Carbit QR decoding and unit tests. It can be tested without
Apple SDKs.

## Known engineering gaps (priority)

1. **Xcode compile verification** must happen first. Fix any API signature issues
   using CI logs (the core Linux tests are not sufficient).
2. **150X pairing mode:** the screenshot/report establishes Android RideScreen AA
   compatibility, but the specific QR/mode may vary. A phone-hosted-hotspot QR
   requires a different workflow; iOS cannot be assumed to programmatically create
   an arbitrary hotspot.
3. **Wire compatibility:** PXC handshake may require different `CLIENT_INFO`
   fields, timing, or media stream behaviors depending on dash firmware.
4. **H.264:** The sample emits 10 fps moving test frames. Confirm 150X accepts the
   codec level, timestamp and raw Annex-B access-unit framing. Tune if needed.
5. **Clock caution:** Only the 21340 model/channel receives an OEM-like query-time
   JSON response. Other dashboard variants are not validated.
6. **Security:** The old Carbit interoperability handshake uses RSA-1024 and raw
   RSA private-key operation on HUID. This is legacy compatibility, not modern
   authentication. No secrets are uploaded; the in-memory RSA key is ephemeral.
7. **Background execution:** iOS does not generally allow perpetual custom H.264
   streaming while the phone is locked. The proof-of-concept is foreground-only.
8. **Commercial distribution:** audit original project AGPL obligations and
   license notices before adapting or shipping code.

## Licensing

Copyright © 2026 nithisak. **All rights reserved** — proprietary software, see [LICENSE](LICENSE).
Versions published before 3 November 2026 carried an AGPL-3.0 notice and remain available
under that licence only as published.

ScreenZT is an original implementation; protocol research credit and third-party notices
(BigInt, MIT) are in [ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md). Not affiliated with Zontes,
CFMoto, Carbit, Apple or Spotify.
