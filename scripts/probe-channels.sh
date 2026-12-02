#!/bin/zsh
# Probes the fixed channel list against live iptv-org data using ffprobe and writes docs/channel-report.md.
set -euo pipefail

root=${0:A:h:h}
cd "$root"

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/antenna-probe-XXXXXX")
trap 'rm -rf "$tmp_dir"' EXIT INT TERM

curl -fsSL --max-time 60 "https://iptv-org.github.io/api/channels.json" -o "$tmp_dir/channels.json" &
p1=$!
curl -fsSL --max-time 60 "https://iptv-org.github.io/api/feeds.json" -o "$tmp_dir/feeds.json" &
p2=$!
curl -fsSL --max-time 60 "https://iptv-org.github.io/api/streams.json" -o "$tmp_dir/streams.json" &
p3=$!
wait $p1
wait $p2
wait $p3

python3 -I - "$root" "$tmp_dir" "./scripts/probe-channels.sh" <<'PY'
import concurrent.futures
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.parse

root = sys.argv[1]
tmp_dir = sys.argv[2]
exact_cmd = sys.argv[3]

FFPROBE = shutil.which("ffprobe") or "/opt/homebrew/bin/ffprobe"
TIMEOUT_SECS = 15
MAX_WORKERS = 6


def detect_mpv_available():
    if os.environ.get("ANTENNA_NO_MPV") == "1" or os.environ.get("ANTENNA_MPV") != "1":
        return False
    pkg_config = shutil.which("pkg-config")
    if pkg_config:
        if subprocess.run([pkg_config, "--exists", "mpv"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            return True
    brew = shutil.which("brew")
    if brew:
        proc = subprocess.run([brew, "--prefix"], capture_output=True, text=True)
        if proc.returncode == 0:
            prefix = proc.stdout.strip()
            if prefix and os.path.isfile(os.path.join(prefix, "lib", "libmpv.dylib")):
                return True
    return os.path.isfile("/opt/homebrew/lib/libmpv.dylib") or os.path.isfile("/usr/local/lib/libmpv.dylib")


MPV_AVAILABLE = detect_mpv_available()


def load_json(path):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def is_bare_ip_host(hostname):
    if not hostname:
        return False
    host = hostname.strip("[]")
    if ":" in host:
        return True
    parts = host.split(".")
    if len(parts) != 4:
        return False
    for part in parts:
        if not part or not part.isdigit() or int(part) > 255:
            return False
    return True


def is_listable_stream_url(url_str):
    try:
        parts = urllib.parse.urlsplit(url_str)
    except ValueError:
        return False
    scheme = (parts.scheme or "").lower()
    if scheme not in ("http", "https"):
        return False
    if not parts.hostname:
        return False
    if not MPV_AVAILABLE and not (parts.path or "").lower().endswith(".m3u8"):
        return False
    if is_bare_ip_host(parts.hostname):
        return False
    return True


def quality_lines(quality):
    if not quality:
        return 0
    m = re.match(r"(\d+)", str(quality).strip())
    return int(m.group(1)) if m else 0


def load_seed_channels():
    seed_path = os.path.join(root, "Sources", "AntennaCore", "Seed.swift")
    with open(seed_path, "r", encoding="utf-8") as f:
        src = f.read()

    m_4k = re.search(r'public static let plus4K\s*=\s*"([^"]+)"', src)
    m_h264 = re.search(r'public static let plusH264\s*=\s*"([^"]+)"', src)
    plus_4k = m_4k.group(1) if m_4k else "https://d8975dc3.wurl.com/master/f36d25e7e52f1ba8d7e56eb859c636563214f541/U2Ftc3VuZy1nYl9CbG9vbWJlcmdUVlBsdXNfSExT/playlist.m3u8"
    plus_h264 = m_h264.group(1) if m_h264 else "https://www.bloomberg.com/media-manifest/streams/phoenix-us.m3u8"

    def find_url(slug, fallback):
        m = re.search(rf'"(https://[^"]*/{slug}\.m3u8)"', src)
        return m.group(1) if m else fallback

    return [
        {
            "name": "Bloomberg TV+",
            "iptv_id": "BloombergTV.us",
            "feed": "Plus",
            "is_seed": True,
            "streams": [
                {"url": plus_4k, "user_agent": None, "referrer": None, "quality": "2160p", "labels": []},
                {"url": plus_h264, "user_agent": None, "referrer": None, "quality": "1080p", "labels": []},
            ] if MPV_AVAILABLE else [
                {"url": plus_h264, "user_agent": None, "referrer": None, "quality": "1080p", "labels": []},
                {"url": plus_4k, "user_agent": None, "referrer": None, "quality": "2160p", "labels": []},
            ],
        },
        {
            "name": "Bloomberg TV US",
            "iptv_id": "BloombergTV.us",
            "feed": "US",
            "is_seed": True,
            "streams": [
                {"url": find_url("us", "https://www.bloomberg.com/media-manifest/streams/us.m3u8"), "user_agent": None, "referrer": None, "quality": "720p", "labels": []},
            ],
        },
        {
            "name": "Bloomberg TV Asia",
            "iptv_id": "BloombergTV.us",
            "feed": "Asia",
            "is_seed": True,
            "streams": [
                {"url": find_url("asia", "https://www.bloomberg.com/media-manifest/streams/asia.m3u8"), "user_agent": None, "referrer": None, "quality": None, "labels": []},
            ],
        },
        {
            "name": "Bloomberg TV Europe",
            "iptv_id": "BloombergTV.us",
            "feed": "Europe",
            "is_seed": True,
            "streams": [
                {"url": find_url("eu", "https://www.bloomberg.com/media-manifest/streams/eu.m3u8"), "user_agent": None, "referrer": None, "quality": None, "labels": []},
            ],
        },
        {
            "name": "Bloomberg TV Australia",
            "iptv_id": "BloombergTV.us",
            "feed": "Australia",
            "is_seed": True,
            "streams": [
                {"url": find_url("aus", "https://www.bloomberg.com/media-manifest/streams/aus.m3u8"), "user_agent": None, "referrer": None, "quality": None, "labels": []},
            ],
        },
        {
            "name": "Bloomberg Originals",
            "iptv_id": "BloombergOriginals.us",
            "feed": "US",
            "is_seed": True,
            "streams": [
                {"url": find_url("qt", "https://www.bloomberg.com/media-manifest/streams/qt.m3u8"), "user_agent": None, "referrer": None, "quality": "1080p", "labels": []},
            ],
        },
    ]


def build_catalog(channels_data, feeds_data, streams_data):
    station_map = {}
    for st in channels_data:
        cid = st.get("id")
        if cid and cid not in station_map:
            station_map[cid] = st

    feeds_by_station = {}
    for fd in feeds_data:
        cid = fd.get("channel")
        if cid:
            feeds_by_station.setdefault(cid, []).append(fd)

    groups = {}
    for row in streams_data:
        url = row.get("url")
        if not url or not is_listable_stream_url(url):
            continue
        cid = row.get("channel")
        if not cid:
            continue
        station = station_map.get(cid)
        if not station or station.get("closed") is not None:
            continue
        feed_list = feeds_by_station.get(cid, [])
        main_feed = next((f["id"] for f in feed_list if f.get("is_main") is True), "main")
        feed_id = row.get("feed") or main_feed
        groups.setdefault((cid, feed_id), []).append(row)

    listed_counts = {}
    for cid, _ in groups.keys():
        listed_counts[cid] = listed_counts.get(cid, 0) + 1

    catalog_rows = []
    for (cid, feed_id), sources in groups.items():
        station = station_map[cid]
        feed_list = feeds_by_station.get(cid, [])
        main_feed = next((f["id"] for f in feed_list if f.get("is_main") is True), "main")
        feed_obj = next((f for f in feed_list if f.get("id") == feed_id), None)
        station_name = station.get("name") or cid
        titles = [s["title"] for s in sources if s.get("title")]

        if feed_id == main_feed or listed_counts.get(cid, 0) == 1:
            name = station_name
        elif len(titles) == len(sources) and titles and all(t == titles[0] for t in titles):
            name = titles[0]
        else:
            name = station_name + " " + ((feed_obj.get("name") if feed_obj else None) or feed_id)

        seen_urls = set()
        deduped = []
        for idx, s in enumerate(sources):
            if s["url"] not in seen_urls:
                seen_urls.add(s["url"])
                deduped.append((idx, s))
        deduped.sort(key=lambda item: (-quality_lines(item[1].get("quality")), item[0]))
        ordered = [item[1] for item in deduped]

        catalog_rows.append({
            "id": f"{cid}@{feed_id}",
            "iptv_id": cid,
            "feed": feed_id,
            "is_main": feed_id == main_feed,
            "name": name,
            "streams": ordered,
        })

    catalog_rows.sort(key=lambda r: r["name"].lower())
    return station_map, groups, catalog_rows


def load_guide_lookup():
    guide_map_path = os.path.join(root, "Resources", "guide-map.json")
    rows = load_json(guide_map_path)

    def lookup(iptv_id, feeds):
        codes = list(dict.fromkeys(row["source"] for row in rows if row["iptvChannel"] == iptv_id
                                   and (row.get("feed") is None or row["feed"] in feeds)))
        if not codes:
            return "no"
        suffix = f",+{len(codes) - 4}" if len(codes) > 4 else ""
        return f"yes ({','.join(codes[:4])}{suffix})"

    return lookup


def clean_error(stderr_text, returncode):
    if returncode in (142, -14):
        return "timeout (15s)"
    lines = [ln.strip() for ln in (stderr_text or "").splitlines() if ln.strip()]
    if not lines:
        return f"ffprobe exit {returncode}"
    # Pick last informative line
    msg = lines[-1]
    msg = re.sub(r"^\[[^\]]+\]\s*", "", msg)
    msg = re.sub(r"https?://\S+", "[URL]", msg)
    msg = re.sub(r"\s+", " ", msg).strip()
    if len(msg) > 60:
        msg = msg[:57].rstrip() + "..."
    return msg


def probe_stream(stream_key):
    url, ua, ref = stream_key
    cmd = [
        "perl", "-e", "alarm shift; exec @ARGV", str(TIMEOUT_SECS),
        FFPROBE,
        "-v", "error",
        "-rw_timeout", "15000000",
        "-threads", "1",
        "-select_streams", "v",
        "-read_intervals", "%+#48",
        "-show_frames",
        "-show_entries", "frame=width,height:format=format_name",
        "-of", "json",
    ]
    if ua:
        cmd.extend(["-user_agent", ua])
    if ref:
        cmd.extend(["-headers", f"Referer: {ref}\r\n"])
    cmd.append(url)

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode == 0:
        try:
            payload = json.loads(proc.stdout or "{}")
            if payload.get("format", {}).get("format_name"):
                frames = [(frame["width"], frame["height"]) for frame in payload.get("frames", [])
                          if frame.get("width", 0) > 0 and frame.get("height", 0) > 0]
                width, height = max(frames, key=lambda size: size[0] * size[1], default=(0, 0))
                return {
                    "answered": True,
                    "decodes_video": bool(frames),
                    "best_w": width,
                    "best_h": height,
                    "error": None if frames else "no decoded video frame",
                }
        except json.JSONDecodeError:
            pass
    return {
        "answered": False,
        "decodes_video": False,
        "best_w": 0,
        "best_h": 0,
        "error": clean_error(proc.stderr, proc.returncode),
    }


channels_data = load_json(os.path.join(tmp_dir, "channels.json"))
feeds_data = load_json(os.path.join(tmp_dir, "feeds.json"))
streams_data = load_json(os.path.join(tmp_dir, "streams.json"))

station_map, groups, catalog_rows = build_catalog(channels_data, feeds_data, streams_data)
guide_lookup = load_guide_lookup()

target_list = []

# 1. The 6 seed channels
seeds = load_seed_channels()
def normalized_seed_url(url):
    parts = urllib.parse.urlsplit(url)
    host = (parts.hostname or "").lower().removeprefix("www.")
    return urllib.parse.urlunsplit((parts.scheme, host, parts.path, parts.query, parts.fragment))
seed_urls = {normalized_seed_url(s["url"]) for seed in seeds for s in seed["streams"]}
for seed in seeds:
    matching = next((r for r in catalog_rows if r["iptv_id"] == seed["iptv_id"] and r["feed"] == seed["feed"]), None)
    seen = set(seed_urls)
    merged_streams = list(seed["streams"])
    if matching:
        for stream in matching["streams"]:
            normalized = normalized_seed_url(stream["url"])
            if normalized not in seen:
                seen.add(normalized)
                merged_streams.append(stream)
    in_cat = (seed["iptv_id"], seed["feed"]) in groups
    target_list.append({
        "name": seed["name"],
        "iptv_id": seed["iptv_id"],
        "feed_display": seed["feed"],
        "guide_feed": seed["feed"],
        "in_catalog": in_cat,
        "streams": merged_streams,
        "is_seed": True,
    })

# 2. Every catalog channel whose name starts with "CNN"
for row in catalog_rows:
    if row["name"].startswith("CNN"):
        target_list.append({
            "name": row["name"],
            "iptv_id": row["iptv_id"],
            "feed_display": row["feed"],
            "guide_feed": row["feed"],
            "in_catalog": True,
            "streams": row["streams"],
            "is_seed": False,
        })

# 3. Fixed named channels
named_specs = [
    ("BBC News", "BBCNews.uk", None),
    ("Sky News", "SkyNews.uk", None),
    ("CNBC", "CNBC.us", None),
    ("NBC News NOW", "NBCNewsNOW.us", None),
    ("ABC News Live", "ABCNewsLive.us", None),
    ("CBS News 24/7", "CBSNews247.us", None),
    ("Fox News", "FoxNewsChannel.us", None),
    ("Al Jazeera English", "AlJazeera.qa", "English"),
    ("France 24 English", "France24.fr", "English"),
    ("DW English", "DW.de", "English"),
    ("NHK World-Japan", "NHKWorldJapan.jp", None),
    ("Euronews English", "EuronewsEnglish.fr", None),
    ("Reuters TV", "ReutersTV.us", None),
]

for display_name, cid, pinned_feed in named_specs:
    if pinned_feed is not None:
        matched_streams = groups.get((cid, pinned_feed), [])
        in_cat = len(matched_streams) > 0
        # Deduplicate & sort as in CatalogBuilder
        seen = set()
        deduped = []
        for idx, s in enumerate(matched_streams):
            if s["url"] not in seen:
                seen.add(s["url"])
                deduped.append((idx, s))
        deduped.sort(key=lambda item: (-quality_lines(item[1].get("quality")), item[0]))
        streams_list = [item[1] for item in deduped]
        feed_display = pinned_feed
        guide_feed = pinned_feed
    else:
        matching_rows = [r for r in catalog_rows if r["iptv_id"] == cid]
        matching_rows.sort(key=lambda r: (0 if r["is_main"] else 1, r["feed"]))
        seen = set()
        deduped = []
        idx = 0
        for r in matching_rows:
            for s in r["streams"]:
                if s["url"] not in seen:
                    seen.add(s["url"])
                    deduped.append((idx, s))
                    idx += 1
        deduped.sort(key=lambda item: (-quality_lines(item[1].get("quality")), item[0]))
        streams_list = [item[1] for item in deduped]
        in_cat = len(streams_list) > 0
        if len(matching_rows) == 1:
            feed_display = matching_rows[0]["feed"]
            guide_feed = matching_rows[0]["feed"]
        elif len(matching_rows) > 1:
            feed_display = "any"
            guide_feed = None
        else:
            feed_display = "—"
            guide_feed = None

    target_list.append({
        "name": display_name,
        "iptv_id": cid,
        "feed_display": feed_display,
        "guide_feed": guide_feed,
        "in_catalog": in_cat,
        "streams": streams_list,
        "is_seed": False,
    })

# Collect unique stream probe jobs
unique_keys = []
seen_keys = set()
for ch in target_list:
    for s in ch["streams"]:
        key = (s["url"], s.get("user_agent") or None, s.get("referrer") or None)
        if key not in seen_keys:
            seen_keys.add(key)
            unique_keys.append(key)

print(f"Probing {len(unique_keys)} unique streams across {len(target_list)} channels...", file=sys.stderr)
results_by_key = {}
with concurrent.futures.ThreadPoolExecutor(max_workers=MAX_WORKERS) as pool:
    future_map = {pool.submit(probe_stream, k): k for k in unique_keys}
    for completed, fut in enumerate(concurrent.futures.as_completed(future_map), 1):
        k = future_map[fut]
        results_by_key[k] = fut.result()
        result = results_by_key[k]
        status = "video" if result["decodes_video"] else (result["error"] or "no video")
        print(f"Probe {completed}/{len(unique_keys)}: {urllib.parse.urlsplit(k[0]).hostname} — {status}", flush=True)

rows_out = []
in_catalog_count = 0
playing_count = 0
playing_names = []

for ch in target_list:
    if ch["in_catalog"]:
        in_catalog_count += 1
    listed = len(ch["streams"])
    answering = 0
    decodes_any = False
    best_w, best_h = 0, 0
    labels = []
    errors = []

    for s in ch["streams"]:
        for lbl in (s.get("labels") or []):
            if lbl not in labels:
                labels.append(lbl)
        key = (s["url"], s.get("user_agent") or None, s.get("referrer") or None)
        res = results_by_key[key]
        if res["answered"]:
            answering += 1
        if res["decodes_video"]:
            decodes_any = True
            if res["best_w"] * res["best_h"] > best_w * best_h:
                best_w, best_h = res["best_w"], res["best_h"]
        if res["error"] and res["error"] not in errors:
            errors.append(res["error"])

    if answering > 0 and decodes_any:
        playing_count += 1
        playing_names.append(ch["name"])

    best_res = f"{best_w}x{best_h}" if (best_w > 0 and best_h > 0) else "—"
    feeds = [ch["guide_feed"]] if ch["feed_display"] != "any" else [
        feed for station_id, feed in groups if station_id == ch["iptv_id"]
    ]
    guide_val = guide_lookup(ch["iptv_id"], feeds)

    notes = []
    if not ch["in_catalog"] and listed == 0:
        notes.append("Not in catalog (0 listable streams)")
    else:
        if labels:
            notes.append(", ".join(labels))
        if not decodes_any and errors:
            notes.append(errors[0])
        elif answering < listed:
            # All-good primary vs partial fallback errors
            notes.append(f"{listed - answering}/{listed} could not be opened")

    note_str = "; ".join(notes) if notes else "—"
    note_str = note_str.replace("|", "/")

    rows_out.append({
        "channel": ch["name"],
        "iptv_feed": f"{ch['iptv_id']} / {ch['feed_display']}",
        "in_catalog": "yes" if ch["in_catalog"] else "no",
        "listed": str(listed),
        "answering": str(answering),
        "decodes": "yes" if decodes_any else "no",
        "best_res": best_res,
        "guide": guide_val,
        "note": note_str,
    })

now_utc = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")


total_channels = len(target_list)
bloomberg_playing = [n for n in playing_names if n.startswith("Bloomberg")]
cnn_playing = [n for n in playing_names if n.startswith("CNN")]
other_playing = [n for n in playing_names if not n.startswith("Bloomberg") and not n.startswith("CNN")]

def fmt_list(items):
    if not items:
        return "none"
    if len(items) == 1:
        return items[0]
    return ", ".join(items[:-1]) + ", and " + items[-1]

summary = (
    f"Of the {total_channels} channels in the fixed list, {in_catalog_count} are in the iptv-org catalog "
    f"under Antenna's listing rules, and {playing_count} have at least one stream that answers and decodes video "
    f"within the 15-second ffprobe timeout. Resolution is the largest frame decoded in the sample. "
    f"Playable Bloomberg channels: {fmt_list(bloomberg_playing)}. "
    f"Playable CNN channels: {fmt_list(cnn_playing)}. "
    f"Other playable news channels: {fmt_list(other_playing)}."
)

lines = [
    "# Channel Playability and Coverage Report",
    "",
    f"- **Run date/time:** {now_utc}",
    f"- **Command:** `{exact_cmd}`",
    f"- **Listing mode:** {'HLS + non-HLS (ANTENNA_MPV=1, libmpv detected)' if MPV_AVAILABLE else 'HLS only (default AVPlayer build)'}",
    "",
    summary,
    "",
    "| Channel | iptv id / feed | In catalog | Streams listed | Streams answering | Decodes video | Best resolution | Guide | Note |",
    "|---|---|---|---:|---:|---|---|---|---|",
]

for r in rows_out:
    lines.append(
        f"| {r['channel']} | {r['iptv_feed']} | {r['in_catalog']} | {r['listed']} | "
        f"{r['answering']} | {r['decodes']} | {r['best_res']} | {r['guide']} | {r['note']} |"
    )

lines.extend(["", "## Individual streams", "",
              "Streams appear in listing order within each channel. A response counts when ffprobe opens the media container. "
              "Each sample reads up to 48 video packets. A timeout can also reflect startup latency.", "",
              "| Channel | Stream | Host | Opened | Decoded frame | Result |",
              "|---|---:|---|---|---|---|"])
for ch in target_list:
    for index, stream in enumerate(ch["streams"], 1):
        res = results_by_key[(stream["url"], stream.get("user_agent") or None, stream.get("referrer") or None)]
        host = urllib.parse.urlsplit(stream["url"]).hostname
        size = f"{res['best_w']}x{res['best_h']}" if res["decodes_video"] else "—"
        result = (res["error"] or "decoded").replace("|", "/")
        lines.append(f"| {ch['name']} | {index} | {host} | {'yes' if res['answered'] else 'no'} | {size} | {result} |")
lines.append("")

report_path = os.path.join(root, "docs", "channel-report.md")
with open(report_path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines))

print(f"Wrote {report_path} ({total_channels} rows, {playing_count} playable).", file=sys.stderr)
PY
