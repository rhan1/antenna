# Region routing reliability

Status: **ARCHITECT-RUN PENDING — real-provider quick gates, 30-minute soak, 20 switches, and credential-value history audit**. The storage-file gate passed on the integrated tree with fake credentials. No real credential file was opened and no live-provider result was obtained in this fix round. Local quick/switch and visual regression checks are in progress.

## Acceptance reset

Previous Keychain acceptance, disposable-service local proxy results, rebuild access checks, and earlier build or test totals do not establish acceptance for file-backed storage. Those results are invalidated for this release. New authenticated fixture controls and integrated tests must use the file-backed API after merge. Earlier playback measurements are not carried forward as passing gates.

The shared contract is `ProxyCredentials(username:password:)` with redacted descriptions and a `ProxyCredentialStore(file:)` that reads, saves, and removes entries by key. `RegionSettingsStore` owns the store, defaults to `credentials.json` in its injected data directory, and can receive a separate credentials-file URL. The provider factory uses `nord` for NordVPN and normalized custom-country keys such as `US` and `GB`. Custom provider wire rows use `credentialKey`; their default reader supplies no credentials. The Nord directory also has no default credential reads.

The credential file is separate from `region-settings.json`: Nord credentials are under `nord`, and custom country entries are under `custom`. The required policy is file mode `0600` inside an Antenna directory with mode `0700`. The file is unencrypted at rest; another process running as the same user can read it. Rebuilding or re-signing the app should require no credential permission dialogs. Integrated tests passed for permission enforcement, redacted descriptions, round trips, malformed or missing files, and injected-store behavior. Reads reject unsafe permissions and symlinks; writes atomically replace a private temporary file. Rebuilt app access passed unattended in 0.667 seconds.

## Required live gates

| Gate | Required | Current result |
|---|---|---|
| US quick playback | Exact `CNNHeadlines.us@SD`, proxy / US, muted, at least 20 seconds of media advancement in 30 seconds | ARCHITECT-RUN PENDING |
| GB quick playback | Exact `BBCNews.uk@UKHD`, proxy / GB, muted and playing | ARCHITECT-RUN PENDING |
| Direct playback | `BloombergTV.us@US`, direct and playing | ARCHITECT-RUN PENDING |
| Provider Off | Exact `CNNHeadlines.us@SD`, regional unavailability reason, no relay and zero relay bytes | ARCHITECT-RUN PENDING |
| Guide continuity | US routed playback, dock and pop out, guide closed, no player restart | ARCHITECT-RUN PENDING |
| US soak | 1,800 seconds, at least 1,700 seconds of media advancement | ARCHITECT-RUN PENDING |
| US / GB switches | 20 attempts within one app process, at least 19 successes with at most one recovery each | ARCHITECT-RUN PENDING |
| Public country | Same nonempty country before, during, and after every mode | ARCHITECT-RUN PENDING |
| Storage file | Injected fake credentials; permissions, isolation, authentication, redaction, and rebuild behavior verified after merge | PASS — fake-file matrix and integrated tests |
| Credential-value history | Every commit reachable from every branch, all supplied credential pairs, positive control, counts only | ARCHITECT-RUN PENDING |

Soak output must report stalls and their duration, relay bytes, CPU seconds and percent, and sampled mean and peak RSS. Switch output must report each result and recovery count, median and worst successful time to first advancing frame, and numeric playback errors. Natural CoreMedia `-12865` failures remain unmeasured; synthetic recovery controls cannot establish live reliability.

## Architect-run harness

Run an already-built bundle after the manager integrates the shared API and app hooks. The script builds and installs nothing:

```sh
scripts/dev/live-region-gates.sh build/Antenna.app quick
scripts/dev/live-region-gates.sh build/Antenna.app switches
scripts/dev/live-region-gates.sh build/Antenna.app soak
```

For these authorized architect runs, the harness passes the path to `Application Support/Antenna/credentials.json` inside the user's Library folder through `--credentials-file`. Only the app opens that file. Credential values never enter the harness, command arguments, or gate output. Every launch is muted, uses `--frame 300,200,668,376`, and injects temporary preferences and data directories. The harness writes an `always` override for the exact GB channel ID into each isolated `region-settings.json`. US and Bloomberg retain the default When blocked policy. Provider Off disables the provider regardless of the per-channel overrides.

All channel selections use `--channel ID`. The manager must also make the app's within-process switch hook alternate the exact US and GB IDs above. The old display-name selector does not satisfy this gate. No additional Always-routing launch flag is required because the isolated configuration supplies the GB override.

`quick` takes about three minutes. `switches` allows a 40-second deadline per switch and at most one recovery per route; its aggregate threshold remains 19 of 20. Individual failures remain visible even when the aggregate passes. `soak` measures 1,800 seconds with a 1,700-second advancement threshold. Missing public-country observations fail all modes. Output is compact JSON with PASS/FAIL and numeric measurements; errors contain only approved domains and codes. Heartbeats go to standard error every 45 seconds, and scratch output is removed on exit.

Local controls can inject `ANTENNA_REGION_GATE_CREDENTIALS_FILE` with a fake credential-file path and `ANTENNA_REGION_GATE_CUSTOM_FILE` with a credentials-free custom Settings configuration or a custom proxy wire-row array. Wire rows with authentication reference their normalized country through `credentialKey`; the harness converts them to isolated Settings rows. The harness rejects credential fields in configuration. `ANTENNA_REGION_GATE_FIXTURE` remains an optional catalog fixture directory; it provides `catalog.json` and, unless the custom-file override is used, `region-settings.json`. An optional `off-catalog.json` supplies an unavailable source for the Off control. Fixture catalogs must retain the exact gate IDs. Any injected control is labeled `control:true` and cannot count as real-provider acceptance. The same local fixture source returned 401 directly and 200 only through the authenticated stand-in. Correct credentials produced proxy/US, relay running, playing, and 26.7 seconds of media advancement in 30 seconds. An absent file produced the regional reason with no relay. A wrong password produced “Region server refused the saved login” without a crash. The by-name control selected the country-bearing catalog row; an unknown exact ID recorded an error and exited 1.

## Developer probe and history audit

`relay-probe` requires `--muted`. Authenticated Nord runs and custom rows with a `credentialKey` require an explicit `--credentials-file PATH`; the probe has no real default credential path. Custom configuration is supplied through `--custom-providers PATH` and must use normalized country credential keys. Unauthenticated custom proxies and direct probes need no credential file. The Nord directory disk cache is disabled in this tool. Its output validator checks all loaded usernames, passwords, and Basic authentication values in memory before output or checkpoint writes. Error records retain approved domain names and numeric codes only.

The probe uses the core router, provider, relay, and AVPlayer path. The harness measures the integrated app process, including CPU, sampled RSS, media advancement, and stalls; shared media services are excluded from app-process resource figures. Recovery is intended to replace the upstream session once per route for supported transient failures and replace the failed player item without resetting the recovery budget. Bounded recovery and permanent-error refusal passed integrated tests. HTTP origins use an explicit CONNECT transport because the modern URLSession proxy API bypasses that scheme; HTTPS origins retain URLSession. Loopback-only tests cover authentication, chunked playlists, Range/HEAD, redirects, and no direct fallback.

The audit defaults to no credential-file access. Positive-control-only mode scans all reachable commits without opening a credential file:

```sh
swift scripts/audit-credentials.swift --positive-control-only
```

An authorized architect can explicitly supply a credential file:

```sh
swift scripts/audit-credentials.swift --credentials-file /path/to/credentials.json
```

`git rev-list --all` supplies every reachable commit from every branch. The audit scans each commit using literal patterns through standard input, including Nord and all custom credential pairs. It emits only the positive-control count, credential-pair count, aggregate username/password match counts, or fixed failure markers. Without an explicit file, secret-match counts are not measured and the audit exits 2. No real-value history audit was run during this conversion.

## Verification for this conversion

The signed default build passed. Default and ANTENNA_NO_MPV=1 each passed 147 XCTest cases (3 skipped) plus 15 Swift Testing cases with zero failures. Command tests proved connect US, restore on leaving, injection rejection, bounded timeout/descendant cleanup, and rotating output logs. The forbidden credential-security API scan was empty. A synthetic history audit found zero username/password matches and 8,554 positive-control matches; the real-value history audit remains architect-run. Final visual and local harness measurements will be recorded below after completion.
