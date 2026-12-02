# Public TV schedule sources for Antenna

**Research status: DONE.** Verified the 26 coverage rows against the saved XMLTV bodies: all 57 distinct positive source IDs have a programme covering the snapshot. A known-good Samsung ID matched and an invalid ID and an out-of-window date did not. Only this document was changed.

**Result, 2026-12-02:** i.mjh.nz's Samsung TV Plus, Pluto TV and Plex XMLTV files are usable anonymously over HTTPS and have programmes spanning 15:33 UTC on December 2. Open EPG's UK file also has current entries. These are independently operated feeds, not a guarantee of future availability, exact stream synchronization, redistribution rights, or a particular quality of metadata. Fetch and cache off the UI thread; find `start <= now < stop` after parsing the numeric UTC offset, then the following programme. Check freshness and fall back to no schedule when a file has no current programme. All sizes below are compressed bytes unless marked plain. The saved bodies were fetched around 14:51–14:58 UTC, and HTTP statuses were rechecked with `curl -L` around 15:33 UTC. The following observations are snapshots, not ongoing uptime tests.

## iptv-org guide metadata

`curl -L https://iptv-org.github.io/api/guides.json` → HTTP 200, 25,862,500 bytes; the supplied local JSON has 180,680 rows. Each object has `channel`, `feed`, `site`, `site_id`, `site_name`, `lang`, and `sources`; there are no programme start, stop or title fields. `sources` can contain actual hosted XML/GZIP URLs: these are pointers to third-party output, not programme objects. Two literal rows (there are many more for each channel):

```json
{"channel":"BloombergTV.us","feed":"Plus","site":"i.mjh.nz","site_id":"PlutoTV/gb#61559552dd585f0007321eca","site_name":"Bloomberg TV+","lang":"en","sources":[]}
{"channel":"BloombergOriginals.us","feed":"SD","site":"i.mjh.nz","site_id":"Flash/epg#quicktake","site_name":"Bloomberg Originals","lang":"en","sources":[]}
```

The local `/tmp/antenna-v1-api/{guides,channels,feeds,streams}.json` files were inspected with `python3 -I`. `/tmp/antenna-v1-api/guides.json` is the saved response for the request above; the other three are saved responses from `https://iptv-org.github.io/api/{channels,feeds,streams}.json` respectively. A `site_id` after `#` is a site-specific ID, not automatically a stable XMLTV ID. Plex US illustrates this: the saved guides row contains `5e20b730f2f8d5003d739db7-68fafc6e558214386ab7ca3a`, but the actual current XML has prefix `6a1610bebdf296985fd95603`; the suffix is the same. Resolve and validate the current full ID.

## Bloomberg's own endpoints

- `curl -L https://www.bloomberg.com/live` and `curl -L https://www.bloomberg.com/live/us` → HTTP 403, 13,856 bytes each. Both saved bodies literally include `<title>Bloomberg - Are you a robot?</title>` and `<div id="px-captcha"></div>`. Searching both returned pages for `schedule|program|epg|api` did not reveal a usable schedule JSON URL; the actual site HTML behind the wall could not be examined. This does not prove Bloomberg has no authenticated or other public schedule API.
- `curl -L https://www.bloomberg.com/media-manifest/streams/us.m3u8` → HTTP 200, 2,120 bytes in the saved response. It is an HLS master, not JSON/XML schedule. The referenced media playlist `https://liveproduseast.akamaized.net/us/Channel-USTV-AWS-virginia-2/Source-USTV-10000-1-slxdlg-BP-HD-4-86X4McEAF4SL_live.m3u8` → HTTP 200; literal excerpt:

```text
#EXTINF:9.877,
#EXT-X-PROGRAM-DATE-TIME:2026-12-02T14:50:49.194600Z
```

- `curl -L https://d8975dc3.wurl.com/master/f36d25e7e52f1ba8d7e56eb859c636563214f541/U2Ftc3VuZy1nYl9CbG9vbWJlcmdUVlBsdXNfSExT/playlist.m3u8` → HTTP 200, 1,562 bytes. Its referenced media playlist is `https://d8975dc3.wurl.com/manifest/f36d25e7e52f1ba8d7e56eb859c636563214f541/U2Ftc3VuZy1nYl9CbG9vbWJlcmdUVlBsdXNfSExT/6aa5efc7-0b33-4514-86d9-b903da45bac0/0.m3u8` → HTTP 200, 5,682 bytes. Literal saved excerpt:

```text
#EXT-X-PROGRAM-DATE-TIME:2026-12-02T14:51:34.498Z
#EXTINF:6.006,
```

Neither saved US nor TV+ master/media playlist contains `EXT-X-DATERANGE` or an `ID3` programme tag. `PROGRAM-DATE-TIME` is a segment timestamp, not a show title. This only checks playlist text; embedded timed ID3 in transport segments was not established and would not be the requested plain JSON/XML interface. The TV+ URL's base64 path decodes to `Samsung-gb_BloombergTVPlus_HLS`. The app's Plus row tries `https://bloomberg.com/media-manifest/streams/phoenix-us.m3u8` first and the Wurl URL above second; equal branding alone does not establish frame-accurate schedules across those streams.

## Hosted sources and evidence

All XML examples are copied from the saved HTTP response bodies; whitespace may be omitted between adjacent XML lines. `+0000` in these examples denotes UTC. Successful HTTP is not itself evidence that a programme covers now: each positive current mapping below was checked against 2026-12-02 15:33 UTC.

`curl -L https://iptv-org.github.io/epg/` → HTTP 404, 9,379 bytes, literal `<title>Page not found &middot; GitHub Pages</title>`. `curl -L https://raw.githubusercontent.com/iptv-org/epg/master/README.md` → HTTP 200, 9,909 bytes; it says `a new \`guide.xml\` file will appear in the current directory` and gives `http://localhost:3000/guide.xml` for a self-hosted instance. It documents a grabber and local output, not a public hosted master guide. Its CC0 badge concerns that repository; it does not establish rights to upstream listings.

### i.mjh.nz: Samsung TV Plus, Pluto TV and Plex

The following are anonymous `curl -L` GETs; each returns HTTP 200 after a redirect to `raw.githubusercontent.com/matthuisman/i.mjh.nz/master/…`. Sizes are the rechecked responses; saved files can differ as sources refresh. XMLTV IDs are Samsung opaque IDs, Pluto channel IDs, or Plex `lineup-channel` IDs. The six sources are independent channel lineups and are compared below. No API key, account or payment was supplied.

| Code | Exact request URL | HTTP | Bytes |
|---|---|---:|---:|
| SU | https://i.mjh.nz/SamsungTVPlus/us.xml.gz | 200 | 518,589 |
| SG | https://i.mjh.nz/SamsungTVPlus/gb.xml.gz | 200 | 262,460 |
| PU | https://i.mjh.nz/PlutoTV/us.xml.gz | 200 | 983,217 |
| PG | https://i.mjh.nz/PlutoTV/gb.xml.gz | 200 | 476,658 |
| XU | https://i.mjh.nz/Plex/us.xml.gz | 200 | 1,265,724 |
| XG | https://i.mjh.nz/Plex/gb.xml.gz | 200 | 726,019 |

Literal channel and current programme samples, one per source:

```xml
<channel id="USAJ3400011A8">
    <display-name>Bloomberg TV+</display-name>
<programme channel="USAJ3400011A8" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Bloomberg Open Interest</title>
```

SU — Samsung US.

```xml
<channel id="GBBA3300033C2">
    <display-name>Bloomberg TV+</display-name>
<programme channel="GBBA3300033C2" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Bloomberg Open Interest</title>
```

SG — Samsung GB.

```xml
<channel id="54ff7ba69222cb1c2624c584">
    <display-name>Bloomberg TV+</display-name>
<programme channel="54ff7ba69222cb1c2624c584" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Bloomberg Open Interest</title>
```

PU — Pluto US.

```xml
<channel id="61559552dd585f0007321eca">
    <display-name>Bloomberg TV+</display-name>
<programme channel="61559552dd585f0007321eca" start="20261202153000 +0000" stop="20261202160000 +0000">
    <title>Bloomberg</title>
```

PG — Pluto GB.

```xml
<channel id="6a1610bebdf296985fd95603-68fafc6e558214386ab7ca3a">
    <display-name>Bloomberg TV</display-name>
<programme channel="6a1610bebdf296985fd95603-68fafc6e558214386ab7ca3a" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Episode 1</title>
```

XU — Plex US.

```xml
<channel id="64305451fc3be5947773c339-61d73ab0a7b7c7f703418516">
    <display-name>Bloomberg TV</display-name>
<programme channel="64305451fc3be5947773c339-61d73ab0a7b7c7f703418516" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Bloomberg Open Interest</title>
```

XG — Plex GB.

`curl -L https://github.com/matthuisman/i.mjh.nz` → HTTP 200, 215,417 bytes; the inspected repository page exposes the source tree. The saved `https://i.mjh.nz/SamsungTVPlus/` directory listing includes `<a href="gb.xml.gz">gb.xml.gz</a>` and `<a href="us.xml.gz">us.xml.gz</a>`. It displayed December 3 directory timestamps even though the HTTP check was December 2 UTC, so do not infer a refresh interval from them. No reliable update cadence or listing-data license was found in the inspected pages. Conditional requests and several-hour caching are reasonable engineering choices, not a published SLA; check start/stop on each refresh. The separate `curl -L https://i.mjh.nz/Foxtel/epg.xml.gz` returned 200, 524,529 bytes, but its `BLM` Bloomberg programmes ended on `20261018110000 +0000` in the saved response, so it is stale and excluded. Its literal channel excerpt is `<channel id="BLM">` followed by `<display-name>Bloomberg Television</display-name>`.

The saved iptv-org `streams.json` directly connects Pluto's GB and US Plus IDs to `https://jmp2.uk/plu-61559552dd585f0007321eca.m3u8` and `https://jmp2.uk/plu-54ff7ba69222cb1c2624c584.m3u8`, both `BloombergTV.us` feed `Plus`. SG `GBBA3300033C2` matches both the channel name and the Wurl URL's decoded Samsung-GB identity; that is a strong identity match, not proof that every programme boundary is identical to the Phoenix stream. Other exact iptv-org i.mjh.nz `site_id` matches are identified in the table; Samsung-name and Open EPG matches are name-based and should be validated against the actual selected feed. `NEWSMAX2` was not treated as NEWSMAX despite an iptv-org guide row associating them.

### open-epg.com

`curl -L https://www.open-epg.com` → HTTP 200, 6,225 bytes. `curl -L https://www.open-epg.com/files/unitedkingdom.xml.gz` → HTTP 200 after redirect to `https://www.open-epg.com/app/download.php?file=unitedkingdom.xml.gz`, 1,192,850 bytes. XMLTV IDs are readable names with `.uk`; this source is called **O** below. A literal live excerpt from the saved file:

```xml
<channel id="BloombergTV.uk"><display-name>Bloomberg TV.uk</display-name>
<programme start="20261202140000 +0000" stop="20261202160000 +0000" channel="BloombergTV.uk"><title>Bloomberg Open Interest</title>
```

The channel line above is a prefix of the actual line; the file also includes an icon element. The source identifies Bloomberg generically, so do not assume it is the Europe feed. The public directory JSON at `https://www.open-epg.com/app/epgfetch.php` (HTTP 200, 30,448 bytes) was saved as `open_epg_fetch.json`; it identifies the UK source as `"url": "https:\/\/www.open-epg.com\/files\/unitedkingdom.xml"` and `"fsgz": "1.14 MB"`. `curl -L https://www.open-epg.com/app/faq.php` → HTTP 200, 21,361 bytes; literal: `We only update each file once a day, so you should only grab it once as well, we recommend after 18:00 CET`. The guide page `https://www.open-epg.com/app/epgguide.php` says `built at least 2 times a day`, so its cadence statements conflict; both pages advise one fetch daily. The FAQ also warns of a 20-download/day limit and potentially stale free files. Cache at least a day, and do not assume a stale file has current listings. No explicit redistribution license was established. `https://www.open-epg.com/files/unitedstates1.xml.gz` → HTTP 200, 75,011 bytes; it is a separate US file and was not used for the table. A different saved US 11 archive was truncated, so it was not treated as evidence of coverage.

### epg.pw

`curl -L https://epg.pw/xmltv/epg_US.xml` → HTTP 200, 166,022,526 bytes plain at recheck (saved uncompressed response about 144 MiB); `curl -L https://epg.pw/xmltv/epg_GB.xml` → HTTP 200, 20,659,207 bytes plain. The saved responses use numeric XMLTV IDs; saved compressed copies are about 20 MiB and 2.3 MiB. They contain current timestamp ranges, for example:

```xml
<channel id="465213">
    <display-name lang="US">Bloomberg Business Television</display-name>
<programme channel="465213" start="20261202150000 +0000" stop="20261202170000 +0000">
    <title lang="zh">Live: Bloomberg The Opening Trade</title>
```

```xml
<channel id="486803">
    <display-name lang="GB">Bloomberg HD</display-name>
<programme channel="486803" start="20261202150000 +0000" stop="20261202170000 +0000">
    <title lang="zh">Bloomberg: The Opening Trade</title>
```

Both dates cover the snapshot, but feed identity is unspecified and the labelled UTC data appears questionable: for example US Fox's `465372` lists `<title lang="zh">Hannity</title>` at 15:00–16:00 UTC. This is a warning signal, not independent proof of an offset error. Do not use epg.pw for precise now/next without independent feed/time validation. No verified update cadence or terms/license was found; the US size alone makes frequent app downloads unattractive. The data is marked **provisional** in the table. Bloomberg IDs cannot safely be assigned to the requested US, Europe or Asia feed from the display names alone.

The requested shorthand IDs differ from the saved `channels.json` in these cases: `AlJazeeraEnglish.qa` → `AlJazeera.qa` feed `English`; `France24English.fr` → `France24.fr` feed `English`; `DWEnglish.de` → `DW.de` feed `English`; `CBSNews.us` → `CBSNews247.us`; `FoxNews.us` → `FoxNewsChannel.us`; `Euronews.fr` English → `EuronewsEnglish.fr`; `Newsmax.us` → `NewsmaxTV.us`. The chosen Reuters, LiveNOW and Scripps IDs are `ReutersTV.us`, `LiveNOWfromFOX.us` and `ScrippsNews.us`. `feeds.json` confirms the English feed IDs for Al Jazeera, France 24 and DW. Other requested IDs exist in the saved channel list.

## Coverage at 2026-12-02 15:33 UTC

Every cell is `yes: source channel id` if a source had a programme spanning the snapshot, or `—` if no sufficiently identified current match was established in that particular file. A dash does not prove the service has no matching channel elsewhere. **EU** and **EG** mean the epg.pw US and GB requests above, and their name-based matches are provisional. In the remaining columns IDs come from the exact URL associated with the code; non-Bloomberg Samsung/Open EPG matches use the display name, while Pluto/Plex IDs are also checked against the local iptv-org guides where available. `*` means same-name channel but regional feed or language has not been independently proven. The table intentionally distinguishes the six Bloomberg feed rows, making 26 requested rows in all.

| iptv-org channel / feed | SU | SG | PU | PG | XU | XG | O | EU | EG |
|---|---|---|---|---|---|---|---|---|---|
| BloombergTV.us / Plus | yes: `USAJ3400011A8` | yes: `GBBA3300033C2` | yes: `54ff7ba69222cb1c2624c584` | yes: `61559552dd585f0007321eca` | — | — | yes: `BloombergTV.uk`* | — | — |
| BloombergTV.us / US | — | — | — | — | yes: `6a1610bebdf296985fd95603-68fafc6e558214386ab7ca3a` | — | — | — | — |
| BloombergTV.us / Asia | — | — | — | — | — | — | — | — | — |
| BloombergTV.us / Europe | — | — | — | — | — | yes: `64305451fc3be5947773c339-61d73ab0a7b7c7f703418516` | — | — | — |
| BloombergTV.us / Australia | — | — | — | — | — | — | — | — | — |
| BloombergOriginals.us / SD | yes: `USAJ30000041W` | — | — | — | yes: `6a1610bebdf296985fd95603-68fafe0dae4af1c7478fbeec` | yes: `64305451fc3be5947773c339-61d73c3ca7b7c7f703418518` | — | — | — |
| CNN.us / any | — | — | — | — | — | — | — | yes: `464857`* | — |
| CNNInternational.us / any | — | — | — | — | — | — | yes: `CNNInternational.uk` | yes: `465021`* | yes: `12064`* |
| BBCNews.uk / any | yes: `US4000033L`* | — | yes: `65d92a8c8b24c80008e285c0` | — | yes: `6a1610bebdf296985fd95603-646fab0e43d6d6838db81a6a` | — | yes: `BBCNews.uk` | yes: `464746`* | yes: `486800`* |
| AlJazeera.qa / English | — | — | — | — | — | — | yes: `AlJazeeraEnglish.uk` | — | yes: `486798`* |
| France24.fr / English | — | — | — | — | — | — | — | — | yes: `12048`* |
| DW.de / English | — | — | — | — | — | — | — | — | — |
| SkyNews.uk / any | yes: `USBB52000022Q` | yes: `GB3300002NF` | yes: `55b285cd2665de274553d66f` | — | — | — | yes: `SkyNews.uk` | — | yes: `9504`* |
| CBSNews247.us / any | — | — | — | — | — | — | — | yes: `464941`* | — |
| ABCNewsLive.us / any | yes: `USBC39000171G` | — | yes: `6508be683a0d700008c534e4` | — | — | — | — | yes: `465150`* | — |
| NBCNewsNOW.us / any | yes: `USBB2200014DK` | — | yes: `5df97894467dfa00091c873c` | — | yes: `6a1610bebdf296985fd95603-5fc70600dd53a6002d8f93ca` | — | — | — | — |
| CNBC.us / any | — | yes: `GBBD3600001NO`* | — | — | — | — | yes: `CNBC.uk`* | yes: `464791`* | — |
| FoxNewsChannel.us / any | — | — | — | — | — | — | — | yes: `465372`* | — |
| EuronewsEnglish.fr / any | — | — | — | yes: `5ca1da6c593a5d78f0e7edce` | — | — | yes: `Euronews.uk`* | — | yes: `12529`* |
| NHKWorldJapan.jp / any | — | — | — | — | — | — | yes: `NHKWorld.uk` | yes: `465327`* | yes: `9430`* |
| TRTWorld.tr / any | — | — | — | — | — | — | yes: `TRTWorld.uk` | — | yes: `9440`* |
| CGTN.cn / any | — | — | — | — | — | — | — | — | — |
| ReutersTV.us / any | — | yes: `GBBD4900001RG`* | — | — | — | — | — | — | — |
| NewsmaxTV.us / any | — | — | — | — | — | yes: `64305451fc3be5947773c339-6abd4743e1b65dffbc995e44`* | yes: `Newsmax.uk`* | yes: `464863`* | — |
| LiveNOWfromFOX.us / any | yes: `USBA300024TN` | — | yes: `63d025db4e83e700086eaa96` | — | — | — | — | — | — |
| ScrippsNews.us / any | yes: `USBD3000073N` | — | yes: `5459795fc9f133a519bc0bef` | — | yes: `6a1610bebdf296985fd95603-5fc705dda2236e002d69f211` | — | — | yes: `464874`* | — |

## Literal evidence for recommended mappings

The following short excerpts are from the exact URL identified by each code above. Each is a literal programme opening tag and title from a programme covering the snapshot. These establish the data present, not synchronization with the app stream.

**BloombergTV.us / Plus — SG**

```xml
<programme channel="GBBA3300033C2" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Bloomberg Open Interest</title>
```

**BloombergTV.us / US — XU**

```xml
<programme channel="6a1610bebdf296985fd95603-68fafc6e558214386ab7ca3a" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Episode 1</title>
```

**BloombergTV.us / Europe — XG**

```xml
<programme channel="64305451fc3be5947773c339-61d73ab0a7b7c7f703418516" start="20261202140000 +0000" stop="20261202160000 +0000">
    <title>Bloomberg Open Interest</title>
```

**BloombergOriginals.us / SD — SU**

```xml
<programme channel="USAJ30000041W" start="20261202135959 +0000" stop="20261202165959 +0000">
    <title>Take Charge</title>
```

**CNNInternational.us / any — O**

```xml
<programme start="20261202150000 +0000" stop="20261202160000 +0000" channel="CNNInternational.uk"><title>Connect the World</title>
```

**BBCNews.uk / any — O**

```xml
<programme start="20261202153000 +0000" stop="20261202160000 +0000" channel="BBCNews.uk"><title>Verified Live</title>
```

**AlJazeera.qa / English — O**

```xml
<programme start="20261202150000 +0000" stop="20261202160000 +0000" channel="AlJazeeraEnglish.uk"><title>NEWSHOUR: The Wider Story</title>
```

**SkyNews.uk / any — PU**

```xml
<programme channel="55b285cd2665de274553d66f" start="20261202153000 +0000" stop="20261202160000 +0000">
    <title>Sky News Today with Jayne Secker</title>
```

**ABCNewsLive.us / any — PU**

```xml
<programme channel="6508be683a0d700008c534e4" start="20261202153000 +0000" stop="20261202160000 +0000">
    <title>ABC News Live First</title>
```

**NBCNewsNOW.us / any — PU**

```xml
<programme channel="5df97894467dfa00091c873c" start="20261202150000 +0000" stop="20261202170000 +0000">
    <title>Current With Christine Romans</title>
```

**EuronewsEnglish.fr / any — PG**

```xml
<programme channel="5ca1da6c593a5d78f0e7edce" start="20261202153000 +0000" stop="20261202160000 +0000">
    <title>Euronews</title>
```

**NHKWorldJapan.jp / any — O**

```xml
<programme start="20261202153000 +0000" stop="20261202160000 +0000" channel="NHKWorld.uk"><title>Dive in Tokyo</title>
```

**TRTWorld.tr / any — O**

```xml
<programme start="20261202153000 +0000" stop="20261202160000 +0000" channel="TRTWorld.uk"><title>The Newsmakers</title>
```

**NewsmaxTV.us / any — XG**

```xml
<programme channel="64305451fc3be5947773c339-6abd4743e1b65dffbc995e44" start="20261202140000 +0000" stop="20261202170000 +0000">
    <title>National Report</title>
```

**LiveNOWfromFOX.us / any — PU**

```xml
<programme channel="63d025db4e83e700086eaa96" start="20261202150000 +0000" stop="20261202190000 +0000">
    <title>LiveNOW from FOX</title>
```

**ScrippsNews.us / any — PU**

```xml
<programme channel="5459795fc9f133a519bc0bef" start="20261202150000 +0000" stop="20261202160000 +0000">
    <title>Morning Rush</title>
```

## Recommendation

Use Samsung GB for the Wurl TV+ identity, with Pluto US as an alternate source when the Plus stream is the corresponding Pluto feed. Use Plex for the identified Bloomberg US and Europe feeds, and Samsung US for Originals; Plex US currently returns generic titles, so display them as supplied. Use the other rows only for the matching feed; do not silently substitute a different region. Open EPG is a fallback for its name-matched UK lineups, subject to its daily download limit. Cache files, refresh in the background, and show no programme when the current window is missing. Treat programme titles and boundaries as source-provided, and verify permission and terms before production distribution.

| iptvChannelID | iptv feed id | Source URL | Source channel id | Live at snapshot? |
|---|---|---|---|---|
| `BloombergTV.us` | `Plus` | [SG](https://i.mjh.nz/SamsungTVPlus/gb.xml.gz) | `GBBA3300033C2` | yes |
| `BloombergTV.us` | `Plus` | [PU](https://i.mjh.nz/PlutoTV/us.xml.gz) | `54ff7ba69222cb1c2624c584` | yes |
| `BloombergTV.us` | `Plus` | [PG](https://i.mjh.nz/PlutoTV/gb.xml.gz) | `61559552dd585f0007321eca` | yes |
| `BloombergTV.us` | `US` | [XU](https://i.mjh.nz/Plex/us.xml.gz) | `6a1610bebdf296985fd95603-68fafc6e558214386ab7ca3a` | yes |
| `BloombergTV.us` | `Europe` | [XG](https://i.mjh.nz/Plex/gb.xml.gz) | `64305451fc3be5947773c339-61d73ab0a7b7c7f703418516` | yes |
| `BloombergOriginals.us` | `SD` | [SU](https://i.mjh.nz/SamsungTVPlus/us.xml.gz) | `USAJ30000041W` | yes |
| `CNNInternational.us` | `any` | [O](https://www.open-epg.com/files/unitedkingdom.xml.gz) | `CNNInternational.uk` | yes |
| `BBCNews.uk` | `any` | [O](https://www.open-epg.com/files/unitedkingdom.xml.gz) | `BBCNews.uk` | yes |
| `AlJazeera.qa` | `English` | [O](https://www.open-epg.com/files/unitedkingdom.xml.gz) | `AlJazeeraEnglish.uk` | yes |
| `SkyNews.uk` | `any` | [PU](https://i.mjh.nz/PlutoTV/us.xml.gz) | `55b285cd2665de274553d66f` | yes |
| `ABCNewsLive.us` | `any` | [PU](https://i.mjh.nz/PlutoTV/us.xml.gz) | `6508be683a0d700008c534e4` | yes |
| `NBCNewsNOW.us` | `any` | [PU](https://i.mjh.nz/PlutoTV/us.xml.gz) | `5df97894467dfa00091c873c` | yes |
| `EuronewsEnglish.fr` | `any` | [PG](https://i.mjh.nz/PlutoTV/gb.xml.gz) | `5ca1da6c593a5d78f0e7edce` | yes |
| `NHKWorldJapan.jp` | `any` | [O](https://www.open-epg.com/files/unitedkingdom.xml.gz) | `NHKWorld.uk` | yes |
| `TRTWorld.tr` | `any` | [O](https://www.open-epg.com/files/unitedkingdom.xml.gz) | `TRTWorld.uk` | yes |
| `NewsmaxTV.us` | `any` | [XG](https://i.mjh.nz/Plex/gb.xml.gz) | `64305451fc3be5947773c339-6abd4743e1b65dffbc995e44` | yes |
| `LiveNOWfromFOX.us` | `any` | [PU](https://i.mjh.nz/PlutoTV/us.xml.gz) | `63d025db4e83e700086eaa96` | yes |
| `ScrippsNews.us` | `any` | [PU](https://i.mjh.nz/PlutoTV/us.xml.gz) | `5459795fc9f133a519bc0bef` | yes |

**Not covered by a verified, feed-specific current recommendation:** BloombergTV.us Asia and Australia (Foxtel Australia was stale); CNN.us; France24.fr English; DW.de English; CBSNews247.us; CNBC.us; FoxNewsChannel.us; CGTN.cn; ReutersTV.us. Some have provisional name matches in the coverage table. BloombergTV.us US/Europe and Newsmax have identity/quality caveats above; the table is not an assertion of frame-level stream alignment.

## What the app ships (manager note, 2026-12-03)

`Sources/AntennaCore/ScheduleProviders.swift` implements the Recommendation table above as one `XMLTVProvider` (behind the `ScheduleProvider` protocol), with one exception: the Plex US mapping for `BloombergTV.us` feed `US` is **not** used, because in the app's live fetch every slot was titled `Episode 1` (`"nowNextText": "Now: Episode 1 · Next: Episode 1 12:00 AM"`, self-test 2026-12-02). Bloomberg TV US therefore shows no schedule text, like Asia and Australia. Files are downloaded at most once per 30 minutes; per-channel results are cached for 30 minutes.
