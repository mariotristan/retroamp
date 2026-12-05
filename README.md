# Retroamp

Retroamp is a compact, retro-inspired Spotify controller for macOS, built with SwiftUI. It shows the current track, artist, album and playback position, and provides play/pause, previous/next and volume controls. The SIGNAL panel is a live level and frequency analyzer driven by Spotify's actual audio output. The TRACK LIST can show the playlist that's currently playing through the optional Spotify Web API connection described below. Queue browsing and EQ controls are not implemented. The artwork and panel styling are original; no Spotify artwork or Winamp assets are bundled.

## Requirements

- macOS 13 or later
- Swift 6 or later (Xcode Command Line Tools are sufficient to build)
- Spotify Desktop for Mac, installed and signed in

Retroamp controls the local Spotify Desktop app through macOS Apple Events; it does not use Spotify's Web API and does not need Spotify developer credentials or a separate Retroamp account. On first use, approve the macOS automation prompt allowing Retroamp to control Spotify. You can review this later in **System Settings → Privacy & Security → Automation**. Playback and volume controls require Spotify Desktop to be available.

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

The palettes are inspired by these editor themes. They are dark-only, matching Retroamp's dark player look. Each theme sets the background, panel gradient, accent (titles, meters, highlights and the play button), text on the accent, foreground, warning and recessed-display colors. All palettes meet WCAG contrast of at least 4.5:1 for the accent and warning text and for text on the accent, and at least 7:1 for primary text, measured on every panel shade. Dimmed secondary text gets its opacity raised per theme so it stays as legible as it is in Classic. Themes change colors only, never controls or behavior.

## Product site

The product page lives in `docs/`, ready for GitHub Pages from the `main` branch's `/docs` folder. It isn't published while the repository is private. Its screenshots are real Retroamp window captures, with song, artist, playlist and account names pixelated for privacy.

## Build and run

```sh
./scripts/run-macos.sh
```

The script builds the Swift package, assembles a local `.build/Retroamp.app` bundle with the Apple Events usage description, and opens it. To compile without opening the app, run `swift build -c release`.

The app icon is original artwork drawn in code by `scripts/make-icon.swift`. Running `swift scripts/make-icon.swift` regenerates `Resources/AppIcon.icns` at every macOS icon size from 16×16 to 512×512@2x. The bundle script copies that file into the bundle's `Contents/Resources` folder.

The app currently depends on Spotify's local AppleScript interface. Spotify must remain installed and signed in; this is a local desktop controller, not a remote Spotify Connect client. The UI polls playback state every two seconds.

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

Measured line coverage is about 93% (3,556 lines; region coverage about 90%). The exact figure varies by a few lines between runs because some paths depend on polling timing. Still untested:

- `RetroampApp.swift`, the `@main` app scene and window setup, which can't run inside a test process.
- Core Audio process-tap creation and the real-time IO callback in `SpotifyAudioTap.swift` (about 69% covered). These need the macOS audio-capture permission and a live Spotify process.
- Button and slider action closures in `ContentView` and `SpotifyWebSetupView`. The underlying model actions are tested directly, but SwiftUI exposes no accessibility tree to a test process to press them.
- A few defensive branches, such as malformed HTTP responses and timer-cancellation paths.
