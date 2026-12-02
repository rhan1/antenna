# Guide coverage

Snapshot: 2026-12-02T21:26:54.891445+00:00. Generated with `python3 scripts/build-guide-map.py`; this developer tool is not run by the app.

Coverage among 9,995 catalog channel/feed rows with named station identities: **22 → 2,480** (2,216 distinct stations after). Loose streams have no station identity and cannot gain a mapping. Seed aliases replace their corresponding catalog rows. Native HLS catalog proof lists 12,109 rows and confirms the same 2,480 covered rows. The app’s later optional-engine catalog snapshot lists 12,374 rows (including non-HLS) and still reports 2,480 guide mappings.

The 17 original hand-verified mappings win conflicts. Automated rows require either an exact source ID token in the stream URL or equal normalized names and countries, with a unique identity on both sides. Duplicates across providers, duplicate catalog feeds, stale channels, and incomplete country listings disqualify name matching. Country suffixes in Open-EPG display names are removed only when they equal the file country. No fuzzy matching is used.

| Method | Covered rows before | Covered rows after |
|---|---:|---:|
| verified | 22 | 22 |
| id | 0 | 1089 |
| name | 0 | 1369 |

| Country | Before | After |
|---|---:|---:|
| AE | 0 | 13 |
| AL | 0 | 7 |
| AR | 0 | 18 |
| AT | 0 | 12 |
| AU | 0 | 8 |
| BA | 0 | 3 |
| BE | 0 | 11 |
| BG | 0 | 11 |
| BO | 0 | 3 |
| BR | 0 | 37 |
| CA | 0 | 30 |
| CH | 0 | 12 |
| CI | 0 | 6 |
| CL | 0 | 10 |
| CO | 0 | 18 |
| CR | 0 | 6 |
| CY | 0 | 3 |
| CZ | 0 | 15 |
| DE | 0 | 227 |
| DK | 0 | 4 |
| DO | 0 | 6 |
| EE | 0 | 5 |
| EG | 0 | 1 |
| ES | 0 | 21 |
| FI | 0 | 14 |
| FR | 2 | 85 |
| GE | 0 | 3 |
| GH | 0 | 2 |
| GR | 0 | 19 |
| GT | 0 | 2 |
| HK | 0 | 3 |
| HN | 0 | 7 |
| HR | 0 | 6 |
| HU | 0 | 15 |
| ID | 0 | 21 |
| IE | 0 | 3 |
| IL | 0 | 11 |
| IN | 0 | 296 |
| IS | 0 | 2 |
| IT | 0 | 38 |
| JP | 2 | 2 |
| KE | 0 | 3 |
| KR | 0 | 12 |
| LT | 0 | 12 |
| LU | 0 | 2 |
| LV | 0 | 5 |
| MD | 0 | 5 |
| ME | 0 | 3 |
| MK | 0 | 1 |
| MN | 0 | 12 |
| MT | 0 | 2 |
| MX | 0 | 13 |
| MY | 0 | 3 |
| NC | 0 | 1 |
| NG | 0 | 3 |
| NL | 0 | 32 |
| NO | 0 | 5 |
| NZ | 0 | 1 |
| PE | 0 | 14 |
| PH | 0 | 3 |
| PK | 0 | 3 |
| PL | 0 | 22 |
| PT | 0 | 25 |
| PY | 0 | 2 |
| QA | 1 | 1 |
| RO | 0 | 57 |
| RS | 0 | 16 |
| RU | 0 | 59 |
| SA | 0 | 1 |
| SE | 0 | 257 |
| SG | 0 | 4 |
| SI | 0 | 2 |
| SK | 0 | 11 |
| SN | 0 | 1 |
| SV | 0 | 1 |
| TH | 0 | 15 |
| TR | 2 | 46 |
| UA | 0 | 7 |
| UG | 0 | 2 |
| UK | 5 | 17 |
| US | 10 | 727 |
| UZ | 0 | 15 |
| VE | 0 | 9 |
| VN | 0 | 31 |
| ZA | 0 | 1 |

## Source inventory and limits

Enumerated every listed XMLTV archive: 60 files across the provider folders on i.mjh.nz and 119 Open-EPG country/shard files, including combined provider files. 174 sources have current programs. The registry includes all 179 sources, even those without mappings.

| Source with no current data | Reason |
|---|---|
| imjh-binge | no_active_programs |
| imjh-foxtel | no_active_programs |
| imjh-singtel | no_active_programs |
| oepg-sports5 | no_active_programs |
| O | BadGzipFile |

Open-EPG documents a daily quota; its UK archive returned a non-gzip body during this run. The saved refusal is retained and the generator backs off instead of repeatedly downloading it. No automated UK name match is shipped from an incomplete inventory. Original verified UK rows remain. Native parsing found current programs for 10 of the 17 original mappings; the seven UK-source mappings could not be revalidated after the quota refusal. This limitation is reported rather than replacing the verified rows or inventing programs. Stale sources add no automated mapping.

| Source | Mapping rows |
|---|---:|
| PU | 285 |
| oepg-india | 277 |
| imjh-plutotv-ar | 118 |
| imjh-plutotv-br | 107 |
| imjh-plutotv-dk | 105 |
| imjh-plutotv-ca | 96 |
| imjh-plutotv-se | 84 |
| oepg-france | 73 |
| imjh-plutotv-no | 72 |
| oepg-germany | 71 |
| oepg-russia | 59 |
| imjh-plutotv-de | 57 |
| oepg-romania | 57 |
| imjh-plutotv-fr | 55 |
| imjh-plutotv-es | 48 |
| imjh-plutotv-it | 44 |
| oepg-turkey | 44 |
| oepg-brazil | 33 |
| oepg-netherlands | 32 |
| oepg-vietnam | 31 |
| oepg-italy | 28 |
| oepg-unitedstates7 | 26 |
| oepg-portugal | 25 |
| imjh-plex-us | 22 |
| PG | 21 |
| oepg-indonesia | 21 |
| oepg-poland | 20 |
| oepg-greece | 19 |
| imjh-samsungtvplus-in | 19 |
| SU | 18 |
| oepg-argentina | 18 |
| oepg-colombia | 16 |
| oepg-serbia | 16 |
| oepg-czech | 15 |
| oepg-hungary | 15 |
| oepg-thailand | 15 |
| oepg-uzbekistan | 15 |
| oepg-spain | 14 |
| oepg-finland | 14 |
| oepg-peru | 14 |
| oepg-uae | 13 |
| oepg-canada | 13 |
| oepg-switzerland | 12 |
| oepg-korea | 12 |
| oepg-lithuania | 12 |
| oepg-mongolia | 12 |
| oepg-belgium | 11 |
| oepg-bulgaria | 11 |
| oepg-israel | 11 |
| oepg-slovakia | 11 |
| oepg-chile | 10 |
| imjh-roku | 9 |
| imjh-samsungtvplus-it | 9 |
| oepg-venezuela | 9 |
| oepg-austria | 8 |
| oepg-albania | 7 |
| oepg-australia | 7 |
| oepg-honduras | 7 |
| oepg-ukraine | 7 |
| oepg-ivorycoast | 6 |
| oepg-costarica | 6 |
| oepg-dominican | 6 |
| oepg-croatia | 6 |
| oepg-mexico | 6 |
| O | 5 |
| oepg-estonia | 5 |
| oepg-latvia | 5 |
| oepg-moldova | 5 |
| oepg-norway | 5 |
| oepg-unitedstates9 | 5 |
| oepg-denmark | 4 |
| oepg-sweden | 4 |
| oepg-singapore | 4 |
| oepg-unitedstates4 | 4 |
| oepg-unitedstates5 | 4 |
| SG | 3 |
| oepg-bosnia | 3 |
| oepg-bolivia | 3 |
| imjh-plex-ca | 3 |
| imjh-samsungtvplus-ca | 3 |
| oepg-cyprus | 3 |
| imjh-plex-fr | 3 |
| oepg-georgia | 3 |
| oepg-hongkong | 3 |
| oepg-ireland | 3 |
| oepg-kenya | 3 |
| oepg-montenegro | 3 |
| oepg-malaysia | 3 |
| oepg-nigeria | 3 |
| oepg-philippines | 3 |
| oepg-pakistan | 3 |
| XG | 2 |
| imjh-samsungtvplus-fr | 2 |
| oepg-ghana | 2 |
| oepg-guatemala | 2 |
| oepg-iceland | 2 |
| oepg-luxembourg | 2 |
| oepg-malta | 2 |
| imjh-plex-mx | 2 |
| oepg-paraguay | 2 |
| oepg-slovenia | 2 |
| oepg-uganda | 2 |
| imjh-plutotv-mx | 1 |
| imjh-samsungtvplus-at | 1 |
| imjh-plex-au | 1 |
| imjh-samsungtvplus-de | 1 |
| oepg-egypt | 1 |
| imjh-samsungtvplus-es | 1 |
| oepg-macedonia | 1 |
| oepg-newcaledonia | 1 |
| imjh-nz | 1 |
| oepg-saudiarabia | 1 |
| oepg-senegal | 1 |
| oepg-elsalvador | 1 |
| imjh-hgtv-go | 1 |
| oepg-unitedstates8 | 1 |
| imjh-dstv-za | 1 |

## Live-file validation

Every exact-ID row resolves: 1089/1089. Seed-1203 name sample resolves: 100/100. All 40 review rows have a current program. These checks parse the downloaded XMLTV bodies at the snapshot time; they do not prove that every regional stream carries an identical schedule.

## Seeded manual review

Seed 1203; 40 name rows read individually. One possible mismatch: Al Arabiya English has an Arabic-transliterated program title. Channel identity and country agree, but the program language warrants caution. The other 39 identities and titles show no obvious mismatch. This is 1/40, below the tighten-and-rerun threshold; it is not proof of frame-accurate synchronization. Generic titles such as “Movie” are source data, not invented titles.

| # | Catalog name | Country | Source name | Current program | Review |
|---:|---|---|---|---|---|
| 1 | Syros TV1 | GR | SYROS TV1.gr | Κόντρα και Ρήξη | No obvious mismatch |
| 2 | Subin TV | IN | SUBIN TV.in | Super Scenes | No obvious mismatch |
| 3 | Toute l'Histoire | FR | Toute l'Histoire.fr | Splendeurs de la Rome ancienne | No obvious mismatch |
| 4 | Calvary TV | IN | Calvary TV.in | Vacate | No obvious mismatch |
| 5 | Raj News Kannada | IN | Raj News Kannada.in | Raj Mega Bulletin | No obvious mismatch |
| 6 | Sport TV+ | PT | Sport TV+.pt | Noite Informativa (Direto) | No obvious mismatch |
| 7 | TV Lux | SK | TV LUX.sk | Fara v meste - Séria 2 | No obvious mismatch |
| 8 | Re TV | LV | Re: TV.lv | Baigais numurs S3E2 Gundega Roze | No obvious mismatch |
| 9 | Euro D | TR | Euro D.tr | Susuz Yaz 1.Bölüm | No obvious mismatch |
| 10 | Mystery TV | US | Mystery TV.us | Conspiracy Files Unsealed: Top 10 Conspiracies Of All Time | No obvious mismatch |
| 11 | Janam TV | IN | Janam TV.in | Polichezhuthu | No obvious mismatch |
| 12 | Top Channel | GR | TOP CHANNEL.gr | Ώρα για Μπάσκετ | No obvious mismatch |
| 13 | EMI TV | RO | EMI TV.ro | Direct pentru tine | No obvious mismatch |
| 14 | Al Arabiya English | SA | Al Arabiya English.sa | Fi Al Marma | Possible language mismatch |
| 15 | DD Goa | IN | DD GOA.in | Defence Dynamics | No obvious mismatch |
| 16 | DR Ramasjang | DK | DR Ramasjang.dk | Ramasjang sover - Zzz | No obvious mismatch |
| 17 | ATG Live | SE | ATG Live.se | Vägen till V75 | No obvious mismatch |
| 18 | Film Cafe | HU | Film Café.hu | Only You - Csak veled | No obvious mismatch |
| 19 | Rete 4 | IT | Rete 4.it | E' sempre Cartabianca | No obvious mismatch |
| 20 | DMI TV | ID | DMI TV.id | DMI TV | No obvious mismatch |
| 21 | CNN Portugal | PT | CNN Portugal.pt | Quest Means Business | No obvious mismatch |
| 22 | TV5MONDE Chefs | FR | TV5MONDE Chefs | La tarte aux fruits trop molle | No obvious mismatch |
| 23 | TVR 1 | RO | TVR 1.ro | Telejurnal | No obvious mismatch |
| 24 | NOVO19 | FR | NOVO19.fr | Nos héros du quotidien | No obvious mismatch |
| 25 | phoenix | DE | phoenix.de | phoenix runde | No obvious mismatch |
| 26 | DD Manipur | IN | DD Manipur.in | Tribal Folk & Modern Dance | No obvious mismatch |
| 27 | Viva Premium | IL | Viva Premium.il | הרוזן - פרק 56 | No obvious mismatch |
| 28 | RTP Memoria | PT | RTP Memória.pt | O Santo | No obvious mismatch |
| 29 | ABC TV WA | AU | ABC TV WA.au | Antiques Roadshow | No obvious mismatch |
| 30 | Apostol TV | HU | Apostol TV.hu | Lelkesít-Ő | No obvious mismatch |
| 31 | Sozcu TV | TR | SÖZCÜ TV.tr | Haber Bülteni | No obvious mismatch |
| 32 | Prarthana Life | IN | Prarthana Life.in | Adhyatmika Parikrama | No obvious mismatch |
| 33 | Thanthi TV | IN | Thanthi TV.in | Top News | No obvious mismatch |
| 34 | Kanal D | TR | KANAL D.tr | Susuz Yaz | No obvious mismatch |
| 35 | Rock TV | RO | Rock TV.ro | Rock This Way | No obvious mismatch |
| 36 | Ramdhenu | IN | Ramdhenu.in | Kidz Wiz | No obvious mismatch |
| 37 | Shemaroo TV | IN | Shemaroo TV.in | Parshuram | No obvious mismatch |
| 38 | Alfa Omega TV | RO | Alfa Omega TV.ro | Calendarul de Advent | No obvious mismatch |
| 39 | Azteca Deportes Network | MX | Azteca Deportes Network | Episodio 2 | No obvious mismatch |
| 40 | Goldmines Bollywood | IN | Goldmines Bollywood.in | Movie | No obvious mismatch |

## Runtime cache

Only sources needed by visible or playing channels are requested. Grid and hover queries share in-flight requests and disk storage. Fresh files and failed attempts have a six-hour cooldown, including after eviction. The compressed payload cache is capped at 200,000,000 bytes and evicts by last access. Tests inject a 100-byte cap: 80 bytes keeps both entries; a 130-byte write evicts the least recently used entry and leaves 90 bytes.
