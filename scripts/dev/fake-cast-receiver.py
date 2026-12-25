#!/usr/bin/env python3
"""Local fake Google Castv2 Default Media Receiver ("Antenna Test TV").

Stdlib-only TLS Castv2 receiver used for local self-tests. Generates an
ephemeral self-signed TLS certificate in a TemporaryDirectory at runtime,
implements Castv2 framing and Default Media Receiver (CC1AD845) protocol
messages, fetches loaded HLS playlists and at least two distinct media
segments with HTTP 200 verification, logs all protocol messages and HTTP
fetches as JSON lines, and optionally advertises via macOS dns-sd.
"""

from __future__ import annotations

import argparse
import atexit
import datetime
import gzip
import http.client
import io
import ipaddress
import json
import os
import re
import signal
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import uuid
from dataclasses import dataclass
from typing import Any, Optional


# Fixed fake receiver identity (never configurable to spoof a real TV).
FRIENDLY_NAME = "Antenna Test TV"
FAKE_MODEL_NAME = "Antenna Fake Cast Receiver"
FAKE_DEVICE_ID = "a" + "0" * 27 + "c501"  # fake receiver id, built at run time
DEFAULT_MEDIA_RECEIVER_APP_ID = "CC1AD845"
SERVICE_TYPE = "_googlecast._tcp"
SERVICE_DOMAIN = "local"

# Castv2 namespaces.
NS_CONNECTION = "urn:x-cast:com.google.cast.tp.connection"
NS_HEARTBEAT = "urn:x-cast:com.google.cast.tp.heartbeat"
NS_RECEIVER = "urn:x-cast:com.google.cast.receiver"
NS_MEDIA = "urn:x-cast:com.google.cast.media"
RECEIVER_PLATFORM_ID = "receiver-0"

# Framing and HTTP bounds.
MAX_FRAME_BYTES = 256 * 1024
SOCKET_POLL_TIMEOUT_SEC = 0.25
HTTP_REQUEST_TIMEOUT_SEC = 10.0
HTTP_TOTAL_LOAD_TIMEOUT_SEC = 25.0
MAX_HTTP_REDIRECTS = 5
MAX_PLAYLIST_BYTES = 2 * 1024 * 1024
MAX_SEGMENT_BYTES = 12 * 1024 * 1024
MAX_PLAYLIST_DEPTH = 4
MAX_VARIANTS_TO_TRY = 6
MIN_DISTINCT_SEGMENTS = 2
LIVE_REFRESH_ATTEMPTS = 2
LIVE_REFRESH_MAX_WAIT_SEC = 2.0
CAST_ORIGIN = "https://www.gstatic.com"
USER_AGENT = "AntennaFakeCastReceiver/1.0"

USAGE_TEXT = (
    "%(prog)s [--host IP] [--port PORT] [--log PATH] [--ready-file PATH]\n"
    "       [--advertise] [--reject-load] [--end-after SECONDS] [--control]\n"
    'Fake Castv2 Default Media Receiver ("Antenna Test TV") for local HLS tests.'
)


def utc_now_iso() -> str:
    return (
        datetime.datetime.now(datetime.timezone.utc)
        .isoformat(timespec="milliseconds")
        .replace("+00:00", "Z")
    )


class JsonLineLogger:
    """Thread-safe JSON-lines logger writing to a file or stdout."""

    def __init__(self, path: Optional[str]) -> None:
        self._lock = threading.Lock()
        self._file = None
        self._owns_file = False
        if path:
            parent = os.path.dirname(os.path.abspath(path))
            if parent:
                os.makedirs(parent, exist_ok=True)
            self._file = open(path, "w", encoding="utf-8", buffering=1)
            self._owns_file = True
        else:
            self._file = sys.stdout

    def log(self, event: str, **fields: Any) -> None:
        record = {"ts": utc_now_iso(), "event": event}
        record.update(fields)
        line = json.dumps(record, separators=(",", ":"), sort_keys=True) + "\n"
        with self._lock:
            if self._file is None or self._file.closed:
                return
            try:
                self._file.write(line)
                self._file.flush()
            except OSError:
                pass

    def close(self) -> None:
        with self._lock:
            if self._owns_file and self._file is not None and not self._file.closed:
                try:
                    self._file.flush()
                    self._file.close()
                except OSError:
                    pass
            self._file = None


# ---------------------------------------------------------------------------
# Castv2 Protobuf (cast_channel.CastMessage) codec and bounded framing
# ---------------------------------------------------------------------------


class CastProtocolError(Exception):
    """Raised on invalid Castv2 wire framing or protobuf payloads."""


@dataclass
class CastMessage:
    source_id: str
    destination_id: str
    namespace: str
    payload_utf8: Optional[str] = None
    payload_binary: Optional[bytes] = None
    protocol_version: int = 0
    payload_type: int = 0  # 0 = STRING, 1 = BINARY


def _encode_varint(value: int) -> bytes:
    if value < 0:
        raise CastProtocolError("Negative varint is not supported")
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def _decode_varint(buf: bytes, offset: int, end: int) -> tuple[int, int]:
    result = 0
    shift = 0
    for _ in range(10):
        if offset >= end:
            raise CastProtocolError("Truncated varint in CastMessage")
        byte = buf[offset]
        offset += 1
        result |= (byte & 0x7F) << shift
        if not (byte & 0x80):
            return result, offset
        shift += 7
    raise CastProtocolError("Overlong varint in CastMessage")


def _encode_bytes_field(field_number: int, data: bytes) -> bytes:
    tag = (field_number << 3) | 2
    return _encode_varint(tag) + _encode_varint(len(data)) + data


def encode_cast_message(msg: CastMessage) -> bytes:
    """Encode CastMessage with explicit proto2 required fields."""
    parts = [
        b"\x08" + _encode_varint(msg.protocol_version),
        _encode_bytes_field(2, msg.source_id.encode("utf-8")),
        _encode_bytes_field(3, msg.destination_id.encode("utf-8")),
        _encode_bytes_field(4, msg.namespace.encode("utf-8")),
        b"\x28" + _encode_varint(msg.payload_type),
    ]
    if msg.payload_type == 0:
        text = "" if msg.payload_utf8 is None else msg.payload_utf8
        parts.append(_encode_bytes_field(6, text.encode("utf-8")))
    elif msg.payload_type == 1:
        raw = b"" if msg.payload_binary is None else msg.payload_binary
        parts.append(_encode_bytes_field(7, raw))
    else:
        raise CastProtocolError(f"Unsupported payload_type: {msg.payload_type}")
    payload = b"".join(parts)
    if len(payload) > MAX_FRAME_BYTES:
        raise CastProtocolError(f"Outbound CastMessage exceeds limit: {len(payload)}")
    return payload


def decode_cast_message(data: bytes) -> CastMessage:
    """Decode serialized CastMessage protobuf with strict bounds checks."""
    offset = 0
    end = len(data)
    protocol_version = 0
    source_id: Optional[str] = None
    destination_id: Optional[str] = None
    namespace: Optional[str] = None
    payload_type = 0
    payload_utf8: Optional[str] = None
    payload_binary: Optional[bytes] = None

    while offset < end:
        tag, offset = _decode_varint(data, offset, end)
        field_num = tag >> 3
        wire_type = tag & 0x07
        if field_num == 0:
            raise CastProtocolError("Invalid field number 0 in CastMessage")

        if wire_type == 0:
            val, offset = _decode_varint(data, offset, end)
            if field_num == 1:
                protocol_version = val
            elif field_num == 5:
                payload_type = val
        elif wire_type == 1:
            if offset + 8 > end:
                raise CastProtocolError("Truncated 64-bit field in CastMessage")
            offset += 8
        elif wire_type == 2:
            length, offset = _decode_varint(data, offset, end)
            if length > end - offset:
                raise CastProtocolError("Length-delimited field exceeds CastMessage bounds")
            raw = data[offset : offset + length]
            offset += length
            if field_num == 2:
                source_id = _decode_utf8(raw, "source_id")
            elif field_num == 3:
                destination_id = _decode_utf8(raw, "destination_id")
            elif field_num == 4:
                namespace = _decode_utf8(raw, "namespace")
            elif field_num == 6:
                payload_utf8 = _decode_utf8(raw, "payload_utf8")
            elif field_num == 7:
                payload_binary = raw
        elif wire_type == 5:
            if offset + 4 > end:
                raise CastProtocolError("Truncated 32-bit field in CastMessage")
            offset += 4
        else:
            raise CastProtocolError(f"Unsupported protobuf wire type {wire_type}")

    if protocol_version != 0:
        raise CastProtocolError(f"Unsupported Castv2 protocol_version {protocol_version}")
    if not source_id or not destination_id or not namespace:
        raise CastProtocolError("Missing required CastMessage routing fields")
    if payload_type not in (0, 1):
        raise CastProtocolError(f"Unsupported CastMessage payload_type {payload_type}")

    return CastMessage(
        source_id=source_id,
        destination_id=destination_id,
        namespace=namespace,
        payload_utf8=payload_utf8,
        payload_binary=payload_binary,
        protocol_version=protocol_version,
        payload_type=payload_type,
    )


def _decode_utf8(raw: bytes, field_name: str) -> str:
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise CastProtocolError(f"Invalid UTF-8 in {field_name}") from exc


def recv_exact(
    sock: ssl.SSLSocket,
    count: int,
    stop_event: threading.Event,
    closed_event: Optional[threading.Event] = None,
) -> Optional[bytes]:
    """Read exactly `count` bytes handling partial TLS reads and stop checks.

    Returns None on clean EOF before any bytes are read for this chunk.
    Raises EOFError if EOF occurs mid-chunk or interrupted mid-frame.
    """
    buf = bytearray()
    while len(buf) < count:
        if stop_event.is_set() or (closed_event is not None and closed_event.is_set()):
            return None if not buf else _raise_eof("Connection interrupted by shutdown")
        try:
            chunk = sock.recv(count - len(buf))
        except (socket.timeout, TimeoutError, ssl.SSLWantReadError, ssl.SSLWantWriteError, BlockingIOError):
            continue
        except (ssl.SSLError, OSError) as exc:
            if stop_event.is_set() or (closed_event is not None and closed_event.is_set()):
                return None
            raise EOFError(f"Socket read error: {exc}") from exc
        if not chunk:
            if not buf:
                return None
            raise EOFError("Truncated Castv2 frame before expected byte count")
        buf.extend(chunk)
    return bytes(buf)


def _raise_eof(message: str) -> bytes:
    raise EOFError(message)


def send_all_bounded(
    sock: ssl.SSLSocket,
    data: bytes,
    stop_event: threading.Event,
    closed_event: threading.Event,
    timeout_sec: float = 5.0,
) -> None:
    """Write all bytes handling partial TLS sends and transient want-read/write."""
    view = memoryview(data)
    sent = 0
    deadline = time.monotonic() + timeout_sec
    while sent < len(data):
        if stop_event.is_set() or closed_event.is_set():
            raise OSError("Socket closed during send")
        if time.monotonic() > deadline:
            raise TimeoutError("Timed out writing Castv2 frame")
        try:
            written = sock.send(view[sent:])
        except (socket.timeout, TimeoutError, ssl.SSLWantReadError, ssl.SSLWantWriteError, BlockingIOError):
            continue
        if written <= 0:
            raise OSError("Socket closed while writing Castv2 frame")
        sent += written


def read_cast_frame(
    sock: ssl.SSLSocket,
    stop_event: threading.Event,
    closed_event: Optional[threading.Event] = None,
) -> Optional[CastMessage]:
    """Read one length-prefixed Castv2 frame from a TLS socket."""
    header = recv_exact(sock, 4, stop_event, closed_event)
    if header is None:
        return None
    (frame_len,) = struct.unpack(">I", header)
    if frame_len == 0 or frame_len > MAX_FRAME_BYTES:
        raise CastProtocolError(
            f"Castv2 frame length {frame_len} out of bounds (1..{MAX_FRAME_BYTES})"
        )
    body = recv_exact(sock, frame_len, stop_event, closed_event)
    if body is None:
        raise EOFError("Connection closed before Castv2 frame body completed")
    return decode_cast_message(body)


# ---------------------------------------------------------------------------
# HLS Playlist parsing, URI resolution, and bounded cancellable HTTP fetching
# ---------------------------------------------------------------------------


class FetchCancelled(Exception):
    """Raised when an in-flight HLS fetch is cancelled due to switch/stop."""


class FetchFailed(Exception):
    """Raised when playlist/variant/segment verification fails."""


@dataclass
class HttpFetchResult:
    url: str
    final_url: str
    status: int
    headers: dict[str, str]
    body: bytes
    duration_ms: float
    truncated: bool = False


@dataclass
class VariantEntry:
    uri: str
    bandwidth: int = 0
    average_bandwidth: int = 0
    width: int = 0
    height: int = 0
    codecs: tuple[str, ...] = ()
    index: int = 0


@dataclass
class SegmentEntry:
    uri: str
    byte_range: Optional[tuple[int, int]] = None  # inclusive (start, end)


class ActiveFetchContext:
    """Tracks cancellation and active HTTP connection for one LOAD request."""

    def __init__(self, stop_event: threading.Event) -> None:
        self.cancel_event = threading.Event()
        self._stop_event = stop_event
        self._lock = threading.Lock()
        self._active_conn: Optional[http.client.HTTPConnection] = None
        self._active_sock: Optional[socket.socket] = None

    def is_cancelled(self) -> bool:
        return self.cancel_event.is_set() or self._stop_event.is_set()

    def check_cancelled(self) -> None:
        if self.is_cancelled():
            raise FetchCancelled("HLS fetch cancelled")

    def set_conn(
        self,
        conn: Optional[http.client.HTTPConnection],
        sock: Optional[socket.socket] = None,
    ) -> None:
        should_abort = False
        with self._lock:
            self._active_conn = conn
            self._active_sock = sock if sock is not None else (conn.sock if conn is not None else None)
            should_abort = self.is_cancelled() and (conn is not None or self._active_sock is not None)
            abort_sock = self._active_sock
            abort_conn = self._active_conn
        if should_abort:
            _abort_http_handles(abort_sock, abort_conn)

    def cancel(self) -> None:
        self.cancel_event.set()
        with self._lock:
            conn = self._active_conn
            sock = self._active_sock
            self._active_conn = None
            self._active_sock = None
        _abort_http_handles(sock, conn)


def _abort_http_handles(
    sock: Optional[socket.socket],
    conn: Optional[http.client.HTTPConnection],
) -> None:
    if sock is not None:
        try:
            sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
    if conn is not None:
        try:
            conn.close()
        except OSError:
            pass


_ATTR_PAIR_RE = re.compile(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)')


def parse_attribute_list(raw: str) -> dict[str, str]:
    attrs: dict[str, str] = {}
    for match in _ATTR_PAIR_RE.finditer(raw):
        key = match.group(1).upper()
        val = match.group(2).strip()
        if len(val) >= 2 and val[0] == '"' and val[-1] == '"':
            val = val[1:-1]
        attrs[key] = val
    return attrs


def resolve_hls_uri(base_url: str, raw_uri: str) -> Optional[str]:
    """Resolve absolute, path-relative, or query-relative URI per RFC 3986."""
    uri = raw_uri.strip()
    if not uri:
        return None
    resolved = urllib.parse.urljoin(base_url, uri)
    resolved, _ = urllib.parse.urldefrag(resolved)
    parsed = urllib.parse.urlsplit(resolved)
    if parsed.scheme.lower() not in ("http", "https") or not parsed.hostname:
        return None
    return resolved


def looks_like_m3u8(data: bytes) -> bool:
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]
    data = data.lstrip(b" \t\r\n")
    return data.startswith(b"#EXTM3U")


def parse_hls_playlist(text: str) -> dict[str, Any]:
    """Parse master or media HLS playlist."""
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    variants: list[VariantEntry] = []
    segments: list[SegmentEntry] = []
    pending_stream_inf: Optional[dict[str, str]] = None
    pending_extinf = False
    pending_gap = False
    pending_byterange: Optional[tuple[int, Optional[int]]] = None
    last_byterange_end: dict[str, int] = {}
    target_duration = 4.0
    is_endlist = False
    ignored_keys = 0
    ignored_maps = 0

    for raw_line in lines:
        line = raw_line.strip()
        if not line:
            continue
        if line.startswith("#"):
            if line.startswith("#EXT-X-STREAM-INF:"):
                pending_stream_inf = parse_attribute_list(line[len("#EXT-X-STREAM-INF:") :])
            elif line.startswith("#EXTINF:"):
                pending_extinf = True
            elif line.startswith("#EXT-X-GAP"):
                pending_gap = True
            elif line.startswith("#EXT-X-BYTERANGE:"):
                spec = line[len("#EXT-X-BYTERANGE:") :].strip()
                if "@" in spec:
                    length_s, offset_s = spec.split("@", 1)
                    try:
                        pending_byterange = (int(length_s), int(offset_s))
                    except ValueError:
                        pending_byterange = None
                else:
                    try:
                        pending_byterange = (int(spec), None)
                    except ValueError:
                        pending_byterange = None
            elif line.startswith("#EXT-X-TARGETDURATION:"):
                try:
                    target_duration = max(0.5, float(line.split(":", 1)[1].strip()))
                except ValueError:
                    pass
            elif line.startswith("#EXT-X-ENDLIST"):
                is_endlist = True
            elif line.startswith("#EXT-X-KEY:"):
                ignored_keys += 1
            elif line.startswith("#EXT-X-MAP:"):
                ignored_maps += 1
            continue

        # Non-comment URI line.
        if pending_stream_inf is not None:
            attrs = pending_stream_inf
            pending_stream_inf = None
            bw = _parse_int(attrs.get("BANDWIDTH"), 0)
            avg_bw = _parse_int(attrs.get("AVERAGE-BANDWIDTH"), bw)
            width, height = _parse_resolution(attrs.get("RESOLUTION", ""))
            codecs = tuple(
                c.strip().lower()
                for c in attrs.get("CODECS", "").split(",")
                if c.strip()
            )
            variants.append(
                VariantEntry(
                    uri=line,
                    bandwidth=bw,
                    average_bandwidth=avg_bw,
                    width=width,
                    height=height,
                    codecs=codecs,
                    index=len(variants),
                )
            )
            pending_extinf = False
            pending_gap = False
            pending_byterange = None
        elif pending_extinf or not variants:
            if pending_gap:
                pending_extinf = False
                pending_gap = False
                pending_byterange = None
                continue
            byte_range: Optional[tuple[int, int]] = None
            if pending_byterange is not None:
                br_len, br_off = pending_byterange
                if br_len > 0:
                    start = br_off if br_off is not None else last_byterange_end.get(line, 0)
                    end = start + br_len - 1
                    byte_range = (start, end)
                    last_byterange_end[line] = end + 1
            segments.append(SegmentEntry(uri=line, byte_range=byte_range))
            pending_extinf = False
            pending_gap = False
            pending_byterange = None

    return {
        "is_master": bool(variants),
        "variants": variants,
        "segments": segments,
        "target_duration": target_duration,
        "is_endlist": is_endlist,
        "ignored_keys": ignored_keys,
        "ignored_maps": ignored_maps,
    }


def _parse_int(value: Optional[str], default: int) -> int:
    if not value:
        return default
    try:
        return int(value)
    except ValueError:
        return default


def _parse_resolution(raw: str) -> tuple[int, int]:
    if "x" not in raw.lower():
        return (0, 0)
    parts = raw.lower().split("x", 1)
    return (_parse_int(parts[0], 0), _parse_int(parts[1], 0))


def rank_variants(variants: list[VariantEntry]) -> list[VariantEntry]:
    """Rank master playlist variants preferring H.264 video <= 1080p."""

    def score(v: VariantEntry) -> tuple[int, int, int, int]:
        codecs = v.codecs
        has_h264 = any(c.startswith(("avc1", "avc3")) for c in codecs)
        has_hevc = any(c.startswith(("hvc1", "hev1", "dvh1", "dvhe")) for c in codecs)
        has_other_video = any(c.startswith(("vp09", "vp9", "av01")) for c in codecs)
        has_audio_only = bool(codecs) and not (has_h264 or has_hevc or has_other_video) and v.height == 0

        if has_h264:
            codec_rank = 3
        elif not codecs:
            codec_rank = 2
        elif has_audio_only:
            codec_rank = 0
        else:
            # HEVC / VP9 / AV1 lower than H.264 for Default Media Receiver.
            codec_rank = 1

        # Prefer <= 1080p over 4K to match Cast compatibility rules.
        if 0 < v.height <= 1080:
            res_bucket = 2
            res_score = v.height
        elif v.height == 0:
            res_bucket = 1
            res_score = 0
        else:
            res_bucket = 0
            res_score = -v.height

        bw = v.average_bandwidth or v.bandwidth
        return (codec_rank, res_bucket, res_score, bw)

    return sorted(variants, key=score, reverse=True)


def http_fetch_bounded(
    url: str,
    *,
    kind: str,
    max_bytes: int,
    allow_truncate: bool,
    ctx: ActiveFetchContext,
    deadline: float,
    byte_range: Optional[tuple[int, int]] = None,
) -> HttpFetchResult:
    """Perform bounded, cancellable HTTP(S) GET with redirect support."""
    current_url = url
    started = time.monotonic()

    for _ in range(MAX_HTTP_REDIRECTS + 1):
        ctx.check_cancelled()
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise FetchFailed(f"Total load timeout exceeded fetching {kind}")
        req_timeout = min(HTTP_REQUEST_TIMEOUT_SEC, remaining)

        parsed = urllib.parse.urlsplit(current_url)
        scheme = parsed.scheme.lower()
        if scheme not in ("http", "https") or not parsed.hostname:
            raise FetchFailed(f"Unsupported URL scheme for {kind}: {current_url}")

        host = parsed.hostname
        port = parsed.port or (443 if scheme == "https" else 80)
        target = parsed.path or "/"
        if parsed.query:
            target = f"{target}?{parsed.query}"

        conn: Optional[http.client.HTTPConnection] = None
        try:
            if scheme == "https":
                ssl_ctx = ssl.create_default_context()
                conn = http.client.HTTPSConnection(host, port, timeout=req_timeout, context=ssl_ctx)
            else:
                conn = http.client.HTTPConnection(host, port, timeout=req_timeout)
            ctx.set_conn(conn)

            conn.connect()
            active_sock = conn.sock
            ctx.set_conn(conn, active_sock)

            headers = {
                "User-Agent": USER_AGENT,
                "Accept": "*/*",
                "Accept-Encoding": "identity",
                "Origin": CAST_ORIGIN,
                "Connection": "close",
            }
            if byte_range is not None:
                headers["Range"] = f"bytes={byte_range[0]}-{byte_range[1]}"

            conn.request("GET", target, headers=headers)
            resp = conn.getresponse()
            status = resp.status
            resp_headers = {k.lower(): v for k, v in resp.getheaders()}

            if status in (301, 302, 303, 307, 308):
                location = resp_headers.get("location")
                if not location:
                    raise FetchFailed(f"Redirect {status} without Location header")
                next_url = resolve_hls_uri(current_url, location)
                if not next_url:
                    raise FetchFailed(f"Invalid redirect Location: {location}")
                current_url = next_url
                continue

            # Read response body in bounded chunks with remaining deadline timeout.
            buf = bytearray()
            truncated = False
            while True:
                ctx.check_cancelled()
                # HTTPResponse closes its file (and a Connection: close socket)
                # as soon as the declared body is exhausted. Do not set a new
                # timeout on that retired descriptor before checking for EOF.
                if resp.isclosed():
                    break
                left = deadline - time.monotonic()
                if left <= 0:
                    raise FetchFailed(f"Timeout reading {kind} body")
                if active_sock is not None:
                    active_sock.settimeout(min(HTTP_REQUEST_TIMEOUT_SEC, max(0.1, left)))
                want = min(65536, max_bytes - len(buf) + 1)
                chunk = resp.read(want)
                if not chunk:
                    break
                if len(buf) + len(chunk) > max_bytes:
                    if allow_truncate:
                        buf.extend(chunk[: max_bytes - len(buf)])
                        truncated = True
                        break
                    raise FetchFailed(f"{kind} exceeded maximum size {max_bytes} bytes")
                buf.extend(chunk)

            raw_body = bytes(buf)
            if resp_headers.get("content-encoding", "").lower() == "gzip" and not truncated:
                try:
                    with gzip.GzipFile(fileobj=io.BytesIO(raw_body)) as gz:
                        decompressed = gz.read(max_bytes + 1)
                    if len(decompressed) > max_bytes:
                        if allow_truncate:
                            decompressed = decompressed[:max_bytes]
                            truncated = True
                        else:
                            raise FetchFailed(f"Decompressed {kind} exceeded maximum size {max_bytes}")
                    raw_body = decompressed
                except OSError as exc:
                    raise FetchFailed(f"Invalid gzip content for {kind}: {exc}") from exc

            elapsed_ms = round((time.monotonic() - started) * 1000.0, 1)
            return HttpFetchResult(
                url=url,
                final_url=current_url,
                status=status,
                headers=resp_headers,
                body=raw_body,
                duration_ms=elapsed_ms,
                truncated=truncated,
            )
        except FetchCancelled:
            raise
        except FetchFailed:
            raise
        except Exception as exc:
            ctx.check_cancelled()
            raise FetchFailed(f"HTTP error fetching {kind}: {exc}") from exc
        finally:
            ctx.set_conn(None)
            if conn is not None:
                try:
                    conn.close()
                except OSError:
                    pass

    raise FetchFailed(f"Too many redirects fetching {kind}")


class HLSLoader:
    """Fetches an HLS URL, walks master variants, and verifies >=2 distinct segments."""

    def __init__(
        self,
        logger: JsonLineLogger,
        conn_id: int,
        request_id: int,
        media_session_id: int,
        ctx: ActiveFetchContext,
        require_cors: bool = False,
    ) -> None:
        self.logger = logger
        self.conn_id = conn_id
        self.request_id = request_id
        self.media_session_id = media_session_id
        self.ctx = ctx
        self.require_cors = require_cors
        self.deadline = time.monotonic() + HTTP_TOTAL_LOAD_TIMEOUT_SEC

    def load(self, url: str) -> dict[str, Any]:
        visited: set[str] = set()
        return self._walk_playlist(url, kind="playlist", depth=0, visited=visited)

    def _log_fetch(
        self,
        *,
        kind: str,
        url: str,
        final_url: Optional[str],
        status: Optional[int],
        num_bytes: int,
        duration_ms: float,
        ok: bool,
        cors_allow_origin: Optional[str] = None,
        truncated: bool = False,
        error: Optional[str] = None,
    ) -> None:
        self.logger.log(
            "http_fetch",
            conn_id=self.conn_id,
            request_id=self.request_id,
            media_session_id=self.media_session_id,
            kind=kind,
            url=url,
            final_url=final_url,
            status=status,
            bytes=num_bytes,
            duration_ms=duration_ms,
            ok=ok,
            cors_allow_origin=cors_allow_origin,
            truncated=truncated,
            error=error,
        )

    def _fetch_logged(
        self,
        url: str,
        *,
        kind: str,
        max_bytes: int,
        allow_truncate: bool,
        byte_range: Optional[tuple[int, int]] = None,
    ) -> HttpFetchResult:
        started = time.monotonic()
        try:
            res = http_fetch_bounded(
                url,
                kind=kind,
                max_bytes=max_bytes,
                allow_truncate=allow_truncate,
                ctx=self.ctx,
                deadline=self.deadline,
                byte_range=byte_range,
            )
        except FetchCancelled:
            raise
        except FetchFailed as exc:
            elapsed_ms = round((time.monotonic() - started) * 1000.0, 1)
            self._log_fetch(
                kind=kind,
                url=url,
                final_url=None,
                status=None,
                num_bytes=0,
                duration_ms=elapsed_ms,
                ok=False,
                error=str(exc),
            )
            raise

        expected_statuses = (200, 206) if byte_range is not None else (200,)
        ok = res.status in expected_statuses and len(res.body) > 0
        error_msg: Optional[str] = None
        if res.status not in expected_statuses:
            error_msg = f"HTTP status {res.status}"
        elif len(res.body) == 0:
            error_msg = "Empty HTTP response body"
        elif self.require_cors:
            acao = (res.headers.get("access-control-allow-origin") or "").strip()
            if acao not in ("*", CAST_ORIGIN):
                ok = False
                error_msg = f"CORS disallowed (Access-Control-Allow-Origin: {acao or 'missing'})"

        self._log_fetch(
            kind=kind,
            url=url,
            final_url=res.final_url,
            status=res.status,
            num_bytes=len(res.body),
            duration_ms=res.duration_ms,
            ok=ok,
            cors_allow_origin=res.headers.get("access-control-allow-origin"),
            truncated=res.truncated,
            error=error_msg,
        )
        if not ok:
            raise FetchFailed(f"{kind} fetch failed ({error_msg})")
        return res

    def _walk_playlist(
        self,
        url: str,
        *,
        kind: str,
        depth: int,
        visited: set[str],
    ) -> dict[str, Any]:
        self.ctx.check_cancelled()
        if depth > MAX_PLAYLIST_DEPTH:
            raise FetchFailed(f"Exceeded max playlist recursion depth ({MAX_PLAYLIST_DEPTH})")
        if url in visited:
            raise FetchFailed(f"Playlist cycle detected: {url}")
        visited.add(url)

        res = self._fetch_logged(
            url,
            kind=kind,
            max_bytes=MAX_PLAYLIST_BYTES,
            allow_truncate=False,
        )
        visited.add(res.final_url)

        if not looks_like_m3u8(res.body):
            raise FetchFailed("Fetched resource is not a valid #EXTM3U playlist")

        text = res.body.decode("utf-8", errors="replace")
        parsed = parse_hls_playlist(text)

        if parsed["is_master"]:
            ranked = rank_variants(parsed["variants"])
            tried = 0
            last_error = "No playable variant in master playlist"
            seen_variant_urls: set[str] = set()
            for variant in ranked:
                self.ctx.check_cancelled()
                resolved = resolve_hls_uri(res.final_url, variant.uri)
                if not resolved or resolved in seen_variant_urls:
                    continue
                seen_variant_urls.add(resolved)
                tried += 1
                if tried > MAX_VARIANTS_TO_TRY:
                    break
                try:
                    return self._walk_playlist(
                        resolved,
                        kind="variant",
                        depth=depth + 1,
                        visited=set(visited),
                    )
                except FetchCancelled:
                    raise
                except FetchFailed as exc:
                    last_error = str(exc)
                    continue
            raise FetchFailed(f"All master variants failed: {last_error}")

        return self._fetch_media_segments(res.final_url, parsed)

    def _fetch_media_segments(self, media_url: str, parsed: dict[str, Any]) -> dict[str, Any]:
        succeeded_keys: list[tuple[str, Optional[tuple[int, int]]]] = []
        succeeded_urls: list[str] = []
        failed_keys: set[tuple[str, Optional[tuple[int, int]]]] = set()
        current_parsed = parsed
        current_base = media_url

        for attempt in range(LIVE_REFRESH_ATTEMPTS + 1):
            self.ctx.check_cancelled()
            candidates: list[tuple[str, Optional[tuple[int, int]]]] = []
            seen_in_playlist: set[tuple[str, Optional[tuple[int, int]]]] = set()
            for seg in current_parsed["segments"]:
                resolved = resolve_hls_uri(current_base, seg.uri)
                if not resolved:
                    continue
                key = (resolved, seg.byte_range)
                if key in seen_in_playlist:
                    continue
                seen_in_playlist.add(key)
                candidates.append(key)

            # For live playlists with >=3 segments, try the newest 2 first to avoid rolled-off edges.
            if not current_parsed["is_endlist"] and len(candidates) >= 3:
                ordered = candidates[-2:] + list(reversed(candidates[:-2]))
            else:
                ordered = candidates

            for seg_url, byte_range in ordered:
                if len(succeeded_keys) >= MIN_DISTINCT_SEGMENTS:
                    break
                key = (seg_url, byte_range)
                if key in succeeded_keys or key in failed_keys:
                    continue
                try:
                    self._fetch_logged(
                        seg_url,
                        kind="segment",
                        max_bytes=MAX_SEGMENT_BYTES,
                        allow_truncate=True,
                        byte_range=byte_range,
                    )
                    succeeded_keys.append(key)
                    succeeded_urls.append(seg_url)
                except FetchCancelled:
                    raise
                except FetchFailed:
                    failed_keys.add(key)
                    continue

            if len(succeeded_keys) >= MIN_DISTINCT_SEGMENTS:
                return {
                    "media_playlist_url": current_base,
                    "segments_ok": len(succeeded_keys),
                    "segment_urls": succeeded_urls,
                    "ignored_keys": current_parsed["ignored_keys"],
                    "ignored_maps": current_parsed["ignored_maps"],
                }

            if current_parsed["is_endlist"] or attempt >= LIVE_REFRESH_ATTEMPTS:
                break

            wait_sec = min(
                LIVE_REFRESH_MAX_WAIT_SEC,
                max(0.25, current_parsed["target_duration"] / 2.0),
                max(0.0, self.deadline - time.monotonic()),
            )
            if wait_sec <= 0:
                break
            if self.ctx.cancel_event.wait(wait_sec):
                raise FetchCancelled("HLS fetch cancelled while waiting for live playlist refresh")

            refreshed = self._fetch_logged(
                media_url,
                kind="playlist_refresh",
                max_bytes=MAX_PLAYLIST_BYTES,
                allow_truncate=False,
            )
            if not looks_like_m3u8(refreshed.body):
                raise FetchFailed("Refreshed media playlist is not valid #EXTM3U")
            current_base = refreshed.final_url
            current_parsed = parse_hls_playlist(refreshed.body.decode("utf-8", errors="replace"))

        raise FetchFailed(
            f"Fetched only {len(succeeded_keys)} distinct media segment(s); "
            f"required at least {MIN_DISTINCT_SEGMENTS} with HTTP 200"
        )


# ---------------------------------------------------------------------------
# Default Media Receiver state & Castv2 connection handler
# ---------------------------------------------------------------------------


@dataclass
class RunningApp:
    app_id: str
    session_id: str
    transport_id: str
    display_name: str = "Default Media Receiver"
    status_text: str = "Default Media Receiver"


@dataclass
class MediaPlaybackState:
    media_session_id: int
    media: dict[str, Any]
    player_state: str  # PLAYING, PAUSED, IDLE
    idle_reason: Optional[str] = None
    playback_rate: float = 1.0
    current_time: float = 0.0
    owner_conn_id: int = 0
    owner_source_id: str = ""


class CastReceiverServer:
    """Coordinates Castv2 sessions, Default Media Receiver state, and HLS fetches."""

    def __init__(
        self,
        *,
        host: str,
        port: int,
        logger: JsonLineLogger,
        reject_load: bool,
        end_after: Optional[float],
        stop_event: threading.Event,
    ) -> None:
        self.host = host
        self.port = port
        self.logger = logger
        self.reject_load = reject_load
        self.end_after = end_after
        self.stop_event = stop_event

        self._state_lock = threading.Lock()
        self._volume_level = 1.0
        self._volume_muted = False
        self._running_app: Optional[RunningApp] = None
        self._media_state: Optional[MediaPlaybackState] = None
        self._next_media_session_id = 0
        self._next_conn_id = 0
        self._load_generation = 0
        self._active_fetch: Optional[ActiveFetchContext] = None
        self._active_fetch_conn_id: Optional[int] = None
        self._active_load_req_id: Optional[int] = None
        self._active_load_source_id: Optional[str] = None
        self._active_load_transport_id: Optional[str] = None
        self._end_timer: Optional[threading.Timer] = None
        self._connections: dict[int, CastConnection] = {}
        self.refuse_connections = False
        self.silent = False
        self.require_cors = False
        self.hold_loads = False
        self.hold_launch = False
        self._held_launches: list[tuple[CastConnection, CastMessage]] = []

    def control(self, line: str) -> None:
        """One command of --control: what the owner of the TV or a bad network does."""
        command, _, value = line.strip().partition(" ")
        with self._state_lock:
            conns = list(self._connections.values())
        self.logger.log("control", command=command, value=value)
        if command == "vanish":  # the connection breaks without a CLOSE; the picture plays on
            for conn in conns:
                conn.close()
        elif command == "refuse":  # new connections are dropped at once
            self.refuse_connections = value == "on"
        elif command == "silent":  # new connections are taken and never answered
            self.silent = value == "on"
        elif command == "hold":  # a slow start: a loaded stream stays BUFFERING until "hold off"
            with self._state_lock:
                self.hold_loads = value == "on"
                if self.hold_loads or self._running_app is None or self._media_state is None \
                        or self._media_state.player_state != "BUFFERING":
                    return
                transport_id = self._running_app.transport_id
                self._media_state.player_state = "PLAYING"
                payload = self._media_status_payload_locked(0)
            self._broadcast(conns, transport_id, NS_MEDIA, payload)
        elif command == "hold-launch":  # the TV app opens slowly: LAUNCH is answered at "hold-launch off"
            with self._state_lock:
                self.hold_launch = value == "on"
                held = [] if self.hold_launch else self._held_launches
                if not self.hold_launch:
                    self._held_launches = []
            for conn, msg in held:
                self._handle_receiver(conn, msg, json.loads(msg.payload_utf8 or "{}"), "LAUNCH")
        elif command == "stall":  # the running picture hangs on its loading circle, until "hold off" or a new LOAD
            with self._state_lock:
                if self._running_app is None or self._media_state is None:
                    return
                transport_id = self._running_app.transport_id
                self._media_state.player_state = "BUFFERING"
                payload = self._media_status_payload_locked(0)
            self._broadcast(conns, transport_id, NS_MEDIA, payload)
        elif command == "volume":  # the TV's own remote
            with self._state_lock:
                self._volume_level = float(value)
            self._broadcast(conns, RECEIVER_PLATFORM_ID, NS_RECEIVER, self.receiver_status_payload(0))
        elif command == "home":  # the TV's own remote leaves the app
            with self._state_lock:
                self._running_app = None
                self._media_state = None
            self._broadcast(conns, RECEIVER_PLATFORM_ID, NS_RECEIVER, self.receiver_status_payload(0))
        elif command == "cors":  # enforce CORS like a real Chromecast receiver
            self.require_cors = value == "on"
        elif command == "break-media":  # the running stream fails
            with self._state_lock:
                if self._running_app is None or self._media_state is None:
                    return
                transport_id = self._running_app.transport_id
                self._media_state.player_state = "IDLE"
                self._media_state.idle_reason = "ERROR"
                payload = self._media_status_payload_locked(0)
                self._media_state = None
            self._broadcast(conns, transport_id, NS_MEDIA, payload)

    @staticmethod
    def _broadcast(conns: list[CastConnection], source_id: str, namespace: str, payload: dict[str, Any]) -> None:
        for conn in conns:
            conn.send_json(source_id=source_id, destination_id="*", namespace=namespace, payload=payload)

    def register_connection(self, conn: CastConnection) -> int:
        with self._state_lock:
            self._next_conn_id += 1
            conn_id = self._next_conn_id
            self._connections[conn_id] = conn
            return conn_id

    def unregister_connection(self, conn_id: int) -> None:
        fetch_to_cancel: Optional[ActiveFetchContext] = None
        timer_to_cancel: Optional[threading.Timer] = None
        with self._state_lock:
            self._connections.pop(conn_id, None)
            if self._active_fetch_conn_id == conn_id and self._active_fetch is not None:
                fetch_to_cancel = self._active_fetch
                self._active_fetch = None
                self._active_fetch_conn_id = None
                self._active_load_req_id = None
            if self._media_state is not None and self._media_state.owner_conn_id == conn_id:
                if self._end_timer is not None:
                    timer_to_cancel = self._end_timer
                    self._end_timer = None
        if fetch_to_cancel is not None:
            fetch_to_cancel.cancel()
        if timer_to_cancel is not None:
            timer_to_cancel.cancel()

    def cancel_all(self) -> None:
        with self._state_lock:
            fetch = self._active_fetch
            self._active_fetch = None
            timer = self._end_timer
            self._end_timer = None
            conns = list(self._connections.values())
        if fetch is not None:
            fetch.cancel()
        if timer is not None:
            timer.cancel()
        for conn in conns:
            conn.close()

    def receiver_status_payload(self, request_id: int) -> dict[str, Any]:
        with self._state_lock:
            return self._receiver_status_payload_locked(request_id)

    def _receiver_status_payload_locked(self, request_id: int) -> dict[str, Any]:
        apps: list[dict[str, Any]] = []
        if self._running_app is not None:
            app = self._running_app
            apps.append(
                {
                    "appId": app.app_id,
                    "displayName": app.display_name,
                    "iconUrl": "",
                    "isIdleScreen": False,
                    "launchedFromCloud": False,
                    "namespaces": [
                        {"name": "urn:x-cast:com.google.cast.cac"},
                        {"name": "urn:x-cast:com.google.cast.debugoverlay"},
                        {"name": NS_MEDIA},
                    ],
                    "sessionId": app.session_id,
                    "statusText": app.status_text,
                    "transportId": app.transport_id,
                }
            )
        return {
            "type": "RECEIVER_STATUS",
            "requestId": request_id,
            "status": {
                "applications": apps,
                "isActiveInput": True,
                "isStandBy": False,
                "volume": {
                    "controlType": "attenuation",
                    "level": self._volume_level,
                    "muted": self._volume_muted,
                    "stepInterval": 0.05,
                },
            },
        }

    def _media_status_entry_locked(self, state: MediaPlaybackState) -> dict[str, Any]:
        entry: dict[str, Any] = {
            "mediaSessionId": state.media_session_id,
            "playbackRate": state.playback_rate,
            "playerState": state.player_state,
            "currentTime": state.current_time,
            "supportedMediaCommands": 15,
            "volume": {
                "level": self._volume_level,
                "muted": self._volume_muted,
            },
            "media": state.media,
            "currentItemId": 1,
            "activeTrackIds": [],
        }
        if state.idle_reason is not None:
            entry["idleReason"] = state.idle_reason
        return entry

    def _media_status_payload_locked(
        self,
        request_id: int,
        override_entry: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        if override_entry is not None:
            entries = [override_entry]
        elif self._media_state is not None:
            entries = [self._media_status_entry_locked(self._media_state)]
        else:
            entries = []
        return {
            "type": "MEDIA_STATUS",
            "requestId": request_id,
            "status": entries,
        }

    def handle_message(self, conn: CastConnection, msg: CastMessage) -> None:
        payload_obj: Optional[dict[str, Any]] = None
        if msg.payload_type == 0 and msg.payload_utf8 is not None:
            try:
                parsed = json.loads(msg.payload_utf8)
                if isinstance(parsed, dict):
                    payload_obj = parsed
            except json.JSONDecodeError:
                payload_obj = None

        self.logger.log(
            "cast_message",
            conn_id=conn.conn_id,
            direction="in",
            protocol_version=msg.protocol_version,
            source_id=msg.source_id,
            destination_id=msg.destination_id,
            namespace=msg.namespace,
            payload_type=msg.payload_type,
            payload=payload_obj if payload_obj is not None else (
                msg.payload_utf8 if msg.payload_type == 0 else f"<binary:{len(msg.payload_binary or b'')}>"
            ),
        )

        if payload_obj is None:
            return

        msg_type = payload_obj.get("type")
        if msg.namespace == NS_CONNECTION:
            self._handle_connection(conn, msg, msg_type)
        elif msg.namespace == NS_HEARTBEAT:
            self._handle_heartbeat(conn, msg, msg_type)
        elif msg.namespace == NS_RECEIVER:
            self._handle_receiver(conn, msg, payload_obj, msg_type)
        elif msg.namespace == NS_MEDIA:
            self._handle_media(conn, msg, payload_obj, msg_type)

    def _handle_connection(
        self,
        conn: CastConnection,
        msg: CastMessage,
        msg_type: Any,
    ) -> None:
        if msg_type == "CONNECT":
            conn.virtual_connections.add((msg.source_id, msg.destination_id))
        elif msg_type == "CLOSE":
            conn.virtual_connections.discard((msg.source_id, msg.destination_id))
            if msg.destination_id == RECEIVER_PLATFORM_ID:
                conn.request_close()
            else:
                fetch_to_cancel: Optional[ActiveFetchContext] = None
                with self._state_lock:
                    if (
                        self._running_app is not None
                        and msg.destination_id == self._running_app.transport_id
                        and self._active_fetch_conn_id == conn.conn_id
                        and self._active_fetch is not None
                    ):
                        fetch_to_cancel = self._active_fetch
                        self._active_fetch = None
                        self._active_fetch_conn_id = None
                if fetch_to_cancel is not None:
                    fetch_to_cancel.cancel()

    def _handle_heartbeat(
        self,
        conn: CastConnection,
        msg: CastMessage,
        msg_type: Any,
    ) -> None:
        if msg_type == "PING":
            conn.send_json(
                source_id=msg.destination_id or RECEIVER_PLATFORM_ID,
                destination_id=msg.source_id,
                namespace=NS_HEARTBEAT,
                payload={"type": "PONG"},
            )

    def _handle_receiver(
        self,
        conn: CastConnection,
        msg: CastMessage,
        payload: dict[str, Any],
        msg_type: Any,
    ) -> None:
        req_id = _safe_request_id(payload.get("requestId"))

        if msg_type == "GET_STATUS":
            conn.send_json(
                source_id=RECEIVER_PLATFORM_ID,
                destination_id=msg.source_id,
                namespace=NS_RECEIVER,
                payload=self.receiver_status_payload(req_id),
            )
            return

        if msg_type == "LAUNCH":
            app_id = payload.get("appId")
            if app_id != DEFAULT_MEDIA_RECEIVER_APP_ID:
                conn.send_json(
                    source_id=RECEIVER_PLATFORM_ID,
                    destination_id=msg.source_id,
                    namespace=NS_RECEIVER,
                    payload={
                        "type": "LAUNCH_ERROR",
                        "requestId": req_id,
                        "reason": "NOT_FOUND",
                    },
                )
                return

            with self._state_lock:
                if self.hold_launch:
                    self._held_launches.append((conn, msg))
                    return
                if (
                    self._running_app is None
                    or self._running_app.app_id != DEFAULT_MEDIA_RECEIVER_APP_ID
                ):
                    session_id = str(uuid.uuid4())
                    transport_id = f"transport-{session_id}"
                    self._running_app = RunningApp(
                        app_id=DEFAULT_MEDIA_RECEIVER_APP_ID,
                        session_id=session_id,
                        transport_id=transport_id,
                    )
                    self._media_state = None
                status_payload = self._receiver_status_payload_locked(req_id)

            conn.send_json(
                source_id=RECEIVER_PLATFORM_ID,
                destination_id=msg.source_id,
                namespace=NS_RECEIVER,
                payload=status_payload,
            )
            return

        if msg_type == "SET_VOLUME":
            vol = payload.get("volume")
            if isinstance(vol, dict):
                with self._state_lock:
                    if "level" in vol and isinstance(vol["level"], (int, float)):
                        self._volume_level = max(0.0, min(1.0, float(vol["level"])))
                    if "muted" in vol and isinstance(vol["muted"], bool):
                        self._volume_muted = vol["muted"]
                    status_payload = self._receiver_status_payload_locked(req_id)
            else:
                status_payload = self.receiver_status_payload(req_id)

            conn.send_json(
                source_id=RECEIVER_PLATFORM_ID,
                destination_id=msg.source_id,
                namespace=NS_RECEIVER,
                payload=status_payload,
            )
            return

        if msg_type == "STOP":
            req_session_id = payload.get("sessionId")
            fetch_to_cancel: Optional[ActiveFetchContext] = None
            timer_to_cancel: Optional[threading.Timer] = None
            closed_transport_id: Optional[str] = None
            invalid_session = False

            with self._state_lock:
                if self._running_app is not None:
                    if req_session_id is not None and req_session_id != self._running_app.session_id:
                        invalid_session = True
                    else:
                        closed_transport_id = self._running_app.transport_id
                        self._running_app = None
                        self._media_state = None
                        self._load_generation += 1
                        if self._active_fetch is not None:
                            fetch_to_cancel = self._active_fetch
                            self._active_fetch = None
                            self._active_fetch_conn_id = None
                            self._active_load_req_id = None
                        if self._end_timer is not None:
                            timer_to_cancel = self._end_timer
                            self._end_timer = None
                status_payload = self._receiver_status_payload_locked(req_id)

            if fetch_to_cancel is not None:
                fetch_to_cancel.cancel()
            if timer_to_cancel is not None:
                timer_to_cancel.cancel()

            if invalid_session:
                conn.send_json(
                    source_id=RECEIVER_PLATFORM_ID,
                    destination_id=msg.source_id,
                    namespace=NS_RECEIVER,
                    payload={
                        "type": "INVALID_REQUEST",
                        "requestId": req_id,
                        "reason": "INVALID_SESSION_ID",
                    },
                )
                return

            if closed_transport_id is not None:
                for src, dst in list(conn.virtual_connections):
                    if dst == closed_transport_id:
                        conn.virtual_connections.discard((src, dst))
                        conn.send_json(
                            source_id=closed_transport_id,
                            destination_id=src,
                            namespace=NS_CONNECTION,
                            payload={"type": "CLOSE"},
                        )

            conn.send_json(
                source_id=RECEIVER_PLATFORM_ID,
                destination_id=msg.source_id,
                namespace=NS_RECEIVER,
                payload=status_payload,
            )
            return

        conn.send_json(
            source_id=RECEIVER_PLATFORM_ID,
            destination_id=msg.source_id,
            namespace=NS_RECEIVER,
            payload={
                "type": "INVALID_REQUEST",
                "requestId": req_id,
                "reason": "INVALID_COMMAND",
            },
        )

    def _handle_media(
        self,
        conn: CastConnection,
        msg: CastMessage,
        payload: dict[str, Any],
        msg_type: Any,
    ) -> None:
        req_id = _safe_request_id(payload.get("requestId"))

        with self._state_lock:
            app = self._running_app
            if app is None or msg.destination_id != app.transport_id:
                invalid = True
                transport_id = msg.destination_id or RECEIVER_PLATFORM_ID
            else:
                invalid = False
                transport_id = app.transport_id

        if invalid:
            conn.send_json(
                source_id=transport_id,
                destination_id=msg.source_id,
                namespace=NS_MEDIA,
                payload={
                    "type": "INVALID_REQUEST",
                    "requestId": req_id,
                    "reason": "INVALID_SESSION_ID",
                },
            )
            return

        if msg_type == "GET_STATUS":
            with self._state_lock:
                status_payload = self._media_status_payload_locked(req_id)
            conn.send_json(
                source_id=transport_id,
                destination_id=msg.source_id,
                namespace=NS_MEDIA,
                payload=status_payload,
            )
            return

        if msg_type == "LOAD":
            self._handle_media_load(conn, msg, payload, req_id, transport_id)
            return

        if msg_type == "STOP":
            req_media_session_id = payload.get("mediaSessionId")
            fetch_to_cancel: Optional[ActiveFetchContext] = None
            timer_to_cancel: Optional[threading.Timer] = None
            old_load_cancel: Optional[tuple[int, str, str]] = None

            invalid_media_session = False
            with self._state_lock:
                if (
                    req_media_session_id is not None
                    and self._media_state is not None
                    and req_media_session_id != self._media_state.media_session_id
                ):
                    invalid_media_session = True
                else:
                    self._load_generation += 1
                    if self._active_fetch is not None:
                        fetch_to_cancel = self._active_fetch
                        self._active_fetch = None
                        if (
                            self._active_load_req_id is not None
                            and self._active_load_source_id is not None
                            and self._active_load_transport_id is not None
                        ):
                            old_load_cancel = (
                                self._active_load_req_id,
                                self._active_load_source_id,
                                self._active_load_transport_id,
                            )
                        self._active_fetch_conn_id = None
                        self._active_load_req_id = None
                        self._active_load_source_id = None
                        self._active_load_transport_id = None
                    if self._end_timer is not None:
                        timer_to_cancel = self._end_timer
                        self._end_timer = None

                    override_entry: Optional[dict[str, Any]] = None
                    if self._media_state is not None:
                        stopped_state = MediaPlaybackState(
                            media_session_id=self._media_state.media_session_id,
                            media=self._media_state.media,
                            player_state="IDLE",
                            idle_reason="CANCELLED",
                            playback_rate=0.0,
                            current_time=self._media_state.current_time,
                        )
                        override_entry = self._media_status_entry_locked(stopped_state)
                        self._media_state = None
                    status_payload = self._media_status_payload_locked(req_id, override_entry=override_entry)

            if invalid_media_session:
                conn.send_json(
                    source_id=transport_id,
                    destination_id=msg.source_id,
                    namespace=NS_MEDIA,
                    payload={
                        "type": "INVALID_REQUEST",
                        "requestId": req_id,
                        "reason": "INVALID_MEDIA_SESSION_ID",
                    },
                )
                return

            if fetch_to_cancel is not None:
                fetch_to_cancel.cancel()
            if timer_to_cancel is not None:
                timer_to_cancel.cancel()
            if old_load_cancel is not None:
                old_req, old_src, old_tr = old_load_cancel
                conn.send_json(
                    source_id=old_tr,
                    destination_id=old_src,
                    namespace=NS_MEDIA,
                    payload={"type": "LOAD_CANCELLED", "requestId": old_req},
                )

            conn.send_json(
                source_id=transport_id,
                destination_id=msg.source_id,
                namespace=NS_MEDIA,
                payload=status_payload,
            )
            return

        if msg_type in ("PAUSE", "PLAY"):
            missing_media = False
            status_payload: Optional[dict[str, Any]] = None
            with self._state_lock:
                if self._media_state is None:
                    missing_media = True
                else:
                    if msg_type == "PAUSE":
                        self._media_state.player_state = "PAUSED"
                        self._media_state.playback_rate = 0.0
                    else:
                        self._media_state.player_state = "PLAYING"
                        self._media_state.playback_rate = 1.0
                    status_payload = self._media_status_payload_locked(req_id)

            if missing_media or status_payload is None:
                conn.send_json(
                    source_id=transport_id,
                    destination_id=msg.source_id,
                    namespace=NS_MEDIA,
                    payload={
                        "type": "INVALID_REQUEST",
                        "requestId": req_id,
                        "reason": "INVALID_MEDIA_SESSION_ID",
                    },
                )
                return

            conn.send_json(
                source_id=transport_id,
                destination_id=msg.source_id,
                namespace=NS_MEDIA,
                payload=status_payload,
            )
            return

        conn.send_json(
            source_id=transport_id,
            destination_id=msg.source_id,
            namespace=NS_MEDIA,
            payload={
                "type": "INVALID_REQUEST",
                "requestId": req_id,
                "reason": "INVALID_COMMAND",
            },
        )

    def _handle_media_load(
        self,
        conn: CastConnection,
        msg: CastMessage,
        payload: dict[str, Any],
        req_id: int,
        transport_id: str,
    ) -> None:
        media = payload.get("media")
        if not isinstance(media, dict):
            media = {}
        raw_url = media.get("contentUrl") or media.get("contentId") or ""
        autoplay = payload.get("autoplay", True)
        if not isinstance(autoplay, bool):
            autoplay = True

        # Cancel any prior in-flight fetch or end-after timer immediately.
        prior_fetch: Optional[ActiveFetchContext] = None
        prior_timer: Optional[threading.Timer] = None
        prior_cancel_notice: Optional[tuple[Optional[CastConnection], int, str, str]] = None

        with self._state_lock:
            self._load_generation += 1
            generation = self._load_generation
            self._next_media_session_id += 1
            media_session_id = self._next_media_session_id

            if self._active_fetch is not None:
                prior_fetch = self._active_fetch
                self._active_fetch = None
                if (
                    self._active_load_req_id is not None
                    and self._active_load_source_id is not None
                    and self._active_load_transport_id is not None
                ):
                    prior_conn = self._connections.get(self._active_fetch_conn_id or -1)
                    prior_cancel_notice = (
                        prior_conn,
                        self._active_load_req_id,
                        self._active_load_source_id,
                        self._active_load_transport_id,
                    )
                self._active_fetch_conn_id = None
                self._active_load_req_id = None
                self._active_load_source_id = None
                self._active_load_transport_id = None

            if self._end_timer is not None:
                prior_timer = self._end_timer
                self._end_timer = None

            # Reject immediately if --reject-load RED control is active.
            if self.reject_load:
                self._media_state = None
                idle_entry = self._media_status_entry_locked(
                    MediaPlaybackState(
                        media_session_id=media_session_id,
                        media=media,
                        player_state="IDLE",
                        idle_reason="ERROR",
                        playback_rate=0.0,
                    )
                )
                idle_payload = self._media_status_payload_locked(0, override_entry=idle_entry)
            else:
                fetch_ctx = ActiveFetchContext(self.stop_event)
                self._active_fetch = fetch_ctx
                self._active_fetch_conn_id = conn.conn_id
                self._active_load_req_id = req_id
                self._active_load_source_id = msg.source_id
                self._active_load_transport_id = transport_id
                idle_payload = None

        if prior_fetch is not None:
            prior_fetch.cancel()
        if prior_timer is not None:
            prior_timer.cancel()
        if prior_cancel_notice is not None:
            p_conn, p_req, p_src, p_tr = prior_cancel_notice
            self.logger.log(
                "load_cancelled",
                conn_id=p_conn.conn_id if p_conn else None,
                request_id=p_req,
                reason="superseded_by_new_load",
            )
            if p_conn is not None:
                p_conn.send_json(
                    source_id=p_tr,
                    destination_id=p_src,
                    namespace=NS_MEDIA,
                    payload={"type": "LOAD_CANCELLED", "requestId": p_req},
                )

        if self.reject_load:
            self.logger.log(
                "load_failed",
                conn_id=conn.conn_id,
                request_id=req_id,
                media_session_id=media_session_id,
                url=raw_url,
                reason="rejected_by_flag",
            )
            conn.send_json(
                source_id=transport_id,
                destination_id=msg.source_id,
                namespace=NS_MEDIA,
                payload={
                    "type": "LOAD_FAILED",
                    "requestId": req_id,
                    "detailedErrorCode": 104,
                    "itemId": 1,
                    "customData": {"reason": "Rejected by --reject-load"},
                },
            )
            if idle_payload is not None:
                conn.send_json(
                    source_id=transport_id,
                    destination_id=msg.source_id,
                    namespace=NS_MEDIA,
                    payload=idle_payload,
                )
            return

        if not isinstance(raw_url, str) or not _is_valid_http_url(raw_url):
            self._finish_load_error(
                conn=conn,
                generation=generation,
                req_id=req_id,
                media_session_id=media_session_id,
                source_id=msg.source_id,
                transport_id=transport_id,
                media=media,
                url=str(raw_url),
                reason="Invalid or unsupported media URL",
            )
            return

        self.logger.log(
            "load_started",
            conn_id=conn.conn_id,
            request_id=req_id,
            media_session_id=media_session_id,
            url=raw_url,
        )

        worker = threading.Thread(
            target=self._run_load_worker,
            kwargs={
                "conn": conn,
                "generation": generation,
                "req_id": req_id,
                "media_session_id": media_session_id,
                "source_id": msg.source_id,
                "transport_id": transport_id,
                "media": media,
                "url": raw_url,
                "autoplay": autoplay,
                "ctx": fetch_ctx,
            },
            daemon=True,
            name=f"hls-load-{media_session_id}",
        )
        worker.start()

    def _run_load_worker(
        self,
        *,
        conn: CastConnection,
        generation: int,
        req_id: int,
        media_session_id: int,
        source_id: str,
        transport_id: str,
        media: dict[str, Any],
        url: str,
        autoplay: bool,
        ctx: ActiveFetchContext,
    ) -> None:
        loader = HLSLoader(
            logger=self.logger,
            conn_id=conn.conn_id,
            request_id=req_id,
            media_session_id=media_session_id,
            ctx=ctx,
            require_cors=self.require_cors,
        )
        try:
            summary = loader.load(url)
        except FetchCancelled:
            self.logger.log(
                "load_cancelled",
                conn_id=conn.conn_id,
                request_id=req_id,
                media_session_id=media_session_id,
                url=url,
                reason="cancelled",
            )
            return
        except FetchFailed as exc:
            self._finish_load_error(
                conn=conn,
                generation=generation,
                req_id=req_id,
                media_session_id=media_session_id,
                source_id=source_id,
                transport_id=transport_id,
                media=media,
                url=url,
                reason=str(exc),
            )
            return
        except Exception as exc:
            self._finish_load_error(
                conn=conn,
                generation=generation,
                req_id=req_id,
                media_session_id=media_session_id,
                source_id=source_id,
                transport_id=transport_id,
                media=media,
                url=url,
                reason=f"Unexpected loader error: {exc}",
            )
            return

        # Commit PLAYING state only if still the active generation and not cancelled.
        timer_to_start: Optional[threading.Timer] = None
        with self._state_lock:
            if ctx.is_cancelled() or generation != self._load_generation:
                return
            if self._running_app is None or self._running_app.transport_id != transport_id:
                return
            self._active_fetch = None
            self._active_fetch_conn_id = None
            self._active_load_req_id = None
            self._active_load_source_id = None
            self._active_load_transport_id = None

            title = ""
            metadata = media.get("metadata")
            if isinstance(metadata, dict) and isinstance(metadata.get("title"), str):
                title = metadata["title"]
            self._running_app.status_text = f"Casting: {title}" if title else "Default Media Receiver"

            self._media_state = MediaPlaybackState(
                media_session_id=media_session_id,
                media=media,
                player_state="BUFFERING" if self.hold_loads else "PLAYING" if autoplay else "PAUSED",
                idle_reason=None,
                playback_rate=1.0 if autoplay else 0.0,
                current_time=0.0,
                owner_conn_id=conn.conn_id,
                owner_source_id=source_id,
            )
            status_payload = self._media_status_payload_locked(req_id)

            if self.end_after is not None and self.end_after >= 0:
                timer_to_start = threading.Timer(
                    self.end_after,
                    self._trigger_end_after,
                    kwargs={
                        "conn": conn,
                        "generation": generation,
                        "media_session_id": media_session_id,
                        "source_id": source_id,
                        "transport_id": transport_id,
                    },
                )
                timer_to_start.daemon = True
                self._end_timer = timer_to_start

        self.logger.log(
            "load_succeeded",
            conn_id=conn.conn_id,
            request_id=req_id,
            media_session_id=media_session_id,
            url=url,
            media_playlist_url=summary["media_playlist_url"],
            segments_ok=summary["segments_ok"],
            segment_urls=summary["segment_urls"],
            ignored_keys=summary["ignored_keys"],
            ignored_maps=summary["ignored_maps"],
        )

        conn.send_json(
            source_id=transport_id,
            destination_id=source_id,
            namespace=NS_MEDIA,
            payload=status_payload,
        )

        if timer_to_start is not None:
            timer_to_start.start()

    def _finish_load_error(
        self,
        *,
        conn: CastConnection,
        generation: int,
        req_id: int,
        media_session_id: int,
        source_id: str,
        transport_id: str,
        media: dict[str, Any],
        url: str,
        reason: str,
    ) -> None:
        with self._state_lock:
            if generation != self._load_generation or self.stop_event.is_set():
                return
            self._active_fetch = None
            self._active_fetch_conn_id = None
            self._active_load_req_id = None
            self._active_load_source_id = None
            self._active_load_transport_id = None
            self._media_state = None
            idle_entry = self._media_status_entry_locked(
                MediaPlaybackState(
                    media_session_id=media_session_id,
                    media=media,
                    player_state="IDLE",
                    idle_reason="ERROR",
                    playback_rate=0.0,
                )
            )
            idle_payload = self._media_status_payload_locked(0, override_entry=idle_entry)

        self.logger.log(
            "load_failed",
            conn_id=conn.conn_id,
            request_id=req_id,
            media_session_id=media_session_id,
            url=url,
            reason=reason,
        )
        conn.send_json(
            source_id=transport_id,
            destination_id=source_id,
            namespace=NS_MEDIA,
            payload={
                "type": "LOAD_FAILED",
                "requestId": req_id,
                "detailedErrorCode": 104,
                "itemId": 1,
                "customData": {"reason": reason},
            },
        )
        conn.send_json(
            source_id=transport_id,
            destination_id=source_id,
            namespace=NS_MEDIA,
            payload=idle_payload,
        )

    def _trigger_end_after(
        self,
        *,
        conn: CastConnection,
        generation: int,
        media_session_id: int,
        source_id: str,
        transport_id: str,
    ) -> None:
        with self._state_lock:
            if (
                self.stop_event.is_set()
                or generation != self._load_generation
                or self._media_state is None
                or self._media_state.media_session_id != media_session_id
            ):
                return
            self._end_timer = None
            finished_state = MediaPlaybackState(
                media_session_id=media_session_id,
                media=self._media_state.media,
                player_state="IDLE",
                idle_reason="FINISHED",
                playback_rate=0.0,
                current_time=self._media_state.current_time,
            )
            self._media_state = None
            idle_entry = self._media_status_entry_locked(finished_state)
            idle_payload = self._media_status_payload_locked(0, override_entry=idle_entry)

        self.logger.log(
            "end_after_triggered",
            conn_id=conn.conn_id,
            media_session_id=media_session_id,
            seconds=self.end_after,
        )
        conn.send_json(
            source_id=transport_id,
            destination_id=source_id,
            namespace=NS_MEDIA,
            payload=idle_payload,
        )


def _safe_request_id(value: Any) -> int:
    if isinstance(value, int) and not isinstance(value, bool):
        return value
    return 0


def _is_valid_http_url(url: str) -> bool:
    parsed = urllib.parse.urlsplit(url.strip())
    return parsed.scheme.lower() in ("http", "https") and bool(parsed.hostname)


class CastConnection:
    """Handles one TLS Castv2 client connection."""

    def __init__(
        self,
        sock: ssl.SSLSocket,
        peer: Any,
        server: CastReceiverServer,
        logger: JsonLineLogger,
        stop_event: threading.Event,
    ) -> None:
        self.sock = sock
        self.peer = str(peer)
        self.server = server
        self.logger = logger
        self.stop_event = stop_event
        self.conn_id = server.register_connection(self)
        self.virtual_connections: set[tuple[str, str]] = set()
        self._send_lock = threading.Lock()
        self._closed = threading.Event()

    def request_close(self) -> None:
        self._closed.set()

    def close(self) -> None:
        self._closed.set()
        with self._send_lock:
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                self.sock.close()
            except OSError:
                pass

    def send_json(
        self,
        *,
        source_id: str,
        destination_id: str,
        namespace: str,
        payload: dict[str, Any],
    ) -> bool:
        if self._closed.is_set() or self.stop_event.is_set():
            return False
        payload_text = json.dumps(payload, separators=(",", ":"))
        msg = CastMessage(
            source_id=source_id,
            destination_id=destination_id,
            namespace=namespace,
            payload_utf8=payload_text,
            protocol_version=0,
            payload_type=0,
        )
        try:
            body = encode_cast_message(msg)
            frame = struct.pack(">I", len(body)) + body
            with self._send_lock:
                if self._closed.is_set():
                    return False
                send_all_bounded(self.sock, frame, self.stop_event, self._closed)
        except OSError as exc:
            self.logger.log("error", conn_id=self.conn_id, scope="send", error=str(exc))
            self._closed.set()
            return False

        self.logger.log(
            "cast_message",
            conn_id=self.conn_id,
            direction="out",
            protocol_version=0,
            source_id=source_id,
            destination_id=destination_id,
            namespace=namespace,
            payload_type=0,
            payload=payload,
        )
        return True

    def serve(self) -> None:
        self.logger.log("client_connected", conn_id=self.conn_id, peer=self.peer)
        try:
            self.sock.settimeout(SOCKET_POLL_TIMEOUT_SEC)
            while not self.stop_event.is_set() and not self._closed.is_set():
                msg = read_cast_frame(self.sock, self.stop_event, self._closed)
                if msg is None:
                    break
                self.server.handle_message(self, msg)
        except (EOFError, CastProtocolError) as exc:
            if not self.stop_event.is_set() and not self._closed.is_set():
                self.logger.log("error", conn_id=self.conn_id, scope="receive", error=str(exc))
        except Exception as exc:
            if not self.stop_event.is_set() and not self._closed.is_set():
                self.logger.log("error", conn_id=self.conn_id, scope="connection", error=str(exc))
        finally:
            self.close()
            self.server.unregister_connection(self.conn_id)
            self.logger.log("client_disconnected", conn_id=self.conn_id, peer=self.peer)


# ---------------------------------------------------------------------------
# Runtime TLS certificate generation, Bonjour advertisement, and readiness
# ---------------------------------------------------------------------------


def generate_ephemeral_cert(temp_dir: str) -> tuple[str, str]:
    """Generate a runtime-only self-signed cert/key in TemporaryDirectory."""
    cert_path = os.path.join(temp_dir, "fake-cast-cert.pem")
    key_path = os.path.join(temp_dir, "fake-cast-key.pem")
    cmd = [
        "/usr/bin/openssl",
        "req",
        "-x509",
        "-newkey",
        "rsa:2048",
        "-nodes",
        "-keyout",
        key_path,
        "-out",
        cert_path,
        "-days",
        "1",
        "-subj",
        f"/CN={FRIENDLY_NAME}",
    ]
    result = subprocess.run(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode != 0:
        err = result.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"/usr/bin/openssl failed (exit {result.returncode}): {err}")
    return cert_path, key_path


def start_bonjour_advertisement(port: int, logger: JsonLineLogger) -> subprocess.Popen[bytes]:
    """Advertise the fake receiver via macOS dns-sd with fixed fn and md."""
    txt_records = [
        f"id={FAKE_DEVICE_ID}",
        "ve=05",
        "ca=4101",
        "st=0",
        f"fn={FRIENDLY_NAME}",
        f"md={FAKE_MODEL_NAME}",
    ]
    cmd = [
        "/usr/bin/dns-sd",
        "-R",
        FRIENDLY_NAME,
        SERVICE_TYPE,
        SERVICE_DOMAIN,
        str(port),
        *txt_records,
    ]
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )
    logger.log(
        "bonjour_started",
        pid=proc.pid,
        service_type=SERVICE_TYPE,
        domain=SERVICE_DOMAIN,
        name=FRIENDLY_NAME,
        port=port,
        txt=txt_records,
    )
    return proc


def stop_bonjour_advertisement(
    proc: Optional[subprocess.Popen[bytes]],
    logger: Optional[JsonLineLogger] = None,
) -> None:
    if proc is None:
        return
    if proc.poll() is None:
        try:
            proc.terminate()
            proc.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            try:
                proc.kill()
                proc.wait(timeout=2.0)
            except OSError:
                pass
        except OSError:
            pass
    if proc.stderr is not None:
        try:
            proc.stderr.close()
        except OSError:
            pass
    if logger is not None:
        logger.log("bonjour_stopped", pid=proc.pid)


def write_ready_file(
    path: str,
    *,
    host: str,
    port: int,
    advertised: bool,
) -> None:
    """Atomically write readiness metadata for deterministic test runners."""
    payload = {
        "host": host,
        "port": port,
        "pid": os.getpid(),
        "friendlyName": FRIENDLY_NAME,
        "modelName": FAKE_MODEL_NAME,
        "serviceType": SERVICE_TYPE,
        "advertised": advertised,
    }
    abs_path = os.path.abspath(path)
    parent = os.path.dirname(abs_path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".ready-", suffix=".tmp", dir=parent or None)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, separators=(",", ":"), sort_keys=True)
            handle.write("\n")
            handle.flush()
        os.replace(tmp_path, abs_path)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def validate_bind_host(raw_host: str) -> tuple[str, int]:
    """Validate explicit unicast bind IP; forbid wildcard 0.0.0.0 / ::."""
    try:
        ip = ipaddress.ip_address(raw_host)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(
            f"--host must be an explicit IP address (got {raw_host!r})"
        ) from exc
    if ip.is_unspecified:
        raise argparse.ArgumentTypeError(
            "Wildcard bind addresses (0.0.0.0 / ::) are not allowed; use 127.0.0.1 or an exact LAN IP"
        )
    if ip.is_multicast:
        raise argparse.ArgumentTypeError(f"Multicast bind address is not allowed: {raw_host}")
    family = socket.AF_INET6 if ip.version == 6 else socket.AF_INET
    return (str(ip), family)


def validate_port(raw_port: str) -> int:
    try:
        port = int(raw_port)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"--port must be an integer (got {raw_port!r})") from exc
    if not (0 <= port <= 65535):
        raise argparse.ArgumentTypeError("--port must be between 0 and 65535")
    return port


def validate_end_after(raw_seconds: str) -> float:
    try:
        seconds = float(raw_seconds)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"--end-after must be a number (got {raw_seconds!r})") from exc
    if seconds < 0:
        raise argparse.ArgumentTypeError("--end-after must be >= 0")
    return seconds


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="fake-cast-receiver.py",
        usage=USAGE_TEXT,
        description=(
            "Listens for Castv2 TLS connections on loopback or an explicit LAN IP, "
            "verifies loaded HLS playlists and segments, and logs JSON lines."
        ),
    )
    parser.add_argument(
        "--host",
        default="127.0.0.1",
        help="Explicit loopback or LAN IPv4/IPv6 address to bind (default: 127.0.0.1; forbids 0.0.0.0).",
    )
    parser.add_argument(
        "--port",
        type=validate_port,
        default=8009,
        help="TCP port to listen on; pass 0 for an ephemeral port (default: 8009).",
    )
    parser.add_argument(
        "--log",
        dest="log_path",
        default=None,
        help="Write JSON-lines protocol and HTTP fetch logs to PATH (default: stdout).",
    )
    parser.add_argument(
        "--ready-file",
        dest="ready_file",
        default=None,
        help="Write JSON {host, port, pid, friendlyName, modelName} once listening.",
    )
    parser.add_argument(
        "--advertise",
        action="store_true",
        help='Advertise _googlecast._tcp via dns-sd -R with fixed fn="Antenna Test TV" and fake md.',
    )
    parser.add_argument(
        "--reject-load",
        action="store_true",
        help="RED control: reject every LOAD with LOAD_FAILED and IDLE/ERROR without fetching.",
    )
    parser.add_argument(
        "--end-after",
        type=validate_end_after,
        default=None,
        metavar="SECONDS",
        help="RED control: emit IDLE/FINISHED this many seconds after entering PLAYING.",
    )
    parser.add_argument(
        "--control",
        action="store_true",
        help="Read commands from stdin, one per line: vanish, refuse on|off, silent on|off, hold on|off, hold-launch on|off, stall, volume LEVEL, home, break-media. "
        "The receiver stops when stdin closes.",
    )
    return parser


def main(argv: Optional[list[str]] = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    try:
        bind_host, addr_family = validate_bind_host(args.host)
    except argparse.ArgumentTypeError as exc:
        parser.error(str(exc))

    stop_event = threading.Event()
    stop_reason = ["normal"]

    def handle_signal(signum: int, _frame: Any) -> None:
        try:
            sig_name = signal.Signals(signum).name
        except ValueError:
            sig_name = str(signum)
        stop_reason[0] = sig_name
        stop_event.set()

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)

    logger = JsonLineLogger(args.log_path)
    temp_dir = tempfile.TemporaryDirectory(prefix="antenna-fake-cast-")
    bonjour_proc: Optional[subprocess.Popen[bytes]] = None
    listen_sock: Optional[socket.socket] = None
    receiver_server: Optional[CastReceiverServer] = None
    client_threads: list[threading.Thread] = []

    def cleanup_resources() -> None:
        nonlocal bonjour_proc
        if bonjour_proc is not None:
            proc = bonjour_proc
            bonjour_proc = None
            stop_bonjour_advertisement(proc, logger)
        try:
            temp_dir.cleanup()
        except OSError:
            pass

    atexit.register(cleanup_resources)

    try:
        cert_path, key_path = generate_ephemeral_cert(temp_dir.name)
        ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ssl_ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ssl_ctx.load_cert_chain(certfile=cert_path, keyfile=key_path)

        listen_sock = socket.socket(addr_family, socket.SOCK_STREAM)
        listen_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listen_sock.bind((bind_host, args.port))
        listen_sock.listen(16)
        listen_sock.settimeout(SOCKET_POLL_TIMEOUT_SEC)

        bound_sockname = listen_sock.getsockname()
        bound_host = bound_sockname[0]
        bound_port = int(bound_sockname[1])

        receiver_server = CastReceiverServer(
            host=bound_host,
            port=bound_port,
            logger=logger,
            reject_load=args.reject_load,
            end_after=args.end_after,
            stop_event=stop_event,
        )

        if args.control:
            def read_commands() -> None:
                for line in sys.stdin:
                    receiver_server.control(line)
                stop_event.set()

            threading.Thread(target=read_commands, daemon=True, name="control").start()

        if args.advertise:
            bonjour_proc = start_bonjour_advertisement(bound_port, logger)

        if args.ready_file:
            write_ready_file(
                args.ready_file,
                host=bound_host,
                port=bound_port,
                advertised=bool(args.advertise),
            )

        logger.log(
            "receiver_started",
            host=bound_host,
            port=bound_port,
            pid=os.getpid(),
            friendly_name=FRIENDLY_NAME,
            model_name=FAKE_MODEL_NAME,
            advertised=bool(args.advertise),
            reject_load=bool(args.reject_load),
            end_after=args.end_after,
        )

        while not stop_event.is_set():
            try:
                raw_client, peer = listen_sock.accept()
            except (socket.timeout, TimeoutError):
                continue
            except OSError as exc:
                if stop_event.is_set():
                    break
                logger.log("error", scope="accept", error=str(exc))
                continue

            def handle_accepted(client_sock: socket.socket, client_peer: Any) -> None:
                tls_sock: Optional[ssl.SSLSocket] = None
                if receiver_server is not None and receiver_server.refuse_connections:
                    logger.log("connection_refused", peer=str(client_peer))
                    client_sock.close()
                    return
                if receiver_server is not None and receiver_server.silent:
                    stop_event.wait()
                    client_sock.close()
                    return
                try:
                    client_sock.settimeout(5.0)
                    tls_sock = ssl_ctx.wrap_socket(client_sock, server_side=True)
                except (ssl.SSLError, OSError) as exc:
                    logger.log("error", scope="tls_handshake", peer=str(client_peer), error=str(exc))
                    try:
                        client_sock.close()
                    except OSError:
                        pass
                    return
                assert receiver_server is not None
                conn = CastConnection(tls_sock, client_peer, receiver_server, logger, stop_event)
                conn.serve()

            thread = threading.Thread(
                target=handle_accepted,
                args=(raw_client, peer),
                daemon=True,
                name="cast-client",
            )
            thread.start()
            client_threads = [t for t in client_threads if t.is_alive()]
            client_threads.append(thread)

        return 0
    except Exception as exc:
        logger.log("error", scope="main", error=str(exc))
        print(f"fake-cast-receiver error: {exc}", file=sys.stderr)
        return 1
    finally:
        stop_event.set()
        logger.log("receiver_stopping", reason=stop_reason[0])
        if listen_sock is not None:
            try:
                listen_sock.close()
            except OSError:
                pass
        if receiver_server is not None:
            receiver_server.cancel_all()
        for thread in client_threads:
            thread.join(timeout=1.0)
        cleanup_resources()
        logger.log("receiver_stopped", reason=stop_reason[0])
        logger.close()


if __name__ == "__main__":
    raise SystemExit(main())
