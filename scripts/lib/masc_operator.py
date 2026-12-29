"""Loopback operator transport shared by local MASC commands."""

from __future__ import annotations

from contextlib import ExitStack, closing
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import re
import stat
import subprocess

OPERATOR_TIMEOUT = 10
MAX_RESPONSE_BYTES = 32 * 1024 * 1024


class OperatorError(ValueError):
    """Operator-facing error containing no raw credentials or stack traces."""


def _port(value: int) -> int:
    if type(value) is not int or not (1 <= value <= 65535):
        raise OperatorError("masc-port must be an integer between 1 and 65535")
    return value


def read_session_cookie(base: Path) -> str:
    with ExitStack() as resources:
        directory = None
        for part in ((base / ".masc").resolve(strict=True), "auth"):
            directory = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            resources.callback(os.close, directory)
            info = os.fstat(directory)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise OperatorError("Workspace auth directory must be owner-controlled")
        fd = os.open("local-operator.session", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_nlink != 1 or info.st_mode & 0o077):
                raise OperatorError("local-operator.session must be a private owner-only file")
            cookie = stream.read(4096).strip(b" \t\n\r\f")
    ident, _, secret = cookie.rpartition(b".")
    if (not re.fullmatch(rb"[a-zA-Z0-9._:-]{1,255}", ident) or ident in (b".", b"..")
            or not re.fullmatch(rb"[0-9a-f]{64}", secret)):
        raise OperatorError("Refresh the local operator session with masc login")
    return cookie.decode("ascii")


def verify_workspace_server(base: Path, port: int, *, timeout: int = OPERATOR_TIMEOUT) -> None:
    """Confirm that `port` is owned by `base` before reading or transmitting session cookies."""
    cmd = ["masc", "setup-server", "--base-path", str(base), "--port", str(port)]
    try:
        raw = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=timeout)
    except FileNotFoundError:
        raise OperatorError("Install masc or add it to PATH before connecting") from None
    except PermissionError:
        raise OperatorError("Check permission to run masc") from None
    except subprocess.TimeoutExpired:
        raise OperatorError("Workspace check timed out; verify MASC server and port") from None
    except (subprocess.SubprocessError, OSError):
        raise OperatorError(f"Failed verifying MASC workspace identity on port {port}") from None
    try:
        owner = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise OperatorError("Unexpected response from masc setup-server") from None
    if not isinstance(owner, dict) or owner.get("server_answers") is not True:
        raise OperatorError(f"MASC server did not answer on port {port}")
    if owner.get("status") != "same_workspace":
        raise OperatorError("Target MASC server is serving a different workspace")


class LocalOperator:
    def __init__(self, base: Path, port: int, *, timeout: int = OPERATOR_TIMEOUT):
        self.base = base.resolve(strict=True)
        self.port = _port(port)
        self.timeout = max(5, min(int(timeout), 300))
        verify_workspace_server(self.base, self.port, timeout=self.timeout)
        try:
            cookie = read_session_cookie(self.base)
        except OSError:
            raise OperatorError("Cannot read local operator session; run masc login") from None
        self.headers = {"Cookie": f"__Host-masc_session={cookie}"}
        health = self.http("/health")
        if (health.get("paths") or {}).get("effective_base_path") != str(self.base):
            raise OperatorError("Target MASC server is serving a different workspace")
        session = self.http("/auth/session")
        self.user_id = session.get("user_id")
        csrf = session.get("csrf_token")
        if not isinstance(csrf, str) or not re.fullmatch(r"[0-9a-f]{64}", csrf):
            raise OperatorError("Invalid CSRF token; refresh local operator session")
        self.headers.update({
            "Origin": f"http://127.0.0.1:{self.port}",
            "Content-Type": "application/json",
            "x-masc-csrf-token": csrf,
        })

    def http(self, path: str, data: dict | None = None) -> dict:
        status, parsed = self.exchange(path, data)
        if status != 200:
            raise OperatorError(f"{path} returned HTTP {status}")
        return parsed

    def exchange(self, path: str, data: dict | None = None) -> tuple[int, dict]:
        """Allow a caller to inspect a structured error before classifying a read."""
        try:
            with closing(HTTPConnection("127.0.0.1", self.port, timeout=self.timeout)) as conn:
                conn.request(
                    "GET" if data is None else "POST",
                    path,
                    headers=self.headers,
                    body=None if data is None else json.dumps(data, ensure_ascii=False).encode("utf-8"),
                )
                with conn.getresponse() as resp:
                    raw = resp.read(MAX_RESPONSE_BYTES + 1)
                    if len(raw) > MAX_RESPONSE_BYTES:
                        raise OperatorError(f"{path} response exceeded size limit")
                    parsed = json.loads(raw.decode("utf-8"))
                    if not isinstance(parsed, dict):
                        raise OperatorError(f"{path} returned unexpected JSON payload")
                    return resp.status, parsed
        except (OSError, HTTPException, UnicodeDecodeError, json.JSONDecodeError):
            raise OperatorError(f"Failed communicating with local MASC server on port {self.port}") from None
