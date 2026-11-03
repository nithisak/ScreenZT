# App Store readiness

Status of what is already prepared in the code, and what still has to be decided or done
before submitting ScreenZT.

## Already prepared

- [x] No private APIs (MediaRemote removed).
- [x] `APPSTORE` compile flag (`SWIFT_ACTIVE_COMPILATION_CONDITIONS=APPSTORE`) removes
      lyrics (unlicensed) and the private `App-Prefs:` Wi-Fi link.
- [x] `PrivacyInfo.xcprivacy`: no tracking, no collected data, required-reason APIs declared.
- [x] `ITSAppUsesNonExemptEncryption = NO` (HTTPS + dash authentication only).
- [x] Usage descriptions for location, local network, camera and Apple Music.
- [x] Privacy policy: `docs/PRIVACY.md` (publish it as a web page, e.g. GitHub Pages).
- [x] On-phone dash preview for reviewers (Settings → Dash layout → Preview dash).

## To decide / do

- [x] **License.** Proprietary from 3 November 2026 (LICENSE); third-party notices in
      ACKNOWLEDGMENTS.md and in the app (Settings → About → Acknowledgments).
- [x] **GitHub repository is private** (since 3 November 2026).
- [ ] Privacy policy contact: replace the GitHub issues link with an e-mail address.
- [ ] **Protocol / trademarks.** The EasyConn/Carbit protocol is used for interoperability
      without a licence. Never use "Zontes", "EasyConn", "Carbit" or their logos in the app
      name, icon or screenshots; say "Not affiliated with Zontes or Carbit". Get legal advice
      before selling.
- [ ] **Apple Developer Program** ($99/year). Then: App ID with Hotspot Configuration,
      distribution certificate and provisioning profile, App Store Connect record.
- [ ] **CI signing**: add a release workflow that builds with `-D APPSTORE`, signs with the
      distribution certificate (stored as GitHub secrets) and uploads via App Store Connect API.
- [ ] **Spotify**: the Spotify developer app must be moved out of development mode
      ("extended quota") before the public can link, and its iOS bundle ID must match.
- [ ] Screenshots (6.7" and 6.1"), app description, keywords, support URL.
- [ ] Review video showing the bike connection (reviewers don't have the motorcycle).

## Review notes (draft)

> ScreenZT streams turn-by-turn navigation and now-playing information from the iPhone to
> the TFT dashboard of compatible motorcycles over the dashboard's own Wi-Fi. It needs the
> motorcycle to connect, so a video of the app working on a bike is attached. Without a bike,
> Settings → Dash layout → Preview dash shows exactly what is streamed to the dashboard.
>
> Background location (`UIBackgroundModes: location`) is used for navigation: the rider
> follows directions on the dashboard while the phone is locked in a pocket or mount, and the
> app keeps streaming the route and next turn. Location is never sent off the device.
>
> Background audio (`UIBackgroundModes: audio`) is used only for spoken turn-by-turn
> directions while the phone is locked; it can be turned off in Settings → Voice guidance.

## App description (draft)

> **ScreenZT — your iPhone on your bike's dash**
>
> Turn-by-turn navigation and music on your motorcycle's TFT dashboard, straight from your
> iPhone. No cables, no extra hardware.
>
> • Turn-by-turn directions with a live map, next-turn card and arrival time
> • Search places, drop a pin or paste a map link; save Home, Work and favourites
> • Now playing from Spotify and Apple Music with artwork
> • Several dashboard layouts: map, music, or both
> • Keeps working with the iPhone locked
>
> Works with motorcycle dashboards that pair with a phone by QR code over Wi-Fi. Not
> affiliated with any motorcycle manufacturer.
