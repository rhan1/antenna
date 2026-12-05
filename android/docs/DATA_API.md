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

## UI decisions

- The activity retains one session in an Android ViewModel and reuses `repository.prefs`, so there is only one preferences facade. Stop retains the selected channel separately because the player clears its state on stop.
- `cachedLoaded` allows seed playback immediately; cached rows and then refreshed rows replace the seed catalog without waiting for network refresh. `programs(channel, fromMillis, toMillis)` is an additive query for the three-hour guide; existing public signatures remain unchanged.
- A first launch without an explicit channel or saved selection starts the first bundled seed immediately. Saved catalog-only selections resolve when the cached or refreshed catalog arrives; failed refresh falls back to a bundled seed.
- Country codes retain the directory spelling; row semantics expose the effective directory country. Country selection clears subdivision. Region selection clears country and subdivision. Favorites retain insertion order.
- Guide work is limited to visible rows and the playing channel. The time axis spans the next three hours; missing guide data leaves the program area empty.
