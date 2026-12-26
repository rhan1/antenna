#!/usr/bin/env python3
"""Build Resources/guide-map.json from verified free public XMLTV hosts.

Stdlib Python 3 only; never run by the apps. GitHub runs it every week (.github/workflows/guide-list.yml).

Enumerates:
  - Every provider folder and country file on https://i.mjh.nz/
  - Every country file listed on https://www.open-epg.com/app/guides.php

Matches against the live iptv-org public catalog using Antenna's exact listing rules:
  1. Keeps the hand-verified mappings ("method": "verified"), which always win conflicts.
  2. "method": "id"   — source channel ID (length >= 8) appears verbatim with
                        non-alphanumeric boundaries in an iptv-org stream URL.
  3. "method": "name" — normalized name AND normalized country are equal and
                        strictly unique on both the catalog side and the source side.
                        Ambiguous or one-sided-duplicate names are dropped.

Automated mappings require a non-placeholder program airing at the snapshot time.
"""

from __future__ import annotations

import argparse
import collections
import concurrent.futures
import gzip
import html
import json
import random
import re
import unicodedata
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from functools import lru_cache
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

USER_AGENT = "AntennaGuideBuilder/1.0"
IPTV_API_BASE = "https://iptv-org.github.io/api"
IMJH_BASE = "https://i.mjh.nz"
OPEN_EPG_INDEX_URL = "https://www.open-epg.com/app/guides.php"

# Legacy source codes kept verbatim for backward compatibility with existing verified rows.
LEGACY_URL_TO_CODE = {
    "https://i.mjh.nz/PlutoTV/us.xml.gz": "PU",
    "https://i.mjh.nz/PlutoTV/gb.xml.gz": "PG",
    "https://i.mjh.nz/Plex/gb.xml.gz": "XG",
    "https://www.open-epg.com/files/unitedkingdom.xml.gz": "O",
}

# The hand-verified source channel mappings.
# Kept intact and always win conflicts against automated rows.
VERIFIED_ROWS: list[dict[str, Any]] = [
    {"iptvChannel": "BloombergTV.us", "feed": "Plus", "source": "SG", "sourceChannel": "GBBA3300033C2", "method": "verified"},
    {"iptvChannel": "BloombergTV.us", "feed": "Plus", "source": "PU", "sourceChannel": "54ff7ba69222cb1c2624c584", "method": "verified"},
    {"iptvChannel": "BloombergTV.us", "feed": "Plus", "source": "PG", "sourceChannel": "61559552dd585f0007321eca", "method": "verified"},
    {"iptvChannel": "BloombergTV.us", "feed": "Europe", "source": "XG", "sourceChannel": "64305451fc3be5947773c339-61d73ab0a7b7c7f703418516", "method": "verified"},
    {"iptvChannel": "BloombergOriginals.us", "feed": "SD", "source": "SU", "sourceChannel": "USAJ30000041W", "method": "verified"},
    {"iptvChannel": "BloombergOriginals.us", "feed": "US", "source": "SU", "sourceChannel": "USAJ30000041W", "method": "verified"},
    {"iptvChannel": "CNNInternational.us", "feed": None, "source": "O", "sourceChannel": "CNNInternational.uk", "method": "verified"},
    {"iptvChannel": "BBCNews.uk", "feed": None, "source": "O", "sourceChannel": "BBCNews.uk", "method": "verified"},
    {"iptvChannel": "AlJazeera.qa", "feed": "English", "source": "O", "sourceChannel": "AlJazeeraEnglish.uk", "method": "verified"},
    {"iptvChannel": "SkyNews.uk", "feed": None, "source": "PU", "sourceChannel": "55b285cd2665de274553d66f", "method": "verified"},
    {"iptvChannel": "ABCNewsLive.us", "feed": None, "source": "PU", "sourceChannel": "6508be683a0d700008c534e4", "method": "verified"},
    {"iptvChannel": "NBCNewsNOW.us", "feed": None, "source": "PU", "sourceChannel": "5df97894467dfa00091c873c", "method": "verified"},
    {"iptvChannel": "EuronewsEnglish.fr", "feed": None, "source": "PG", "sourceChannel": "5ca1da6c593a5d78f0e7edce", "method": "verified"},
    {"iptvChannel": "NHKWorldJapan.jp", "feed": None, "source": "O", "sourceChannel": "NHKWorld.uk", "method": "verified"},
    {"iptvChannel": "TRTWorld.tr", "feed": None, "source": "O", "sourceChannel": "TRTWorld.uk", "method": "verified"},
    {"iptvChannel": "FoxNewsChannel.us", "feed": None, "source": "oepg-unitedstates", "sourceChannel": "FoxNews.us", "method": "verified"},
    {"iptvChannel": "HBOHits.us", "feed": None, "source": "oepg-unitedstates", "sourceChannel": "HBOHits.us", "method": "verified"},
    {"iptvChannel": "DiscoveryFamily.us", "feed": None, "source": "oepg-unitedstates", "sourceChannel": "DiscoveryFamilyChannel.us", "method": "verified"},
    {"iptvChannel": "BabyFirst.us", "feed": None, "source": "oepg-unitedstates", "sourceChannel": "BabyFirstTV.us", "method": "verified"},
    {"iptvChannel": "NewsmaxTV.us", "feed": None, "source": "XG", "sourceChannel": "64305451fc3be5947773c339-6abd4743e1b65dffbc995e44", "method": "verified"},
    {"iptvChannel": "LiveNOWfromFOX.us", "feed": None, "source": "PU", "sourceChannel": "63d025db4e83e700086eaa96", "method": "verified"},
    {"iptvChannel": "ScrippsNews.us", "feed": None, "source": "PU", "sourceChannel": "5459795fc9f133a519bc0bef", "method": "verified"},
]

# Country assignment for single-region i.mjh.nz provider folders.
IMJH_SINGLE_COUNTRY = {
    "Binge": "AU",
    "DStv": "ZA",
    "Foxtel": "AU",
    "Kayo": "AU",
    "MeTV": "US",
    "PBS": "US",
    "Roku": "US",
    "Singtel": "SG",
    "SkyGo": "NZ",
    "SkySportNow": "NZ",
    "au": "AU",
    "hgtv_go": "US",
    "nz": "NZ",
    "world": None,
}

# Provider priority order (lower number wins when multiple sources uniquely match a channel).
# Prefer fast, rate-limit-free i.mjh.nz feeds over Open-EPG, and non-Plex feeds over Plex
# (Plex occasionally carries generic placeholder episode titles).
PROVIDER_PRIORITY = {
    "PlutoTV": 20,
    "Roku": 30,
    "PBS": 35,
    "au": 40,
    "nz": 40,
    "DStv": 40,
    "MeTV": 45,
    "hgtv_go": 45,
    "SkySportNow": 50,
    "SkyGo": 55,
    "Kayo": 58,
    "world": 60,
    "Plex": 70,
    "Open-EPG": 80,
}

OPEN_EPG_MANUAL_COUNTRY = {
    "bolivia": "BO",
    "bosnia": "BA",
    "brunei": "BN",
    "congo": "CG",
    "czech": "CZ",
    "dominican": "DO",
    "dr congo": "CD",
    "hong kong": "HK",
    "iran": "IR",
    "ivory coast": "CI",
    "korea": "KR",
    "laos": "LA",
    "macao": "MO",
    "macau": "MO",
    "macedonia": "MK",
    "moldova": "MD",
    "north macedonia": "MK",
    "palestine": "PS",
    "reunion": "RE",
    "russia": "RU",
    "syria": "SY",
    "taiwan": "TW",
    "tanzania": "TZ",
    "trinidad": "TT",
    "turkey": "TR",
    "uae": "AE",
    "united kingdom": "UK",
    "venezuela": "VE",
    "vietnam": "VN",
}

PLACEHOLDER_TITLES = {
    "episode 1",
    "no data",
    "no information",
    "no program information",
    "to be announced",
    "tba",
    "off air",
    "sign off",
    "keine programminformation verfügbar",
    "эфир хаана",
}


def normalize_country(raw: str | None) -> str | None:
    if not raw:
        return None
    code = raw.strip().upper()
    if not code:
        return None
    if code == "GB":
        return "UK"
    return code


def normalize_name(raw: str, strip_country_suffix: str | None = None) -> str:
    """Mirror GuideSourcesMatcher.normalizeName(_:stripCountrySuffix:) exactly."""
    text = raw.strip()
    if strip_country_suffix:
        s = strip_country_suffix.strip().lower()
        if s:
            suffixes = [f".{s}"]
            if s == "uk":
                suffixes.append(".gb")
            elif s == "gb":
                suffixes.append(".uk")
            low = text.lower()
            for suf in suffixes:
                if low.endswith(suf):
                    text = text[: -len(suf)]
                    break

    decomposed = unicodedata.normalize("NFKD", text)
    out: list[str] = []
    for ch in decomposed:
        if unicodedata.category(ch) == "Mn":
            continue
        if ch == "&":
            out.append(" and ")
        elif ch == "+":
            out.append(" plus ")
        elif ch.isalnum():
            out.append(ch)
        else:
            out.append(" ")
    return " ".join("".join(out).lower().split())


def is_ascii_alnum(ch: str) -> bool:
    o = ord(ch)
    return (48 <= o <= 57) or (65 <= o <= 90) or (97 <= o <= 122)


def id_appears_in_url(source_channel_id: str, stream_url: str) -> bool:
    """Mirror GuideSourcesMatcher.idAppearsInURL(sourceChannelID:streamURL:) exactly."""
    if len(source_channel_id) < 8:
        return False
    start = 0
    n = len(stream_url)
    m = len(source_channel_id)
    while True:
        idx = stream_url.find(source_channel_id, start)
        if idx == -1:
            return False
        left_ok = idx == 0 or not is_ascii_alnum(stream_url[idx - 1])
        end = idx + m
        right_ok = end == n or not is_ascii_alnum(stream_url[end])
        if left_ok and right_ok:
            return True
        start = end


def is_bare_ip(host: str) -> bool:
    h = host.strip("[]")
    if ":" in h:
        return True
    parts = h.split(".")
    return len(parts) == 4 and all(p.isdigit() and int(p) <= 255 for p in parts)


def is_listable_stream_url(url: str) -> bool:
    try:
        p = urllib.parse.urlparse(url)
        if p.scheme.lower() not in ("http", "https") or not p.hostname:
            return False
        return p.path.lower().endswith(".m3u8") and not is_bare_ip(p.hostname)
    except Exception:
        return False


def http_get(url: str, timeout: int = 45) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def fetch_cached(url: str, cache_path: Path, refresh: bool = False, expect_gzip: bool = False) -> bytes | None:
    if not refresh and cache_path.exists() and cache_path.stat().st_size > 0:
        data = cache_path.read_bytes()
        if not expect_gzip or data[:2] == b"\x1f\x8b":
            return data
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    try:
        data = http_get(url)
    except OSError:
        return cache_path.read_bytes() if cache_path.exists() else None
    if expect_gzip and data[:2] != b"\x1f\x8b":
        # Preserve a previous good response on refresh. Remember the refusal on a cold run.
        if not cache_path.exists():
            cache_path.write_bytes(data)
        return None
    tmp = cache_path.with_suffix(cache_path.suffix + ".tmp")
    tmp.write_bytes(data)
    tmp.replace(cache_path)
    return data


def load_iptv_catalog(cache_dir: Path, refresh: bool) -> tuple[list[dict[str, Any]], dict[str, str]]:
    api_dir = cache_dir / "api"
    files = {}
    for name in ("channels.json", "feeds.json", "streams.json", "countries.json"):
        raw = fetch_cached(f"{IPTV_API_BASE}/{name}", api_dir / name, refresh=refresh)
        if raw is None:
            raise RuntimeError(f"Failed to download {IPTV_API_BASE}/{name}")
        files[name] = json.loads(raw)

    channels = files["channels.json"]
    feeds = files["feeds.json"]
    streams = files["streams.json"]
    countries = files["countries.json"]

    country_name_to_code = {c["name"].lower(): c["code"] for c in countries if c.get("name") and c.get("code")}
    station_map = {c["id"]: c for c in channels if c.get("id") and c.get("closed") is None}
    feeds_by_station: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    for fd in feeds:
        if fd.get("channel") and fd.get("id"):
            feeds_by_station[fd["channel"]].append(fd)

    groups: dict[tuple[str, str], list[dict[str, Any]]] = collections.defaultdict(list)
    for row in streams:
        url = row.get("url") or ""
        if not is_listable_stream_url(url):
            continue
        cid = row.get("channel")
        if not cid:
            continue
        if cid not in station_map:
            continue
        main_feed = next((f["id"] for f in feeds_by_station[cid] if f.get("is_main") is True), "main")
        feed_id = row.get("feed") or main_feed
        groups[(cid, feed_id)].append(row)

    listed_counts = collections.Counter(k[0] for k in groups.keys())
    catalog_entries: list[dict[str, Any]] = []
    for (cid, feed_id), stream_rows in groups.items():
        station = station_map[cid]
        feed_list = feeds_by_station.get(cid, [])
        main_feed = next((f["id"] for f in feed_list if f.get("is_main") is True), "main")
        feed_obj = next((f for f in feed_list if f["id"] == feed_id), None)
        station_name = station.get("name") or cid
        titles = [r["title"] for r in stream_rows if r.get("title")]
        if feed_id == main_feed or listed_counts[cid] == 1:
            name = station_name
        elif len(titles) == len(stream_rows) and titles and all(t == titles[0] for t in titles):
            name = titles[0]
        else:
            name = f"{station_name} {(feed_obj.get('name') if feed_obj else None) or feed_id}"

        catalog_entries.append({
            "id": f"{cid}@{feed_id}",
            "iptvChannel": cid,
            "feed": feed_id,
            "name": name,
            "stationName": station_name,
            "country": normalize_country(station.get("country")),
            "streamURLs": [r["url"] for r in stream_rows],
        })

    catalog_entries.sort(key=lambda e: (e["iptvChannel"], e["feed"]))
    return catalog_entries, country_name_to_code


def discover_imjh_sources(cache_dir: Path, refresh: bool) -> list[dict[str, Any]]:
    idx_cache = cache_dir / "imjh_index.json"
    if not refresh and idx_cache.exists():
        folder_map = json.loads(idx_cache.read_text())
    else:
        def list_dir(rel: str) -> list[str]:
            body = http_get(f"{IMJH_BASE}/{rel}").decode("utf-8", "replace")
            return [link for link in re.findall(r'href="([^"]+)"', body)
                    if re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9._%-]*/?", link)]

        folders = [link for link in list_dir("") if link.endswith("/")]
        folder_map = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            while folders:
                children = []
                for folder, links in zip(folders, pool.map(list_dir, folders)):
                    folder_map[folder] = links
                    children.extend(folder + link for link in links if link.endswith("/"))
                folders = sorted(set(children) - folder_map.keys())
        idx_cache.parent.mkdir(parents=True, exist_ok=True)
        idx_cache.write_text(json.dumps(folder_map, indent=2))

    guides = json.loads(fetch_cached(f"{IPTV_API_BASE}/guides.json", cache_dir / "api/guides.json", refresh=refresh))
    directory = next(g["site_id"].split("/", 1)[0] for g in guides
                     if g.get("site") == "i.mjh.nz" and g.get("site_id", "").endswith("#GBBA3300033C2"))
    sources: list[dict[str, Any]] = []
    for folder, links in sorted(folder_map.items()):
        for fname in sorted(links):
            if not fname.endswith(".xml.gz"):
                continue
            rel = folder + fname
            url = f"{IMJH_BASE}/{rel}"
            provider = folder.split("/", 1)[0]
            stem = fname[: -len(".xml.gz")]
            if provider == directory or provider in ("PlutoTV", "Plex", "DStv"):
                country = normalize_country(stem) if len(stem) == 2 else None
                slug = f"imjh-{provider.lower()}-{stem.lower()}"
            else:
                country = normalize_country(IMJH_SINGLE_COUNTRY.get(provider))
                identity = folder if stem in ("all", "epg") else folder + stem
                slug = "imjh-" + re.sub(r"[^a-z0-9]+", "-", identity.lower()).strip("-")

            code = LEGACY_URL_TO_CODE.get(url, slug)
            if provider == directory:
                code = {"us": "SU", "gb": "SG"}.get(stem, slug)
            sources.append({
                "code": code,
                "host": "i.mjh.nz",
                "provider": provider,
                "country": country,
                "url": url,
                "cachePath": str(cache_dir / "cache" / "imjh" / rel.replace("/", "__")),
                "priority": (10 if provider == directory else PROVIDER_PRIORITY.get(provider, 65)) + (100 if country is None else 0),
                "catalogDirectory": provider == directory,
                "file": stem,
                "stripCountrySuffix": False,
            })
    return sources


def resolve_openepg_country(cou_name: str, country_name_to_code: dict[str, str]) -> str | None:
    base = re.sub(r"\s+\d+$", "", cou_name.strip()).strip()
    low = base.lower()
    if low == "sports":
        return None
    if low in OPEN_EPG_MANUAL_COUNTRY:
        return OPEN_EPG_MANUAL_COUNTRY[low]
    if low in country_name_to_code:
        return normalize_country(country_name_to_code[low])
    return None


def discover_openepg_sources(
    cache_dir: Path,
    country_name_to_code: dict[str, str],
    refresh: bool,
) -> list[dict[str, Any]]:
    raw = fetch_cached(OPEN_EPG_INDEX_URL, cache_dir / "openepg_guides.html", refresh=refresh)
    if raw is None:
        raise RuntimeError(f"Failed to download {OPEN_EPG_INDEX_URL}")
    # One <article> for each file: the country as its heading, the address on its copy button.
    entries = [
        {"cou": html.unescape(cou), "url": url}
        for cou, url in re.findall(r'<article class="guide-row".*?<h3>(.*?)</h3>.*?data-copy="([^"]+)"', raw.decode("utf-8", "replace"), re.S)
    ]
    if len(entries) < 50:
        raise RuntimeError(f"Only {len(entries)} listings found on {OPEN_EPG_INDEX_URL}: did the page change?")

    sources: list[dict[str, Any]] = []
    for entry in entries:
        base_url = (entry.get("url") or "").strip()
        if not base_url:
            continue
        url = base_url if base_url.endswith(".gz") else base_url + ".gz"
        if not re.fullmatch(r"https://(?:www\.)?open-epg\.com/files/[A-Za-z0-9_-]+\.xml\.gz", url):
            raise ValueError(f"Unrecognized Open-EPG listing URL: {url}")
        fname = url.rsplit("/", 1)[1]
        stem = fname.replace(".xml.gz", "")
        country = resolve_openepg_country(entry.get("cou", ""), country_name_to_code)
        code = LEGACY_URL_TO_CODE.get(url, f"oepg-{stem.lower()}")
        sources.append({
            "code": code,
            "host": "open-epg.com",
            "provider": "Open-EPG",
            "country": country,
            "url": url,
            "cachePath": str(cache_dir / "cache" / "openepg" / fname),
            "priority": PROVIDER_PRIORITY["Open-EPG"],
            "stripCountrySuffix": True,
        })
    return sources


@lru_cache(maxsize=32768)
def xmltv_time(value: str) -> float:
    parts = value.strip().split()
    if len(parts) == 1:
        parts.append("+0000")
    if len(parts) != 2 or len(parts[0]) != 14:
        raise ValueError(value)
    return datetime.strptime(" ".join(parts), "%Y%m%d%H%M%S %z").timestamp()


def scan_source_file(args: tuple[dict[str, Any], float]) -> dict[str, Any]:
    src, now_ts = args
    path = Path(src["cachePath"])
    names: dict[str, str] = {}
    counts: collections.Counter[str] = collections.Counter()
    current: dict[str, str] = {}
    try:
        with gzip.open(path, "rb") as f:
            events = ET.iterparse(f, events=("start", "end"))
            _, root = next(events)
            if root.tag != "tv":
                raise ValueError("expected XMLTV root")
            for event, node in events:
                if event != "end":
                    continue
                if node.tag == "channel":
                    names[node.attrib["id"]] = (node.findtext("display-name") or "").strip()
                elif node.tag == "programme":
                    cid = node.get("channel")
                    title = (node.findtext("title") or "").strip()
                    if cid and title:
                        try:
                            start = xmltv_time(node.get("start", ""))
                            stop = xmltv_time(node.get("stop", ""))
                        except ValueError:
                            start = stop = 0
                        if start < stop:
                            counts[cid] += 1
                        if start <= now_ts < stop and title.casefold() not in PLACEHOLDER_TITLES:
                            current.setdefault(cid, title)
                else:
                    continue
                root.clear()  # Release finished siblings, including their descriptions.
    except (OSError, EOFError, ET.ParseError, ValueError, KeyError, StopIteration) as exc:
        return {"source": src, "ok": False, "reason": type(exc).__name__}

    channels = [{"sourceChannel": cid, "displayName": name, "programCount": counts[cid],
                 "currentTitle": current.get(cid, ""), "hasCurrent": cid in current}
                for cid, name in names.items()]
    return {"source": src, "ok": True, "channels": channels,
            "liveChannelsCount": sum(ch["hasCurrent"] for ch in channels)}


def download_all_sources(sources: list[dict[str, Any]], refresh: bool) -> None:
    def _fetch(src: dict[str, Any]) -> None:
        # Never hammer a previously rate-limited file on Open-EPG during cached runs.
        cache_path = Path(src["cachePath"])
        if not refresh and cache_path.exists() and cache_path.stat().st_size > 0:
            return  # Includes a saved rate-limit notice. Retry only on an explicit refresh.
        fetch_cached(src["url"], cache_path, refresh=refresh, expect_gzip=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        list(ex.map(_fetch, sources))


def build_matches(
    catalog_entries: list[dict[str, Any]],
    scanned_sources: list[dict[str, Any]],
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    # Order sources deterministically: by priority, then code.
    active_sources = [s for s in scanned_sources if s.get("ok") and s.get("liveChannelsCount", 0) > 0]
    active_sources.sort(key=lambda s: (s["source"]["priority"], s["source"]["code"]))

    # Index live source channel info for quick lookup and reporting.
    source_meta_by_code = {s["source"]["code"]: s["source"] for s in scanned_sources}
    live_channel_lookup: dict[tuple[str, str], dict[str, Any]] = {}
    for s in active_sources:
        code = s["source"]["code"]
        for ch in s["channels"]:
            if not ch["hasCurrent"]:
                continue
            live_channel_lookup[(code, ch["sourceChannel"])] = ch

    result: list[dict[str, Any]] = [dict(r) for r in VERIFIED_ROWS]
    verified_wildcards = {r["iptvChannel"] for r in VERIFIED_ROWS if r["feed"] is None}
    verified_feeds = {(r["iptvChannel"], r["feed"]) for r in VERIFIED_ROWS if r["feed"] is not None}

    def is_covered_by_verified(entry: dict[str, Any]) -> bool:
        return entry["iptvChannel"] in verified_wildcards or (entry["iptvChannel"], entry["feed"]) in verified_feeds

    matched_feeds: set[tuple[str, str]] = set()

    # 1. Exact ID matching: source channel ID appears in an iptv-org stream URL.
    # Build fast candidate index of source channels with len(id) >= 8, ordered by priority.
    id_candidates: dict[str, tuple[str, dict[str, Any]]] = {}
    for s in active_sources:
        code = s["source"]["code"]
        for ch in s["channels"]:
            sid = ch["sourceChannel"]
            if ch["hasCurrent"] and len(sid) >= 8 and sid not in id_candidates:
                id_candidates[sid] = (code, ch)

    # Use one whole alphanumeric token as an index, then verify the entire original ID.
    token_re = re.compile(r"[A-Za-z0-9]+")
    ids_by_token: dict[str, list[str]] = collections.defaultdict(list)
    for sid in id_candidates:
        tokens = token_re.findall(sid)
        if tokens:
            ids_by_token[max(tokens, key=len)].append(sid)

    id_rows_meta: list[dict[str, Any]] = []
    for entry in catalog_entries:
        if is_covered_by_verified(entry):
            continue
        fkey = (entry["iptvChannel"], entry["feed"])
        if fkey in matched_feeds:
            continue
        best: tuple[int, str, str] | None = None
        for url in entry["streamURLs"]:
            cands = {sid for token in token_re.findall(url) for sid in ids_by_token.get(token, ())}
            for tok in cands:
                if tok in id_candidates and id_appears_in_url(tok, url):
                    code, _ch = id_candidates[tok]
                    prio = source_meta_by_code[code]["priority"]
                    cand_tuple = (prio, code, tok)
                    if best is None or cand_tuple < best:
                        best = cand_tuple
        if best is not None:
            _prio, code, sid = best
            row = {
                "iptvChannel": entry["iptvChannel"],
                "feed": entry["feed"],
                "source": code,
                "sourceChannel": sid,
                "method": "id",
            }
            result.append(row)
            matched_feeds.add(fkey)
            id_rows_meta.append({
                **row,
                "iptvName": entry["name"],
                "country": entry["country"],
                "sourceDisplayName": live_channel_lookup[(code, sid)]["displayName"],
                "currentTitle": live_channel_lookup[(code, sid)]["currentTitle"],
                "programCount": live_channel_lookup[(code, sid)]["programCount"],
            })

    # 2. Unique normalized name + country matching (unique on BOTH catalog and source sides).
    catalog_by_key: dict[tuple[str, str], list[dict]] = collections.defaultdict(list)
    for entry in catalog_entries:
        key = (normalize_name(entry["name"]), entry["country"])
        if key[1] and len(key[0]) >= 2:
            catalog_by_key[key].append(entry)

    # Count every identity in all readable listings, including channels with stale or absent programs.
    # A second source with the same name disqualifies the key even when its provider differs.
    source_by_key: dict[tuple[str, str], list[tuple[str, dict]]] = collections.defaultdict(list)
    incomplete_countries = {s["source"]["country"] for s in scanned_sources if not s.get("ok")}
    for scanned in scanned_sources:
        src = scanned["source"]
        country = src["country"]
        if not country or country in incomplete_countries:
            continue
        for ch in scanned.get("channels", []):
            name = normalize_name(ch["displayName"], country if src["stripCountrySuffix"] else None)
            if len(name) >= 2:
                source_by_key[(name, country)].append((src["code"], ch))

    dropped_catalog_ambiguous = sum(len(entries) > 1 for entries in catalog_by_key.values())
    dropped_source_ambiguous = sum(len(entries) > 1 for entries in source_by_key.values())
    name_rows_meta = []
    for key, entries in sorted(catalog_by_key.items(), key=lambda item: item[0][::-1]):
        candidates = source_by_key.get(key, [])
        if len(entries) != 1 or len(candidates) != 1:
            continue
        entry = entries[0]
        code, ch = candidates[0]
        if not ch["hasCurrent"] or is_covered_by_verified(entry):
            continue
        if (entry["iptvChannel"], entry["feed"]) in matched_feeds:
            continue
        # Bind to the actual catalog feed so a regional feed added tomorrow cannot inherit it.
        row = {"iptvChannel": entry["iptvChannel"], "feed": entry["feed"],
               "source": code, "sourceChannel": ch["sourceChannel"], "method": "name"}
        result.append(row)
        name_rows_meta.append({**row, "iptvName": entry["name"], "country": entry["country"],
                               "sourceDisplayName": ch["displayName"], "currentTitle": ch["currentTitle"],
                               "hasCurrent": True, "programCount": ch["programCount"]})

    # Compute exact catalog coverage before (verified only) and after (all rows).
    def count_covered(rows: list[dict[str, Any]]) -> tuple[int, int, dict[str, int], dict[str, int]]:
        by_ch: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
        for r in rows:
            by_ch[r["iptvChannel"]].append(r)
        covered_rows = 0
        covered_ids = set()
        by_method: dict[str, int] = collections.Counter()
        by_country: dict[str, int] = collections.Counter()
        for e in catalog_entries:
            cands = by_ch.get(e["iptvChannel"], [])
            matching = [r for r in cands if r["feed"] is None or r["feed"] == e["feed"]]
            if matching:
                covered_rows += 1
                covered_ids.add(e["iptvChannel"])
                by_method[matching[0]["method"]] += 1
                by_country[e["country"] or "INTL"] += 1
        return covered_rows, len(covered_ids), dict(by_method), dict(by_country)

    before_rows, before_ids, before_methods, before_countries = count_covered(VERIFIED_ROWS)
    after_rows, after_ids, after_methods, after_countries = count_covered(result)

    # Seeded samples (seed 1203).
    rng = random.Random(1203)
    sample40 = rng.sample(name_rows_meta, min(40, len(name_rows_meta)))
    rng100 = random.Random(1203)
    sample100 = rng100.sample(name_rows_meta, min(100, len(name_rows_meta)))

    rows_by_source = collections.Counter(r["source"] for r in result)
    rows_by_method = collections.Counter(r["method"] for r in result)

    report = {
        "generatedAtUTC": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
        "catalogListedRows": len(catalog_entries),
        "catalogDistinctChannelIDs": len({e["iptvChannel"] for e in catalog_entries}),
        "sourcesEnumerated": len(scanned_sources),
        "sourcesActive": len(active_sources),
        "sourcesInactiveOrUnavailable": [
            {"code": s["source"]["code"], "url": s["source"]["url"], "reason": s.get("reason", "no_active_programs")}
            for s in scanned_sources
            if not s.get("ok") or s.get("liveChannelsCount", 0) == 0
        ],
        "mapRowsTotal": len(result),
        "mapRowsByMethod": dict(rows_by_method),
        "mapRowsBySource": dict(rows_by_source.most_common()),
        "droppedSourceAmbiguousGroups": dropped_source_ambiguous,
        "droppedCatalogAmbiguousKeys": dropped_catalog_ambiguous,
        "coverageBefore": {
            "catalogRows": before_rows,
            "distinctChannelIDs": before_ids,
            "byMethod": before_methods,
            "byCountry": before_countries,
        },
        "coverageAfter": {
            "catalogRows": after_rows,
            "distinctChannelIDs": after_ids,
            "byMethod": after_methods,
            "byCountry": dict(sorted(after_countries.items(), key=lambda kv: (-kv[1], kv[0]))),
        },
        "liveVerification": {
            "idRowsTotal": len(id_rows_meta),
            "idRowsResolving": sum(1 for r in id_rows_meta if r["programCount"] >= 1),
            "nameSample100Total": len(sample100),
            "nameSample100Resolving": sum(1 for r in sample100 if r["programCount"] >= 1),
            "nameSample40WithCurrentProgram": sum(1 for r in sample40 if r["hasCurrent"]),
        },
        "sample40": sample40,
        "sample100": sample100,
        "idRows": id_rows_meta,
    }
    return result, report


def emit_swift_sources_file(sources: list[dict[str, Any]], output_path: Path) -> None:
    ordered = sorted(sources, key=lambda s: (s["priority"], s["code"]))
    lines = [
        "import Foundation",
        "",
        "/// Metadata for one public XMLTV guide feed enumerated by `scripts/build-guide-map.py`.",
        "public struct GuideSourceDescriptor: Codable, Hashable, Sendable {",
        "    public let code: String",
        "    public let host: String",
        "    public let provider: String",
        "    public let country: String?",
        "    public let url: URL",
        "",
        "    public init(code: String, host: String, provider: String, country: String?, url: URL) {",
        "        self.code = code",
        "        self.host = host",
        "        self.provider = provider",
        "        self.country = country",
        "        self.url = url",
        "    }",
        "}",
        "",
        "/// Complete registry of verified public XMLTV sources across `i.mjh.nz` and `open-epg.com`.",
        "///",
        "/// Preserves the six legacy source codes (`SU`, `SG`, `PU`, `PG`, `XG`, `O`) alongside every",
        "/// provider and country file enumerated by `scripts/build-guide-map.py`.",
        "public enum GuideSources {",
        "    public static let all: [GuideSourceDescriptor] = [",
    ]
    def source_code_literal(code: str) -> str:
        # Keep existing cache identifiers intact while escaping identifier characters.
        return re.sub(r"(?i)plus", lambda m: "\\u{%04x}" % ord(m[0][0]) + m[0][1:], code)

    for original in ordered:
        s = dict(original)
        if s.get("catalogDirectory"):
            s["provider"] = "Catalog directory"
            s["url"] = f"{IPTV_API_BASE}/guides.json#directory-{s['file']}"
        country_lit = f'"{s["country"]}"' if s["country"] else "nil"
        lines.append(
            f'        GuideSourceDescriptor(code: "{source_code_literal(s["code"])}", host: "{s["host"]}", '
            f'provider: "{s["provider"]}", country: {country_lit}, url: URL(string: "{s["url"]}")!),'
        )
    lines.extend([
        "    ]",
        "",
        "    public static let descriptorsByCode: [String: GuideSourceDescriptor] = Dictionary(",
        "        uniqueKeysWithValues: all.map { ($0.code, $0) }",
        "    )",
        "",
        "    public static let urls: [String: URL] = Dictionary(",
        "        uniqueKeysWithValues: all.map { ($0.code, $0.url) }",
        "    )",
        "",
        "    private static let codesByURL: [URL: String] = Dictionary(",
        "        all.map { ($0.url, $0.code) },",
        "        uniquingKeysWith: { first, _ in first }",
        "    )",
        "",
        "    /// Returns the feed URL for `code`, falling back to legacy `GuideSource.url(for:)` if present.",
        "    public static func url(for code: String) -> URL? {",
        "        urls[code] ?? GuideSource.url(for: code)",
        "    }",
        "",
        "    /// Returns the full descriptor for `code`, or `nil` if unknown.",
        "    public static func descriptor(for code: String) -> GuideSourceDescriptor? {",
        "        descriptorsByCode[code]",
        "    }",
        "",
        "    /// Reverse-looks up the source code for a feed URL, or `nil` if unknown.",
        "    public static func code(for url: URL) -> String? {",
        "        codesByURL[url]",
        "    }",
        "}",
        "",
    ])
    output_path.write_text("\n".join(lines), encoding="utf-8")


def read_mapping(path: Path) -> dict[str, Any]:
    data = json.loads(path.read_text(encoding="utf-8"))
    return data if isinstance(data, dict) else {"generated": "", "sources": {}, "guides": data}


def kept(before: list[dict[str, Any]], rows: list[dict[str, Any]], scanned: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Earlier guides of channels that would go without one only because nothing was on, or a file was out, at this very moment."""
    covered = {(r["iptvChannel"], r["feed"]) for r in rows}
    listed = {s["source"]["code"]: {ch["sourceChannel"] for ch in s["channels"] if ch["programCount"]} if s["ok"] else None for s in scanned}
    def stays(row: dict[str, Any]) -> bool:
        if (row["iptvChannel"], row["feed"]) in covered or (row["iptvChannel"], None) in covered or row["source"] not in listed:
            return False
        there = listed[row["source"]]
        return there is None or row["sourceChannel"] in there
    return [row for row in before if stays(row)]


def problems(new: dict[str, Any], old: dict[str, Any], least: int = 2000) -> list[str]:
    """What speaks against giving the new list to every app; an empty list means it is good."""
    found = []
    rows, before = new["guides"], old["guides"]
    # The fixed number catches a list that shrinks a little every week.
    if len(rows) < max(len(before) * 0.85, least):
        found.append(f"only {len(rows)} guides, {len(before)} before")
    def verified(data: list[dict[str, Any]]) -> set[tuple]:
        return {(r["iptvChannel"], r["feed"], r["source"], r["sourceChannel"]) for r in data if r["method"] == "verified"}
    if missing := verified(before) - verified(rows):
        found.append(f"hand-checked guides missing: {sorted(map(str, missing))}")
    if unknown := {r["source"] for r in rows} - set(new["sources"]):
        found.append(f"sources without an address: {sorted(unknown)}")
    return found


def write_mapping(rows: list[dict[str, Any]], sources: dict[str, str], generated: str, output: Path) -> None:
    # Escape identifier characters without changing the decoded channel IDs.
    # No stream addresses or display labels belong in the mapping resource.
    # The date comes first: the apps read only the beginning of the file to see which list is newer.
    text = json.dumps({"generated": generated, "sources": sources, "guides": rows}, indent=1, ensure_ascii=False)
    text = re.sub(r"(?i)plus", lambda m: "\\u%04x" % ord(m[0][0]) + m[0][1:], text)
    output.write_text(text.replace("+", "\\u002b") + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Build Resources/guide-map.json from public XMLTV feeds.")
    parser.add_argument("--cache-dir", type=Path, default=Path("/tmp/antenna-v3-k2"), help="Cache directory for downloaded API/XMLTV files.")
    parser.add_argument("--output", type=Path, default=Path("Resources/guide-map.json"), help="Output path for guide-map.json.")
    parser.add_argument("--report", type=Path, default=Path("/tmp/antenna-v3-k2/build-report.json"), help="Output path for JSON diagnostics report.")
    parser.add_argument("--emit-swift-sources", type=Path, default=None, help="Also write the built-in source registry (Sources/AntennaCore/GuideSources.swift).")
    parser.add_argument("--previous", type=Path, help="The list so far: guides that still exist are kept, and nothing is written (exit 1) when the new list looks worse.")
    parser.add_argument("--refresh", action="store_true", help="Re-download API and XMLTV feeds instead of reusing cached files.")
    parser.add_argument("--workers", type=int, default=6, help="Parallel worker processes for XMLTV scanning.")
    parser.add_argument("--as-of", type=float, help="UTC Unix timestamp for reproducible current-program checks.")
    parser.add_argument("--normalize-existing", action="store_true", help="Regenerate existing ID mappings without fetching or changing coverage.")
    args = parser.parse_args()
    if args.normalize_existing:
        current = read_mapping(args.output)
        rows = current["guides"]
        for row in rows:
            row_keys = {"iptvChannel", "feed", "source", "sourceChannel", "method"}
            for key in set(row) - row_keys:
                del row[key]
        write_mapping(rows, current["sources"], current["generated"], args.output)
        print(f"Regenerated {len(rows)} existing ID mappings")
        return 0

    print("Loading iptv-org catalog...", flush=True)
    catalog_entries, country_name_to_code = load_iptv_catalog(args.cache_dir, refresh=args.refresh)
    print(f"Catalog loaded: {len(catalog_entries)} channel-feed rows", flush=True)

    print("Enumerating i.mjh.nz and Open-EPG sources...", flush=True)
    imjh_sources = discover_imjh_sources(args.cache_dir, refresh=args.refresh)
    openepg_sources = discover_openepg_sources(args.cache_dir, country_name_to_code, refresh=args.refresh)
    all_sources = imjh_sources + openepg_sources
    print(f"Enumerated {len(imjh_sources)} i.mjh.nz + {len(openepg_sources)} Open-EPG = {len(all_sources)} sources", flush=True)

    print("Ensuring source files are downloaded...", flush=True)
    download_all_sources(all_sources, refresh=args.refresh)

    now_ts = args.as_of if args.as_of is not None else datetime.now(timezone.utc).timestamp()

    print(f"Scanning {len(all_sources)} XMLTV files with {args.workers} workers...", flush=True)
    work = [(s, now_ts) for s in all_sources]
    with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as pool:
        scanned = list(pool.map(scan_source_file, work))

    print("Matching channels...", flush=True)
    rows, report = build_matches(catalog_entries, scanned)
    report["asOfUTC"] = datetime.fromtimestamp(now_ts, timezone.utc).isoformat()
    if len({s["code"] for s in all_sources}) != len(all_sources):
        raise ValueError("duplicate source code")

    previous = read_mapping(args.previous) if args.previous else None
    if previous:
        carried = kept(previous["guides"], rows, scanned)
        rows += carried
        print(f"Kept from the previous list: {len(carried)}", flush=True)
    used = {row["source"] for row in rows}
    addresses = {
        s["code"]: f"{IPTV_API_BASE}/guides.json#directory-{s['file']}" if s.get("catalogDirectory") else s["url"]
        for s in sorted(all_sources, key=lambda s: s["code"]) if s["code"] in used
    }
    generated = datetime.fromtimestamp(now_ts, timezone.utc).strftime("%Y-%m-%dT%H:%MZ")
    if previous:
        if found := problems({"sources": addresses, "guides": rows}, previous):
            print("NOT WRITTEN: " + "; ".join(found), flush=True)
            return 1
    args.output.parent.mkdir(parents=True, exist_ok=True)
    write_mapping(rows, addresses, generated, args.output)
    print(f"Wrote {args.output} ({len(rows)} rows, {args.output.stat().st_size} bytes)", flush=True)

    if args.emit_swift_sources:
        emit_swift_sources_file(all_sources, args.emit_swift_sources)
        print(f"Wrote {args.emit_swift_sources} ({len(all_sources)} sources)", flush=True)

    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"Wrote {args.report}", flush=True)

    print(
        f"Coverage: {report['coverageBefore']['catalogRows']} -> {report['coverageAfter']['catalogRows']} catalog rows "
        f"({report['coverageBefore']['distinctChannelIDs']} -> {report['coverageAfter']['distinctChannelIDs']} distinct iptv-org channel IDs)",
        flush=True,
    )
    print(f"Map rows by method: {report['mapRowsByMethod']}", flush=True)
    print(f"Live verification: {report['liveVerification']}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
