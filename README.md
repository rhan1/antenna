<p align="center"><img src="Resources/icon-source.png" width="220" alt="Antenna app icon: a wood-cabinet TV showing color bars"></p>
<h1 align="center">Antenna</h1>

A small native live TV app for Mac, Android tablets and Android TV boxes. See [Android tablets](#android-tablets) for the Android build and setup, and [Android TV boxes](#android-tv-boxes) to install it on a TV. On Mac, it shows live TV in a borderless 16:9 window (no title bar, rounded corners, normal window level) with a click-to-mute button in the bottom-right corner, a hover bar for switching channels, a program guide window that docks the live picture above a TV-style channel grid, and a quick-switch search panel over the free [iptv-org](https://github.com/iptv-org/iptv) catalog. Antenna opens on the last channel you watched.

Swift, SwiftUI + AppKit + AVFoundation. macOS 26. When mpv is installed, a second engine (libmpv) plays what the Mac player cannot, including 4K streams.

The design follows Apple's Human Interface Guidelines: standard macOS-style buttons (rounded rectangles; teal with black text when a button is on), pop-up menus with up-down arrows, the macOS text sizes, and Liquid Glass only on the hover bar that floats over the video. The Android tablet app uses the same layout, colors and buttons, sized for touch.

![The Mac guide: live picture docked above a TV-style grid of US news channels](docs/shots/guide-default.png)

## Mac features

- **Borderless mini player** with click-to-mute, a hover bar with up to four pinned channels, then last-watched channels (up to 30 remembered, favorites filling short histories), and larger controls with more recent channels in full screen.
- **Program guide** that docks the live picture above a TV-style grid, with filters by region, country, category and language. The country filter is type-to-search: type a few letters (or a code like UK or USA) and press Return. The guide starts on United States; pick another country or All Countries at any time. Favorites and search always cover every country.
- **Quick switch** (Cmd-K): type a few letters, press Return.
- **Plays channels blocked in your country through NordVPN or your own proxies.** The two are equals: pick NordVPN in Settings, or plug in whatever proxies you have (HTTP, HTTPS or SOCKS5, with or without a login, one per country). Antenna sends only that channel's stream through a server in the channel's country, switching country automatically per channel. The rest of your Mac's connection is untouched. See [Blocked channels and VPNs](#blocked-channels-and-vpns).
- **Batman mode** (Cmd-B): a wall of live news channels from around the world covering the whole screen, with optional captions. See [Batman mode](#batman-mode).
- **Cast to a TV** with AirPlay or Chromecast / Google TV: the TV plays the channel and your Mac becomes the remote. See [Cast to a TV](#cast-to-a-tv).
- **4K** streams when mpv is installed.
- **Hide unavailable** channels that are offline or blocked from your network.
- **Start screen:** the piraTza Systems pirate shows how far the first channel has come and leaves with the first picture, after three seconds at the earliest; the sound waits for it, and a click or key skips it. The tablet has it too.

## Install (build it yourself)

There is no download; you build your own copy, which takes about a minute and avoids the "unidentified developer" warning.

1. A Mac on macOS 26 with Apple's command-line tools: `xcode-select --install`
   (developed with Swift 6.4; if your Swift is older and the build stops with a compile error, update the command-line tools or open an issue with the error)
2. `git clone https://github.com/rhan1/antenna.git && cd antenna`
3. `scripts/build.sh && cp -R build/Antenna.app /Applications/`

To update later: `git pull && scripts/build.sh && cp -R build/Antenna.app /Applications/`.

## Android tablets

Requires Android 8 (API 26) or newer. Built and tested on an Android 16 tablet.

The tablet app looks and works like the Mac app, adapted for touch: the same guide layout (live picture top-left, channel details and UP NEXT beside it, filters, and the channel grid with a red now line), the same buttons and colors, and every control at least 48 dp. It includes favorites, a full-quality player including 4K where the device can decode it, and automatic return to the last channel you watched.

- **Dead feeds** reload once by themselves after a network or VPN change or an 8-second stall; if the feed is still dead, a **Reload** button appears in the middle of the picture.
- **Filters** scroll sideways in one row (the search box has the buttons' height); the gear at the end opens Settings. The channel count is in the grid's header ("Today · 12,229 channels").
- **Country** opens a sheet from the bottom with the search field ready: type a few letters (or a code like UK) and press Enter for the top match. The guide starts on United States until you pick another country or "Any country"; your pick is remembered.
- **Top bar:** tap the picture to show the channel name, your pinned channels (a small teal pin marks them), your recent channels by full name (remembered after a restart), Now/Next, Guide, the favorite star, the pin and full screen (every button the same height). The pin button pins or unpins the channel you are watching, up to four (a fifth replaces the oldest); long-press a pinned channel for **Unpin**. The bar hides after six seconds. In full screen it shows Now/Next and as many pinned and recent channels as fit, as on the Mac.
- **Full screen:** swipe up or down on the picture to change to the next or previous channel in the guide (a hint appears the first time).

![The Android tablet guide, landscape](docs/shots/tablet-guide.png)

### Batman mode

Tap the bat symbol (no label) in the guide header or on the player bar for the Mac's wall of live news channels, edge to edge and in the same lineup and order (see [Batman mode](#batman-mode)). On a tablet held sideways the wall is a 4 × 4 grid: the first 16 countries. Every row is always full: when the tablet's video decoders cannot play 16 at once, when too many tiles keep stalling, or when a channel dies with no replacement left, the wall drops to the next complete grid (4 × 3, 3 × 3, 3 × 2, 2 × 2) and keeps the channels that work. Each tile plays the smallest picture that covers it and steps its quality down when tiles stall. Tap a tile for sound (a teal border marks it), tap again to mute; double-tap to enlarge it at full quality; long-press for **Replace channel…**, **Show captions** and **Reset lineup**. The **CC** chip shows the channels' own captions; on Android 13 or newer, the tile you are listening to gets live captions when its channel sends none, recognized on the tablet and never in the cloud, if the speech model for that language is already installed (Antenna never downloads one). Back, or the bat chip, returns to the screen and channel you came from.

### Build and install

On a Mac, install JDK 17 and the Android SDK command-line tools:

```sh
brew install openjdk@17 && brew install --cask android-commandlinetools
export JAVA_HOME="$(brew --prefix openjdk@17)/libexec/openjdk.jdk/Contents/Home"
export ANDROID_HOME="$(brew --prefix)/share/android-commandlinetools"
export PATH="$ANDROID_HOME/platform-tools:$PATH"
sdkmanager "platform-tools" "platforms;android-36" "build-tools;36.0.0"
```

If you already have an Android SDK, set `ANDROID_HOME` to that installation instead. Accept the SDK licenses when prompted. From the repository root, build with one command:

```sh
android/build.sh
```

The script prints the APK path and size. Release signing uses a local keystore and password file in `~/.config/antenna-android/` by default (`release.keystore` and `release.keystore.password`, key alias `antenna`). Override their paths with `ANTENNA_KEYSTORE` and `ANTENNA_KEYSTORE_PASSWORD_FILE`. If either file is missing, the build uses the debug key and prints a warning. Keep the same signing key for future updates.

Enable Developer options and **USB debugging** on the tablet, connect it by USB, and accept the debugging authorization prompt. Install from the repository root:

```sh
adb install -r android/app/build/outputs/apk/release/antenna-release.apk
```

### Region routing

Open the **Settings gear → Region routing**. Choose **NordVPN** and enter your **SERVICE credentials** from Nord Account's manual setup page, or choose **Custom proxies** and plug in whatever proxies you have: HTTP, HTTPS or SOCKS5, with or without a login, one per country (country, host, port and, if the proxy asks for them, username and password). The two work as equals. Enable **Route blocked channels**.

Routing is stream-only: only Antenna's video traffic uses the proxy. Credentials are stored encrypted on the tablet and never leave it.

### Tests

The Batman lineup and layout cases live in `Resources/batman-lineup.json`, checked by both `swift test` and the Android unit tests so the two apps cannot drift.

With JDK 17 and the Android SDK configured:

```sh
cd android
./gradlew --no-daemon testReleaseUnitTest
./gradlew --no-daemon connectedReleaseAndroidTest
```

Run the connected tests on an Android emulator, not on a tablet you use: afterwards the app is uninstalled, which erases its favorites, pins, settings and proxy login. Tests that lack what they need (a picture, a speech model, a helper's input) show as skipped.

## Android TV boxes

The same app runs on Android TV boxes with Android 8 or newer and needs nothing but the remote.

1. On the box, open the Play Store and install the free app **Downloader**.
2. Open Downloader, allow it to install apps when Android asks, and enter this address:
   `https://github.com/rhan1/antenna/releases/latest/download/antenna.apk`
3. Choose **Install**. Antenna is then among the apps on the TV's home screen.

| Key | In the guide | In full screen | In Batman mode |
|---|---|---|---|
| Up / Down | Move from row to row; from the first row up to the filters and buttons | Next / previous channel | Move between the tiles; from the top row up to CC and the bat |
| Left / Right | Move the program times | Show the bar, then move along it | Move between the tiles |
| OK | Play the channel; OK again for full screen | Show the bar, or press the button with the white ring | Hear the tile; OK again makes it large |
| Hold OK | Add to or remove from favorites | Unpin a pinned channel on the bar | Replace the channel, captions, reset |
| Back | Close a menu or the keyboard | Hide the bar, then return to the guide | Leave the large picture, then Batman mode |

A white ring shows where you are. Channel up and down on the remote also change the channel in full screen. There is no floating picture on a TV: Home stops the channel.

![The guide on an Android TV box, with the white ring on the playing channel](docs/shots/tv-guide.png)

## What it plays

Antenna contains no channels or video of its own. It reads the public [iptv-org](https://github.com/iptv-org/iptv) catalog of publicly available streams and plays them with the Mac's built-in player. The catalog is community-maintained: some streams are offline, some are blocked outside their home country, and it includes adult channels. You are responsible for what you watch and for following the rules where you live.

## Build

```sh
scripts/build.sh                      # -> build/Antenna.app (release, ad-hoc signed)
codesign --verify build/Antenna.app   # exits 0
swift test                            # unit tests
```

`scripts/build.sh` works from a clean checkout with one command (it needs the Xcode command-line tools).

The tests (`swift test`) need the full Xcode: the command-line tools alone do not include XCTest.

For 4K and non-HLS streams: `brew install mpv`, then `scripts/build.sh`.

`scripts/build.sh` detects libmpv through pkg-config or Homebrew and links to the installed library without bundling it; without mpv it builds AVPlayer-only. `ANTENNA_NO_MPV=1 scripts/build.sh` forces AVPlayer-only. The second engine is used only for streams the Mac player cannot show, with hardware decoding.

After removing or upgrading mpv, build again with `scripts/build.sh`: an app built with mpv does not open when that library is missing.

## Using it

- **Mute:** click the button in the bottom-right corner (it appears when the pointer is over the video and stays visible while muted), or press `M`. Up/Down change the volume by 5 %.
- **Hover bar:** move the pointer to the top strip of the video. It shows the channel, "Now / Next" when a schedule is known, your pinned channels, your most recently watched channels, newest first (click to switch; favorites fill in when the history is short; larger buttons and more channels in full screen), a **Guide** button, and a star and a pin for the current channel. Clicking the channel name opens Quick Switch. It fades 0.6 s after the pointer leaves the strip.
- **Guide:** Cmd-G (also Cmd-L / Cmd-F, the hover bar's Guide button, Channel > Guide…, Dock > Guide…). One window: the live picture moves into its top-left corner (same stream, no restart), with the channel, current program, facts and UP NEXT beside it. Below: search, Favorites, Region / Country / Category / Language / Quality drop-downs (Country opens a search box: type to narrow the list, arrow keys to move, Return picks the top match), Has guide, Hide unavailable (all one row; the search box matches the buttons), and the grid. The grid's header shows the channel count ("Today · 12,229 channels", plus "· N hidden" when Hide unavailable hides some); one row per channel, 30-minute columns from the current half hour, a red now line, the program in progress tinted. Click a row once to watch it in the docked picture; clicking a program also shows its details and every channel fact. Up/Down select without switching; Return watches the selected channel; right-click to favorite, pin to the hover bar, copy the stream URL or open the website. In the Favorites view, drag rows to reorder. Closing the guide with its close button, Cmd-W, Esc, Cmd-G again, or **Pop out player** returns the picture to exactly its prior floating frame, with playback continuing. The details area follows the last click.
The guide's Quality filter (Any, 4K, Full HD, HD) uses each channel's real resolution, read from its stream when known, and the catalog label otherwise.
- **Quick Switch:** Cmd-K (or click the channel name in the hover bar). Type to search; single-click or Return watches and closes, Up/Down choose, Cmd-Return favorites, Cmd-G opens the guide, Esc closes. It is the only window that floats above others, and only while it is open.
- **Favorites:** unlimited. Add with Cmd-D (Channel > Add Current Channel to Favorites), the star in the hover bar, the guide header or a grid row. Play with Cmd-1 … Cmd-9 (pinned channels take the first numbers), the Channel menu, the Dock menu, or the pills in the hover bar.
- **Pinned channels:** up to four, for the channels you flip between. Click the pin next to the star to pin or unpin the current channel, or right-click a guide row; a fifth pin replaces the oldest. Pins sit first in the hover bar in the order you pinned them, marked with a small teal pin, and play with Cmd-1 … Cmd-4. They are separate from favorites. When the bar is narrow, recent channels give way first, then pins whose names do not fit.
- **Full screen:** click the arrows at the top-right of the hover bar, press Ctrl-Cmd-F, or double-click the picture. Esc, the same controls, or another double-click restores the exact floating frame. The picture stays 16:9 with black letterboxing and avoids a display notch.
- **Window:** drag the video to move it; drag an edge or corner to resize (16:9 is kept, minimum 320 x 180). View > Actual Size (668 x 376) / Double Size. The position and size are remembered.
- **Popular channels:** favorites stay in your order; recent viewing and a curated list of well-known channels raise useful results. Search balances name relevance and popularity.
- **Availability:** Hide unavailable is on by default. Unknown channels stay visible. Turn it off to see dimmed rows labeled Offline or Not available in your region. Results reflect this Mac’s network; background checks prioritize favorites and visible rows, pause ten minutes after the guide closes, and confirm failures before hiding a channel.
- Closing the floating player stops playback; click the Dock icon to bring it back.

## Batman mode

Press **Cmd-B**, click the bat button (a bat cut out of a small round disc, no label) in the hover bar (left of Cast) or in the guide header, or choose **View > Batman Mode** (also in the Dock menu) to cover the whole display the player is on with live news channels, edge to edge: as many tiles as the screen allows (up to 25), touching each other and the screen edges. Each tile fills its space, trimming a sliver of the picture instead of showing black bars. The default lineup is one main news channel per country, a global macro view: each region's economically dominant countries (largest economies, dominant currencies, financial hubs) plus politically volatile countries whose news moves markets. Twenty countries are always on the wall, in this order: the United States, Mexico, Brazil, the United Kingdom, France, Germany, Russia, Ukraine, Qatar, Saudi Arabia, Israel, Turkey, Iran, South Africa, Egypt, China, Japan, India, Singapore and Australia. A screen that fits more tiles (a large display or a projector) adds South Korea, Nigeria, Indonesia, Spain and Kenya, in that order. Each country's channel was picked by playing its candidate feeds and keeping ones that show a full picture (not boxed in by text panels or stuck on a placeholder card) and start reliably. A channel that does not answer is replaced by another channel from the same country, then by a country not yet on the wall. Domestic channels speak their own language; captions help (see below).

- **Sound:** every tile starts muted. Click a tile to hear it (a thin teal border marks it); click it again to mute it. Up/Down change its volume.
- **Enlarge:** double-click a tile to fill the screen with it at full quality; double-click again or press Esc to return to the wall.
- **Channel names:** move the pointer over a tile to see its flag and name.
- **Change a tile:** right-click it and choose **Replace Channel...** (Quick Switch picks the replacement, and Antenna remembers it). **Reset Lineup** returns to the default channels.
- **Captions:** off by default. Press **C**, choose **View > Show Captions**, or right-click a tile. Channels that broadcast captions or subtitles show them on their tiles. The tile you are listening to, if no captions arrive from its channel within a few seconds, gets live captions transcribed on your Mac by Apple's speech recognition (macOS asks for Speech Recognition permission the first time); the audio never leaves your Mac. Languages Apple's on-device recognition does not support show no live captions.
- **Quality** adjusts to your network: each tile asks for no more than its size on screen, and when tiles start to stall Antenna lowers the bitrate of tiles you have not listened to recently, then raises it again after a minute without stalls.
- Press **Esc** or **Cmd-B** to leave. The floating player returns exactly as it was: same place, size and channel.
- **Blocked channels:** with region routing on (see [Blocked channels and VPNs](#blocked-channels-and-vpns)), blocked channels play on the wall too, each tile through its own server in the channel's country, several countries at once. Routing through a system VPN command is not used for tiles, because it would switch the whole Mac.
- A tile whose channel stops working is replaced by another channel from the same country (or a country not yet on the wall); "Unavailable" appears only when the lineup runs out.

## Dead feeds

When the network changes (for example a VPN switch) while a channel plays, Antenna reloads it once after a short settle delay (at most once per 5 s). A feed that stays stalled for 8 s also reloads itself once. If the feed is still dead, a centered **Reload** button appears over the picture (it never shows during normal playback). **View > Reload Channel** (Cmd-R) reloads the current channel at any time.

## Cast to a TV

Click the AirPlay-shaped **Cast** button immediately to the left of Full Screen, **Cast** beside **Pop out player** in the guide, or **Channel > Cast To**. The same menu groups AirPlay and Chromecast / Google TV. Choose **AirPlay…** to open Apple's native receiver picker, or choose a discovered Chromecast by name. Allow the macOS **Local Network** permission prompt so Antenna can find TVs and send them your selected channel. The Mac and TV must be on the same network.

The TV plays the channel itself. Antenna pauses its local picture and audio and shows **Connecting to <TV name>…** until the TV plays, then **Playing on <TV name>**. Channel switching, Quick Switch, mute, and the Up/Down volume keys become the TV's remote. **Stop**, **Stop Casting** in the menu or Dock menu, closing the player, and quitting end the remote session. Stop Casting resumes the current channel on the Mac; closing the player stops playback. The volume and mute keys change the TV's own level; starting a cast or changing the channel never does. If a channel does not play on the TV, Antenna tries its other versions, then once more through this Mac (with the stream's own headers, without a region server), and then your region server, and keeps the TV connected for your next choice. If the connection breaks (the Mac slept, Wi-Fi dropped), Antenna reconnects; if that fails, the Mac stays quiet and shows **Play Here**. The same happens when somebody ends the cast at the TV. If the picture on the TV hangs, **Cmd-R** starts the channel over there; after 20 seconds Antenna does it once by itself.

Casting uses the channel catalog's highest compatible HLS stream up to 1080p H.264 for AirPlay and Chromecast; the optional local 4K libmpv engine does not run on the TV. AirPlay route selection is handled by macOS, and Chromecast uses Google's Default Media Receiver.

A channel whose site does not allow web players reaches the TV through the Mac. So does any other channel the TV cannot open directly (for example with a VPN on the Mac, required stream headers, or a configured regional proxy): the TV fetches the stream through a temporary relay on the Mac's LAN address. Its URLs include a random access token. This listener closes when casting stops or switches to a direct channel. The Mac must remain awake and connected for these channels; Antenna prevents idle sleep only while this relayed cast is active. Direct channels are fetched by the TV without this relay. Channel providers can impose additional device, codec, or access restrictions.

Blocked channels using **Run a command** need a proxy provider for casting, because changing the Mac's VPN does not route the TV's connection.

## Blocked channels and VPNs

Region routing is **off by default**. Open **Antenna > Settings…** (Cmd-,), choose a provider in **Regions**, and save its configuration. Once configured, **When a channel is blocked** tries the stream directly first, except for streams already known to be blocked or labeled Geo-blocked. A regional authorization failure retries through the channel’s country. Channels in this Mac’s current public country, and channels without a country, stay direct. Right-click a guide or Quick Switch row for **Regions > Automatic / Always play via the channel’s country / Never**.

- **NordVPN:** enter the service username and password from the provider’s account page under manual setup. Antenna discovers a proxy in the channel’s country and routes only that TV stream, including its playlists and segments. The rest of the Mac’s connection stays unchanged.
- **Custom proxies:** as good a choice as NordVPN. Plug in whatever proxies you have, from any provider or your own server: HTTP, HTTPS or SOCKS5, with or without a login, one per country. Enter the country, hostname, port and scheme, plus the username and password if the proxy asks for them. Only the TV stream goes through the proxy, the same as with NordVPN.
- **Run a command:** save a connect command containing `{country}`, an optional restore command, and a timeout. Antenna replaces the placeholder with a validated two-letter country code and checks the public country before retrying playback. **This changes the whole Mac’s connection, not just the TV stream.** The restore command runs when leaving a channel that needs it, turning routing off, or quitting. Command output goes to a rotating log in Antenna’s Application Support folder.

Proxy credentials live in `Application Support/Antenna/credentials.json` inside your user Library folder. The private file uses permissions `0600` (owner read/write) inside the `0700` Antenna directory (owner access only). NordVPN uses the `nord` entry; custom credentials use normalized country keys such as `US` or `GB` under `custom`. The separate region configuration contains no proxy username or password. **The credential file is unencrypted at rest, and another process running as the same user can read it.** This trade-off avoids credential permission dialogs after rebuilding or re-signing Antenna.

During setup the picture shows “Connecting via <Country>…”. Routed playback adds a small “via <Country>” label to the hover bar and guide header. A stream that works only through a provider remains classified as blocked, but stays visible with Hide unavailable when routing is configured for it. If the region server rejects the saved login, the reason is “Region server refused the saved login.” If a country has no usable server or playback fails, Antenna tries the channel’s next stream and then shows the regional unavailability reason. DRM and some low-latency playlist features may still prevent a routed stream from playing.

Developer verification of an already-built app: `scripts/dev/live-region-gates.sh build/Antenna.app quick` (about three minutes), `switches` (20 switches), or `soak` (30 minutes). The app reads its credential file through `--credentials-file`; the script passes only its path and never opens it. All other settings and data are isolated, and playback stays muted. The gates select `CNNHeadlines.us@SD` and `BBCNews.uk@UKHD` with a per-channel Always routing override for the GB channel only, print compact JSON with PASS/FAIL, and leave the Mac’s network settings unchanged. Fake-file controls can inject `ANTENNA_REGION_GATE_CREDENTIALS_FILE` and `ANTENNA_REGION_GATE_CUSTOM_FILE` (a custom-provider configuration without credentials).

## Where data lives

File paths below are relative to your user Library folder.

| What | Where |
|---|---|
| Settings (favorites, pinned channels, last channel, mute, volume, window frame, recents) | `defaults read io.github.rhan1.antenna` (`Preferences/io.github.rhan1.antenna.plist`) |
| Channel catalog cache (refreshed at most once every 24 h, in the background) | `Application Support/Antenna/catalog.json` (or `catalog-mpv.json` when the app is built with mpv) |
| Channel logos (loaded lazily) | `Application Support/Antenna/Logos/` |
| Channel directory details (regions, languages, networks…; refreshed at most once every 24 h) | `Application Support/Antenna/directory.json` |
| The newest weekly guide list, once there is one newer than the app's own | `Application Support/Antenna/guide-map.json` |
| Program guide files (on demand, at most once every 6 h per file; 200 MB LRU cap) | `Application Support/Antenna/Guide/` |
| Region provider, mode, per-channel overrides, proxy hosts, and command settings | `Application Support/Antenna/region-settings.json` (contains no proxy credentials) |
| NordVPN’s country list (refreshed after 7 days) | `Application Support/Antenna/nord-countries.json` |
| Proxy usernames and passwords | `Application Support/Antenna/credentials.json` (`0600` inside the `0700` Antenna directory) |
| Availability observations and Hide unavailable setting | `Application Support/Antenna/availability.json` |
| Guide window frame | the `guideFrame` key in the settings above |

With no network the app works from the cached catalog, or from the five built-in Bloomberg channels.

Network use is limited to: the iptv-org API (`https://iptv-org.github.io/api/*.json`), channel logo URLs, the stream URLs you play, background availability GETs to catalog stream URLs, public-country checks at ipinfo.io when routing is configured, NordVPN’s public server directory when that provider is selected, the configured proxy for the selected TV stream, public XMLTV schedule files on i.mjh.nz and open-epg.com (each at most once per 6 hours), and local TV discovery and connections to the TV you choose when casting. The list of which channel uses which listing ships in `Resources/guide-map.json`. GitHub rebuilds it every Monday (`.github/workflows/guide-list.yml`, `scripts/build-guide-map.py`) and refuses a list that looks worse than the last one; both apps ask this repository for a newer one at most once a day and use it from their next start. The app downloads a guide file only for a visible or playing channel.

## Swap the icon

```sh
scripts/make-icon.sh path/to/icon-1024.png   # or a .svg
scripts/build.sh
```

`make-icon.sh` renders every icon size from the one file, writes `Resources/AppIcon.icns`, and keeps a copy of the source as `Resources/icon-source.<ext>`. The shipped icon comes from `Resources/icon-source.png`.

## Reset

```sh
defaults delete io.github.rhan1.antenna                 # settings: favorites, pins, last channel, mute, window frame
```

To remove cached data and saved proxy credentials, quit Antenna and delete its folder from your user Library's Application Support directory.

## Self-test (unattended proof)

```sh
build/Antenna.app/Contents/MacOS/Antenna --self-test 30 --muted [--channel <id or URL>] [--frame x,y,w,h] --out result.json
```

Launches normally but muted, plays for the given seconds, writes `{playing, presentationWidth, presentationHeight, secondsAdvanced, muted, windowLevel, frame, cornerRadius, channel, errors, …}` and exits 0. It exits nonzero when a requested check fails, a requested screenshot is not written, or nothing plays (`selfTestFailures` names which); add `--expect-no-picture` to a run that is meant to show none. An exact `--channel <id>` waits for the catalog; an unknown ID records an error and exits nonzero. `--channel-name` prefers a catalog row with a country over a title-only stream row with the same name. It uses a temporary defaults suite (or `--defaults-suite <name>`) and a temporary data folder (or `--data-dir <dir>`). Credentials default to that isolated data folder; only an explicit `--credentials-file <path>` selects a file elsewhere. Test hooks: `--offscreen [--virtual-screen W,H]` (with `--self-test --muted`: no Dock icon, keeps every window outside all displays and never activates the app, so tests run in the background; proofs that need a display use a virtual screen of that size, default 1800×1169; captures use `--shot`, which draws the hover bar's tint without the glass blur), `--bat-sheet <png>` (writes the bat symbol at 16, 32 and 128 pt on dark and light, then exits), `--seed-recents <ids>` and `--seed-pins <ids>` (comma-separated channel ids for the hover bar), `--pointer x,y` (a simulated pointer position in the window, top-left origin), `--capture <png> [--capture-at <s>]`, `--open-guide`, `--filter-country <code>`, `--favorites-only`, `--select-row <n>`, `--click-row <n>`, `--filter-category <id>`, `--filter-quality <lines|4k|fullhd|hd>` (filters the guide by quality), `--quality-menu-shot <png> [--quality-menu-at <s>]` (with `--open-guide`: captures the open Quality menu), `--hide-unavailable on|off`, `--check-availability` (explicitly enables background checks in self-test), `--guide-size w,h`, `--pop-out-at <s>`, `--quick-switch <text>`, `--country-picker <text>` (opens the guide's country picker with the text typed; the guide `--shot` includes it), `--batman-menu <tile> --batman-menu-shot <png> [--batman-menu-at <s>]` (with `--batman`: opens a tile's menu and writes the wall with the menu), `--shot <png> [--shot-at <s>]` (the app's own window image; use `--capture` for the floating player, whose Liquid Glass bar only the window server can draw), `--show-browser [--browser-search <text>] [--capture-browser <png>]` (round-1 names, now open the guide), `--dump-menus <txt>`, `--refresh-catalog`, `--offline-catalog`.

Guide, Quick Switch, and full-screen proofs require a secondary display. Pass `--frame` with coordinates on that display; a missing secondary display produces a proof error instead of moving the proof onto the primary screen. For an explicitly approved run on the built-in display, add `--allow-primary-display` together with `--self-test`, `--muted`, and a frame inside that display.

Cast proof hooks are `--cast-to "Antenna Test TV"`, `--cast-switch <channel>`, and `--cast-stop-after <seconds>`. They require `--self-test` and `--muted`, and refuse other receiver names. The JSON includes `castDevice`, `castState`, `castLoadedURLs`, `castErrors`, `localPlaybackPaused`, and window snapshots before, during, and after casting. `scripts/dev/fake-cast-receiver.py --help` describes the local TLS receiver, HLS fetch logs, Bonjour advertisement, and rejection/end controls. For Bonjour discovery, bind the fake to the Mac's LAN address with `--host <LAN-IP> --advertise`; for a loopback-only protocol test, use its default address and pass `--cast-endpoint 127.0.0.1:<port>` to Antenna.

## Known limits

- Without mpv installed, HEVC-in-TS streams cannot be decoded by AVFoundation, so such channels fall back to an H.264 stream where one exists (typically 1080p) and non-HLS streams are not listed. DASH (`.mpd`) streams are never listed, because neither player opens them. 4K needs roughly 10 Mbps of steady bandwidth.
- iptv-org streams are community-maintained; some are geo-blocked or offline. A channel that cannot start shows "Channel unavailable" with a Reload button.
