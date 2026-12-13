#!/usr/bin/env python3
"""Operator control CLI for the unified multi-channel Radio Lane Add-on.

Authenticates via the workspace's private local operator session cookie and CSRF
token against the local MASC server and invokes `lane_operator` tools cleanly.
"""

from __future__ import annotations

import argparse
from contextlib import ExitStack, closing
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys

SLUG_RE = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
HANDLE_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}")
OPERATOR_TIMEOUT = 10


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


def verify_workspace_server(base: Path, port: int) -> None:
    """Confirm that `port` is owned by `base` before reading or transmitting session cookies."""
    cmd = ["masc", "setup-server", "--base-path", str(base), "--port", str(port)]
    try:
        raw = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=OPERATOR_TIMEOUT)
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
    def __init__(self, base: Path, port: int, installation: str = "radio"):
        self.base = base.resolve(strict=True)
        self.port = _port(port)
        self.installation = _slug(installation, "installation")
        verify_workspace_server(self.base, self.port)
        try:
            cookie = read_session_cookie(self.base)
        except OSError:
            raise RadioCtlError("Cannot read local operator session; run masc login") from None
        self.headers = {"Cookie": f"__Host-masc_session={cookie}"}
        health = self.http("/health?full=1")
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
            with closing(HTTPConnection("127.0.0.1", self.port, timeout=OPERATOR_TIMEOUT)) as conn:
                conn.request(
                    "GET" if data is None else "POST",
                    path,
                    headers=self.headers,
                    body=None if data is None else json.dumps(data, ensure_ascii=False),
                )
                with conn.getresponse() as resp:
                    if resp.status != 200:
                        raise RadioCtlError(f"{path} returned HTTP {resp.status}")
                    raw = resp.read(2 * 1024 * 1024 + 1)
                    if len(raw) > 2 * 1024 * 1024:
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
        if resp.get("status") != "confirmed":
            detail = (resp.get("result") or {}).get("message", "operation refused")
            raise RadioCtlError(f"Worker refused {tool}: {detail}")
        return resp["result"]


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", type=Path, required=True)
    parser.add_argument("--masc-port", type=int, required=True)
    parser.add_argument("--installation", default="radio")
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("status", help="Show station, channels, tracks, and revision")
    sub.add_parser("reload", help="Reload station.toml, spots.json, and seed library")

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
    return parser


def main():
    os.umask(0o077)
    args = build_parser().parse_args()
    try:
        client = RadioOperatorClient(args.base_path, args.masc_port, args.installation)
        if args.cmd == "status":
            out = client.invoke("radio_configure", {"action": "status"})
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
