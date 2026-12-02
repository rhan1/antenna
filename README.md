<p align="center"><img src="Resources/icon-source.png" width="220" alt="Antenna app icon: a wood-cabinet TV showing color bars"></p>
<h1 align="center">Antenna</h1>

A small native Mac TV app. It shows live TV in a borderless 16:9 window (no title bar, rounded corners, normal window level) with a click-to-mute button in the bottom-right corner, a hover bar for switching channels, a program guide window that docks the live picture above a TV-style channel grid, and a quick-switch search panel over the free [iptv-org](https://github.com/iptv-org/iptv) catalog. Bloomberg TV+ is the first-launch channel; after that Antenna opens the last channel you watched.

Swift, SwiftUI + AppKit + AVFoundation. macOS 26. No third-party code.

![The guide with the live picture docked](docs/shots/guide-default.png)

## Install (build it yourself)

There is no download; you build your own copy, which takes about a minute and avoids the "unidentified developer" warning.

1. A Mac on macOS 26 with Apple's command-line tools: `xcode-select --install`
   (developed with Swift 6.4; if your Swift is older and the build stops with a compile error, update the command-line tools or open an issue with the error)
2. `git clone https://github.com/rhan1/antenna.git && cd antenna`
3. `scripts/build.sh && cp -R build/Antenna.app /Applications/`

To update later: `git pull && scripts/build.sh && cp -R build/Antenna.app /Applications/`.

## What it plays

Antenna contains no channels or video of its own. It reads the public [iptv-org](https://github.com/iptv-org/iptv) catalog of publicly available streams and plays them with the Mac's built-in player. The catalog is community-maintained: some streams are offline, some are blocked outside their home country, and it includes adult channels. You are responsible for what you watch and for following the rules where you live.

## Build

```sh
scripts/build.sh                      # -> build/Antenna.app (release, ad-hoc signed)
codesign --verify build/Antenna.app   # exits 0
swift test                            # unit tests
```

`scripts/build.sh` works from a clean checkout with one command (it needs the Xcode command-line tools).

## Using it

- **Mute:** click the button in the bottom-right corner (it appears when the pointer is over the video and stays visible while muted), or press `M`. Up/Down change the volume by 5 %.
- **Hover bar:** move the pointer to the top strip of the video. It shows the channel, "Now / Next" when a schedule is known, up to 6 favorites (click to switch), a **Guide** button and a star for the current channel. Clicking the channel name opens Quick Switch. It fades 0.6 s after the pointer leaves the strip.
- **Guide:** Cmd-G (also Cmd-L / Cmd-F, the hover bar's Guide button, Channel > Guide…, Dock > Guide…). One window: the live picture moves into its top-left corner (same stream, no restart), with the channel, current program, facts and UP NEXT beside it. Below: search, Favorites, Region / Country / Category / Language drop-downs, Has guide, and the grid — one row per channel, 30-minute columns from the current half hour, a red now line, the program in progress tinted. Click a program for its details and every channel fact; double-click or Return watches a channel; right-click to favorite, copy the stream URL or open the website. In the Favorites view, drag rows to reorder. Closing the guide or **Pop out player** returns the picture to the floating window at its saved frame.
- **Quick Switch:** Cmd-K (or click the channel name in the hover bar). Type to search; Up/Down choose, Return watches, Cmd-Return favorites, Cmd-G opens the guide, Esc closes. It is the only window that floats above others, and only while it is open.
- **Favorites:** unlimited. Add with Cmd-D (Channel > Add Current Channel to Favorites), the star in the hover bar, the guide header or a grid row. Play with Cmd-1 … Cmd-9, the Channel menu, the Dock menu, or the pills in the hover bar.
- **Window:** drag the video to move it; drag an edge or corner to resize (16:9 is kept, minimum 320 x 180). View > Actual Size (668 x 376) / Double Size. The position and size are remembered.
- Closing the window stops playback; click the Dock icon to bring it back.

## Where data lives

| What | Where |
|---|---|
| Settings (favorites, last channel, mute, volume, window frame, recents) | `defaults read io.github.rhan1.antenna` (`~/Library/Preferences/io.github.rhan1.antenna.plist`) |
| Channel catalog cache (refreshed at most once every 24 h, in the background) | `~/Library/Application Support/Antenna/catalog.json` |
| Channel logos (loaded lazily) | `~/Library/Application Support/Antenna/Logos/` |
| Channel directory details (regions, languages, networks…; refreshed at most once every 24 h) | `~/Library/Application Support/Antenna/directory.json` |
| Program guide files (each downloaded at most once every 6 h) | `~/Library/Application Support/Antenna/Guide/` |
| Guide window frame | the `guideFrame` key in the settings above |

With no network the app works from the cached catalog, or from the six built-in Bloomberg channels.

Network use is limited to: the iptv-org API (`https://iptv-org.github.io/api/*.json`), channel logo URLs, the stream URLs you play, and the schedule files listed in [docs/schedule-sources.md](docs/schedule-sources.md) (i.mjh.nz and open-epg.com XMLTV files, each at most once per 6 hours). The channel-to-guide mappings ship in `Resources/guide-map.json`; [docs/channel-report.md](docs/channel-report.md) lists which news channels actually play (`scripts/probe-channels.sh`).

## Swap the icon

```sh
scripts/make-icon.sh path/to/icon-1024.png   # or a .svg
scripts/build.sh
```

`make-icon.sh` renders every icon size from the one file, writes `Resources/AppIcon.icns`, and keeps a copy of the source as `Resources/icon-source.<ext>`. The shipped icon is a placeholder (`Resources/icon-source.svg`).

## Reset

```sh
defaults delete io.github.rhan1.antenna                 # settings: favorites, last channel, mute, window frame
rm -rf ~/Library/Application\ Support/Antenna        # catalog and logo caches
```

## Self-test (unattended proof)

```sh
build/Antenna.app/Contents/MacOS/Antenna --self-test 30 --muted [--channel <id or URL>] [--frame x,y,w,h] --out result.json
```

Launches normally but muted, plays for the given seconds, writes `{playing, presentationWidth, presentationHeight, secondsAdvanced, muted, windowLevel, frame, cornerRadius, channel, errors, …}` and exits 0. It never reads or writes the real settings (it uses a temporary defaults suite, or `--defaults-suite <name>`) or the real Application Support folder (it uses a temporary folder, or `--data-dir <dir>`). Test hooks: `--pointer x,y` (a simulated pointer position in the window, top-left origin), `--capture <png> [--capture-at <s>]`, `--open-guide`, `--filter-country <code>`, `--favorites-only`, `--select-row <n>`, `--guide-size w,h`, `--pop-out-at <s>`, `--quick-switch <text>`, `--shot <png> [--shot-at <s>]` (the app's own window image), `--show-browser [--browser-search <text>] [--capture-browser <png>]` (round-1 names, now open the guide), `--dump-menus <txt>`, `--refresh-catalog`, `--offline-catalog`.

## Known limits

- The 2160p Bloomberg TV+ stream (Samsung TV Plus via Wurl) carries HEVC video inside MPEG-TS segments, which AVFoundation does not decode: AVPlayer exposes only its audio track. Antenna detects a stream with no video track and moves on to the channel's next stream, so Bloomberg TV+ plays Bloomberg's own 1080p H.264 TV+ stream first. Many other catalog streams that are HEVC-in-TS are skipped the same way.
- iptv-org streams are community-maintained; some are geo-blocked or offline. A channel that cannot start shows "Channel unavailable" with a Retry button.
