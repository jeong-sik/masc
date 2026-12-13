"""Zero-dependency developer & OS signal watchers for MASC Patchbay.

Adds 5 everyday local triggers using only the Python standard library:
  - git_watch: local Git repository commit, branch, and tag transitions
  - stdin_pipe: streaming line/regex matcher for piped logs or command output
  - http_poll: HTTP/HTTPS endpoint status & SHA-256 content change detector
  - process_watch: OS process start/exit watcher (never leaks raw CLI args)
  - power_battery: AC/Battery power source & low-battery threshold watcher

All watchers emit structured dicts to an injected `emit(payload)` callback
(backed by MASC's signed webhook ingress in `hub.py`) and stop cleanly on a
`threading.Event`.
"""
from __future__ import annotations

import codecs
from dataclasses import dataclass
import hashlib
import http.client
import io
import ipaddress
import math
import os
from pathlib import Path
import platform
import re
import selectors
import shutil
import socket
import stat
import subprocess
import sys
import threading
import time
from typing import Any, Callable, TextIO
from urllib.error import HTTPError, URLError
from urllib.parse import SplitResult, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

MAX_STDIN_LINE_BYTES = 65_536
MAX_PATTERN_LEN = 512
MAX_HTTP_BODY_BYTES = 262_144
MAX_HTTP_REDIRECTS = 3
MAX_TAG_LIST_IN_PAYLOAD = 50
BATTERY_HYSTERESIS_PCT = 5


def _validate_positive_interval(value: float, minimum: float, label: str) -> float:
    if not isinstance(value, (int, float)) or isinstance(value, bool) or not math.isfinite(value) or value < minimum:
        raise ValueError(f"{label} must be a finite number >= {minimum}, got {value!r}")
    return float(value)


def _check_rate_limit(rate_limiter: Any | None) -> bool:
    if rate_limiter is None:
        return True
    return bool(rate_limiter.allow())


def _has_control_newline(value: str) -> bool:
    return "\r" in value or "\n" in value or "\x00" in value


# ── 1. Local Git Repository Watcher ─────────────────────────────────────


@dataclass(frozen=True)
class GitRepoState:
    head: str | None
    branch: str | None
    tags: frozenset[str]


def _run_git(repo_dir: Path, args: list[str], timeout: float = 5.0) -> subprocess.CompletedProcess[str]:
    git_bin = shutil.which("git")
    if not git_bin:
        raise RuntimeError("git executable not found in PATH")
    return subprocess.run(
        [git_bin, "--no-optional-locks", "-C", str(repo_dir), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=False,
    )


def probe_git_repo(repo_path: Path, timeout: float = 5.0) -> GitRepoState:
    resolved = repo_path.resolve(strict=True)
    if not resolved.is_dir():
        raise ValueError(f"git_watch path is not a directory: {repo_path}")
    check = _run_git(resolved, ["rev-parse", "--is-inside-work-tree"], timeout=timeout)
    if check.returncode != 0 or check.stdout.strip() != "true":
        raise ValueError(f"Not a git work tree: {resolved}")

    head_res = _run_git(resolved, ["rev-parse", "--verify", "-q", "HEAD"], timeout=timeout)
    head = head_res.stdout.strip() if head_res.returncode == 0 and head_res.stdout.strip() else None

    branch_res = _run_git(resolved, ["symbolic-ref", "--short", "-q", "HEAD"], timeout=timeout)
    branch = branch_res.stdout.strip() if branch_res.returncode == 0 and branch_res.stdout.strip() else None

    tags_res = _run_git(resolved, ["tag", "--list"], timeout=timeout)
    if tags_res.returncode != 0:
        raise RuntimeError(f"git tag --list failed ({tags_res.returncode}): {tags_res.stderr.strip()}")
    tags = frozenset(line.strip() for line in tags_res.stdout.splitlines() if line.strip())
    return GitRepoState(head=head, branch=branch, tags=tags)


def diff_git_state(prev: GitRepoState, curr: GitRepoState) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    if prev.branch != curr.branch:
        events.append({
            "trigger_kind": "git_watch",
            "transport": "git_watch",
            "event": "branch_changed",
            "previous_branch": prev.branch,
            "branch": curr.branch,
            "head": curr.head,
        })
    if prev.head != curr.head:
        events.append({
            "trigger_kind": "git_watch",
            "transport": "git_watch",
            "event": "commit_changed",
            "previous_head": prev.head,
            "head": curr.head,
            "branch": curr.branch,
        })
    added_tags = sorted(curr.tags - prev.tags)
    removed_tags = sorted(prev.tags - curr.tags)
    if added_tags or removed_tags:
        events.append({
            "trigger_kind": "git_watch",
            "transport": "git_watch",
            "event": "tags_changed",
            "added": added_tags[:MAX_TAG_LIST_IN_PAYLOAD],
            "removed": removed_tags[:MAX_TAG_LIST_IN_PAYLOAD],
            "added_count": len(added_tags),
            "removed_count": len(removed_tags),
            "branch": curr.branch,
            "head": curr.head,
        })
    return events


def run_git_watcher(
    *,
    repo_path: Path,
    emit: Callable[[dict[str, Any]], None],
    stop: threading.Event,
    interval_sec: float = 2.0,
    probe: Callable[[Path], GitRepoState] = probe_git_repo,
    rate_limiter: Any | None = None,
) -> None:
    interval = _validate_positive_interval(interval_sec, 0.05, "interval_sec")
    resolved = repo_path.resolve(strict=True)
    if not resolved.is_dir():
        raise ValueError(f"git_watch path is not a directory: {repo_path}")

    prev: GitRepoState | None = None
    try:
        prev = probe(resolved)
    except Exception as exc:
        sys.stderr.write(f"[signal-triggers] git_watch initial probe warning ({resolved}): {exc}\n")

    while not stop.wait(interval):
        try:
            curr = probe(resolved)
        except Exception as exc:
            sys.stderr.write(f"[signal-triggers] git_watch probe error ({resolved}): {exc}\n")
            continue
        if prev is None:
            prev = curr
            continue
        for ev in diff_git_state(prev, curr):
            ev["repo"] = resolved.name
            ev["observed_at"] = time.time()
            if _check_rate_limit(rate_limiter):
                emit(ev)
        prev = curr


# ── 2. Stdin Log / Pipe Pattern Watcher ─────────────────────────────────


def compile_line_matcher(pattern: str | None) -> Callable[[str], bool]:
    if pattern is None or pattern == "":
        return lambda line: line.strip() != ""
    if len(pattern) > MAX_PATTERN_LEN:
        raise ValueError(f"stdin_pipe pattern exceeds {MAX_PATTERN_LEN} characters")
    try:
        compiled = re.compile(pattern)
    except re.error as exc:
        raise ValueError(f"Invalid stdin_pipe regex pattern: {exc}") from exc
    return lambda line: compiled.search(line) is not None


def _read_bounded_line(
    stream: TextIO,
    max_chars: int = MAX_STDIN_LINE_BYTES,
    stop: threading.Event | None = None,
) -> tuple[str, bool, bool]:
    """Read one line up to `max_chars` without unbounded memory growth.

    Returns `(line_without_eol, truncated, eof)`.
    """
    chunk = stream.readline(max_chars + 1)
    if chunk == "":
        return "", False, True
    if chunk.endswith("\n"):
        return chunk.rstrip("\r\n"), False, False
    if len(chunk) <= max_chars:
        return chunk.rstrip("\r\n"), False, False
    # Drain remainder of the oversized line until newline, EOF, or stop signal.
    truncated_text = chunk[:max_chars]
    while stop is None or not stop.is_set():
        extra = stream.readline(max_chars)
        if extra == "" or extra.endswith("\n"):
            break
    return truncated_text.rstrip("\r\n"), True, False


def _selectable_fd_for_stream(stream: TextIO) -> int | None:
    try:
        fd = stream.fileno()
    except (AttributeError, io.UnsupportedOperation, ValueError, OSError):
        return None
    try:
        st = os.fstat(fd)
    except OSError:
        return None
    # Regular files use bounded readline; pipes/sockets/TTYs use selectors so
    # stop.set() / SIGTERM unblocks cleanly within 0.25s even on idle streams.
    if stat.S_ISREG(st.st_mode):
        return None
    return fd


def run_stdin_pattern_watcher(
    *,
    stream: TextIO,
    emit: Callable[[dict[str, Any]], None],
    stop: threading.Event,
    pattern: str | None = None,
    max_line_chars: int = MAX_STDIN_LINE_BYTES,
    rate_limiter: Any | None = None,
) -> None:
    if max_line_chars < 16 or max_line_chars > MAX_STDIN_LINE_BYTES:
        raise ValueError(f"max_line_chars must be within 16..{MAX_STDIN_LINE_BYTES}")
    matcher = compile_line_matcher(pattern)
    line_num = 0

    def emit_line(text: str, truncated: bool) -> None:
        nonlocal line_num
        line_num += 1
        if matcher(text) and _check_rate_limit(rate_limiter):
            emit({
                "trigger_kind": "stdin_pipe",
                "transport": "stdin_pipe",
                "event": "line_matched",
                "line_number": line_num,
                "line": text,
                "truncated": truncated,
                "pattern": pattern or "",
                "observed_at": time.time(),
            })

    fd = _selectable_fd_for_stream(stream)
    if fd is not None:
        sel = selectors.DefaultSelector()
        try:
            sel.register(fd, selectors.EVENT_READ)
        except (OSError, ValueError):
            sel.close()
            fd = None
        else:
            decoder = codecs.getincrementaldecoder("utf-8")("replace")
            buf: list[str] = []
            buf_len = 0
            discarding = False
            truncated = False

            def feed_text(chunk: str) -> None:
                nonlocal buf, buf_len, discarding, truncated
                pos = 0
                total = len(chunk)
                while pos < total:
                    nl = chunk.find("\n", pos)
                    if discarding:
                        if nl == -1:
                            return
                        emit_line("".join(buf).rstrip("\r"), True)
                        buf = []
                        buf_len = 0
                        discarding = False
                        truncated = False
                        pos = nl + 1
                        continue
                    if nl != -1:
                        segment = chunk[pos:nl]
                        if segment.endswith("\r"):
                            segment = segment[:-1]
                        rem = max_line_chars - buf_len
                        if len(segment) > rem:
                            if rem > 0:
                                buf.append(segment[:rem])
                            is_trunc = True
                        else:
                            if segment:
                                buf.append(segment)
                            is_trunc = truncated
                        emit_line("".join(buf).rstrip("\r"), is_trunc)
                        buf = []
                        buf_len = 0
                        truncated = False
                        pos = nl + 1
                    else:
                        segment = chunk[pos:]
                        rem = max_line_chars - buf_len
                        if len(segment) > rem:
                            if rem > 0:
                                buf.append(segment[:rem])
                                buf_len += rem
                            discarding = True
                            truncated = True
                        elif segment:
                            buf.append(segment)
                            buf_len += len(segment)
                        return

            try:
                while not stop.is_set():
                    try:
                        ready = sel.select(timeout=0.25)
                    except (OSError, ValueError):
                        break
                    if not ready:
                        continue
                    try:
                        raw = os.read(fd, 4096)
                    except BlockingIOError:
                        continue
                    except OSError as exc:
                        sys.stderr.write(f"[signal-triggers] stdin_pipe read error: {exc}\n")
                        break
                    if not raw:
                        tail = decoder.decode(b"", final=True)
                        if tail:
                            feed_text(tail)
                        if buf or discarding:
                            emit_line("".join(buf).rstrip("\r"), truncated)
                        break
                    decoded = decoder.decode(raw, final=False)
                    if decoded:
                        feed_text(decoded)
            finally:
                sel.close()
            return

    while not stop.is_set():
        try:
            text, is_truncated, eof = _read_bounded_line(stream, max_chars=max_line_chars, stop=stop)
        except (UnicodeDecodeError, OSError) as exc:
            sys.stderr.write(f"[signal-triggers] stdin_pipe read error: {exc}\n")
            break
        if eof:
            break
        emit_line(text, is_truncated)


# ── 3. HTTP / RSS / Healthcheck Poll Watcher ────────────────────────────


@dataclass(frozen=True)
class HttpPollState:
    ok: bool
    status: int | None
    body_sha256: str | None
    body_bytes: int
    etag: str | None
    content_type: str | None
    error: str | None


def _effective_port(scheme: str, port: int | None) -> int:
    if port is not None:
        return port
    return 443 if scheme == "https" else 80


def _normalized_origin(parsed: SplitResult) -> tuple[str, str, int]:
    scheme = parsed.scheme.lower()
    host = (parsed.hostname or "").lower()
    return (scheme, host, _effective_port(scheme, parsed.port))


def _ip_is_non_public(ip: ipaddress.IPv4Address | ipaddress.IPv6Address) -> bool:
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    return not ip.is_global or ip.is_multicast


def _is_non_public_host_literal(host: str) -> bool:
    cleaned = host.strip().lower().rstrip(".")
    if not cleaned:
        return True
    if cleaned in ("localhost", "localhost.localdomain") or cleaned.endswith(".localhost"):
        return True
    ip_text = cleaned.split("%", 1)[0]
    try:
        ip = ipaddress.ip_address(ip_text)
        return _ip_is_non_public(ip)
    except ValueError:
        pass
    # Catch POSIX shorthand/decimal/octal/hex IPv4 literals (e.g. 127.1, 2130706433, 0x7f000001).
    try:
        packed = socket.inet_aton(ip_text)
    except OSError:
        return False
    return _ip_is_non_public(ipaddress.IPv4Address(packed))


def _host_resolves_non_public(host: str, port: int) -> bool:
    if _is_non_public_host_literal(host):
        return True
    try:
        infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except (socket.gaierror, OSError):
        return False
    for info in infos:
        addr = info[4][0]
        if not isinstance(addr, str):
            continue
        try:
            ip = ipaddress.ip_address(addr.split("%", 1)[0])
        except ValueError:
            continue
        if _ip_is_non_public(ip):
            return True
    return False


def _request_has_authorization(req: Any) -> bool:
    return any(k.lower() == "authorization" for k in req.headers) or any(
        k.lower() == "authorization" for k in req.unredirected_hdrs
    )


class _SafeHttpRedirectHandler(HTTPRedirectHandler):
    max_redirections = MAX_HTTP_REDIRECTS

    def redirect_request(self, req: Any, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> Any:
        if _has_control_newline(newurl):
            raise URLError("Refused redirect URL containing control characters")
        parsed = urlsplit(newurl)
        try:
            _ = parsed.port
        except ValueError as exc:
            raise URLError(f"Refused redirect with invalid port: {exc}") from exc
        if parsed.scheme.lower() not in ("http", "https") or not parsed.hostname:
            raise URLError(f"Refused redirect to unsupported scheme or missing host: {parsed.scheme!r}")
        if parsed.username is not None or parsed.password is not None:
            raise URLError("Refused redirect containing embedded credentials")

        orig = urlsplit(req.full_url)
        orig_origin = _normalized_origin(orig)
        new_origin = _normalized_origin(parsed)

        # Never downgrade an authenticated HTTPS request to cleartext HTTP.
        if orig_origin[0] == "https" and new_origin[0] == "http" and _request_has_authorization(req):
            raise URLError("Refused HTTPS-to-HTTP redirect with Authorization header")

        # SSRF guard: refuse redirects from a public host to loopback/private/link-local/metadata
        # targets, including shorthand/decimal/hex IPv4 literals and DNS resolving to non-public IPs.
        if not _is_non_public_host_literal(orig_origin[1]) and _host_resolves_non_public(new_origin[1], new_origin[2]):
            raise URLError("Refused redirect from public host to local/private address")

        new_req = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new_req is not None and orig_origin != new_origin:
            # Never leak Authorization headers across origins on redirect.
            for key in list(new_req.headers.keys()):
                if key.lower() == "authorization":
                    del new_req.headers[key]
            for key in list(new_req.unredirected_hdrs.keys()):
                if key.lower() == "authorization":
                    del new_req.unredirected_hdrs[key]
        return new_req


def validate_http_poll_url(url: str) -> str:
    if _has_control_newline(url):
        raise ValueError("http_poll URL must not contain CR/LF/NUL characters")
    cleaned = url.strip()
    parsed = urlsplit(cleaned)
    try:
        _ = parsed.port
    except ValueError as exc:
        raise ValueError(f"http_poll URL has invalid port: {exc}") from exc
    if parsed.scheme.lower() not in ("http", "https") or not parsed.hostname:
        raise ValueError(f"http_poll URL must use http:// or https:// with a hostname, got {url!r}")
    if parsed.username is not None or parsed.password is not None:
        raise ValueError("http_poll URL must not embed credentials (user:pass@)")
    if parsed.fragment:
        raise ValueError("http_poll URL must not contain a fragment (#)")
    return cleaned


def _validate_auth_token(auth_token: str | None) -> str | None:
    if auth_token is None:
        return None
    if _has_control_newline(auth_token):
        raise ValueError("http_poll auth_token must not contain CR/LF/NUL characters")
    return auth_token


def probe_http_endpoint(
    url: str,
    *,
    timeout: float = 10.0,
    max_body_bytes: int = MAX_HTTP_BODY_BYTES,
    auth_token: str | None = None,
) -> HttpPollState:
    safe_url = validate_http_poll_url(url)
    safe_token = _validate_auth_token(auth_token)
    headers = {"User-Agent": "masc-signal-triggers/0.1"}
    if safe_token:
        headers["Authorization"] = f"Bearer {safe_token}"
    req = Request(safe_url, headers=headers, method="GET")
    opener = build_opener(_SafeHttpRedirectHandler)
    try:
        with opener.open(req, timeout=timeout) as resp:
            raw = resp.read(max_body_bytes + 1)
            capped = raw[:max_body_bytes]
            digest = hashlib.sha256(capped).hexdigest()
            status = int(getattr(resp, "status", 200))
            return HttpPollState(
                ok=200 <= status < 400,
                status=status,
                body_sha256=digest,
                body_bytes=len(capped),
                etag=resp.headers.get("ETag"),
                content_type=resp.headers.get("Content-Type"),
                error=None,
            )
    except HTTPError as exc:
        try:
            try:
                err_body = exc.read(max_body_bytes)
            except Exception:
                err_body = b""
            return HttpPollState(
                ok=False,
                status=int(exc.code),
                body_sha256=hashlib.sha256(err_body).hexdigest() if err_body else None,
                body_bytes=len(err_body),
                etag=exc.headers.get("ETag") if exc.headers else None,
                content_type=exc.headers.get("Content-Type") if exc.headers else None,
                error=f"HTTP {exc.code}",
            )
        finally:
            exc.close()
    except (URLError, http.client.HTTPException, OSError, TimeoutError, ValueError) as exc:
        return HttpPollState(
            ok=False,
            status=None,
            body_sha256=None,
            body_bytes=0,
            etag=None,
            content_type=None,
            error=str(exc),
        )


def diff_http_state(url: str, prev: HttpPollState, curr: HttpPollState) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    if prev.status != curr.status or prev.ok != curr.ok:
        events.append({
            "trigger_kind": "http_poll",
            "transport": "http_poll",
            "event": "status_changed",
            "url": url,
            "previous_status": prev.status,
            "status": curr.status,
            "ok": curr.ok,
            "error": curr.error,
        })
    elif curr.ok and prev.body_sha256 is not None and curr.body_sha256 is not None and prev.body_sha256 != curr.body_sha256:
        events.append({
            "trigger_kind": "http_poll",
            "transport": "http_poll",
            "event": "content_changed",
            "url": url,
            "status": curr.status,
            "previous_sha256": prev.body_sha256,
            "body_sha256": curr.body_sha256,
            "body_bytes": curr.body_bytes,
            "etag": curr.etag,
            "content_type": curr.content_type,
        })
    return events


def run_http_poll_watcher(
    *,
    url: str,
    emit: Callable[[dict[str, Any]], None],
    stop: threading.Event,
    interval_sec: float = 30.0,
    timeout: float = 10.0,
    auth_token: str | None = None,
    probe: Callable[[str], HttpPollState] | None = None,
    rate_limiter: Any | None = None,
) -> None:
    safe_url = validate_http_poll_url(url)
    safe_token = _validate_auth_token(auth_token)
    interval = _validate_positive_interval(interval_sec, 0.05, "interval_sec")
    do_probe = probe if probe is not None else (lambda u: probe_http_endpoint(u, timeout=timeout, auth_token=safe_token))

    prev: HttpPollState | None = None
    try:
        prev = do_probe(safe_url)
    except Exception as exc:
        sys.stderr.write(f"[signal-triggers] http_poll initial probe warning ({safe_url}): {exc}\n")

    while not stop.wait(interval):
        try:
            curr = do_probe(safe_url)
        except Exception as exc:
            sys.stderr.write(f"[signal-triggers] http_poll probe error ({safe_url}): {exc}\n")
            continue
        if prev is None:
            prev = curr
            continue
        for ev in diff_http_state(safe_url, prev, curr):
            ev["observed_at"] = time.time()
            if _check_rate_limit(rate_limiter):
                emit(ev)
        prev = curr


# ── 4. OS Process Start / Exit Watcher ──────────────────────────────────


@dataclass(frozen=True)
class ProcessEntry:
    pid: int
    comm: str


def parse_ps_output(
    text: str,
    target_filter: str,
    *,
    exclude_pids: frozenset[int] = frozenset(),
) -> dict[int, ProcessEntry]:
    needle = target_filter.strip().lower()
    if not needle:
        raise ValueError("process_watch target filter must not be empty")
    found: dict[int, ProcessEntry] = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) < 2:
            continue
        try:
            pid = int(parts[0])
        except ValueError:
            continue
        if pid in exclude_pids:
            continue
        args = parts[1].strip()
        if not args:
            continue
        argv0 = args.split(None, 1)[0]
        if argv0.startswith("-"):
            comm = argv0.lstrip("-") or argv0
        else:
            comm = Path(argv0).name or argv0
        # Never match our own hub/bridge watcher invocations.
        lower_args = args.lower()
        if "addons/signal-triggers/hub.py" in lower_args or "addons/signal-triggers/bridge.py" in lower_args:
            continue
        if needle in comm.lower() or needle in lower_args:
            # Intentionally omit raw CLI args from ProcessEntry so secrets in
            # unrelated process command lines are never forwarded in payloads.
            found[pid] = ProcessEntry(pid=pid, comm=comm)
    return found


def probe_processes(target_filter: str, timeout: float = 5.0) -> dict[int, ProcessEntry]:
    ps_bin = shutil.which("ps")
    if not ps_bin:
        raise RuntimeError("ps executable not found in PATH")
    res = subprocess.run(
        [ps_bin, "-eww", "-o", "pid=,args="],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f"ps exited with status {res.returncode}")
    return parse_ps_output(res.stdout, target_filter, exclude_pids=frozenset({os.getpid()}))


def diff_process_sets(
    target_filter: str,
    prev: dict[int, ProcessEntry],
    curr: dict[int, ProcessEntry],
) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    started_pids = sorted(set(curr) - set(prev))
    exited_pids = sorted(set(prev) - set(curr))
    if started_pids:
        events.append({
            "trigger_kind": "process_watch",
            "transport": "process_watch",
            "event": "process_started",
            "target": target_filter,
            "pids": started_pids[:50],
            "commands": sorted({curr[p].comm for p in started_pids})[:20],
            "active_count": len(curr),
        })
    if exited_pids:
        events.append({
            "trigger_kind": "process_watch",
            "transport": "process_watch",
            "event": "process_exited",
            "target": target_filter,
            "pids": exited_pids[:50],
            "commands": sorted({prev[p].comm for p in exited_pids})[:20],
            "active_count": len(curr),
            "all_exited": len(curr) == 0,
        })
    return events


def run_process_watcher(
    *,
    target_filter: str,
    emit: Callable[[dict[str, Any]], None],
    stop: threading.Event,
    interval_sec: float = 2.0,
    probe: Callable[[str], dict[int, ProcessEntry]] = probe_processes,
    rate_limiter: Any | None = None,
) -> None:
    cleaned = target_filter.strip()
    if not cleaned:
        raise ValueError("process_watch target name must not be empty")
    interval = _validate_positive_interval(interval_sec, 0.05, "interval_sec")
    prev: dict[int, ProcessEntry] | None = None
    try:
        prev = probe(cleaned)
    except Exception as exc:
        sys.stderr.write(f"[signal-triggers] process_watch initial probe warning: {exc}\n")

    while not stop.wait(interval):
        try:
            curr = probe(cleaned)
        except Exception as exc:
            sys.stderr.write(f"[signal-triggers] process_watch probe error: {exc}\n")
            continue
        if prev is None:
            prev = curr
            continue
        for ev in diff_process_sets(cleaned, prev, curr):
            ev["observed_at"] = time.time()
            if _check_rate_limit(rate_limiter):
                emit(ev)
        prev = curr


# ── 5. Power Source & Battery Watcher ───────────────────────────────────


@dataclass(frozen=True)
class PowerState:
    source: str  # "ac" | "battery" | "unknown"
    percent: int | None
    charging_status: str | None  # "charging" | "discharging" | "charged" | "not_charging" | None


def parse_macos_pmset_batt(text: str) -> PowerState:
    source = "unknown"
    if "'AC Power'" in text:
        source = "ac"
    elif "'Battery Power'" in text:
        source = "battery"
    pct_match = re.search(r"(\d{1,3})%", text)
    percent = int(pct_match.group(1)) if pct_match else None
    if percent is not None:
        percent = max(0, min(100, percent))
    lower = text.lower()
    if "discharging" in lower:
        status: str | None = "discharging"
    elif "not charging" in lower:
        status = "not_charging"
    elif "charged" in lower and "charging" not in lower.replace("charged", ""):
        status = "charged"
    elif "charging" in lower:
        status = "charging"
    else:
        status = None
    return PowerState(source=source, percent=percent, charging_status=status)


def _read_small_sysfs(path: Path) -> str | None:
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    fd: int | None = None
    try:
        fd = os.open(os.fspath(path), flags)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None
        raw = os.read(fd, 256)
        return raw.decode("utf-8", "replace").strip()
    except OSError:
        return None
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass


def parse_linux_power_supply(root: Path = Path("/sys/class/power_supply")) -> PowerState:
    if not root.is_dir():
        return PowerState(source="unknown", percent=None, charging_status=None)
    try:
        allowed_base = (
            Path("/sys").resolve(strict=True)
            if root == Path("/sys/class/power_supply")
            else root.resolve(strict=True)
        )
        entries = sorted(root.iterdir())
    except OSError:
        return PowerState(source="unknown", percent=None, charging_status=None)

    ac_online: bool | None = None
    battery_pct: int | None = None
    battery_status: str | None = None
    for entry in entries:
        try:
            resolved_entry = entry.resolve(strict=True)
        except OSError:
            continue
        if not resolved_entry.is_dir() or not resolved_entry.is_relative_to(allowed_base):
            continue
        supply_type = (_read_small_sysfs(resolved_entry / "type") or "").lower()
        if supply_type == "mains":
            online = _read_small_sysfs(resolved_entry / "online")
            if online == "1":
                ac_online = True
            elif online == "0" and ac_online is None:
                ac_online = False
        elif supply_type == "battery":
            scope = (_read_small_sysfs(resolved_entry / "scope") or "").lower()
            if scope == "device":
                # Skip peripheral device batteries (e.g. Bluetooth mouse/keyboard).
                continue
            cap = _read_small_sysfs(resolved_entry / "capacity")
            if cap is not None and cap.isascii() and cap.isdigit():
                battery_pct = max(0, min(100, int(cap)))
            st = (_read_small_sysfs(resolved_entry / "status") or "").lower()
            if st in ("charging", "discharging", "full", "not charging"):
                if st == "full":
                    battery_status = "charged"
                elif st == "not charging":
                    battery_status = "not_charging"
                else:
                    battery_status = st
    source = "ac" if ac_online is True else ("battery" if ac_online is False or battery_status == "discharging" else "unknown")
    return PowerState(source=source, percent=battery_pct, charging_status=battery_status)


def probe_power_state(timeout: float = 5.0) -> PowerState:
    if platform.system() == "Darwin":
        pmset = shutil.which("pmset")
        if not pmset:
            return PowerState(source="unknown", percent=None, charging_status=None)
        try:
            res = subprocess.run(
                [pmset, "-g", "batt"],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=timeout,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            return PowerState(source="unknown", percent=None, charging_status=None)
        if res.returncode != 0:
            return PowerState(source="unknown", percent=None, charging_status=None)
        return parse_macos_pmset_batt(res.stdout)
    return parse_linux_power_supply()


def diff_power_state(
    prev: PowerState,
    curr: PowerState,
    *,
    low_threshold: int | None,
    low_alerted: bool,
) -> tuple[list[dict[str, Any]], bool]:
    events: list[dict[str, Any]] = []
    next_alerted = low_alerted

    if prev.source != "unknown" and curr.source != "unknown" and prev.source != curr.source:
        events.append({
            "trigger_kind": "power_battery",
            "transport": "power_battery",
            "event": "power_source_changed",
            "previous_source": prev.source,
            "source": curr.source,
            "percent": curr.percent,
            "charging_status": curr.charging_status,
        })
        if curr.source == "ac":
            next_alerted = False

    if low_threshold is not None and curr.percent is not None:
        if curr.source == "battery" and curr.percent <= low_threshold and not next_alerted:
            events.append({
                "trigger_kind": "power_battery",
                "transport": "power_battery",
                "event": "battery_low",
                "source": curr.source,
                "percent": curr.percent,
                "threshold": low_threshold,
                "charging_status": curr.charging_status,
            })
            next_alerted = True
        elif curr.percent >= low_threshold + BATTERY_HYSTERESIS_PCT:
            next_alerted = False

    return events, next_alerted


def run_power_battery_watcher(
    *,
    emit: Callable[[dict[str, Any]], None],
    stop: threading.Event,
    low_threshold: int | None = 20,
    interval_sec: float = 10.0,
    probe: Callable[[], PowerState] = probe_power_state,
    rate_limiter: Any | None = None,
) -> None:
    if low_threshold is not None and (low_threshold < 1 or low_threshold > 99):
        raise ValueError(f"battery_below threshold must be within 1..99, got {low_threshold!r}")
    interval = _validate_positive_interval(interval_sec, 0.05, "interval_sec")

    prev: PowerState | None = None
    low_alerted = False
    try:
        prev = probe()
        low_alerted = (
            low_threshold is not None
            and prev.source == "battery"
            and prev.percent is not None
            and prev.percent <= low_threshold
        )
    except Exception as exc:
        sys.stderr.write(f"[signal-triggers] power_battery initial probe warning: {exc}\n")

    while not stop.wait(interval):
        try:
            curr = probe()
        except Exception as exc:
            sys.stderr.write(f"[signal-triggers] power_battery probe error: {exc}\n")
            continue
        if prev is None:
            prev = curr
            low_alerted = (
                low_threshold is not None
                and prev.source == "battery"
                and prev.percent is not None
                and prev.percent <= low_threshold
            )
            continue
        if curr.source == "unknown" and prev.source != "unknown":
            # Transient probe failure: keep previous known power state to prevent flap.
            continue
        events, low_alerted = diff_power_state(prev, curr, low_threshold=low_threshold, low_alerted=low_alerted)
        for ev in events:
            ev["observed_at"] = time.time()
            if _check_rate_limit(rate_limiter):
                emit(ev)
        prev = curr
