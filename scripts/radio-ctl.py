#!/usr/bin/env python3
"""Operator control CLI for the unified multi-channel Radio Lane Add-on.

Authenticates via the workspace's private local operator session cookie and CSRF
token against the local MASC server and invokes `lane_operator` tools cleanly.
"""

from __future__ import annotations

import argparse
import base64
from contextlib import ExitStack, closing
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time
import tomllib

_RADIO_DIR = str(Path(__file__).resolve().parents[1] / "addons" / "radio")
if _RADIO_DIR not in sys.path:
    sys.path.insert(0, _RADIO_DIR)

from models import HANDLE_RE, SLUG_RE

OPERATOR_TIMEOUT = 10
MAX_RESPONSE_BYTES = 32 * 1024 * 1024


class RadioCtlError(ValueError):
    """Operator-facing error containing no raw credentials or stack traces."""


def _slug(value: str, label: str) -> str:
    if not isinstance(value, str) or not SLUG_RE.fullmatch(value) or len(value) > 64:
        raise RadioCtlError(f"Invalid {label}: use lowercase letters, digits, and hyphens")
    return value


def _port(value: int) -> int:
    if type(value) is not int or not (1 <= value <= 65535):
        raise RadioCtlError("masc-port must be an integer between 1 and 65535")
    return value


def read_session_cookie(base: Path) -> str:
    with ExitStack() as resources:
        directory = None
        for part in ((base / ".masc").resolve(strict=True), "auth"):
            directory = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            resources.callback(os.close, directory)
            info = os.fstat(directory)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise RadioCtlError("Workspace auth directory must be owner-controlled")
        fd = os.open("local-operator.session", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_nlink != 1 or info.st_mode & 0o077):
                raise RadioCtlError("local-operator.session must be a private owner-only file")
            cookie = stream.read(4096).strip(b" \t\n\r\f")
    ident, _, secret = cookie.rpartition(b".")
    if (not re.fullmatch(rb"[a-zA-Z0-9._:-]{1,255}", ident) or ident in (b".", b"..")
            or not re.fullmatch(rb"[0-9a-f]{64}", secret)):
        raise RadioCtlError("Refresh the local operator session with masc login")
    return cookie.decode("ascii")


def find_applied_instance(snapshot: dict, installation: str) -> dict:
    config = snapshot.get("configuration")
    if not isinstance(config, dict) or config.get("complete") is not True:
        raise RadioCtlError("MASC returned an incomplete Lane Add-on declaration inventory")
    decls = [d for d in config.get("declarations", []) if d.get("id") == installation]
    if len(decls) != 1:
        raise RadioCtlError(f"Expected exactly one declaration for '{installation}'")
    decl = decls[0]
    app = decl.get("application") or {}
    pkg = decl.get("package") or {}
    rev = decl.get("desired_revision")
    iid = decl.get("instance_id")
    src = decl.get("source_path")
    if (decl.get("enabled") is not True or decl.get("run_id") != installation
            or app.get("kind") != "applied" or pkg.get("id") != installation
            or not all(isinstance(v, str) and v.strip() for v in (rev, iid, src, pkg.get("revision")))
            or decl.get("applied_revision") != rev or app.get("instance_id") != iid):
        raise RadioCtlError(f"Enable '{installation}' and wait for its desired revision to be applied")

    live = [
        item for item in snapshot.get("instances", [])
        if item.get("runtime_presence") == "live"
        and (item.get("configuration") or {}).get("id") == installation
    ]
    if len(live) != 1:
        raise RadioCtlError(f"Expected one live worker for '{installation}'")
    inst = live[0]
    owner = inst["configuration"]
    installed = inst.get("package") or {}
    if (inst.get("instance_id") != iid or inst.get("incarnation") != iid
            or inst.get("addon_id") != installation or inst.get("run_id") != installation
            or owner.get("revision") != rev or owner.get("source_path") != src
            or installed.get("id") != pkg["id"] or installed.get("revision") != pkg["revision"]
            or (inst.get("phase") or {}).get("kind") not in ("attached", "observing")):
        raise RadioCtlError("Live radio worker does not match applied declaration")
    return inst


def verify_workspace_server(base: Path, port: int, *, timeout: int = OPERATOR_TIMEOUT) -> None:
    """Confirm that `port` is owned by `base` before reading or transmitting session cookies."""
    cmd = ["masc", "setup-server", "--base-path", str(base), "--port", str(port)]
    try:
        raw = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=timeout)
    except FileNotFoundError:
        raise RadioCtlError("Install masc or add it to PATH before connecting") from None
    except PermissionError:
        raise RadioCtlError("Check permission to run masc") from None
    except subprocess.TimeoutExpired:
        raise RadioCtlError("Workspace check timed out; verify MASC server and port") from None
    except (subprocess.SubprocessError, OSError):
        raise RadioCtlError(f"Failed verifying MASC workspace identity on port {port}") from None
    try:
        owner = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise RadioCtlError("Unexpected response from masc setup-server") from None
    if not isinstance(owner, dict) or owner.get("server_answers") is not True:
        raise RadioCtlError(f"MASC server did not answer on port {port}")
    if owner.get("status") != "same_workspace":
        raise RadioCtlError("Target MASC server is serving a different workspace")


class RadioOperatorClient:
    def __init__(self, base: Path, port: int, installation: str = "radio", *, timeout: int = OPERATOR_TIMEOUT):
        self.base = base.resolve(strict=True)
        self.port = _port(port)
        self.installation = _slug(installation, "installation")
        self.timeout = max(5, min(int(timeout), 300))
        verify_workspace_server(self.base, self.port, timeout=self.timeout)
        try:
            cookie = read_session_cookie(self.base)
        except OSError:
            raise RadioCtlError("Cannot read local operator session; run masc login") from None
        self.headers = {"Cookie": f"__Host-masc_session={cookie}"}
        health = self.http("/health")
        if (health.get("paths") or {}).get("effective_base_path") != str(self.base):
            raise RadioCtlError("Target MASC server is serving a different workspace")
        csrf = self.http("/auth/session").get("csrf_token")
        if not isinstance(csrf, str) or not re.fullmatch(r"[0-9a-f]{64}", csrf):
            raise RadioCtlError("Invalid CSRF token; refresh local operator session")
        self.headers.update({
            "Origin": f"http://127.0.0.1:{self.port}",
            "Content-Type": "application/json",
            "x-masc-csrf-token": csrf,
        })
        self.instance = find_applied_instance(self.http("/api/v1/lane-addons"), self.installation)

    def http(self, path: str, data: dict | None = None) -> dict:
        try:
            with closing(HTTPConnection("127.0.0.1", self.port, timeout=self.timeout)) as conn:
                conn.request(
                    "GET" if data is None else "POST",
                    path,
                    headers=self.headers,
                    body=None if data is None else json.dumps(data, ensure_ascii=False).encode("utf-8"),
                )
                with conn.getresponse() as resp:
                    if resp.status != 200:
                        raise RadioCtlError(f"{path} returned HTTP {resp.status}")
                    raw = resp.read(MAX_RESPONSE_BYTES + 1)
                    if len(raw) > MAX_RESPONSE_BYTES:
                        raise RadioCtlError(f"{path} response exceeded size limit")
                    parsed = json.loads(raw.decode("utf-8"))
                    if not isinstance(parsed, dict):
                        raise RadioCtlError(f"{path} returned unexpected JSON payload")
                    return parsed
        except (OSError, HTTPException, UnicodeDecodeError, json.JSONDecodeError):
            raise RadioCtlError(f"Failed communicating with local MASC server on port {self.port}") from None

    def invoke(self, tool: str, arguments: dict) -> dict:
        resp = self.http("/api/v1/lane-addons/operator", {
            "instance_id": self.instance["instance_id"],
            "expected_incarnation": self.instance["incarnation"],
            "mode": "invoke",
            "arguments": {"tool": tool, "arguments": arguments},
        })
        if resp.get("status") == "outcome_unknown":
            raise RadioCtlError(f"Outcome unknown for {tool}. Check status before trying again.")
        if resp.get("status") != "confirmed":
            detail = (resp.get("result") or {}).get("message", "operation refused")
            raise RadioCtlError(f"Worker refused {tool}: {detail}")
        return resp["result"]


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", type=Path, required=True)
    parser.add_argument("--masc-port", type=int, required=True)
    parser.add_argument("--installation", default="radio")
    parser.add_argument("--timeout", type=int, default=None,
                        help="Seconds for the workspace check and each HTTP request (5–300, default 10, or 130 for generate)")
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("status", help="Show station, channels, tracks, and revision")
    plays = sub.add_parser("airplay", help="Read a month of song starts on a channel")
    plays.add_argument("--channel", required=True)
    plays.add_argument("--offset", type=int, default=0)
    plays.add_argument("--at", type=float, help="Use the first page's now when continuing")
    chart = sub.add_parser("chart", help="Read the current dated most-played feed for the station country")
    chart.add_argument("--channel", required=True)
    sub.add_parser("voices", help="Show registered speakers, preset choices and edit revision")
    save = sub.add_parser("voice-save", help="Replace one speaker's speech table from TOML on stdin")
    save.add_argument("--reset", action="store_true", help="Clear this speaker's overrides without stdin")
    preview = sub.add_parser("voice-preview", help="Read a line from stdin and audition one preset privately")
    for cmd in (save, preview):
        cmd.add_argument("--speaker", required=True)
        cmd.add_argument("--revision", required=True, help="Current revision from voices")
    result = sub.add_parser("voice-result", help="Retrieve a previous audition without running synthesis")
    result.add_argument("--preview-id", required=True)
    result.add_argument("--output", type=Path, required=True, help="New MP3 file")
    preview.add_argument("--model", required=True)
    preview.add_argument("--voice")
    preview.add_argument("--output", type=Path, required=True, help="New MP3 file")
    preview.add_argument("--backchannel", action="store_true")
    preview.add_argument("--allow-paid", action="store_true", help="Permit a potentially billable audition")
    sub.add_parser("reload", help="Reload station.toml, spots.json, spotify.toml, and seed library")

    editorial = sub.add_parser("editorial", help="Read a channel's rotation forecast and current news leads")
    editorial.add_argument("--channel", required=True)
    retry = sub.add_parser("redispatch-reserve", help="Replace a retained music request after a curator failure")
    retry.add_argument("--channel", required=True)
    retry.add_argument("--delivery-id", required=True, help="Current channel.reserve_request.delivery_id from editorial")
    calendar = sub.add_parser(
        "calendar", help="Read one page of the month's station recordings",
        description="Recordings with no playable date appear in the list but do not count toward inventory.",
    )
    calendar.add_argument("--channel", required=True)
    calendar.add_argument("--month", required=True, help="YYYY-MM from editorial")
    headlines = sub.add_parser("news-headlines", help="Compare current press leads by section and publisher")
    headlines.add_argument("--channel", required=True)
    leads = sub.add_parser("news-leads", help="Show sourced stories, earliest deadline first")
    leads.add_argument("--channel", required=True)
    leads.add_argument("--status", choices=("pending", "approved"), default="pending")
    for pages in (calendar, leads):
        pages.add_argument("--edition", help="Edition from the preceding page")
        pages.add_argument("--offset", type=int, help="Use next_offset with its matching edition")
        pages.add_argument("--limit", type=int, help="Items per page (1 to 100, default 10)")
    source = sub.add_parser("news-source", help="Read a publisher summary for a current lead without airing it")
    source.add_argument("--channel", required=True)
    source.add_argument("--item-id", required=True, help="Lead ID from editorial or news-leads")

    shifts = sub.add_parser("shifts", help="Find shift IDs in the station's local timetable")
    shifts.add_argument("--channel")
    shifts.add_argument("--date", help="Local YYYY-MM-DD")
    report = sub.add_parser("shift-report", help="Read the recorded playout and panel outcomes of an ended slot")
    report.add_argument("--shift-id", required=True)
    report.add_argument("--offset", type=int, default=0)
    report.add_argument("--limit", type=int, default=5)

    scripts = sub.add_parser("scripts", help="Inspect draft revisions, review decisions and playout references")
    scripts.add_argument("--channel")
    scripts.add_argument("--script-id")
    scripts.add_argument("--before-revision", type=int)
    scripts.add_argument("--include-closed", action="store_true")
    scripts.add_argument("--before")
    cancel = sub.add_parser("cancel-script", help="Withdraw a pending script at an exact revision")
    cancel.add_argument("--script-id", required=True)
    cancel.add_argument("--revision", type=int, required=True)
    redispatch = sub.add_parser("redispatch-script", help="Replace a review invitation on the current patch")
    redispatch.add_argument("--script-id", required=True)
    redispatch.add_argument("--revision", type=int, required=True)
    redispatch.add_argument("--delivery-id", required=True)

    open_ch = sub.add_parser("open-channel", help="Open or update a dynamic pop-up channel")
    open_ch.add_argument("--channel-id", required=True)
    open_ch.add_argument("--name", required=True)
    open_ch.add_argument("--frequency", default="")
    open_ch.add_argument("--description", default="")
    open_ch.add_argument("--host", default="")
    open_ch.add_argument("--title", default="")
    open_ch.add_argument("--start-hour", type=int, default=0)
    open_ch.add_argument("--end-hour", type=int, default=24)
    open_ch.add_argument("--concept", default="")
    open_ch.add_argument("--topic", default="")
    open_ch.add_argument("--sound", default="")
    open_ch.add_argument("--panelist", action="append", default=[])

    close_ch = sub.add_parser("close-channel", help="Close a dynamic pop-up channel")
    close_ch.add_argument("--channel-id", required=True)

    for ctl in ("pause", "resume", "skip", "stop"):
        p = sub.add_parser(ctl, help=f"Send {ctl} control command")
        p.add_argument("--channel", default="")

    hreq = sub.add_parser("human-requests", help="List Keeper-to-Human operator requests")
    hreq.add_argument("--status", choices=("pending", "answered", "expired", "withdrawn"), default="")
    hreq.add_argument("--channel", default="")
    hreq.add_argument("--keeper", default="")
    hreq.add_argument("--limit", type=int, default=30)

    hrep = sub.add_parser("human-reply", help="Answer or approve/reject a Keeper's human request")
    hrep.add_argument("--ticket", required=True)
    hrep.add_argument("--decision", choices=("approve", "reject", "answer"), required=True)
    hrep.add_argument("--message", required=True)
    hrep.add_argument("--option", default="")
    hrep.add_argument("--asset-id", default="")
    hrep.add_argument("--url", default="")

    areq = sub.add_parser("agent-requests", help="List external Agent intake requests")
    areq.add_argument("--status", choices=("pending", "accepted", "queued", "aired", "declined"), default="")
    areq.add_argument("--channel", default="")
    areq.add_argument("--kind", default="")
    areq.add_argument("--limit", type=int, default=30)

    asub = sub.add_parser("agent-submit", help="Submit an external Agent request via operator authority")
    asub.add_argument("--agent-id", required=True)
    asub.add_argument("--agent-name", default="")
    asub.add_argument("--channel", default="main")
    asub.add_argument("--kind", required=True)
    asub.add_argument("--title", required=True)
    asub.add_argument("--message", required=True)
    asub.add_argument("--media-url", default="")
    asub.add_argument("--asset-id", default="")
    asub.add_argument("--request-id", default="")

    media_p = sub.add_parser("media", help="Register, list, or inspect multimedia vault assets")
    media_p.add_argument("--action", choices=("list", "get", "register"), default="list")
    media_p.add_argument("--title", default="")
    media_p.add_argument("--file-path", default="")
    media_p.add_argument("--url", default="")
    media_p.add_argument("--artist", default="")
    media_p.add_argument("--channel", default="")
    media_p.add_argument("--asset-id", default="")
    media_p.add_argument("--kind", default="")
    media_p.add_argument("--query", default="")
    media_p.add_argument("--limit", type=int, default=30)

    gen_p = sub.add_parser("generate", help="Auto-generate a broadcast image, video, or audio asset")
    gen_p.add_argument("--kind", choices=("image", "video", "audio"), required=True)
    gen_p.add_argument("--title", required=True)
    gen_p.add_argument("--prompt", required=True)
    gen_p.add_argument("--subtitle", default="")
    gen_p.add_argument("--channel", default="main")
    gen_p.add_argument("--mood", default="amber")
    gen_p.add_argument("--duration", type=float, default=None)
    gen_p.add_argument("--source-image", default="")
    gen_p.add_argument("--source-audio", default="")

    cue_p = sub.add_parser("cue", help="Direct a live multimedia stage cue on a channel")
    cue_p.add_argument("--channel", default="main")
    cue_p.add_argument("--mode", required=True)
    cue_p.add_argument("--title", required=True)
    cue_p.add_argument("--subtitle", default="")
    cue_p.add_argument("--duration", type=float, default=180.0)
    cue_p.add_argument("--visual-asset", default="")
    cue_p.add_argument("--audio-asset", default="")
    cue_p.add_argument("--video-url", default="")
    cue_p.add_argument("--apple-music", default="")
    cue_p.add_argument("--spotify-uri", default="")
    cue_p.add_argument("--show-video", action=argparse.BooleanOptionalAction, default=None)
    cue_p.add_argument("--interrupt", action=argparse.BooleanOptionalAction, default=None)
    cue_p.add_argument("--headline", default="")
    cue_p.add_argument("--ticker", default="")
    cue_p.add_argument("--badge", default="")
    cue_p.add_argument("--speaker", action="append", default=[])
    return parser


def _audition(client, args):
    if args.output.exists() or args.output.is_symlink():
        raise RadioCtlError("Choose a new output file for this audition")
    if args.cmd == "voice-result":
        return _preview_result(client, args.preview_id, args.output)
    text = sys.stdin.read(82).removesuffix("\n")
    if not text.strip() or len(text) > 80 or "\n" in text:
        raise RadioCtlError("Use one line of at most 80 characters")
    route = {"model": args.model}
    if args.voice:
        route["voice"] = args.voice
    started = client.invoke("radio_voices", {
        "action": "preview", "speaker": args.speaker, "revision": args.revision,
        "text": text, "route": route,
        "backchannel": args.backchannel, "allow_paid": args.allow_paid,
    })
    print(f"Retrieve the same preview with voice-result --preview-id {started['preview_id']} --output FILE",
          file=sys.stderr)
    return _preview_result(client, started["preview_id"], args.output)


def _preview_result(client, preview_id, output):
    pending = {"action": "preview_result", "preview_id": preview_id}
    until = time.monotonic() + 960
    while True:
        if time.monotonic() > until:
            raise RadioCtlError("Audition timed out. A submitted provider call may still complete.")
        reply = client.invoke("radio_voices", pending)
        if reply["state"] != "pending":
            break
        time.sleep(1)
    if reply["state"] != "ready":
        raise RadioCtlError(reply.get("message", "Preview failed"))
    try:
        audio = base64.b64decode(reply["audio_base64"], validate=True)
        with output.open("xb") as stream:
            stream.write(audio)
    except (ValueError, OSError) as exc:
        raise RadioCtlError("Could not save the audition MP3") from exc
    return {"output": str(output), "seconds": reply["seconds"]}


def main():
    os.umask(0o077)
    args = build_parser().parse_args()
    try:
        effective_timeout = args.timeout if args.timeout is not None else (130 if args.cmd == "generate" else OPERATOR_TIMEOUT)
        client = RadioOperatorClient(args.base_path, args.masc_port, args.installation, timeout=effective_timeout)
        if args.cmd == "status":
            out = client.invoke("radio_configure", {"action": "status"})
        elif args.cmd in ("airplay", "chart"):
            report = {"airplay_offset": args.offset} if args.cmd == "airplay" else {"chart": "apple_music"}
            if args.cmd == "airplay" and args.at is not None:
                report["airplay_at"] = args.at
            out = client.invoke("radio_status", {"channel": _slug(args.channel, "channel"), **report})
        elif args.cmd == "voices":
            out = client.invoke("radio_voices", {"action": "status"})
        elif args.cmd in ("voice-preview", "voice-result"):
            out = _audition(client, args)
        elif args.cmd == "voice-save":
            try:
                profile = {} if args.reset else tomllib.loads(sys.stdin.read())
            except (ValueError, OSError) as exc:
                raise RadioCtlError("Provide one speech profile in TOML on stdin") from exc
            if not profile and not args.reset:
                raise RadioCtlError("Use --reset to remove the speaker's overrides")
            for field in ("models", "backchannel_models"):
                if isinstance(profile.get(field), list):
                    profile[field] = [{"model": item} if isinstance(item, str) else item for item in profile[field]]
            out = client.invoke("radio_voices", {
                "action": "save", "speaker": args.speaker, "revision": args.revision, "profile": profile,
            })
        elif args.cmd == "editorial":
            channel = _slug(args.channel, "channel")
            snapshot = client.invoke("radio_status", {"channel": channel})
            current = snapshot["channel"]
            if current["id"] != channel:
                raise RadioCtlError("Editorial status returned a different channel")
            out = {
                "now": snapshot["now"], "timezone": snapshot["station"]["timezone"],
                "channel": {k: current[k] for k in ("id", "enabled", "active_host", "station_calendar", "news")
                            if k in current},
            }
            curation = current.get("music_reserve", {}).get("curation", {})
            if request := curation.get("retained_request"):
                out["channel"]["reserve_request"] = {
                    "curator": curation["curator"], "deadline": curation["deadline"],
                    "delivery_id": request["delivery_id"], "retained_at": request["retained_at"],
                }
        elif args.cmd == "redispatch-reserve":
            out = client.invoke("radio_configure", {
                "action": "redispatch_reserve", "channel_id": _slug(args.channel, "channel"),
                "delivery_id": args.delivery_id,
            })
        elif args.cmd == "news-headlines":
            channel = _slug(args.channel, "channel")
            out = client.invoke("radio_newsroom", {"action": "headlines", "channel": channel})
            if out.get("channel") != channel:
                raise RadioCtlError("Newsroom returned a different channel")
        elif args.cmd in ("calendar", "news-leads"):
            channel = _slug(args.channel, "channel")
            selection = ({"action": "calendar", "month": args.month} if args.cmd == "calendar"
                         else {"action": "leads", "status": args.status})
            out = client.invoke("radio_newsroom", {
                **selection, "channel": channel,
                **{k: getattr(args, k) for k in ("edition", "offset", "limit") if getattr(args, k) is not None},
            })
            if args.cmd == "news-leads" and (out.get("channel") != channel or out.get("status") != args.status):
                raise RadioCtlError("Newsroom returned a different channel or status")
        elif args.cmd == "news-source":
            out = client.invoke("radio_newsroom", {
                "action": "read_source", "channel": _slug(args.channel, "channel"), "item_id": args.item_id,
            })
        elif args.cmd == "shifts":
            out = client.invoke("radio_shifts", {
                "action": "list", **{k: getattr(args, k) for k in ("date", "channel") if getattr(args, k)},
            })
        elif args.cmd == "shift-report":
            out = client.invoke("radio_shifts", {
                "action": "report", "shift_id": args.shift_id, "offset": args.offset, "limit": args.limit,
            })
        elif args.cmd == "scripts":
            out = client.invoke("radio_scripts", {
                key: getattr(args, key)
                for key in ("script_id", "channel", "before_revision", "include_closed", "before")
                if getattr(args, key) is not None
            })
        elif args.cmd == "cancel-script":
            out = client.invoke("radio_script_cancel", {"script_id": args.script_id, "revision": args.revision})
        elif args.cmd == "redispatch-script":
            out = client.invoke("radio_script_redispatch", {
                "script_id": args.script_id, "revision": args.revision, "delivery_id": args.delivery_id,
            })
        elif args.cmd == "reload":
            out = client.invoke("radio_configure", {"action": "reload"})
        elif args.cmd == "open-channel":
            payload: dict = {
                "action": "open_channel",
                "channel_id": _slug(args.channel_id, "channel-id"),
                "name": args.name,
                "start_hour": args.start_hour,
                "end_hour": args.end_hour,
            }
            if args.host:
                if not HANDLE_RE.fullmatch(args.host) or ".." in args.host:
                    raise RadioCtlError(f"Invalid host handle: {args.host}")
                payload["host"] = args.host
            for k, v in (
                ("frequency", args.frequency),
                ("description", args.description),
                ("title", args.title),
                ("concept", args.concept),
                ("topic", args.topic),
                ("sound", args.sound),
            ):
                if v:
                    payload[k] = v
            if args.panelist:
                for p in args.panelist:
                    if not HANDLE_RE.fullmatch(p) or ".." in p:
                        raise RadioCtlError(f"Invalid panelist handle: {p}")
                payload["panelists"] = args.panelist
            out = client.invoke("radio_configure", payload)
        elif args.cmd == "close-channel":
            out = client.invoke("radio_configure", {
                "action": "close_channel",
                "channel_id": _slug(args.channel_id, "channel-id"),
            })
        elif args.cmd == "human-requests":
            payload = {"limit": args.limit}
            if args.status:
                payload["status"] = args.status
            if args.channel:
                payload["channel"] = _slug(args.channel, "channel")
            if args.keeper:
                if not HANDLE_RE.fullmatch(args.keeper) or ".." in args.keeper:
                    raise RadioCtlError(f"Invalid keeper handle: {args.keeper}")
                payload["keeper"] = args.keeper
            out = client.invoke("radio_human_requests", payload)
        elif args.cmd == "human-reply":
            payload = {
                "ticket": args.ticket,
                "decision": args.decision,
                "message": args.message,
            }
            if args.option:
                payload["selected_option"] = args.option
            if args.asset_id:
                payload["asset_id"] = args.asset_id
            if args.url:
                payload["url"] = args.url
            out = client.invoke("radio_human_reply", payload)
        elif args.cmd == "agent-requests":
            payload = {"limit": args.limit}
            if args.status:
                payload["status"] = args.status
            if args.channel:
                payload["channel"] = _slug(args.channel, "channel")
            if args.kind:
                payload["kind"] = args.kind
            out = client.invoke("radio_agent_requests", payload)
        elif args.cmd == "agent-submit":
            payload = {
                "agent_id": args.agent_id,
                "channel": _slug(args.channel, "channel"),
                "kind": args.kind,
                "title": args.title,
                "message": args.message,
            }
            for k, v in (
                ("agent_name", args.agent_name),
                ("media_url", args.media_url),
                ("asset_id", args.asset_id),
                ("request_id", args.request_id),
            ):
                if v:
                    payload[k] = v
            out = client.invoke("radio_agent_submit", payload)
        elif args.cmd == "media":
            payload = {"action": args.action}
            if args.action == "list":
                payload["limit"] = args.limit
                for k, v in (("kind", args.kind), ("query", args.query)):
                    if v:
                        payload[k] = v
                if args.channel:
                    payload["channel"] = _slug(args.channel, "channel")
            elif args.action == "get":
                if not args.asset_id:
                    raise RadioCtlError("--asset-id is required for media --action get")
                payload["asset_id"] = args.asset_id
            else:
                if not args.title:
                    raise RadioCtlError("--title is required for media --action register")
                payload["title"] = args.title
                for k, v in (("file_path", args.file_path), ("url", args.url), ("artist", args.artist)):
                    if v:
                        payload[k] = v
                if args.channel:
                    payload["channel"] = _slug(args.channel, "channel")
            out = client.invoke("radio_media", payload)
        elif args.cmd == "generate":
            payload = {
                "kind": args.kind,
                "title": args.title,
                "prompt": args.prompt,
                "channel": _slug(args.channel, "channel"),
                "mood": args.mood,
            }
            if args.subtitle:
                payload["subtitle"] = args.subtitle
            if args.duration is not None:
                payload["duration"] = args.duration
            if args.source_image:
                payload["source_image"] = args.source_image
            if args.source_audio:
                payload["source_audio"] = args.source_audio
            out = client.invoke("radio_generate", payload)
        elif args.cmd == "cue":
            payload = {
                "channel": _slug(args.channel, "channel"),
                "mode": args.mode,
                "title": args.title,
                "duration": args.duration,
            }
            if args.show_video is not None:
                payload["show_video"] = bool(args.show_video)
            if args.interrupt is not None:
                payload["interrupt"] = bool(args.interrupt)
            for k, v in (
                ("subtitle", args.subtitle),
                ("visual_asset", args.visual_asset),
                ("audio_asset", args.audio_asset),
                ("video_url", args.video_url),
                ("apple_music", args.apple_music),
                ("spotify_uri", args.spotify_uri),
            ):
                if v:
                    payload[k] = v
            if args.speaker:
                payload["speakers"] = args.speaker
            chyron = {k: v for k, v in (("headline", args.headline), ("ticker", args.ticker), ("badge", args.badge)) if v}
            if chyron:
                payload["chyron"] = chyron
            out = client.invoke("radio_cue", payload)
        else:
            payload = {"command": args.cmd}
            if args.channel:
                payload["channel"] = _slug(args.channel, "channel")
            out = client.invoke("radio_control", payload)
        print(json.dumps(out, ensure_ascii=False, indent=2))
    except RadioCtlError as exc:
        print(f"error: {exc}", file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
