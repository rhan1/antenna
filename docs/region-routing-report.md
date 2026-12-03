# Region routing reliability

Status: **NOT DONE — live verification blocked**. The existing provider Keychain
entry denied noninteractive access. No soak or switch success is claimed.

The developer probe uses the same `RegionRouter` → `NordProxyProvider` →
`ProxyRelay` path intended for the app, with AVPlayer on the main actor. The lane
baseline does not include player integration; the integrated app must be checked
separately. Probe CPU and RSS would describe the probe process, excluding shared
media services, rather than the complete app.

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
probe does this automatically; app integration remains the manager's gate.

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

## Rerun after authorized Keychain access is available

Use a round work directory outside the repository for output; never use a real
preferences or Application Support path. All network launches remain muted.

```sh
swift build --product relay-probe
.build/debug/relay-probe --reliability-soak --seconds 1800 --muted --out "$ROUND_WORK/soak.json"
.build/debug/relay-probe --switch-test US,UK,US,UK,US,UK,US,UK,US,UK,US,UK,US,UK,US,UK,US,UK,US,UK --seconds 3 --muted --out "$ROUND_WORK/switches.json"
.build/debug/relay-probe --switch-test US,UK,US --seconds 3 --inject-coremedia-failure-at-switch 3 --muted --out "$ROUND_WORK/recovery-control.json"
```

Compare exact IP values privately in the raw output. Publish countries and address
identity comparisons rather than a machine's public IP. The integrated app must
also prove its own recovery, routing indicators, and playback continuity.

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
