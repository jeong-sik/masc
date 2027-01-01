"""Isolated MASC server + Keeper lifecycle session shared by all external benchmark adapters."""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
import atexit
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any
import urllib.error
import urllib.request

REPO_ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO_ROOT / "scripts" / "lib"))
sys.path.insert(0, str(REPO_ROOT / "scripts" / "harness" / "lib"))

import mcp_http_wire  # noqa: E402


DEFAULT_SANDBOX_IMAGE = "masc-sandbox-test:ci"
DEFAULT_PORT_MIN = 9400
DEFAULT_PORT_MAX = 19999
_RESERVED_PROD_PORTS = frozenset({8935, 8938})
_FRESH_LOCK_GRACE_SEC = 2.0

_OWNED_LOCKS_MU = threading.Lock()
_OWNED_PORT_LOCKS: dict[int, tuple[Path, str]] = {}


def port_lock_dir(lock_dir: Path | None = None) -> Path:
    """Return the shared lockfile directory (`${TMPDIR:-/tmp}/masc-bench-ports`)."""
    if lock_dir is not None:
        return Path(lock_dir)
    tmp_base = os.environ.get("TMPDIR") or "/tmp"
    return Path(tmp_base) / "masc-bench-ports"


def _resolve_port_bound(explicit: int | None, env_var: str, default: int) -> int:
    if explicit is not None:
        return explicit
    raw = os.environ.get(env_var)
    if raw is None or not raw.strip():
        return default
    try:
        return int(raw.strip())
    except ValueError as exc:
        raise ValueError(f"Invalid integer for {env_var}: {raw!r}") from exc


def _is_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def _parse_lock_metadata(raw: str) -> tuple[int | None, str | None]:
    text = raw.strip()
    if not text:
        return None, None
    try:
        doc = json.loads(text)
        if isinstance(doc, dict):
            pid = doc.get("pid")
            token = doc.get("token")
            return (
                pid if isinstance(pid, int) and not isinstance(pid, bool) and pid > 0 else None,
                token if isinstance(token, str) and token else None,
            )
    except json.JSONDecodeError:
        pass
    try:
        pid = int(text.splitlines()[0].strip())
        return (pid if pid > 0 else None), None
    except ValueError:
        return None, None


def _is_lock_stale(lock_path: Path) -> bool:
    try:
        st = lock_path.stat()
        raw = lock_path.read_text(encoding="utf-8", errors="replace")
    except FileNotFoundError:
        return True
    except OSError:
        return False
    pid, _ = _parse_lock_metadata(raw)
    if pid is not None:
        return not _is_pid_alive(pid)
    return (time.time() - st.st_mtime) >= _FRESH_LOCK_GRACE_SEC


def _create_lockfile_atomic(lock_path: Path, port: int, token: str) -> bool:
    payload = (
        json.dumps(
            {"pid": os.getpid(), "token": token, "port": port, "created_at": time.time()},
            sort_keys=True,
            separators=(",", ":"),
        )
        + "\n"
    ).encode("utf-8")
    try:
        fd = os.open(str(lock_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except FileExistsError:
        return False
    try:
        os.write(fd, payload)
    except BaseException:
        os.close(fd)
        try:
            lock_path.unlink()
        except OSError:
            pass
        raise
    os.close(fd)
    return True


def _try_reserve_port_lock(lock_dir: Path, port: int) -> tuple[Path, str] | None:
    lock_dir.mkdir(parents=True, exist_ok=True)
    lock_path = lock_dir / f"{port}.lock"
    token = secrets.token_hex(12)
    if _create_lockfile_atomic(lock_path, port, token):
        return lock_path, token
    if not _is_lock_stale(lock_path):
        return None
    gc_lock_path = lock_dir / ".gc.lock"
    with gc_lock_path.open("a+", encoding="utf-8") as gc_fh:
        fcntl.flock(gc_fh.fileno(), fcntl.LOCK_EX)
        try:
            if not _is_lock_stale(lock_path):
                return None
            try:
                lock_path.unlink()
            except FileNotFoundError:
                pass
            if _create_lockfile_atomic(lock_path, port, token):
                return lock_path, token
        finally:
            fcntl.flock(gc_fh.fileno(), fcntl.LOCK_UN)
    return None


def _release_lock_entry(lock_path: Path, expected_token: str | None = None) -> None:
    try:
        raw = lock_path.read_text(encoding="utf-8", errors="replace")
    except (FileNotFoundError, OSError):
        return
    pid, token = _parse_lock_metadata(raw)
    if pid is not None and pid != os.getpid():
        return
    if expected_token is not None and token is not None and token != expected_token:
        return
    try:
        lock_path.unlink()
    except FileNotFoundError:
        pass


def release_isolated_port(
    port: int,
    *,
    lock_dir: Path | None = None,
    token: str | None = None,
) -> None:
    """Release an atomic port reservation owned by this process."""
    entry: tuple[Path, str] | None = None
    with _OWNED_LOCKS_MU:
        existing = _OWNED_PORT_LOCKS.get(port)
        if existing is not None and (token is None or existing[1] == token):
            entry = _OWNED_PORT_LOCKS.pop(port)
    if entry is not None:
        _release_lock_entry(entry[0], entry[1])
    else:
        _release_lock_entry(port_lock_dir(lock_dir) / f"{port}.lock", token)


def _cleanup_owned_port_locks() -> None:
    with _OWNED_LOCKS_MU:
        entries = list(_OWNED_PORT_LOCKS.values())
        _OWNED_PORT_LOCKS.clear()
    for lock_path, tok in entries:
        _release_lock_entry(lock_path, tok)


atexit.register(_cleanup_owned_port_locks)


def _is_loopback_port_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        try:
            sock.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def pick_isolated_port(
    min_port: int | None = None,
    max_port: int | None = None,
    *,
    lock_dir: Path | None = None,
) -> int:
    """Atomically reserve and return a free loopback TCP port (never touching 8935/8938)."""
    lo = _resolve_port_bound(min_port, "MASC_BENCH_PORT_MIN", DEFAULT_PORT_MIN)
    hi = _resolve_port_bound(max_port, "MASC_BENCH_PORT_MAX", DEFAULT_PORT_MAX)
    if lo < 1024 or hi > 65535 or lo > hi:
        raise ValueError(f"Invalid isolated port range: {lo}..{hi}")

    resolved_lock_dir = port_lock_dir(lock_dir)
    span = hi - lo + 1
    offset = secrets.randbelow(span)

    for step in range(span):
        port = lo + ((offset + step) % span)
        if port in _RESERVED_PROD_PORTS:
            continue
        reserved = _try_reserve_port_lock(resolved_lock_dir, port)
        if reserved is None:
            continue
        lock_path, token = reserved
        if not _is_loopback_port_free(port):
            _release_lock_entry(lock_path, token)
            continue
        with _OWNED_LOCKS_MU:
            _OWNED_PORT_LOCKS[port] = (lock_path, token)
        return port
    raise RuntimeError(f"No free isolated TCP port in {lo}..{hi} available")


def resolve_masc_binary(explicit: Path | None = None, *, env: Mapping[str, str] = os.environ) -> Path:
    candidates = [
        explicit,
        Path(env["MASC_BENCH_BINARY"]) if env.get("MASC_BENCH_BINARY") else None,
        REPO_ROOT / "_build" / "default" / "bin" / "main_eio.exe",
        REPO_ROOT / "bin" / "main_eio.exe",
    ]
    for cand in candidates:
        if cand is not None and cand.is_file() and os.access(cand, os.X_OK):
            return cand.resolve()
    raise FileNotFoundError(
        "MASC server binary not found. Build `./bin/main_eio.exe` or set MASC_BENCH_BINARY."
    )


def git_head_sha(repo_root: Path = REPO_ROOT) -> str | None:
    try:
        out = subprocess.check_output(
            ["git", "-C", str(repo_root), "rev-parse", "HEAD"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        return out if len(out) == 40 else None
    except Exception:  # noqa: BLE001
        return None


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def order_name_for(service: str, model: str) -> str:
    encoded = json.dumps({"model": model, "provider": service}, sort_keys=True, separators=(",", ":")).encode()
    return "model-" + hashlib.sha256(encoded).hexdigest()


_SLOT_MARKER_RE = re.compile(r"^[a-z0-9._-]+$")
_BLOB_SHA_RE = re.compile(r"sha256=([0-9a-f]{64})")


def _strip_frontmatter(content: str) -> str:
    lines = content.splitlines()
    if lines and lines[0].strip() == "---":
        for idx in range(1, len(lines)):
            if lines[idx].strip() == "---":
                return "\n".join(lines[idx + 1 :])
    return content


def _parse_slot_header(line: str) -> tuple[str, list[str]] | None:
    if len(line) <= 4 or not line.startswith("### "):
        return None
    rest = line[4:].strip()
    if rest.endswith("]"):
        open_bracket = rest.rfind("[")
        if open_bracket != -1:
            inside = rest[open_bracket + 1 : -1]
            head = inside.split(":", 1)[0].strip()
            if head == "primary":
                rest = rest[:open_bracket].strip()
    declared_vars: list[str] = []
    open_paren = rest.find("(")
    if open_paren != -1 and rest.endswith(")") and rest[open_paren + 1 : open_paren + 7] == "vars: ":
        raw_vars = rest[open_paren + 7 : -1]
        declared_vars = sorted({v.strip() for v in raw_vars.split(",") if v.strip()})
        marker = rest[:open_paren].strip()
    else:
        marker = rest
    if not marker or not _SLOT_MARKER_RE.match(marker):
        return None
    return marker, declared_vars


def parse_keeper_md_slots(content: str) -> tuple[str, dict[str, tuple[list[str], str]]]:
    """Split a keeper.md file into (preamble, {marker: (vars, paragraph)}) matching Prompt_registry.split_body."""
    body = _strip_frontmatter(content)
    preamble_lines: list[str] = []
    slots: dict[str, tuple[list[str], str]] = {}
    pending: tuple[str, list[str]] | None = None
    paragraph_lines: list[str] = []

    def _flush() -> None:
        if pending is None:
            return
        marker, declared_vars = pending
        paragraph = "\n".join(paragraph_lines).strip()
        if marker not in slots and paragraph:
            slots[marker] = (declared_vars, paragraph)

    for line in body.split("\n"):
        header = _parse_slot_header(line)
        if header is not None:
            _flush()
            pending = header
            paragraph_lines = []
        elif pending is not None:
            paragraph_lines.append(line)
        else:
            preamble_lines.append(line)
    _flush()
    return "\n".join(preamble_lines).strip(), slots


def build_prompt_overrides_payload(
    override_md_path: Path,
    *,
    default_md_path: Path | None = None,
) -> dict[str, Any]:
    """Build a schema_version=2 prompt_overrides.json envelope from a keeper.md file."""
    override_text = override_md_path.read_text(encoding="utf-8")
    ov_preamble, ov_slots = parse_keeper_md_slots(override_text)
    if not ov_preamble:
        raise ValueError(f"Prompt override file {override_md_path} has empty preamble before first ### slot")

    def_preamble = ""
    def_slots: dict[str, tuple[list[str], str]] = {}
    if default_md_path is not None and default_md_path.is_file():
        def_preamble, def_slots = parse_keeper_md_slots(default_md_path.read_text(encoding="utf-8"))

    entries: list[dict[str, Any]] = [
        {
            "key": "keeper",
            "value": ov_preamble,
            "authored_against": hashlib.sha256(def_preamble.encode("utf-8")).hexdigest(),
            "template_variables": [],
        }
    ]
    for marker, (ov_vars, ov_para) in sorted(ov_slots.items()):
        default_entry = def_slots.get(marker)
        if default_entry is not None and default_entry[1] == ov_para:
            continue
        def_para = default_entry[1] if default_entry is not None else ""
        entries.append(
            {
                "key": f"keeper.{marker}",
                "value": ov_para,
                "authored_against": hashlib.sha256(def_para.encode("utf-8")).hexdigest(),
                "template_variables": sorted(ov_vars),
            }
        )
    entries.sort(key=lambda e: str(e["key"]))
    return {"schema_version": 2, "overrides": entries}


_VALID_ATTACHED_LOADING = frozenset({"deferred", "eager"})


def _parse_csv_list(raw: str) -> list[str]:
    return [item.strip() for item in raw.split(",") if item.strip()]


def parse_optional_csv(raw: str | None) -> list[str] | None:
    """Parse an optional CSV value where None means absent and '' means an explicit empty list."""
    if raw is None:
        return None
    return _parse_csv_list(raw)


def parse_attached_loading(raw: str | None, *, allow_blank: bool = True) -> str | None:
    """Validate keeper tools.attached_loading against MASC's closed vocabulary (deferred | eager)."""
    if raw is None:
        return None
    value = raw.strip()
    if not value:
        if allow_blank:
            return None
        raise ValueError(
            "Invalid attached_loading ''; expected one of: "
            + ", ".join(sorted(_VALID_ATTACHED_LOADING))
        )
    if value not in _VALID_ATTACHED_LOADING:
        raise ValueError(
            f"Invalid attached_loading {raw!r}; expected one of: "
            + ", ".join(sorted(_VALID_ATTACHED_LOADING))
        )
    return value


def _toml_string(value: str) -> str:
    """Quote `value` as a one-line TOML basic string.

    JSON escapes the same characters the same way, except that TOML also forbids a raw DEL
    and has no surrogate pairs, so non-ASCII text stays as it is.
    """
    return json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")


@dataclass
class KeeperTurnResult:
    keeper_name: str
    operation_id: str | None
    # "ok" | "no_answer" | "timeout" | "provider_error" | "transport_error"
    # "no_answer": the turn ended without text, as after a turn of tool calls only.
    status: str
    reply_text: str
    duration_ms: int
    # Keeper lifetime totals observed after this operation settled.
    # An unfinished operation cannot supply a final usage snapshot.
    input_tokens: int | None = None
    output_tokens: int | None = None
    cost_usd: float | None = None
    tool_calls: list[str] = field(default_factory=list)
    error: str | None = None
    raw_status: dict[str, Any] = field(default_factory=dict)
    operation_settled: bool = False


def _completed_reply(status: dict[str, Any]) -> tuple[str, str]:
    """The turn status and the answer the server stored for an operation that succeeded.

    The server looks the answer up by operation, so it does not depend on how
    many messages the chat history endpoint returns.
    """
    completed = status.get("completed_reply")
    if not isinstance(completed, dict):
        return "transport_error", ""
    if completed.get("status") != "available":
        # Every other reason says that the server could not look the answer up.
        return ("no_answer" if completed.get("reason") == "reply_not_found" else "transport_error"), ""
    answers: list[str] = []
    for reply in completed.get("replies") or []:
        blocks = reply.get("blocks")
        # A turn that stopped at a checkpoint stores a status notice, which is not an answer.
        if blocks and blocks[0].get("t") == "status":
            continue
        text = str(reply.get("text") or "").strip()
        if text:
            answers.append(text)
    return ("ok" if answers else "no_answer"), "\n\n".join(answers)


class IsolatedMascServer:
    """Manages one isolated MASC workspace server on a free port >= 9400."""

    def __init__(
        self,
        *,
        models: list[str],
        work_dir: Path | None = None,
        masc_binary: Path | None = None,
        sandbox_image: str = DEFAULT_SANDBOX_IMAGE,
        enable_memory_recall: bool = False,
        enable_librarian: bool = False,
        enable_otel: bool = False,
        otel_endpoint: str | None = None,
        extra_env: dict[str, str] | None = None,
        autonomous_enabled: bool = False,
        prompt_override_path: Path | None = None,
        tools_allow: list[str] | None = None,
        extra_deny_tools: list[str] | None = None,
        attached_loading: str | None = None,
        disable_skills: bool | None = None,
        capture_provider_inputs_dir: Path | None = None,
        settings_env: Mapping[str, str] = os.environ,
    ) -> None:
        # An argument left at None takes its MASC_BENCH_* value from settings_env. A caller that has
        # already read those values passes {}, so that a value it found blank stays blank.
        self.models = models
        self.sandbox_image = sandbox_image
        self.enable_memory_recall = enable_memory_recall
        self.enable_librarian = enable_librarian
        self.enable_otel = enable_otel
        self.otel_endpoint = otel_endpoint
        self.extra_env = dict(extra_env or {})
        self.autonomous_enabled = autonomous_enabled

        env_prompt = settings_env.get("MASC_BENCH_PROMPT_OVERRIDE")
        self.prompt_override_path: Path | None = (
            Path(prompt_override_path).resolve()
            if prompt_override_path is not None
            else (Path(env_prompt).resolve() if env_prompt and env_prompt.strip() else None)
        )
        self.tools_allow: list[str] | None = (
            list(tools_allow)
            if tools_allow is not None
            else parse_optional_csv(settings_env.get("MASC_BENCH_TOOLS_ALLOW"))
        )
        self.extra_deny_tools: list[str] = (
            list(extra_deny_tools)
            if extra_deny_tools is not None
            else _parse_csv_list(settings_env.get("MASC_BENCH_TOOLS_DENY") or "")
        )
        self.attached_loading: str | None = (
            parse_attached_loading(attached_loading, allow_blank=False)
            if attached_loading is not None
            else parse_attached_loading(settings_env.get("MASC_BENCH_ATTACHED_LOADING"), allow_blank=True)
        )
        if disable_skills is not None:
            self.disable_skills = disable_skills
        else:
            raw_ds = (settings_env.get("MASC_BENCH_DISABLE_SKILLS") or "").strip().lower()
            self.disable_skills = raw_ds in ("1", "true", "yes")
        env_capture = settings_env.get("MASC_BENCH_CAPTURE_PROVIDER_INPUTS_DIR")
        self.capture_provider_inputs_dir: Path | None = (
            Path(capture_provider_inputs_dir).resolve()
            if capture_provider_inputs_dir is not None
            else (Path(env_capture).resolve() if env_capture and env_capture.strip() else None)
        )

        self._owns_work_dir = work_dir is None
        self.work_dir = (work_dir or Path(tempfile.mkdtemp(prefix="masc-bench-"))).resolve()
        self.base_path = self.work_dir / "workspace"
        self.config_dir = self.base_path / ".masc" / "config"
        self.server_log = self.work_dir / "server.log"
        self.binary_source = resolve_masc_binary(masc_binary, env=settings_env)
        self.binary_path = self.work_dir / "bin" / "masc"
        self.binary_sha256: str = ""
        # The commit the running binary was built from; None until the server reports it.
        self.masc_commit_sha: str | None = None
        self.port = pick_isolated_port()
        with _OWNED_LOCKS_MU:
            self._port_lock: tuple[Path, str] | None = _OWNED_PORT_LOCKS.get(self.port)
        self.origin = f"http://127.0.0.1:{self.port}"

        self._proc: subprocess.Popen[bytes] | None = None
        self._stopping = threading.Event()
        self._session_cookie: str = ""
        self._csrf_token: str = ""
        self._mcp_session_id: str | None = None
        self._req_id = 100
        self._active_keepers: list[str] = []
        # What create_keeper() wrote for each Keeper, which can differ from the server-wide values.
        self._keeper_tool_settings: dict[str, dict[str, Any]] = {}

    def _clean_env(self) -> dict[str, str]:
        env = os.environ.copy()
        for var in (
            "MCP_TOKEN",
            "MCP_AUTH_TOKEN",
            "MASC_TOKEN",
            "SLACK_BOT_TOKEN",
            "SLACK_APP_TOKEN",
            "DISCORD_BOT_TOKEN",
            "MASC_KEEPER_AUTONOMOUS_ENABLED",
        ):
            env.pop(var, None)
        env["MASC_OTEL_ENABLED"] = "1" if self.enable_otel else "0"
        if self.otel_endpoint:
            env["OTEL_EXPORTER_OTLP_ENDPOINT"] = self.otel_endpoint
        env.update(self.extra_env)
        return env

    def _promote_sandbox_image(self) -> None:
        try:
            image_id = subprocess.check_output(
                ["docker", "image", "inspect", self.sandbox_image, "--format", "{{.Id}}"],
                stderr=subprocess.DEVNULL,
                text=True,
            ).strip()
            if image_id:
                (self.config_dir / "sandbox-image-builds.toml").write_text(
                    f'[images.base.docker]\nreference = "{image_id}"\n',
                    encoding="utf-8",
                )
        except Exception:  # noqa: BLE001
            # Benchmarks that do not require Docker Keepers still run cleanly.
            pass

    def _connect_models(self) -> None:
        if not self.models:
            return
        env = self._clean_env()

        def _run_models_cmd(command: str, request: dict[str, Any]) -> tuple[int, dict[str, Any]]:
            done = subprocess.run(
                [str(self.binary_path), "models", command, "--base-path", str(self.base_path)],
                input=json.dumps(request, sort_keys=True, separators=(",", ":")).encode("utf-8"),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
            )
            raw = done.stdout.decode("utf-8", errors="replace").strip()
            if not raw:
                raise RuntimeError(
                    f"masc models {command} produced empty stdout (rc={done.returncode}): {done.stderr.decode(errors='replace').strip()}"
                )
            return done.returncode, json.loads(raw)

        code, found = _run_models_cmd("found", {})
        if code != 0:
            raise RuntimeError(f"masc models found failed: {found.get('error') or found}")

        connected = {acc["service"] for acc in (found.get("accounts") or []) if isinstance(acc, dict) and acc.get("service")}
        discovered = {row["service"]: row for row in (found.get("found") or []) if isinstance(row, dict) and row.get("service")}

        accounts: dict[str, dict[str, Any]] = {}
        changes: list[dict[str, Any]] = []
        first_order: str | None = None

        for entry in self.models:
            service, model = entry.split(":", 1)
            if service not in connected and service not in accounts:
                row = discovered.get(service)
                if row is None:
                    raise RuntimeError(f"masc found no login, key, or server for service {service!r} on this host")
                if row.get("source") == "OWN_LOGIN":
                    way = {"own_login": True}
                elif row.get("variable"):
                    way = {"variable": row["variable"]}
                elif row.get("keptLogin"):
                    way = {"kept_login": row["keptLogin"]}
                else:
                    way = {}
                accounts[service] = {"service": service, "with": way}
            order = order_name_for(service, model)
            if first_order is None:
                first_order = order
            changes.append(
                {
                    "change": "set_order",
                    "order": order,
                    "max_context": None,
                    "steps": [{"service": service, "model": model}],
                }
            )

        if first_order is not None and not found.get("default"):
            changes.append({"change": "set_default", "order": first_order})

        request = {
            "expected_revision": found["revision"],
            "accounts": list(accounts.values()),
            "changes": changes,
        }
        code, answer = _run_models_cmd("connect", request)
        unknown_windows = [
            f"{row.get('service')}:{row.get('model')}"
            for row in (answer.get("refusals") or [])
            if isinstance(row, dict) and row.get("code") == "unknown_window"
        ]
        if unknown_windows:
            # The window decides when masc compacts and ends a turn, so a guessed
            # one measures the guess instead of masc.
            raise RuntimeError(
                "masc does not know the context window of "
                + ", ".join(unknown_windows)
                + "; name a model that its catalog lists"
            )
        if code != 0:
            raise RuntimeError(f"masc models connect failed: {answer.get('error') or answer}")

    def _workspace_precondition_headers(self) -> dict[str, str]:
        return {
            "Origin": self.origin,
            "x-masc-expected-base-path": str(self.base_path),
            "x-masc-expected-masc-root": str(self.base_path / ".masc"),
        }

    def _wait_until_ready_and_authenticated(self, *, ready_timeout_sec: float) -> None:
        if self._proc is None:
            raise RuntimeError("MASC server process was not started")
        ready_headers = self._workspace_precondition_headers()
        deadline = time.monotonic() + ready_timeout_sec
        last_error: str | None = None

        while time.monotonic() < deadline:
            if self._proc.poll() is not None:
                tail = self.server_log.read_text(errors="replace")[-2000:] if self.server_log.exists() else ""
                raise RuntimeError(f"MASC server exited early ({self._proc.returncode}):\n{tail}")
            try:
                ready_req = urllib.request.Request(
                    f"{self.origin}/health/ready",
                    headers=ready_headers,
                    method="GET",
                )
                with urllib.request.urlopen(ready_req, timeout=2.0) as resp:
                    if resp.status != 200:
                        time.sleep(0.5)
                        continue
            except urllib.error.HTTPError as exc:
                try:
                    detail = exc.read().decode("utf-8", errors="replace")
                finally:
                    exc.close()
                if exc.code == 409:
                    raise RuntimeError(
                        f"Port {self.port} is serving a different MASC workspace "
                        f"(HTTP 409 on GET /health/ready): {detail}"
                    ) from exc
                last_error = f"HTTP {exc.code} on GET /health/ready: {detail}"
                time.sleep(0.5)
                continue
            except Exception as exc:  # noqa: BLE001
                last_error = str(exc)
                time.sleep(0.5)
                continue

            if self._proc.poll() is not None:
                tail = self.server_log.read_text(errors="replace")[-2000:] if self.server_log.exists() else ""
                raise RuntimeError(f"MASC server exited during startup ({self._proc.returncode}):\n{tail}")

            try:
                auth_data = self.http_json("GET", "/auth/session", timeout=5.0)
            except RuntimeError as exc:
                cause = exc.__cause__
                if isinstance(cause, urllib.error.HTTPError) and cause.code == 503:
                    last_error = str(exc)
                    time.sleep(0.5)
                    continue
                raise
            except Exception as exc:  # noqa: BLE001
                last_error = str(exc)
                time.sleep(0.5)
                continue

            csrf_token = str(auth_data.get("csrf_token") or "")
            if not csrf_token:
                raise RuntimeError("GET /auth/session returned no csrf_token")
            self._csrf_token = csrf_token
            return

        tail = self.server_log.read_text(errors="replace")[-2000:] if self.server_log.exists() else ""
        extra = f"\nLast probe error: {last_error}" if last_error else ""
        raise TimeoutError(f"MASC server did not become ready on port {self.port}:{extra}\n{tail}")

    def start(self, ready_timeout_sec: float = 45.0) -> "IsolatedMascServer":
        self._stopping.clear()
        try:
            self.work_dir.mkdir(parents=True, exist_ok=True)
            self.binary_path.parent.mkdir(parents=True, exist_ok=True)
            if not self.binary_path.exists():
                shutil.copy2(self.binary_source, self.binary_path)
                self.binary_path.chmod(0o500)
            self.binary_sha256 = file_sha256(self.binary_path)

            self.base_path.mkdir(parents=True, exist_ok=True)

            env = self._clean_env()
            subprocess.run(
                [str(self.binary_path), "init", "--base-path", str(self.base_path)],
                env=env,
                check=True,
                stdout=subprocess.DEVNULL,
            )
            subprocess.run(
                [
                    str(self.binary_path),
                    "config",
                    "set",
                    "--base-path",
                    str(self.base_path),
                    "transport.https_port=0",
                    f"autonomous.enabled={'true' if self.autonomous_enabled else 'false'}",
                ],
                env=env,
                check=True,
                stdout=subprocess.DEVNULL,
            )
            if self.enable_memory_recall or self.enable_librarian:
                subprocess.run(
                    [
                        str(self.binary_path),
                        "config",
                        "set",
                        "--base-path",
                        str(self.base_path),
                        f"memory_os.recall={'true' if self.enable_memory_recall else 'false'}",
                        f"memory_os.librarian={'true' if self.enable_librarian else 'false'}",
                    ],
                    env=env,
                    check=True,
                    stdout=subprocess.DEVNULL,
                )

            self._promote_sandbox_image()
            self._connect_models()

            if self.prompt_override_path is not None:
                if not self.prompt_override_path.is_file():
                    raise FileNotFoundError(f"MASC_BENCH_PROMPT_OVERRIDE not found: {self.prompt_override_path}")
                overrides_payload = build_prompt_overrides_payload(
                    self.prompt_override_path,
                    default_md_path=REPO_ROOT / "config" / "prompts" / "keeper.md",
                )
                overrides_file = self.base_path / ".masc" / "prompt_overrides.json"
                overrides_file.parent.mkdir(parents=True, exist_ok=True)
                overrides_file.write_text(
                    json.dumps(overrides_payload, indent=2, ensure_ascii=False) + "\n",
                    encoding="utf-8",
                )

            self._refuse_if_stopping()
            subprocess.run(
                [str(self.binary_path), "login", "--base-path", str(self.base_path), "--port", str(self.port)],
                env=env,
                check=True,
                stdout=subprocess.DEVNULL,
            )

            session_file = self.base_path / ".masc" / "auth" / "local-operator.session"
            self._session_cookie = session_file.read_text(encoding="utf-8").strip()
            if not self._session_cookie:
                raise RuntimeError(f"Empty local-operator session file: {session_file}")

            self._refuse_if_stopping()
            with self.server_log.open("wb") as log_fh:
                self._proc = subprocess.Popen(
                    [str(self.binary_path), "--port", str(self.port), "--base-path", str(self.base_path)],
                    env=env,
                    stdout=log_fh,
                    stderr=subprocess.STDOUT,
                )
            # stop() either found the process above or set the flag before this line.
            self._refuse_if_stopping()

            self._wait_until_ready_and_authenticated(ready_timeout_sec=ready_timeout_sec)
            self._mcp_initialize()
            self.masc_commit_sha = self._read_binary_commit()
            return self
        except BaseException:
            self.stop(cleanup_work_dir=True)
            raise

    def _refuse_if_stopping(self) -> None:
        """End a start() that stop() overtook in another thread; the caller removes what start() made."""
        if self._stopping.is_set():
            raise RuntimeError("the MASC server was stopped while it was starting")

    def _read_binary_commit(self) -> str | None:
        """Ask the server for its build stamp. The checkout's HEAD says nothing about MASC_BENCH_BINARY."""
        try:
            health = self.http_json("GET", "/health", timeout=10.0)
        except Exception:  # noqa: BLE001
            return None
        build = health.get("build") if isinstance(health, dict) else None
        commit = build.get("binary_commit") if isinstance(build, dict) else None
        return commit if isinstance(commit, str) and commit else None

    def _operator_headers(self, *, content_type: str | None = "application/json") -> dict[str, str]:
        headers = self._workspace_precondition_headers()
        headers["Cookie"] = f"__Host-masc_session={self._session_cookie}"
        if self._csrf_token:
            headers["x-masc-csrf-token"] = self._csrf_token
        if content_type:
            headers["Content-Type"] = content_type
        return headers

    def http_json(self, method: str, path: str, body: dict[str, Any] | None = None, timeout: float = 30.0) -> Any:
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(
            f"{self.origin}{path}",
            data=data,
            headers=self._operator_headers(content_type="application/json" if data is not None else None),
            method=method,
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read().decode("utf-8")
                return json.loads(raw) if raw.strip() else {}
        except urllib.error.HTTPError as exc:
            try:
                detail = exc.read().decode("utf-8", errors="replace")
            finally:
                exc.close()
            raise RuntimeError(f"HTTP {exc.code} on {method} {path}: {detail}") from exc

    def _mcp_rpc(self, method: str, params: dict[str, Any], *, timeout: float = 45.0) -> dict[str, Any]:
        self._req_id += 1
        req_id = self._req_id
        payload = {"jsonrpc": "2.0", "id": req_id, "method": method, "params": params}
        headers = self._operator_headers()
        headers["Accept"] = "application/json, text/event-stream"
        if self._mcp_session_id:
            headers["Mcp-Session-Id"] = self._mcp_session_id
        req = urllib.request.Request(
            f"{self.origin}/mcp",
            data=json.dumps(payload).encode("utf-8"),
            headers=headers,
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if not self._mcp_session_id:
                sid = resp.headers.get("Mcp-Session-Id")
                if sid:
                    self._mcp_session_id = sid
            raw_headers = list(resp.headers.items())
            body_bytes = resp.read()
        return mcp_http_wire.response_for(body_bytes, raw_headers, req_id)

    def _mcp_initialize(self) -> None:
        self._mcp_rpc(
            "initialize",
            {
                "protocolVersion": "2025-11-25",
                "capabilities": {},
                "clientInfo": {"name": "masc-bench-runner", "version": "1.0.0"},
            },
        )

    def call_tool(self, name: str, arguments: dict[str, Any], *, timeout: float = 45.0) -> dict[str, Any]:
        resp = self._mcp_rpc("tools/call", {"name": name, "arguments": arguments}, timeout=timeout)
        if "error" in resp:
            raise RuntimeError(f"MCP tool {name} RPC error: {resp['error']}")
        result = resp.get("result") or {}
        content = result.get("content") or []
        text = "\n".join(
            str(block.get("text", ""))
            for block in content
            if isinstance(block, dict) and block.get("type") == "text"
        )
        if result.get("isError"):
            raise RuntimeError(f"MCP tool {name} returned error: {text}")
        if not text.strip():
            return {}
        try:
            parsed = json.loads(text)
            if isinstance(parsed, dict) and "result" in parsed and isinstance(parsed["result"], dict):
                return parsed["result"]
            return parsed if isinstance(parsed, dict) else {"value": parsed}
        except json.JSONDecodeError:
            return {"text": text}

    def declare_loopback_mcp_provider(
        self,
        *,
        provider_id: str,
        label: str,
        mcp_url: str,
        read_tools: list[str] | None = None,
    ) -> Path:
        """Write an official no_credential loopback identity override TOML into this isolated workspace."""
        overrides_dir = self.config_dir / "identity-overrides"
        overrides_dir.mkdir(parents=True, exist_ok=True)
        read_tools_toml = ", ".join(_toml_string(t) for t in (read_tools or []))
        toml_text = (
            f'id = {_toml_string(provider_id)}\n'
            f'label = {_toml_string(label)}\n'
            'category = "development"\n'
            'keywords = ["benchmark", "harness", "eval"]\n'
            f'mcp_url = {_toml_string(mcp_url)}\n'
            'credential_source = "no_credential"\n'
            f'access_token_env = {_toml_string(f"MASC_BENCH_{provider_id.upper()}_TOKEN")}\n'
            f'expires_at_env = {_toml_string(f"MASC_BENCH_{provider_id.upper()}_EXPIRES_AT")}\n'
            f'refresh_token_file = {_toml_string(f"/home/keeper/.{provider_id}/refresh_token")}\n'
            'renew_before_sec = 600\n'
            f'read_tools = [{read_tools_toml}]\n'
        )
        target = overrides_dir / f"{provider_id}.toml"
        target.write_text(toml_text, encoding="utf-8")
        return target

    def attach_identity_provider(self, keeper_name: str, provider_id: str) -> dict[str, Any]:
        return self.http_json(
            "POST",
            f"/api/v1/keepers/{keeper_name}/oauth-login",
            {"provider": provider_id},
            timeout=30.0,
        )

    def create_keeper(
        self,
        *,
        name: str,
        arm: str,
        instructions: str,
        network_mode: str = "none",
        disable_native_tools: bool = False,
        disable_web_tools: bool = True,
        tools_allow: list[str] | None = None,
        attached_allow: list[str] | None = None,
        attached_loading: str | None = None,
    ) -> dict[str, Any]:
        service, model = arm.split(":", 1)
        runtime_id = order_name_for(service, model)

        effective_tools_allow = self.tools_allow if tools_allow is None else list(tools_allow)
        effective_attached_loading = (
            parse_attached_loading(attached_loading, allow_blank=False)
            if attached_loading is not None
            else self.attached_loading
        )

        profile_dir = self.config_dir / "keepers"
        profile_dir.mkdir(parents=True, exist_ok=True)
        lines = [
            "[keeper]",
            "always_allow = true",
            'sandbox_profile = "docker"',
            'sandbox_image = "base"',
            f"network_mode = {_toml_string(network_mode)}",
        ]
        if disable_native_tools:
            lines.append('tools.native = "none"')
        if effective_tools_allow is not None:
            lines.append(
                "tools.allow = [" + ", ".join(_toml_string(t) for t in effective_tools_allow) + "]"
            )
        if attached_allow is not None:
            lines.append("tools.attached_allow = [" + ", ".join(_toml_string(t) for t in attached_allow) + "]")
        if effective_attached_loading is not None:
            lines.append(f"tools.attached_loading = {_toml_string(effective_attached_loading)}")
        deny: list[str] = []
        if disable_web_tools:
            deny.extend(
                [
                    "WebSearch",
                    "WebFetch",
                    "BrowserTabs",
                    "BrowserRead",
                    "BrowserGoto",
                    "BrowserAct",
                    "BrowserInteract",
                ]
            )
        for tool_name in self.extra_deny_tools:
            if tool_name not in deny:
                deny.append(tool_name)
        if deny:
            lines.append("tools.deny = [" + ", ".join(_toml_string(d) for d in deny) + "]")
        if self.disable_skills:
            lines.append("skills.names = []")
        lines.append(f"instructions = {_toml_string(instructions)}")
        (profile_dir / f"{name}.toml").write_text("\n".join(lines) + "\n", encoding="utf-8")
        self._keeper_tool_settings[name] = {
            "tools_allow": effective_tools_allow,
            "attached_loading": effective_attached_loading,
        }

        resp = self.http_json(
            "POST",
            f"/api/v1/keepers/{name}/up",
            {
                "name": name,
                "instructions": instructions,
                "runtime_id": runtime_id,
                "expected_workspace": {
                    "base_path": str(self.base_path),
                    "masc_root": str(self.base_path / ".masc"),
                },
                "activation_mode": "manual",
            },
            timeout=60.0,
        )
        if not resp.get("ok"):
            raise RuntimeError(f"Keeper up failed for {name}: {resp}")
        self._active_keepers.append(name)
        self.http_json(
            "POST",
            "/api/v1/keepers/tool-approval-mode",
            {"name": name, "mode": "yolo"},
            timeout=20.0,
        )
        return resp

    def send_and_wait(
        self,
        *,
        keeper_name: str,
        message: str,
        timeout_sec: float | None = 600.0,
        poll_interval_sec: float = 1.5,
    ) -> KeeperTurnResult:
        """Send one message and wait until its turn settles.

        `timeout_sec=None` sets no limit of its own: the wait ends when the turn
        settles or when `stop()` is called from another thread.
        """
        started = time.monotonic()
        try:
            submit = self.call_tool(
                "masc_keeper_msg",
                {"name": keeper_name, "message": message},
                timeout=30.0,
            )
        except Exception as exc:  # noqa: BLE001
            return KeeperTurnResult(
                keeper_name=keeper_name,
                operation_id=None,
                status="transport_error",
                reply_text="",
                duration_ms=int((time.monotonic() - started) * 1000),
                error=f"masc_keeper_msg failed: {exc}",
            )

        operation_id = submit.get("operation_id")
        if not isinstance(operation_id, str) or not operation_id:
            return KeeperTurnResult(
                keeper_name=keeper_name,
                operation_id=None,
                status="transport_error",
                reply_text="",
                duration_ms=int((time.monotonic() - started) * 1000),
                error=f"masc_keeper_msg returned no operation_id: {submit}",
            )

        deadline = math.inf if timeout_sec is None else started + timeout_sec
        final_status: dict[str, Any] = {}
        state = ""
        poll_error: str | None = None
        while time.monotonic() < deadline and not self._stopping.is_set():
            try:
                status_payload = self.call_tool(
                    "masc_keeper_delegate_status",
                    {"target": keeper_name, "operation_id": operation_id},
                    timeout=20.0,
                )
            except Exception as exc:  # noqa: BLE001
                poll_error = str(exc)
                if self._stopping.is_set():
                    break
                exit_code = self._proc.poll() if self._proc is not None else None
                if exit_code is not None:
                    return KeeperTurnResult(
                        keeper_name=keeper_name,
                        operation_id=operation_id,
                        status="transport_error",
                        reply_text="",
                        duration_ms=int((time.monotonic() - started) * 1000),
                        error=f"MASC server exited ({exit_code}) before the turn settled: {poll_error}",
                    )
                self._stopping.wait(poll_interval_sec)
                continue
            poll_error = None
            if status_payload.get("operation_id") != operation_id:
                return KeeperTurnResult(
                    keeper_name=keeper_name,
                    operation_id=operation_id,
                    status="transport_error",
                    reply_text="",
                    duration_ms=int((time.monotonic() - started) * 1000),
                    error="keeper_delegate_status operation_id mismatch",
                    raw_status=status_payload,
                )
            state = str(status_payload.get("state") or "")
            if state in ("Succeeded", "Failed", "Cancelled"):
                final_status = status_payload
                break
            self._stopping.wait(poll_interval_sec)

        if not final_status and self._stopping.is_set():
            return KeeperTurnResult(
                keeper_name=keeper_name,
                operation_id=operation_id,
                status="transport_error",
                reply_text="",
                duration_ms=int((time.monotonic() - started) * 1000),
                error="the MASC server was stopped before the turn settled",
            )

        duration_ms = int((time.monotonic() - started) * 1000)
        if not final_status:
            return KeeperTurnResult(
                keeper_name=keeper_name,
                operation_id=operation_id,
                # A turn whose state could not be read is not known to have run out of time.
                status="timeout" if poll_error is None else "transport_error",
                reply_text="",
                duration_ms=duration_ms,
                error=f"timed out after {timeout_sec}s" + (f": {poll_error}" if poll_error else ""),
            )

        usage_in, usage_out, cost_usd = self._read_keeper_usage(keeper_name)
        if state == "Succeeded":
            status, reply_text = _completed_reply(final_status)
            return KeeperTurnResult(
                keeper_name=keeper_name,
                operation_id=operation_id,
                status=status,
                reply_text=reply_text,
                duration_ms=duration_ms,
                input_tokens=usage_in,
                output_tokens=usage_out,
                cost_usd=cost_usd,
                error=(
                    None
                    if status == "ok"
                    else f"the turn succeeded without a readable answer: {final_status.get('completed_reply')}"
                ),
                raw_status=final_status,
                operation_settled=True,
            )

        detail_parts = [
            str(final_status.get(k))
            for k in ("state", "failure_kind", "request_failure_kind", "failure_detail")
            if final_status.get(k)
        ]
        return KeeperTurnResult(
            keeper_name=keeper_name,
            operation_id=operation_id,
            # The server fails a turn that ends without a word, and names it apart from other failures.
            status="no_answer" if final_status.get("request_failure_kind") == "no_visible_reply" else "provider_error",
            reply_text="",
            duration_ms=duration_ms,
            input_tokens=usage_in,
            output_tokens=usage_out,
            cost_usd=cost_usd,
            error=": ".join(detail_parts) or state,
            raw_status=final_status,
            operation_settled=True,
        )

    def _read_keeper_usage(self, keeper_name: str) -> tuple[int | None, int | None, float | None]:
        try:
            cfg = self.http_json("GET", f"/api/v1/keepers/{keeper_name}/config", timeout=10.0)
        except Exception:  # noqa: BLE001
            return None, None, None
        metrics = cfg.get("metrics") if isinstance(cfg, dict) else None
        usage = metrics.get("accounted_usage") if isinstance(metrics, dict) else None
        if not isinstance(usage, dict):
            return None, None, None
        in_tok = usage.get("input_tokens")
        out_tok = usage.get("output_tokens")
        cost = usage.get("cost_usd")
        return (
            in_tok if isinstance(in_tok, int) else None,
            out_tok if isinstance(out_tok, int) else None,
            float(cost) if isinstance(cost, (int, float)) else None,
        )

    def _capture_provider_inputs(self, keeper_name: str | None = None) -> None:
        if self.capture_provider_inputs_dir is None:
            return
        keepers_root = self.base_path / ".masc" / "keepers"
        if not keepers_root.is_dir():
            return
        target_names = [keeper_name] if keeper_name else [p.name for p in sorted(keepers_root.iterdir()) if p.is_dir()]
        tool_blobs_root = self.base_path / ".masc" / "tool_blobs"
        ov_file = self.base_path / ".masc" / "prompt_overrides.json"
        for kname in target_names:
            pi_root = keepers_root / kname / "provider-inputs"
            if not pi_root.is_dir():
                continue
            jsonl_files = sorted(pi_root.rglob("*.jsonl"))
            if not jsonl_files:
                continue
            dest = self.capture_provider_inputs_dir / kname
            dest.mkdir(parents=True, exist_ok=True)
            if ov_file.is_file() and not (dest / "prompt_overrides.json").exists():
                shutil.copy2(ov_file, dest / "prompt_overrides.json")
            first_row: dict[str, Any] | None = None
            turn_count = 0
            for jf in jsonl_files:
                shutil.copy2(jf, dest / jf.name)
                for line in jf.read_text(encoding="utf-8", errors="replace").splitlines():
                    if not line.strip():
                        continue
                    turn_count += 1
                    if first_row is None:
                        try:
                            first_row = json.loads(line)
                        except json.JSONDecodeError:
                            pass
            if isinstance(first_row, dict):
                sp = first_row.get("system_prompt") if isinstance(first_row.get("system_prompt"), dict) else {}
                sp_ref = str(sp.get("content_ref") or "")
                sp_sha: str | None = None
                m = _BLOB_SHA_RE.search(sp_ref)
                if m:
                    sp_sha = m.group(1)
                    blob_src = tool_blobs_root / sp_sha[:2] / sp_sha
                    if blob_src.is_file():
                        shutil.copy2(blob_src, dest / f"system_prompt_{sp_sha[:12]}.txt")
                ts_list = first_row.get("tool_schemas") if isinstance(first_row.get("tool_schemas"), list) else []
                tool_names = [str(item.get("name")) for item in ts_list if isinstance(item, dict) and item.get("name")]
                tool_bytes = sum(
                    int(item["artifact"]["bytes"])
                    for item in ts_list
                    if isinstance(item, dict)
                    and isinstance(item.get("artifact"), dict)
                    and isinstance(item["artifact"].get("bytes"), int)
                )
                summary = {
                    "keeper": kname,
                    "turn_count": turn_count,
                    "system_prompt_bytes": sp.get("bytes"),
                    "system_prompt_sha256": sp_sha,
                    "tool_schema_count": len(ts_list),
                    "tool_schema_bytes": tool_bytes,
                    "tool_names": tool_names,
                    "prompt_override_path": str(self.prompt_override_path) if self.prompt_override_path else None,
                    "extra_deny_tools": self.extra_deny_tools,
                    "disable_skills": self.disable_skills,
                    **self._keeper_tool_settings.get(
                        kname, {"tools_allow": self.tools_allow, "attached_loading": self.attached_loading}
                    ),
                }
                (dest / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    def shutdown_keeper(self, keeper_name: str) -> None:
        capture_err: BaseException | None = None
        try:
            self._capture_provider_inputs(keeper_name)
        except Exception as exc:  # noqa: BLE001
            capture_err = exc
        try:
            self.http_json(
                "POST",
                f"/api/v1/keepers/{keeper_name}/shutdown",
                timeout=20.0,
            )
        except Exception:  # noqa: BLE001
            pass
        if keeper_name in self._active_keepers:
            self._active_keepers.remove(keeper_name)
        if capture_err is not None:
            raise capture_err

    def _release_port_reservation(self) -> None:
        lock_info = self._port_lock
        if lock_info is None:
            return
        self._port_lock = None
        lock_path, token = lock_info
        with _OWNED_LOCKS_MU:
            existing = _OWNED_PORT_LOCKS.get(self.port)
            if existing is not None and existing[1] == token:
                _OWNED_PORT_LOCKS.pop(self.port, None)
        _release_lock_entry(lock_path, token)

    def _remove_auth(self) -> None:
        """Remove the sign-in of this server. A work_dir that the caller keeps is kept without it."""
        auth_dir = self.base_path / ".masc" / "auth"
        if os.path.lexists(auth_dir):
            shutil.rmtree(auth_dir)

    def stop(self, cleanup_work_dir: bool = False) -> None:
        self._stopping.set()  # ends every send_and_wait() still waiting in another thread
        capture_err: BaseException | None = None
        auth_err: OSError | None = None
        try:
            try:
                self._capture_provider_inputs()
            except Exception as exc:  # noqa: BLE001
                capture_err = exc
            for keeper in list(self._active_keepers):
                try:
                    self.shutdown_keeper(keeper)
                except Exception as exc:  # noqa: BLE001
                    if capture_err is None:
                        capture_err = exc
        finally:
            try:
                if self._proc is not None:
                    proc = self._proc
                    self._proc = None
                    try:
                        if proc.poll() is None:
                            proc.terminate()
                            proc.wait(timeout=10.0)
                        else:
                            proc.wait()
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        try:
                            proc.wait(timeout=5.0)
                        except Exception:  # noqa: BLE001
                            pass
            finally:
                try:
                    self._remove_auth()
                except OSError as exc:
                    auth_err = exc
                try:
                    if cleanup_work_dir and self._owns_work_dir and self.work_dir.exists():
                        shutil.rmtree(self.work_dir, ignore_errors=True)
                finally:
                    self._release_port_reservation()
        if auth_err is not None:
            if capture_err is not None:
                raise auth_err from capture_err
            raise auth_err  # keeps the failure that led here, such as that of start(), in the traceback
        if capture_err is not None:
            raise capture_err

    def __enter__(self) -> "IsolatedMascServer":
        return self.start()

    def __exit__(self, *_: Any) -> None:
        self.stop(cleanup_work_dir=True)
