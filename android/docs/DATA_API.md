# Android data API

## Progress

NOT-DONE: Guide parser, matching, cache, Android data stores, repository, most fixtures, integration, and release gates remain in progress. Compilation and test verification are in progress.

DONE: CountryMatcher and six Swift test cases; seed, catalog, directory, popularity ports and seed test drafted; 179 guide source descriptors transcribed; generated asset wiring added. These drafts await compilation and behavioral verification.

## Decisions

Country folding uses Unicode NFD and the root locale as specified.

Name ordering uses a case-insensitive numeric-aware comparator to approximate Swift localizedStandardCompare. Country filtering compares codes exactly as the Mac does, including UK and GB.
