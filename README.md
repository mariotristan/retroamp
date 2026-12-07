<div align="center">

<img src="docs/assets/retroamp-icon.png" alt="Retroamp app icon" width="96" height="96">

# Retroamp

[![macOS CI](https://github.com/mariotristan/retroamp/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/mariotristan/retroamp/actions/workflows/ci.yml) ![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white) ![Swift 6+](https://img.shields.io/badge/Swift-6%2B-F05138?logo=swift&logoColor=white) ![SwiftUI](https://img.shields.io/badge/SwiftUI-native-0A84FF?logo=swift&logoColor=white) ![Spotify desktop](https://img.shields.io/badge/Spotify-desktop%20controller-1DB954?logo=spotify&logoColor=white)

<p align="center">
  <a href="https://mariotristan.github.io/retroamp/"><img alt="Website" src="https://img.shields.io/badge/WEBSITE-open-3F51D8?style=for-the-badge&amp;logo=safari&amp;logoColor=white"></a>
  <a href="https://github.com/mariotristan/retroamp/releases/latest"><img alt="Download the latest release" src="https://img.shields.io/github/v/release/mariotristan/retroamp?style=for-the-badge&amp;label=DOWNLOAD&amp;color=78C547&amp;logo=apple&amp;logoColor=white"></a>
  <a href="#download-and-install"><img alt="Install guide" src="https://img.shields.io/badge/INSTALL-guide-263340?style=for-the-badge&amp;logo=gitbook&amp;logoColor=white"></a>
</p>

</div>

Retroamp is a compact, retro-inspired Spotify controller for macOS, built with SwiftUI. It shows the current track, artist, album and playback position, and provides play/pause, previous/next and volume controls. The SIGNAL panel is a live level and frequency analyzer driven by Spotify's actual audio output. The TRACK LIST can show the playlist that's currently playing through the optional Spotify Web API connection described below. Queue browsing and EQ controls are not implemented. The artwork and panel styling are original; no Spotify artwork or Winamp assets are bundled.

## Requirements

- macOS 13 or later
- Spotify Desktop for Mac, installed and signed in

Retroamp controls the local Spotify Desktop app through macOS Apple Events; it does not use Spotify's Web API and does not need Spotify developer credentials or a separate Retroamp account. On first use, approve the macOS automation prompt allowing Retroamp to control Spotify. You can review this later in **System Settings → Privacy & Security → Automation**. Playback and volume controls require Spotify Desktop to be available.

## Download and install

Download the universal Apple Silicon and Intel app ZIP and its SHA-256 file from [GitHub Releases](https://github.com/mariotristan/retroamp/releases). No compiler is needed. The signal meter requires macOS 14.2 or later.

**The current prebuilt app is ad-hoc signed only: it is not signed with an Apple Developer ID and is not notarized.** macOS Gatekeeper will warn or block it because Apple cannot verify the developer or scan it for malicious software. Only proceed if you trust this source and accept that risk.

1. Download `Retroamp-0.1.0-macos-universal-unsigned.zip` and its `.sha256` file. In Terminal, run `cd ~/Downloads && shasum -a 256 -c Retroamp-0.1.0-macos-universal-unsigned.zip.sha256`. A matching checksum detects corruption, but does not independently authenticate the download.
2. Open the ZIP in Finder and drag `Retroamp.app` to Applications.
3. Try opening the app. If macOS blocks it and you still trust it, open **System Settings → Privacy & Security**, choose **Open Anyway** for Retroamp, and confirm. See [Apple's instructions](https://support.apple.com/en-us/102445). Do not disable Gatekeeper globally.
4. Approve the Automation prompt for Spotify and, for the signal meter, the system-audio recording permission.

You can alternatively build the app yourself as described below.

## Playlist track list (optional Spotify Web API)

Spotify's local AppleScript interface reports only the current track, not the playlist, album or other context it's playing from. To list the current playlist, Retroamp uses the Spotify Web API with **your own** Spotify developer app:

1. Create an app in the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) and select **Web API**.
2. Add the Redirect URI `http://127.0.0.1:43821/callback`.
3. In Retroamp, choose **CONNECT…** in the TRACK LIST panel, paste the app's **Client ID**, then choose **Save & Connect** and approve access in your browser.

Retroamp uses the Authorization Code flow with PKCE, so no client secret is needed, requested or stored. The Client ID (a public identifier) is kept in user defaults. Access and refresh tokens are stored only in your macOS login Keychain, and **Disconnect** removes them. Requested scopes are `user-read-playback-state`, `playlist-read-private` and `playlist-read-collaborative` (read-only), plus `user-modify-playback-state` for starting a clicked song. If you connected before this permission was added, choose **Disconnect** and connect again. During sign-in, Retroamp listens on `127.0.0.1:43821` until the browser redirect arrives (or five minutes pass).

Spotify account and API limits (development mode, since February 2026):

- The developer app's owner must have Spotify Premium. Up to five users can be allow-listed under **User Management**.
- Spotify returns playlist items only for playlists you **own or collaborate on**. Other playlists show their name and owner, with a note that tracks can't be listed. Some Spotify-generated or editorial playlists aren't available to third-party apps at all (HTTP 404).
- Items load 50 per request, up to 1,000 rows. Larger playlists are marked as truncated.
- Rate limits (HTTP 429) are honored using `Retry-After`. Expired tokens are refreshed automatically, and revoked access returns the panel to **Connect**.

The panel labels the playback source: **PLAYLIST**, **ALBUM**, **ARTIST**, **LIKED SONGS**, **PODCAST SHOW**, **NO CONTEXT** (queue, radio, autoplay or a single item) or **NO DEVICE**. Only playlists are listed; other sources show the current item with a note. The row matching the track in the local Spotify app is highlighted. If the Web API reports a different track (for example, playback on another device), the panel says so. Playback controls still go through local AppleScript and don't need the Web API.

**Click a song to play it.** Clicking a playable row starts that song in this playlist, so playback continues through the playlist afterwards:

- With Spotify Premium, when the Web API's active device is this Mac, Retroamp uses Web API start-playback with the playlist and the row's position. This starts the exact occurrence you clicked, even if the song appears more than once.
- Otherwise (no Premium, missing permission, another active device, or a Web API error), Retroamp uses local Spotify (`play track … in context …`). This works on this Mac without the Web API play permission, but if a song appears more than once, Spotify may start a different occurrence. Retroamp says so.
- Spotify accepts unavailable items without reporting an error and plays something else, so Retroamp checks which song actually started. If it isn't the requested song, Retroamp says so, for example when the song is unavailable in your region or the playlist changed (choose **REFRESH**).
- Local files and unavailable items are shown dimmed and can't be started from Retroamp.

## Audio visualizer

The SIGNAL panel uses a Core Audio process tap (macOS 14.2 or later) that captures **only Spotify's audio**, then computes RMS level and 16 log-spaced frequency bands (40 Hz–16 kHz) with Accelerate. Audio is analyzed in memory only; it is never recorded, written to disk or transmitted. Capturing does not mute or alter Spotify's output.

On first use, macOS asks for audio-recording permission. You can review it later in **System Settings → Privacy & Security → Screen & System Audio Recording** (under *System Audio Recording Only*). Panel states:

- **LIVE AUDIO**: real bands and dBFS level from Spotify's output.
- **SILENCE**: the tap is connected, but Spotify is producing digital silence (for example, while paused).
- **NO AUDIO**: Spotify reports playback with volume above 0, but the tap receives only silence. This usually means the audio-recording permission was denied; allow it and relaunch Retroamp.
- **NO SPOTIFY**: Spotify has no Core Audio process yet. Open Spotify and start playback.
- **UNSUPPORTED / CAPTURE ERROR**: macOS is older than 14.2, or Core Audio returned an error, which is shown in the panel.

No placeholder or simulated levels are ever drawn.

The SIGNAL panel's **STYLE** menu selects **Bars**, **Wave**, **Dots** or **Combined** and remembers the choice across launches (`RetroampSignalStyle`). Combined overlays translucent bars, a spectrum line and foreground-colored dots at the same measured levels. Every style uses the same 16 audio-derived frequency bands and the active theme. Wave connects the spectrum levels; it is **not** a time-domain waveform. During silence all styles show a flat baseline, with no residual levels or autonomous animation. Connecting, missing-audio and capture-error messages remain visible instead of a visualization. Existing saved Bars, Wave and Dots choices remain valid.

On launch, Retroamp confirms its Spotify link by reading track metadata and writing Spotify's current volume value back unchanged. The check does not alter playback or volume.

## Themes

Choose a color theme from the **THEME** menu in the header or from **Theme** in the menu bar. Your choice is saved in the app's preferences (`RetroampTheme`, in the `com.retroamp.app` domain), so it persists across launches. Missing or unknown values fall back to Retroamp Classic.

| Theme | Accent | Notes |
|---|---|---|
| Retroamp Classic (default) | Neon lime | The original Retroamp look, unchanged |
| Dracula | Purple `#BD93F9` | The top panel shade is darkened from `#44475A` to `#343746` so the purple stays readable |
| Catppuccin Mocha | Green `#A6E3A1` | Crust, Base and Mantle backgrounds, with Peach for warnings |
| Nord | Frost `#88C0D0` | Polar Night panels, with nord13 for warnings (nord12 orange was too dark) |
| Gruvbox Dark | Yellow `#FABD2F` | Orange `#FE8019` for warnings |
| Tokyo Night | Blue `#7AA2F7` | Orange `#FF9E64` for warnings |
| One Dark | Green `#98C379` | Yellow `#E5C07B` for warnings |

These seven original palettes remain available under **Retroamp originals**, with their existing stored IDs unchanged. They are dark-only. They meet WCAG contrast of at least 4.5:1 for accent and warning text and for text on the accent, and at least 7:1 for primary text, measured on every panel shade.

Retroamp also includes all **60 supplied terminal themes**, with their exact key, name, slug, group, badge, dark flag, background, foreground, cursor, selection and 16 ANSI colors. Both the header's **THEME** menu and the menu-bar **Theme** menu group the full set:

| Group | Themes |
|---|---|
| Everyday | 4 |
| Just for fun | 36 |
| LATAM holidays | 9 |
| US holidays | 11 |

The terminal background maps directly to the canvas, foreground to primary text, cursor to interactive highlights and selection to the selected playlist row. Panels and display wells blend a small amount of foreground into the canvas. ANSI yellow supplies warnings, green supplies connection/live status, and red supplies capture errors; the more contrasting normal or bright variant is used. Text on accent and selection fills uses black or white, whichever is more readable. Dimmed secondary text gets its opacity raised per theme. The supplied colors are not changed, so the original palettes' contrast guarantees do **not** extend to every terminal theme.

The `dark` flag selects native dark or light control styling. Theme choice persists across launches. Theme display names omit “Slalom”; the original catalog names and metadata remain intact. Imported themes use `terminal:<key>` storage IDs to avoid replacing originals with the same display name (for example the Dracula choices in different groups). Themes change presentation only, never playback or app structure.

`Sources/Retroamp/TerminalThemeCatalog.swift` is generated data. To reimport the supplied catalog, run `python3 scripts/import-terminal-themes.py /path/to/terminal-themes/themes.js`; the importer validates every entry and preserves all its values.

## Product site

The [product page](https://mariotristan.github.io/retroamp/) lives in `docs/`. Its screenshots capture Retroamp's interface in an isolated demo with fictional track, artist and playlist data; they do not show live playback or audio.

## Build and run

Building from source requires Swift 6 or later (Xcode Command Line Tools are sufficient) and Python 3 for bundle validation.

```sh
./scripts/run-macos.sh
```

The script builds the Swift package, assembles a local `.build/Retroamp.app` bundle with the Apple Events usage description, and opens it. To compile without opening the app, run `swift build -c release`.

The app icon is original artwork drawn in code by `scripts/make-icon.swift`. Running `swift scripts/make-icon.swift` regenerates `Resources/AppIcon.icns` at every macOS icon size from 16×16 to 512×512@2x. The bundle script copies that file into the bundle's `Contents/Resources` folder.

The app currently depends on Spotify's local AppleScript interface. Spotify must remain installed and signed in; this is a local desktop controller, not a remote Spotify Connect client. The UI polls playback state every two seconds.

## macOS CI and distribution

`.github/workflows/ci.yml` checks pull requests and pushes to `main`: workflow/shell lint, packaging-policy tests, the Swift suite with coverage, an **arm64 + x86_64 universal** release build, and a real unsigned installer whose extracted payload is compared byte-for-byte with the app. macOS policy tests also compile an original tiny C fixture and use an **ad-hoc** signature to verify Hardened Runtime and XML entitlement export; this is not Developer ID signing or notarization. CI does not install or launch the app, use signing secrets, or upload an unsigned installer for distribution.

`.github/workflows/distribution.yml` has **only a manual `workflow_dispatch` trigger**, restricted to `main` and the **macos-distribution** GitHub environment. After this workflow is reviewed and separately merged, a maintainer can choose **Actions → macOS distribution → Run workflow**, select `main`, and supply a three-component numeric version (for example `0.2.0`) and a positive, monotonically increasing build number. Values update the generated bundle only, not the source plist. This produces downloadable Actions artifacts retained for 30 days; it does **not** create a tag, GitHub Release, Pages deployment, or merge. Download and redistribute the `.pkg` itself and its SHA-256 file.

Before enabling distribution, create **Settings → Environments → macos-distribution**, require a trusted reviewer, prevent self-review, and restrict deployment branches to `main`. Protect `main` with review and CI requirements. Do not run signing from an unreviewed branch or a fork. An unconfigured environment alone does not provide approval protection.

Use an Apple Developer Program team with valid **Developer ID Application** and **Developer ID Installer** certificates, each exported with its private key as a password-protected `.p12`. Configure these **environment secrets only through GitHub settings or another approved secret-management tool**, never source files, chat, or workflow inputs:

| Environment secret | Value |
|---|---|
| `DEVELOPER_ID_APPLICATION_P12_BASE64` | Base64-encoded Application `.p12`, including its certificate chain |
| `DEVELOPER_ID_APPLICATION_PASSWORD` | Application `.p12` export password |
| `DEVELOPER_ID_APPLICATION_IDENTITY` | Exact `Developer ID Application: … (TEAMID)` identity |
| `DEVELOPER_ID_INSTALLER_P12_BASE64` | Base64-encoded Installer `.p12`, including its certificate chain |
| `DEVELOPER_ID_INSTALLER_PASSWORD` | Installer `.p12` export password |
| `DEVELOPER_ID_INSTALLER_IDENTITY` | Exact `Developer ID Installer: … (TEAMID)` identity |
| `APPLE_NOTARY_KEY_P8` | Contents of a team-level App Store Connect API private key authorized for notarization |
| `APPLE_NOTARY_KEY_ID` | That API key's ID |
| `APPLE_NOTARY_ISSUER_ID` | That team API key's issuer UUID (individual keys are not supported by this workflow) |

Set the environment **variable** `APPLE_TEAM_ID` to the common ten-character Apple team ID. Both signing identities must belong to it. Secrets are exposed only to the signing step, after tests/build; certificates, passwords, private keys, keychains and notarization responses are never artifact uploads. Temporary private files have restrictive permissions, and the temporary signing keychain/files are removed on exit. No login/default keychain or global credential configuration is changed.

The signing script enables Hardened Runtime and only the Apple Events/audio-input entitlements in `Resources/Retroamp.entitlements`; it does not enable App Sandbox, debugging, JIT, or library-validation bypasses. This preserves local Spotify automation, loopback OAuth and audio capture; users still approve macOS privacy permissions. The app is signed with **Developer ID Application**, ZIP-submitted with `notarytool`, required to return **Accepted**, stapled, and assessed by Gatekeeper. The already-stapled app is packaged for `/Applications/Retroamp.app` with a **Developer ID Installer** signature and secure timestamp. The installer is independently notarized and stapled. `codesign`, entitlement/team checks, `stapler validate`, `pkgutil --check-signature`, both Gatekeeper assessments and the extracted payload comparison must all pass before the package/checksum are uploaded. The installer has no custom scripts, does not relocate an existing app, and does not bundle Spotify or user settings.

Local checks without credentials:

```sh
python3 -m unittest discover -s Tests/Packaging -p 'test_*.py'
./scripts/build-macos-app.sh --universal
./scripts/package-macos.sh --unsigned
```

These generate `.build/Retroamp.app` and a clearly named `*-unsigned.pkg` for inspection, not a notarized release. The unsigned ZIP offered on GitHub Releases is a separate, explicitly unnotarized distribution. The existing `run-macos.sh` still builds/opens the native local bundle. A full signed/notarized result can only be verified after credentials, the protected environment and an authorized manual run exist; passing unsigned checks is not evidence of notarization.

References: [Apple notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and [custom notarization workflows](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

## Testing

```sh
./scripts/test.sh
```

The suite uses Swift Testing and runs with only the Command Line Tools installed (no Xcode or XCTest needed). The script runs `swift test --enable-code-coverage` and then prints an `llvm-cov` report for every file in `Sources/`. No production files are excluded; only `.build/` and `Tests/` are filtered out.

The tests never touch real Spotify, the network, the Keychain service the app uses, or your Retroamp settings:

- AppleScript runs against a simulated Spotify. A small set of real `NSAppleScript` calls run without targeting Spotify.
- Web API calls go to a stub HTTP transport.
- Tokens use an in-memory store, or a throwaway Keychain service that the tests delete.
- Audio capture uses a fake tap.
- Views are rendered offscreen with isolated `UserDefaults`.

The PKCE loopback test binds a local port starting at 43951.

Measured line coverage is about 92% (about 3,800 instrumented lines after the theme and signal-style expansion; region coverage about 90%). The generated catalog contains constants rather than instrumented executable lines; its full field-by-field equality to the supplied catalog was checked separately. The exact figure varies by a few lines between runs because some paths depend on polling timing. Still untested:

- `RetroampApp.swift`, the `@main` app scene and window setup, which can't run inside a test process.
- Core Audio process-tap creation and the real-time IO callback in `SpotifyAudioTap.swift` (about 69% covered). These need the macOS audio-capture permission and a live Spotify process.
- Button and slider action closures in `ContentView` and `SpotifyWebSetupView`. The underlying model actions are tested directly, but SwiftUI exposes no accessibility tree to a test process to press them.
- A few defensive branches, such as malformed HTTP responses and timer-cancellation paths.
