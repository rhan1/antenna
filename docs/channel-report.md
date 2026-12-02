# Channel Playability and Coverage Report

- **Run date/time:** 2026-12-03 03:19:06 +07 (2026-12-02 20:19:06 UTC)
- **Command:** `./scripts/probe-channels.sh`
- **Listing mode:** HLS + non-HLS (libmpv detected)

Of the 29 channels in the fixed list, 27 are in the iptv-org catalog under Antenna's listing rules, and 23 have at least one stream that answers and decodes video within the 15-second ffprobe timeout. Resolution is the largest frame decoded in the sample. Playable Bloomberg channels: Bloomberg TV+, Bloomberg TV US, Bloomberg TV Asia, Bloomberg TV Europe, Bloomberg TV Australia, and Bloomberg Originals. Playable CNN channels: CNN, CNN Brasil, CNN en Espanol, CNN Indonesia, CNN International, CNN International North America, CNN News 18, and CNN Portugal. Other playable news channels: BBC News, NBC News NOW, CBS News 24/7, Fox News, Al Jazeera English, France 24 English, DW English, NHK World-Japan, and Euronews English.

| Channel | iptv id / feed | In catalog | Streams listed | Streams answering | Decodes video | Best resolution | Guide | Note |
|---|---|---|---:|---:|---|---|---|---|
| Bloomberg TV+ | BloombergTV.us / Plus | yes | 11 | 2 | yes | 1280x720 | yes (SG,PU,PG) | 9/11 failed: timeout (15s) |
| Bloomberg TV US | BloombergTV.us / US | yes | 3 | 3 | yes | 1280x720 | no | — |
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
| CNN Originals | CNNOriginals.us / SD | yes | 1 | 1 | no | — | no | no decoded video frame |
| CNN Portugal | CNNPortugal.pt / SD | yes | 1 | 1 | yes | 1280x720 | no | — |
| BBC News | BBCNews.uk / any | yes | 17 | 4 | yes | 1920x1080 | yes (O) | Geo-blocked; 13/17 failed: [URL] Server returned 403 Forbidden (access denied) |
| Sky News | SkyNews.uk / — | no | 0 | 0 | no | — | yes (PU) | Not in catalog (0 listable streams) |
| CNBC | CNBC.us / — | no | 0 | 0 | no | — | no | Not in catalog (0 listable streams) |
| NBC News NOW | NBCNewsNOW.us / SD | yes | 6 | 1 | yes | 1920x1080 | yes (PU) | Geo-blocked; 5/6 failed: timeout (15s) |
| ABC News Live | ABCNewsLive.us / SD | yes | 2 | 0 | no | — | yes (PU) | Geo-blocked; [URL] Server returned 403 Forbidden (access denied) |
| CBS News 24/7 | CBSNews247.us / SD | yes | 12 | 10 | yes | 1280x720 | no | 2/12 failed: timeout (15s) |
| Fox News | FoxNewsChannel.us / SD | yes | 2 | 2 | yes | 960x540 | no | — |
| Al Jazeera English | AlJazeera.qa / English | yes | 9 | 5 | yes | 1920x1080 | yes (O) | 4/9 failed: timeout (15s) |
| France 24 English | France24.fr / English | yes | 14 | 13 | yes | 1920x1080 | no | 1/14 failed: [URL] Server returned 403 Forbidden (access denied) |
| DW English | DW.de / English | yes | 9 | 5 | yes | 1920x1080 | no | 4/9 failed: no decoded video frame |
| NHK World-Japan | NHKWorldJapan.jp / any | yes | 8 | 3 | yes | 1920x1080 | yes (O) | Geo-blocked; 5/8 failed: timeout (15s) |
| Euronews English | EuronewsEnglish.fr / any | yes | 7 | 2 | yes | 1920x1080 | yes (PG) | 5/7 failed: timeout (15s) |
| Reuters TV | ReutersTV.us / SD | yes | 5 | 1 | no | — | no | Geo-blocked; no decoded video frame |

## Individual streams

Streams appear in listing order within each channel. A response counts when ffprobe opens the media container. Each sample reads up to 48 video packets. A timeout can also reflect startup latency.

| Channel | Stream | Host | Opened | Decoded frame | Result |
|---|---:|---|---|---|---|
| Bloomberg TV+ | 1 | d8975dc3.wurl.com | no | — | timeout (15s) |
| Bloomberg TV+ | 2 | www.bloomberg.com | no | — | timeout (15s) |
| Bloomberg TV+ | 3 | 66e4bbba.wurl.com | no | — | timeout (15s) |
| Bloomberg TV+ | 4 | d2d98ykcmmhgd4.cloudfront.net | no | — | timeout (15s) |
| Bloomberg TV+ | 5 | jmp2.uk | no | — | timeout (15s) |
| Bloomberg TV+ | 6 | jmp2.uk | yes | 1280x720 | decoded |
| Bloomberg TV+ | 7 | cdn4.skygo.mn | yes | 1280x720 | decoded |
| Bloomberg TV+ | 8 | jmp2.uk | no | — | timeout (15s) |
| Bloomberg TV+ | 9 | jmp2.uk | no | — | timeout (15s) |
| Bloomberg TV+ | 10 | jmp2.uk | no | — | timeout (15s) |
| Bloomberg TV+ | 11 | jmp2.uk | no | — | timeout (15s) |
| Bloomberg TV US | 1 | www.bloomberg.com | yes | 1280x720 | decoded |
| Bloomberg TV US | 2 | mumbai-edge.smartplaytv.in | yes | 1280x720 | decoded |
| Bloomberg TV US | 3 | tvsen6.aynaott.com | yes | 768x432 | decoded |
| Bloomberg TV Asia | 1 | www.bloomberg.com | yes | 1280x720 | decoded |
| Bloomberg TV Europe | 1 | www.bloomberg.com | yes | 1280x720 | decoded |
| Bloomberg TV Australia | 1 | www.bloomberg.com | yes | 1280x720 | decoded |
| Bloomberg Originals | 1 | www.bloomberg.com | yes | 1920x1080 | decoded |
| Bloomberg Originals | 2 | dai.google.com | no | — | timeout (15s) |
| Bloomberg Originals | 3 | d3qwwydnxv5vo9.cloudfront.net | no | — | timeout (15s) |
| Bloomberg Originals | 4 | 2fa38f3b.wurl.com | no | — | timeout (15s) |
| CNN | 1 | tvsen6.aynaott.com | yes | 1280x720 | decoded |
| CNN | 2 | p13.usnlive.com | yes | 960x540 | decoded |
| CNN Brasil | 1 | d25usgadhphvwi.cloudfront.net | yes | 1920x1080 | decoded |
| CNN en Espanol | 1 | amg00803-cnnfast-amg00803c3-lg-es-5477.playouts.now.amagi.tv | yes | 1920x1080 | decoded |
| CNN en Espanol | 2 | streaming.onnethn.com | yes | 720x720 | decoded |
| CNN Headlines | 1 | amg01918-cnnus-amg01918c1-vizio-us-1813.playouts.now.amagi.tv | no | — | [URL] Server returned 401 Unauthorized (authorization fai... |
| CNN Indonesia | 1 | video.detik.com | yes | 1280x720 | decoded |
| CNN International | 1 | d3bp6dwmpbdajl.cloudfront.net | yes | 1920x1080 | decoded |
| CNN International | 2 | vid.hls.protv.ro | yes | 1280x720 | decoded |
| CNN International North America | 1 | d2sybdl23b9psq.cloudfront.net | yes | 1920x1080 | decoded |
| CNN News 18 | 1 | n18syndication.akamaized.net | yes | 1920x1080 | decoded |
| CNN Originals | 1 | amg01918-cnnus-amg01918c2-vizio-us-9192.playouts.now.amagi.tv | yes | — | no decoded video frame |
| CNN Portugal | 1 | github.com | yes | 1280x720 | decoded |
| BBC News | 1 | vs-cmaf-push-ww-live.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 2 | pb-iiczlgfysam0q.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 3 | b638a299.wurl.com | no | — | timeout (15s) |
| BBC News | 4 | vs-cmaf-push-ww-live.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 5 | vs-hls-push-ww-live.akamaized.net | no | — | timeout (15s) |
| BBC News | 6 | vs-cmaf-push-uk-live.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 7 | vs-hls-push-uk-live.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 8 | jmp2.uk | no | — | timeout (15s) |
| BBC News | 9 | mumbai-edge.smartplaytv.in | yes | 544x480 | decoded |
| BBC News | 10 | n-5-1.eu.cdn-redge.media | no | — | timeout (15s) |
| BBC News | 11 | stream.mcquack.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 12 | stream8.cinerama.uz | yes | 1920x1080 | decoded |
| BBC News | 13 | tvsen1.aynaott.com | yes | 768x432 | decoded |
| BBC News | 14 | vs-hls-push-ww-live.akamaized.net | no | — | timeout (15s) |
| BBC News | 15 | vs-hls-push-uk-live.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 16 | vs-cmaf-push-uk-live.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| BBC News | 17 | dash2.antik.sk | yes | 1920x1080 | decoded |
| NBC News NOW | 1 | d1si3n1st4nkgb.cloudfront.net | no | — | timeout (15s) |
| NBC News NOW | 2 | d1bl6tskrpq9ze.cloudfront.net | no | — | timeout (15s) |
| NBC News NOW | 3 | livehub-voidnet.onrender.com | no | — | timeout (15s) |
| NBC News NOW | 4 | pb-o6czxr182vtiv.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| NBC News NOW | 5 | xumo-drct-nbcnn-ir8ze.fast.nbcuni.com | yes | 1920x1080 | decoded |
| NBC News NOW | 6 | jmp2.uk | no | — | timeout (15s) |
| ABC News Live | 1 | pb-0n3n2ej0w8pl9.akamaized.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| ABC News Live | 2 | jmp2.uk | no | — | timeout (15s) |
| CBS News 24/7 | 1 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 2 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 3 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 4 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 5 | jmp2.uk | no | — | timeout (15s) |
| CBS News 24/7 | 6 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 7 | cbsn-us-vtt.cbsnstream.cbsnews.com | yes | 1280x720 | decoded |
| CBS News 24/7 | 8 | cbsn-us.cbsnstream.cbsnews.com | no | — | timeout (15s) |
| CBS News 24/7 | 9 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 10 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 11 | jmp2.uk | yes | 1216x684 | decoded |
| CBS News 24/7 | 12 | jmp2.uk | yes | 1216x684 | decoded |
| Fox News | 1 | tvsen6.aynaott.com | yes | 768x432 | decoded |
| Fox News | 2 | p14.usnlive.com | yes | 960x540 | decoded |
| Al Jazeera English | 1 | live-hls-apps-aje-fa.getaj.net | no | — | timeout (15s) |
| Al Jazeera English | 2 | live-hls-apps-aje-v3-fa.getaj.net | no | — | timeout (15s) |
| Al Jazeera English | 3 | live-hls-web-aje-fa.thehlive.com | yes | 1920x1080 | decoded |
| Al Jazeera English | 4 | amg00222-amg00222c4-amgplt0002.playout.now3.amagi.tv | yes | 1920x1080 | decoded |
| Al Jazeera English | 5 | n-5-1.eu.cdn-redge.media | no | — | timeout (15s) |
| Al Jazeera English | 6 | fta.ektv.in | yes | 1920x1080 | decoded |
| Al Jazeera English | 7 | streams.tangotv.in | yes | 720x720 | decoded |
| Al Jazeera English | 8 | cdn-7.pishow.tv | no | — | [URL] Input/output error |
| Al Jazeera English | 9 | dash4.antik.sk | yes | 1280x720 | decoded |
| France 24 English | 1 | freem3u.xyz | yes | 1920x1080 | decoded |
| France 24 English | 2 | live.france24.com | yes | 1920x1080 | decoded |
| France 24 English | 3 | live.france24.com | yes | 1920x1080 | decoded |
| France 24 English | 4 | amg00106-amg00106c1-samsung-nz-4151.playouts.now.amagi.tv | no | — | [URL] Server returned 403 Forbidden (access denied) |
| France 24 English | 5 | amg00106-france24-france24-samsunguk-qvpp8.amagi.tv | yes | — | no decoded video frame |
| France 24 English | 6 | live.france24.com | yes | 1280x720 | decoded |
| France 24 English | 7 | live.france24.com | yes | 1280x720 | decoded |
| France 24 English | 8 | mumbai-edge.smartplaytv.in | yes | 1280x720 | decoded |
| France 24 English | 9 | a-cdn.klowdtv.com | yes | 1280x720 | decoded |
| France 24 English | 10 | live.france24.com | yes | 1024x576 | decoded |
| France 24 English | 11 | live.france24.com | yes | 1024x576 | decoded |
| France 24 English | 12 | live.france24.com | yes | 640x360 | decoded |
| France 24 English | 13 | live.france24.com | yes | 640x360 | decoded |
| France 24 English | 14 | dash3.antik.sk | yes | 1280x720 | decoded |
| DW English | 1 | amg01644-amg01644c1-amgplt0343.playout.now3.amagi.tv | yes | — | no decoded video frame |
| DW English | 2 | dwamdstream102.akamaized.net | no | — | timeout (15s) |
| DW English | 3 | freem3u.xyz | no | — | timeout (15s) |
| DW English | 4 | stream8.cinerama.uz | yes | 1920x1080 | decoded |
| DW English | 5 | stream.mcquack.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| DW English | 6 | cdn-7.pishow.tv | no | — | [URL] Input/output error |
| DW English | 7 | fta.ektv.in | yes | 1920x1080 | decoded |
| DW English | 8 | mumt05.tangotv.in | yes | 720x720 | decoded |
| DW English | 9 | tvsen6.aynaott.com | yes | 1280x720 | decoded |
| NHK World-Japan | 1 | cdn.pishow.tv | no | — | timeout (15s) |
| NHK World-Japan | 2 | masterpl.hls.nhkworld.jp | yes | 1920x1080 | decoded |
| NHK World-Japan | 3 | freem3u.xyz | yes | 1920x1080 | decoded |
| NHK World-Japan | 4 | nhk.lls.pbs.org | no | — | timeout (15s) |
| NHK World-Japan | 5 | media-osa.hls.nhkworld.jp | no | — | timeout (15s) |
| NHK World-Japan | 6 | media-tyo.hls.nhkworld.jp | no | — | timeout (15s) |
| NHK World-Japan | 7 | fta.ektv.in | no | — | timeout (15s) |
| NHK World-Japan | 8 | mumt07.tangotv.in | yes | 720x720 | decoded |
| Euronews English | 1 | jmp2.uk | no | — | timeout (15s) |
| Euronews English | 2 | cdn-euronews.akamaized.net | no | — | timeout (15s) |
| Euronews English | 3 | jmp2.uk | no | — | timeout (15s) |
| Euronews English | 4 | jmp2.uk | no | — | timeout (15s) |
| Euronews English | 5 | a-cdn.klowdtv.com | yes | 1280x720 | decoded |
| Euronews English | 6 | streams.sofast.tv | no | — | timeout (15s) |
| Euronews English | 7 | dash4.antik.sk | yes | 1920x1080 | decoded |
| Reuters TV | 1 | amg00453-reuters-amg00453c1-rakuten-uk-2110.playouts.now.amagi.tv | yes | — | no decoded video frame |
| Reuters TV | 2 | amg00453-reuters-amg00453c1-samsung-gb-2113.playouts.now.amagi.tv | no | — | [URL] Server returned 403 Forbidden (access denied) |
| Reuters TV | 3 | d5bxknkoxytmb.cloudfront.net | no | — | [URL] Server returned 403 Forbidden (access denied) |
| Reuters TV | 4 | amg00453-reuters-amg00453c1-vizio-us-2107.playouts.now.amagi.tv | no | — | [URL] Server returned 403 Forbidden (access denied) |
| Reuters TV | 5 | amg00453-reuters-amg00453c1-xumo-us-2073.playouts.now.amagi.tv | no | — | timeout (15s) |
