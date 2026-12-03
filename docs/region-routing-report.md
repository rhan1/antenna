# Region routing reliability

Status: **ARCHITECT-RUN PENDING — real-provider playback, soak, switches, and credential-value history audit**. The existing provider Keychain entry denies noninteractive access in this environment. The manager must not retry it. No real-provider soak or switch success is claimed.

The developer probe uses the same `RegionRouter` → `NordProxyProvider` →
`ProxyRelay` path used by the integrated app, with AVPlayer on the main actor. The original lane probe remains a developer tool. The architect-run script below measures the actual app process, including CPU, sampled RSS, media advancement, and stalls; shared media services are excluded from app-process resource figures.

## Live gates

| CNN Headlines via United States | Required | Observed |
|---|---:|---|
| Muted elapsed playback | 1,800 seconds | Not started: Keychain access denied |
| Media advancement | ≥ 1,700 seconds | Not measured |
| Stalls / stalled seconds | Report counts and duration | Not measured |
| Relay bytes / requests | Report totals | No relay created |
| Process CPU / RSS | Report CPU seconds, percent, mean and peak RSS | Not measured |

| United States ↔ United Kingdom switches | Required | Observed |
|---|---:|---|
| Alternating CNN Headlines / BBC News UK HD | 20 attempts | Not started: Keychain access denied |
| Success after at most one recovery | ≥ 19/20 | Not measured |
| Median / worst time to first advancing frame | Report seconds | Not measured |
| CoreMedia `-12865` failures | Reproduce or bound in live run | No live evidence; synthetic policy controls only |

| Machine public address | Public country | Address comparison |
|---|---|---|
| Before playback | Not measured | Initialization stopped before IP lookup |
| During playback | Not measured | No playback |
| After playback | Not measured | No playback |

`SecKeychainSetUserInteractionAllowed(false)` runs before every probe Keychain
access. A separate noninteractive reader returned:

```text
keychainPreflight interactionAllowed=false available=false status=-25293
```

The built probe also failed immediately for both live commands with exit 2:

```text
existing proxy Keychain entry unavailable with interaction disabled
```

The real item was read only. No password dialog, credential argument, provider
connection, system network change, real preference access, or real Application
Support access was used. The provider directory disk cache is disabled. There is
no raw playback JSON because initialization did not reach playback.

## Recovery and measurement implementation

`ProxyRelay.recoverPlayback(after:)` replaces the upstream session once per
explicit route configuration for CoreMedia `-12865`, including wrapped errors,
or a URL timeout, lost connection, or connection refusal. Permanent failures do
not consume a retry. A second recovery returns `false`. The caller must replace
the failed AVPlayerItem with the same relay URL and resume muted playback. The
probe does this automatically; the integrated player performs this replacement without reconfiguring the route or resetting its recovery budget.

Each exchange captures its session, proxy configuration, and forwarded headers
together. Authentication challenges and redirects therefore retain the original
route's values after a switch. The redirect callback now matches
`URLSessionTaskDelegate`, preserving forwarded headers and Range values. Relay
errors omit localized descriptions and full request URLs.

The probe requires `--muted` and sets both mute and zero volume before play and
on every measurement tick. JSON is validated in memory for secret values and
forbidden credential fields before any output or atomic checkpoint write. Error
records contain only approved domain names and numeric codes. A positive and
negative output-validation control returned:

```text
output validation GREEN=true RED=true
```

The soak records progress every 30 seconds, media advancement, notification stall
counts, time without media advancement, relay bytes, process CPU, and sampled RSS.
Switches record route setup and time from switch request to advancing video,
including route setup and recovery. The separate injected-error option is marked
in results and must never be counted as a natural failure reproduction.

## Architect-run gates

Run an already-built bundle; the script builds and installs nothing:

```sh
scripts/dev/live-region-gates.sh build/Antenna.app quick
scripts/dev/live-region-gates.sh build/Antenna.app switches
scripts/dev/live-region-gates.sh build/Antenna.app soak
```

The app reads its existing Keychain entry itself, with interaction disabled. The script accepts no credentials and never calls the Keychain. Every launch is muted, uses `--frame 300,200,668,376`, and injects temporary preferences and data directories. Output is one compact JSON record per gate with PASS/FAIL and numeric measurements; error records contain only domain/code pairs. Heartbeats go to standard error every 45 seconds. Scratch output is removed on exit.

`quick` checks CNN via US (20 seconds of advancement in 30), BBC via GB, Bloomberg direct, provider Off with no relay and the regional reason, and guide dock/pop-out without a restart. It takes about three minutes. `switches` alternates the two channels 20 times **within one app process**, allowing at most one automatic recovery for each route. It reports individual first-frame times, all failures, success count, median, and worst successful time; at least 19/20 must pass. Each switch has a 40-second deadline. `soak` measures 1,800 seconds, requiring at least 1,700 seconds of media advancement. It reports stalls (no advancement for at least two seconds after playback begins), CPU, and sampled mean/peak RSS. All modes compare public country before, during, and after; missing lookups fail the gate.

Local control mode accepts `ANTENNA_REGION_GATE_FIXTURE`, an isolated directory containing a fake custom-provider configuration and catalog, plus a random `ANTENNA_REGION_GATE_TEST_SERVICE` and optional `ANTENNA_REGION_GATE_TEST_KEYCHAIN`. An optional `off-catalog.json` supplies a local HTTP 403 source for the Off control while successful routing uses an HTTPS source through the stand-in proxy. These hooks work only in self-test. They never select the production Keychain service. A local control is labeled `control:true` and cannot be mistaken for real-provider acceptance.

The real-value history scan also needs architect access. Run `swift scripts/audit-credentials.swift` only in that authorized environment. It emits counts only and includes a positive control; do not print the actual values.

## Unit controls

`swift test --filter ProxyRelay` passed **11 tests in 3 suites**, with no failures.
The controls use synthetic errors and fake `example.com` configuration; no real
service is written. The redirect task is never resumed.

| Literal control input | Expected and asserted result |
|---|---|
| `CoreMediaErrorDomain -12865`, first recovery | `true`; recovery counter `1` |
| Same error, second recovery without route change | `false`; counter remains `1` |
| Explicit route change, then `-12865` | `true`; cumulative counter `2` |
| `CoreMediaErrorDomain -12660` | `false`; no retry consumed |
| `example.com -12865` | `false`; no retry consumed |
| `NSURLErrorUserAuthenticationRequired` | `false`; no retry consumed |
| Wrapped `AVFoundationErrorDomain -11800` → `CoreMediaErrorDomain -12865` | `true` |
| Redirect after first → second route configuration | First route's Referer retained; second route's Referer rejected; `Range: bytes=10-19` retained |

These controls establish the code's retry bound. They do not establish live
recovery or satisfy the 30-minute and 20-switch acceptance gates.

Broader selected suites passed on default and `ANTENNA_NO_MPV=1`: 113 XCTest
cases (3 existing skips), plus 11 Swift Testing cases, with zero failures. The
existing Keychain round-trip test was explicitly excluded because it does not
disable interaction; these are selected-suite results, not unfiltered suite
results. All test cache paths are injected.

The first broader no-MPV run failed the existing directory performance ceiling:
`493.399 ms` against `<150 ms`. The targeted recheck passed at `31.969 ms`, and
the complete selected-suite recheck passed at `36.505 ms`. This variability is
recorded rather than treating the first run as a pass.

The scoped public-path/email-pattern scan found zero matches; its positive and
negative controls passed. The credential-value history scan remains blocked by
the denied Keychain read, so no credential-history cleanliness claim is made.

## Local gate-script control

The script passed against an authenticated local HTTP CONNECT stand-in using a throwaway Keychain service in a disposable private Keychain. Successful routes tunneled the selected Bloomberg HTTPS stream under fake CNN/BBC catalog rows; this tests the script and app wiring, not those channels or real country exits. The Off fixture used a local HTTP 403 source. The app read fake credentials through its normal Custom proxies factory; no credential values were passed in arguments, printed, or copied to JSON. The private Keychain and item were deleted afterward.

| Local quick control | Route / country | Advancement | Result |
|---|---|---:|---|
| cnn-us | proxy / US | 25.4 s | PASS |
| bbc-gb | proxy / GB | 28 s | PASS |
| bloomberg-direct | direct / — | 29.2 s | PASS |
| provider-off | direct / — | 0 s | PASS |
| guide-continuity | proxy / US | 32.6 s | PASS |

Guide dock/pop-out reported `playerRestarted=false`. Public-country comparisons were `VN` before, throughout, and after both control modes.

| Local switch | Requested country | First advancing frame | Result | Errors |
|---:|---|---:|---|---|
| 1 | US | 2.32 s | PASS | None |
| 2 | GB | 1.25 s | PASS | None |
| 3 | US | 1.5 s | PASS | None |
| 4 | GB | 1.5 s | PASS | None |
| 5 | US | 1.25 s | PASS | None |
| 6 | GB | 1.75 s | PASS | None |
| 7 | US | 1.75 s | PASS | None |
| 8 | GB | 1.76 s | PASS | None |
| 9 | US | 1.5 s | PASS | None |
| 10 | GB | 1.75 s | PASS | None |
| 11 | US | 1.25 s | PASS | None |
| 12 | GB | 1.5 s | PASS | None |
| 13 | US | 1.5 s | PASS | None |
| 14 | GB | 1.49 s | PASS | None |
| 15 | US | 1.75 s | PASS | None |
| 16 | GB | 1.5 s | PASS | None |
| 17 | US | 1.5 s | PASS | None |
| 18 | GB | 1.75 s | PASS | None |
| 19 | US | 1.75 s | PASS | None |
| 20 | GB | 1.77 s | PASS | None |

Local control: 20/20 successful; median 1.5 s, worst 2.32 s; zero recoveries and no CoreMedia errors. This does not bound real-provider failures. The initial all-loopback HTTP fixture failed the routed checks with zero proxy CONNECTs; the script correctly emitted FAIL. Its direct and Off controls passed. Positive routing controls therefore use the prototype's HTTPS tunnel path.

Final integrated validation: the default signed app builds successfully. Unfiltered default and `ANTENNA_NO_MPV=1` test runs each pass 140 XCTest cases (3 existing skips) plus 11 Swift Testing cases, with zero failures. The five full-screen cycles restore `[300,200,668,376]` exactly, stay at window level 0, and report no player restart. The engine remains opt-in because its separate 2160p timing gate failed; no 4K timing fix is claimed.
