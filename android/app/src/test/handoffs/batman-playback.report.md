# Batman playback (A4)

Status: NOT-DONE. Build and full verification pending.

1. DONE: tile-only load control uses 4/12/1.5/3 second buffers; normal builder retains defaults. Verified the builder's tile branch by inspection.
2. DONE: retained tile dimensions, governor bitrate, enlargement, and decoder ceiling are reapplied after selector updates. Decoder retries preserve width and the smaller height. Tests cover reset, fallback, enlargement/restoration, and bitrate bounds; full execution pending. Verified enlarge(null) restores size and governor bitrate for every tile. Preserved the original constraint fallback for feeds lacking a smaller rendition, matching the Mac's preferredMaximumResolution/preferredPeakBitRate behavior.
3. DONE: stall tracker arms only on actual playback, consumes one buffering event, and resets for new streams/errors/stops. Paused and initial buffering are ignored. Verified the existing 5 second ticker applies every cap returned by tick(); added 60 second recovery and stall controls. Test execution pending.
4. DONE: load loop uses pure BatmanTileWatchdog.decide with immediate Unavailable replacement and 30/20 second deadlines. Tests cover both sides of each deadline, playback, and immediate failure. The 16-core-ID fixture confirms tile 3 UK -> Sky -> South Korea when the four unshown core feeds are unavailable; an available Japan control still precedes extras, preserving BatmanLineup.replacementEntries. Test execution pending.
5. DONE: each active session owns a child supervisor scope for catalog resolution, watchdogs/replacement, and ticker. Stop cancels that scope; start creates one new scope and resumes resolution or tiles. Release is idempotent and prevents restart. Player stop cancels and drops route/log jobs, clears media, and release is idempotent. Tile callbacks retain their no-op lambda. Coroutine tests exercise cancellation, restart, parent cancellation, and repeated release; execution pending.
6. DONE: every tile receives the same session-owned direct OkHttpClient (one connection pool); the constructor default still creates the normal player's client with its existing 15 second timeouts. Confirmed each player's route job, country, proxy, and generation remain independent; route(cc) uses router.proxyFor(cc) then router.httpClientFor(found), and startStream binds that client to the Media3 source. No global route is changed. Existing proxy/routing tests included in final suite.
7. NOT-DONE: outcome logger added; final gates pending. Each load observes its first actual playback (including playback shorter than a watchdog tick) and logs Playing once. Before replacement/exhaustion it logs Unavailable once, with route and last height. All observer jobs are children of the cancelled watchdog/session scope.

Files changed (relative to android/app/src):

- main/java/io/github/rhan1/antenna/ui/BatmanSession.kt
- main/java/io/github/rhan1/antenna/player/AntennaPlayer.kt
- main/java/io/github/rhan1/antenna/player/TilePlaybackCaps.kt (new)
- main/java/io/github/rhan1/antenna/player/TileStallTracker.kt (new)
- main/java/io/github/rhan1/antenna/player/PlaybackJobs.kt (new)
- main/java/io/github/rhan1/antenna/core/BatmanTileWatchdog.kt (new)
- test/java/io/github/rhan1/antenna/ui/BatmanSessionLogicTest.kt
- test/java/io/github/rhan1/antenna/player/TilePlaybackCapsTest.kt (new)
- test/java/io/github/rhan1/antenna/player/TileStallTrackerTest.kt (new)
- test/java/io/github/rhan1/antenna/player/PlaybackJobsTest.kt (new)
- test/java/io/github/rhan1/antenna/core/BatmanTileWatchdogTest.kt (new)
- test/handoffs/batman-playback.report.md (new)

Decision: keep this report under the allowed unit-test tree to honor the edit boundary.

Verification so far:

- git diff --check: passed. Audited tracked and untracked paths; all edits are within the permitted files/tree.
- The requested source-label pipeline returned `0`. RED visible-label input returned `1`; GREEN contentDescription input returned `0`.
- Counter controls: RED `tests=3, failures=1`; GREEN `tests=3, failures=0`.
- The initial release gate was cancelled after more than ten minutes waiting on the shared Kotlin daemon over local RMI, without compiler output. Only this worktree's wrapper was cancelled. Retry uses the environment project property `kotlin.compiler.execution.strategy=in-process`; repository build settings are unchanged.
- RED watchdog control passed: temporarily increasing FIRST_START_MS to 30_001 produced `4 tests completed, 1 failed`, `BUILD FAILED`, and `java.lang.AssertionError: expected:<Replace> but was:<Wait>`. The runner restored FIRST_START_MS=30_000 and removed the recovery copy in finally. Full GREEN gate is running with in-process compilation.
- No device commands or browser used. Visual/runtime verification belongs to integration; this lane builds the instrumentation APK only.
