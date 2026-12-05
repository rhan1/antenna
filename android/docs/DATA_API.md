# Android data API

## Progress

DONE: Catalog, directory, seed, popularity, guide registry and parser, and Android data stores are implemented. testReleaseUnitTest passed with 18 tests and zero failures; assembleRelease passed. The UK-alias red control failed as expected: testCodeAndAliasFirst expected GB but was null; the alias was restored and the full suite passed. A malformed-XML red control failed before the scanner change and passed afterward. The generated guide-map and popularity assets matched their source files byte-for-byte inside the release APK. The merge-base diff was checked against the authorized paths.

The final commit and clean-tree check are recorded in the execution response.

## Public data API

`Http.client` is the direct shared OkHttp client. It applies the Android user agent and 60-second timeouts.

`AppPrefs(context)` stores app-private preferences. `favorites` and `filter` are state flows; update them with `setFavorites` and `setFilter`. `lastChannelId` is nullable on first launch, `muted` is a Boolean, `noteWatched(id)` records playback history, and `history` provides a history snapshot.

`CatalogStore(context)` provides `loadCached(): Snapshot`, `needsRefresh(): Boolean`, and suspending `refresh(force: Boolean = false): Snapshot`. A snapshot contains `catalog` and `directory`; an empty cache merges the seed channels.

`AvailabilityStore(filesDir, client)` exposes `updates: StateFlow<Long>`, `availability(channel)`, `isUnavailable(channel, routingActive)`, `probe(channels)`, and `recordPlayback(channelId, succeeded, httpStatus)`. It retains observations for six hours. `classify(status)` maps HTTP status codes.

`GuideStore(context)` exposes the suspending `programs(sourceCode, channelId)`, which returns matching XMLTV programs. Its cache refreshes after 24 hours and has a 150 MiB disk cap.

`AntennaRepository(context)` exposes `catalog`, `directory`, `index`, and `loading` state flows, plus `prefs` and `availability`. `start()` loads the cache and refreshes if due. `hasGuide(channel)` checks map coverage; `nowNext(channel)` returns a `NowNext(now, next)` or null. `filtered(filter, favorites, routingActive)` applies the directory filters and guide ranking. `countryOptions`, `regionOptions`, `categoryOptions`, and `languageOptions` return counted choices; `channel(id)` resolves row and seed identifiers. The non-country choices are `FilterOption(name, code, count)`.

`GuideFilterState` stores search text, favorites-only, guide-only, unavailable visibility, region, country, category, language, subdivision, and minimum-quality filters.

## Decisions

Country folding uses Unicode NFD and the root locale. Name ordering uses a case-insensitive numeric-aware comparator to approximate Swift localizedStandardCompare. Country filtering compares codes exactly as the Mac does, including UK and GB. The XMLTV parser uses a tolerant character scanner shared by Android and JVM tests.
