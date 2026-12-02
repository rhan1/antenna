# Channel Playability and Coverage Report

- **Run date/time:** 2026-12-03 01:46:17 +07 (2026-12-02 18:46:17 UTC)
- **Command:** `./scripts/probe-channels.sh`

Of the 29 channels in the fixed list, 27 are in the iptv-org catalog under Antenna's listing rules, and 24 have at least one stream that answers and decodes video within the 15-second ffprobe timeout, based on a detected video codec; ffprobe does not verify playback. Playable Bloomberg channels: Bloomberg TV+, Bloomberg TV US, Bloomberg TV Asia, Bloomberg TV Europe, Bloomberg TV Australia, and Bloomberg Originals. Playable CNN channels: CNN, CNN Brasil, CNN en Espanol, CNN Indonesia, CNN International, CNN International North America, CNN News 18, and CNN Portugal. Other playable news channels: BBC News, NBC News NOW, ABC News Live, CBS News 24/7, Fox News, Al Jazeera English, France 24 English, DW English, NHK World-Japan, and Euronews English.

| Channel | iptv id / feed | In catalog | Streams listed | Streams answering | Decodes video | Best resolution | Guide | Note |
|---|---|---|---:|---:|---|---|---|---|
| Bloomberg TV+ | BloombergTV.us / Plus | yes | 11 | 2 | yes | 1920x1080 | yes (SG,PU,PG) | 9/11 failed: timeout (15s) |
| Bloomberg TV US | BloombergTV.us / US | yes | 3 | 2 | yes | 1280x720 | no | 1/3 failed: timeout (15s) |
| Bloomberg TV Asia | BloombergTV.us / Asia | yes | 1 | 1 | yes | 1280x720 | no | — |
| Bloomberg TV Europe | BloombergTV.us / Europe | yes | 1 | 1 | yes | 1280x720 | yes (XG) | — |
| Bloomberg TV Australia | BloombergTV.us / Australia | yes | 1 | 1 | yes | 1280x720 | no | — |
| Bloomberg Originals | BloombergOriginals.us / US | yes | 4 | 1 | yes | 1920x1080 | no | 3/4 failed: timeout (15s) |
| CNN | CNN.us / SD | yes | 2 | 2 | yes | 1280x720 | no | — |
| CNN Brasil | CNNBrasil.br / SD | yes | 1 | 1 | yes | 1920x1080 | no | — |
| CNN en Espanol | CNNenEspanol.us / SD | yes | 2 | 2 | yes | 1920x1080 | no | — |
| CNN Headlines | CNNHeadlines.us / SD | yes | 1 | 0 | no | — | no | Geo-blocked; [URL] Server returned 401 Unauthorized (authorization fai... |
| CNN Indonesia | CNNIndonesia.id / SD | yes | 1 | 1 | yes | 1280x720 | no | — |
| CNN International | CNNInternational.us / Europe | yes | 2 | 2 | yes | 1920x1080 | yes (O) | — |
| CNN International North America | CNNInternational.us / NorthAmerica | yes | 1 | 1 | yes | 1920x1080 | yes (O) | — |
| CNN News 18 | CNNNews18.in / SD | yes | 1 | 1 | yes | 1920x1080 | no | — |
| CNN Originals | CNNOriginals.us / SD | yes | 1 | 1 | no | — | no | no video stream |
| CNN Portugal | CNNPortugal.pt / SD | yes | 1 | 1 | yes | 1280x720 | no | — |
| BBC News | BBCNews.uk / any | yes | 13 | 5 | yes | 1920x1080 | yes (O) | Geo-blocked; 8/13 failed: [URL] Server returned 403 Forbidden (access denied) |
| Sky News | SkyNews.uk / — | no | 0 | 0 | no | — | yes (PU) | Not in catalog (0 listable streams) |
| CNBC | CNBC.us / — | no | 0 | 0 | no | — | no | Not in catalog (0 listable streams) |
| NBC News NOW | NBCNewsNOW.us / SD | yes | 6 | 4 | yes | 1920x1080 | yes (PU) | Geo-blocked; 2/6 failed: [URL] Server returned 403 Forbidden (access denied) |
| ABC News Live | ABCNewsLive.us / SD | yes | 2 | 1 | yes | 1280x720 | yes (PU) | Geo-blocked; 1/2 failed: [URL] Server returned 403 Forbidden (access denied) |
| CBS News 24/7 | CBSNews247.us / SD | yes | 12 | 10 | yes | 1280x720 | no | 2/12 failed: timeout (15s) |
| Fox News | FoxNewsChannel.us / SD | yes | 2 | 2 | yes | 960x540 | no | — |
| Al Jazeera English | AlJazeera.qa / English | yes | 9 | 7 | yes | 1920x1080 | yes (O) | 2/9 failed: timeout (15s) |
| France 24 English | France24.fr / English | yes | 14 | 12 | yes | 1920x1080 | no | 2/14 failed: [URL] Server returned 404 Not Found |
| DW English | DW.de / English | yes | 9 | 5 | yes | 1920x1080 | no | 4/9 failed: no video stream |
| NHK World-Japan | NHKWorldJapan.jp / any | yes | 8 | 7 | yes | 1920x1080 | yes (O) | Geo-blocked; 1/8 failed: [URL] Server returned 404 Not Found |
| Euronews English | EuronewsEnglish.fr / any | yes | 7 | 3 | yes | 1920x1080 | yes (PG) | 4/7 failed: timeout (15s) |
| Reuters TV | ReutersTV.us / SD | yes | 5 | 1 | no | — | no | Geo-blocked; no video stream |
