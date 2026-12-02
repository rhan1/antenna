# A nightly program guide

A scheduled job could fill gaps for popular channels whose schedules are available only through individual listings sites. Antenna would still download a small XMLTV file when someone watches a channel or opens its row. The grabber would run on GitHub, outside the app. This is a proposal.

## What the job would publish

Start with a short list of uncovered channel **feeds**, including the language, region and time shift of each. Select a listings site for each feed, pin a revision of the grabber, and run it on a nightly GitHub Actions schedule with a custom channels file, a two-day horizon and gzip output. Keep request concurrency low. The upstream project documents the channels, days, output and compression options. [Grabber usage](https://github.com/iptv-org/epg#usage)

Publish one file per country or provider to stable GitHub Pages URLs. Before replacing a file, check that it parses, contains the expected feed IDs, covers the publication time and has programs for the next day. Keep the last good file if a batch fails and record when its listings expire. After an initial sample review, add the stable URLs and explicit feed-level mappings to Antenna. The desktop download and cache rules would then apply as they do today.

## Limits

A site definition says where to look. It takes a successful grab to measure how many additional feeds have usable schedules. Regional editions, sports blackouts and time shifts can produce different programs on channels with similar names. A listings site can change markup, block hosted runners or return incomplete data. A nightly schedule also leaves room for late programming changes.

A public workflow needs a bounded runtime and enough hosting capacity. Redistributing listings requires permission from their source. The grabber's software license alone does not grant that permission.

## Decisions for the owner

Choose the first countries and channels, approve sources whose terms permit public redistribution, and enable scheduled Actions and Pages publishing with repository-scoped permissions. Assign someone to review failed runs and source changes. A pilot can then report additional verified feeds, runner minutes, file sizes and the age of the oldest listing before the channel list grows.
