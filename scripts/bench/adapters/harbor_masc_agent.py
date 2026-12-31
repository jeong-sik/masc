"""Harbor BaseAgent adapter running the real MASC OCaml Keeper against any Harbor BaseEnvironment.

Usage:
  PYTHONPATH=/path/to/masc harbor run \
    --dataset terminal-bench@2.0 \
    --agent scripts.bench.adapters.harbor_masc_agent:MascKeeperAgent \
    --model anthropic/claude-sonnet-4-5 \
    --n-concurrent 1
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import math
import os
from pathlib import Path
import posixpath
import shlex
import stat
import tempfile
import threading
import uuid
from typing import Any

from harbor.agents.base import BaseAgent
from harbor.environments.base import BaseEnvironment
from harbor.models.agent.context import AgentContext

from scripts.bench.core.keeper_settings import HARBOR_MAX_INLINE_OUTPUT_BYTES, KeeperSettings
from scripts.bench.core.masc_session import IsolatedMascServer, git_head_sha
from scripts.bench.core.mcp_tool_proxy import LoopbackMcpToolProxy
from scripts.bench.core.scorecard import export_atif_trajectory


# Maps Harbor model provider prefixes onto MASC config/model-services.toml service IDs.
_HARBOR_PROVIDER_TO_MASC_SERVICE: dict[str, str] = {
    "anthropic": "claude",
    "claude": "claude",
    "openai": "openai-responses",
    "openai-responses": "openai-responses",
    "google": "gemini",
    "gemini": "gemini",
    "openrouter": "openrouter",
    "xai": "xai",
    "zai": "glm-coding",
    "glm-coding": "glm-coding",
    "kimi": "kimi_coding",
    "ollama": "ollama_cloud",
}


def resolve_masc_arm(model_name: str | None, env_override: str | None = None) -> str:
    """Resolve Harbor's provider/model string to MASC's service:model arm."""
    if env_override and ":" in env_override:
        return env_override
    if not model_name:
        raise ValueError("Harbor model_name or MASC_BENCH_ARM (service:model) is required")
    if ":" in model_name and "/" not in model_name:
        return model_name
    if "/" in model_name:
        provider, model = model_name.split("/", 1)
        service = _HARBOR_PROVIDER_TO_MASC_SERVICE.get(provider.lower(), provider.lower())
        return f"{service}:{model}"
    raise ValueError(f"Cannot infer MASC service:model from Harbor model_name={model_name!r}")


# Wire-output inline ceiling for container tool results (balanced head+tail truncation
# prevents 25–64 KB stdout dumps from replaying quadratically across remaining turns).
MAX_INLINE_OUTPUT_BYTES: int = HARBOR_MAX_INLINE_OUTPUT_BYTES


def _decode_utf8_prefix(raw: bytes, limit: int) -> str:
    if limit <= 0:
        return ""
    end = min(len(raw), limit)
    while end > 0:
        try:
            return raw[:end].decode("utf-8")
        except UnicodeDecodeError:
            end -= 1
    return ""


def _decode_utf8_suffix(raw: bytes, limit: int) -> str:
    if limit <= 0:
        return ""
    start = max(0, len(raw) - limit)
    while start < len(raw):
        try:
            return raw[start:].decode("utf-8")
        except UnicodeDecodeError:
            start += 1
    return ""


def truncate_output_middle(
    text: str,
    *,
    max_bytes: int = MAX_INLINE_OUTPUT_BYTES,
    hint: str = "narrow the command or redirect to a file and inspect with harbor_env_env_read_file",
) -> str:
    """Bound tool output to max_bytes UTF-8 by keeping head (40%) and tail (60%) with an exact omission notice."""
    if max_bytes <= 0:
        raise ValueError(f"max_bytes must be positive, got {max_bytes}")
    raw = text.encode("utf-8")
    if len(raw) <= max_bytes:
        return text
    head_budget = (max_bytes * 2) // 5
    tail_budget = max_bytes - head_budget
    head_text = _decode_utf8_prefix(raw, head_budget)
    tail_text = _decode_utf8_suffix(raw, tail_budget)
    # Snap to line boundaries when a newline lies in the outer half of each slice.
    head_nl = head_text.rfind("\n")
    if head_nl > len(head_text) // 2:
        head_text = head_text[: head_nl + 1]
    tail_nl = tail_text.find("\n")
    if 0 <= tail_nl < len(tail_text) // 2:
        tail_text = tail_text[tail_nl + 1 :]
    head_bytes = len(head_text.encode("utf-8"))
    tail_bytes = len(tail_text.encode("utf-8"))
    omitted_raw = raw[head_bytes : len(raw) - tail_bytes]
    omitted_bytes = len(omitted_raw)
    omitted_lines = omitted_raw.count(b"\n")
    lines_note = f" ({omitted_lines} lines)" if omitted_lines else ""
    notice = (
        f"\n... [truncated {omitted_bytes} bytes{lines_note} from middle; "
        f"showing first {head_bytes} and last {tail_bytes} bytes — {hint}] ...\n"
    )
    return f"{head_text}{notice}{tail_text}"


def format_exec_output(
    return_code: int,
    stdout: str | None,
    stderr: str | None,
    *,
    max_bytes: int = MAX_INLINE_OUTPUT_BYTES,
) -> str:
    """Format shell execution results as concise plain text (no JSON double-escaping) with middle truncation.

    Each stream is cut on its own, so the [stderr] marker always separates the two.
    """
    out = stdout or ""
    err = stderr or ""
    half = max_bytes // 2
    # A stream shorter than half leaves the rest of the budget to the other one.
    out_budget = max(half, max_bytes - len(err.encode("utf-8")))
    err_budget = max(max_bytes - half, max_bytes - len(out.encode("utf-8")))
    parts: list[str] = []
    if out:
        shown = truncate_output_middle(out, max_bytes=out_budget)
        parts.append(shown if shown.endswith("\n") or not err else shown + "\n")
    if err:
        parts.append("[stderr]\n" + truncate_output_middle(err, max_bytes=err_budget))
    bounded = "".join(parts) or "(no output)"
    if return_code != 0:
        return f"Exit code {return_code}\n{bounded}"
    return bounded


def resolve_masc_timeout_sec(raw: str | None) -> float | None:
    """Parse MASC_BENCH_TIMEOUT_SEC; None leaves the limit to Harbor's per-task agent timeout."""
    if not raw:
        return None
    seconds = float(raw)
    if not math.isfinite(seconds) or seconds <= 0:
        raise ValueError(f"MASC_BENCH_TIMEOUT_SEC must be a positive number of seconds, got {raw!r}")
    return seconds


# Copies the target into a private directory and prints that directory, or a word that says why not.
_STAGE_EDIT = """target={target}
if [ -L "$target" ]; then echo symlink
elif [ ! -e "$target" ]; then echo missing
elif [ ! -f "$target" ]; then echo not_regular
else
  tmp=${{TMPDIR:-/tmp}}
  stage=$(mktemp -d "${{tmp%/}}/masc-edit.XXXXXX") || exit 1
  if cat < "$target" > "$stage/original"; then echo "$stage"; else rm -rf -- "$stage"; exit 1; fi
fi"""
_STAGE_REFUSALS = {
    "symlink": "is not a regular file but a symbolic link; edit the file it points to",
    "missing": "does not exist",
    "not_regular": "is not a regular file",
}

# Writes through the existing file instead of replacing it, which keeps its owner, mode and hard links.
# A write that fails part way, such as on a full disk, puts the original text back.
_COMMIT_EDIT = """target={target}
stage={stage}
if [ -L "$target" ] || [ ! -f "$target" ]; then echo changed; exit 0; fi
before=$(cksum < "$stage/original") && now=$(cksum < "$target") || exit 1
if [ "$before" != "$now" ]; then echo changed; exit 0; fi
opened=
if [ ! -w "$target" ]; then chmod -- u+w "$target" || exit 1; opened=1; fi
if cat "$stage/updated" > "$target"; then outcome=written
else
  cat "$stage/original" > "$target"
  if [ "$(cksum < "$target")" = "$before" ]; then outcome=restored; else outcome=damaged; fi
fi
if [ -n "$opened" ]; then chmod -- u-w "$target" || exit 1; fi
echo "$outcome"
"""
_COMMIT_REFUSALS = {
    "changed": "was changed by something else during this edit; read it again and retry",
    "restored": "could not be written, so its original text was put back",
    "damaged": "could not be written in full, and its original text could not be put back; read it before going on",
}


def _read_regular_file(host_path: Path, shown_path: str) -> str:
    """Read a file that came from the container without following a link out of the download directory."""
    try:
        fd = os.open(host_path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as exc:
        raise ValueError(f"{shown_path} is not a regular file") from exc
    with os.fdopen(fd, "rb") as fh:
        if not stat.S_ISREG(os.fstat(fh.fileno()).st_mode):
            raise ValueError(f"{shown_path} is not a regular file")
        raw = fh.read()
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(f"{shown_path} is not valid UTF-8 text") from exc


def _replace_text(original: str, path: str, old: str, new: str, replace_all: bool) -> tuple[str, int]:
    count = original.count(old)
    if count == 0:
        raise ValueError(f"old_string not found in {path}")
    if count > 1 and not replace_all:
        raise ValueError(
            f"old_string matched {count} times in {path}; "
            "include more surrounding context or set replace_all=true"
        )
    return original.replace(old, new), count


class MascKeeperAgent(BaseAgent):
    """Harbor BaseAgent bridging Harbor's isolated task container into a real MASC Keeper via loopback MCP."""

    SUPPORTS_ATIF: bool = True

    def __init__(
        self,
        logs_dir: Path,
        model_name: str | None = None,
        *args: Any,
        **kwargs: Any,
    ) -> None:
        super().__init__(logs_dir=logs_dir, model_name=model_name, *args, **kwargs)
        self._arm = resolve_masc_arm(model_name, self._get_env("MASC_BENCH_ARM"))
        self._timeout_sec = resolve_masc_timeout_sec(self._get_env("MASC_BENCH_TIMEOUT_SEC"))
        self._proxy: LoopbackMcpToolProxy | None = None
        self._server: IsolatedMascServer | None = None
        self._keeper_name: str = ""
        self._settings_record: dict[str, Any] | None = None  # None until setup() has read the settings
        self._loop: asyncio.AbstractEventLoop | None = None

    @staticmethod
    def name() -> str:
        return "masc-keeper"

    def version(self) -> str | None:
        sha = git_head_sha()
        return sha[:12] if sha else "dev"

    def _run_coro_sync(self, coro: Any, timeout: float = 120.0) -> Any:
        assert self._loop is not None
        # wait_for cancels the call and waits for it to end, so nothing still uses a file that the caller
        # removes next. The longer wait here only covers a loop that no longer runs.
        fut = asyncio.run_coroutine_threadsafe(asyncio.wait_for(coro, timeout), self._loop)
        try:
            return fut.result(timeout=timeout + 30)
        except TimeoutError as exc:
            fut.cancel()
            if str(exc):
                raise  # the call's own account of a timeout says more than this one
            raise TimeoutError(f"the container did not answer within {timeout:g} seconds") from exc

    def _register_environment_tools(self, proxy: LoopbackMcpToolProxy, environment: BaseEnvironment) -> None:
        cwd_lock = threading.Lock()
        cached_cwd: list[str | None] = [None]
        # The proxy runs tool calls in parallel. File changes take turns, because two of them can name
        # one file by different paths.
        file_changes = threading.Lock()

        def _shell_answer(script: str, failure: str) -> str:
            """Run a script that reports by its last line of output."""
            result = self._run_coro_sync(environment.exec(command=script, timeout_sec=60), timeout=75)
            lines = [line for line in (result.stdout or "").splitlines() if line.strip()]
            if result.return_code != 0 or not lines:
                raise RuntimeError(f"{failure}: {(result.stderr or '').strip() or f'exit code {result.return_code}'}")
            return lines[-1]

        def _resolve_container_path(path: str) -> str:
            if path.startswith("/"):
                return path
            with cwd_lock:
                wd = cached_cwd[0]
            if wd is None:
                res = self._run_coro_sync(environment.exec(command="pwd", timeout_sec=15), timeout=25)
                candidate = (res.stdout or "").strip()
                if res.return_code == 0 and candidate.startswith("/"):
                    with cwd_lock:
                        cached_cwd[0] = candidate
                    wd = candidate
                else:
                    return path
            return posixpath.normpath(posixpath.join(wd, path))

        def _exec_shell(args: dict[str, Any]) -> str:
            command = str(args.get("command", ""))
            cwd = args.get("cwd")
            raw_timeout = args.get("timeout_sec")
            timeout_sec = 120 if raw_timeout is None else int(raw_timeout)
            if timeout_sec <= 0:
                raise ValueError(f"timeout_sec must be > 0, got {timeout_sec}")
            result = self._run_coro_sync(
                environment.exec(command=command, cwd=cwd, timeout_sec=timeout_sec),
                timeout=timeout_sec + 15,
            )
            return format_exec_output(result.return_code, result.stdout, result.stderr)

        def _read_file(args: dict[str, Any]) -> str:
            path = str(args["path"])
            raw_start = args.get("start_line")
            raw_end = args.get("end_line")
            start_line = 1 if raw_start is None else int(raw_start)
            end_line = (start_line + 399) if raw_end is None else int(raw_end)
            if start_line < 1:
                raise ValueError(f"start_line must be >= 1, got {start_line}")
            if end_line < start_line:
                raise ValueError(f"end_line ({end_line}) must be >= start_line ({start_line})")
            cmd = f"sed -n '{start_line},{end_line}p' {shlex.quote(path)}"
            result = self._run_coro_sync(environment.exec(command=cmd, timeout_sec=30), timeout=45)
            if result.return_code != 0:
                raise RuntimeError(result.stderr or f"failed to read {path}")
            return truncate_output_middle(
                result.stdout or "",
                hint="pass a narrower start_line/end_line range to harbor_env_env_read_file",
            )

        def _write_file(args: dict[str, Any]) -> str:
            path = str(args["path"])
            content = str(args["content"])
            target_path = _resolve_container_path(path)
            payload = content.encode("utf-8")
            host_tmp = self.logs_dir / f"upload-{uuid.uuid4().hex[:8]}.tmp"
            try:
                host_tmp.write_bytes(payload)
                with file_changes:
                    self._run_coro_sync(environment.upload_file(host_tmp, target_path), timeout=60)
            finally:
                host_tmp.unlink(missing_ok=True)
            return (
                f"Wrote {len(payload)} bytes to {path} "
                "(file contents are current in context; no need to read it back)."
            )

        def _edit_file(args: dict[str, Any]) -> str:
            path = str(args.get("path") or "")
            if not path:
                raise ValueError("path is required")
            old_string = args.get("old_string")
            new_string = args.get("new_string")
            if not isinstance(old_string, str) or not old_string:
                raise ValueError(
                    "old_string must be a non-empty string; use harbor_env_env_write_file to create or overwrite a file"
                )
            if not isinstance(new_string, str):
                raise ValueError("new_string must be a string")
            if old_string == new_string:
                raise ValueError("old_string and new_string are identical; no edit requested")
            raw_replace_all = args.get("replace_all", False)
            if not isinstance(raw_replace_all, bool):
                raise ValueError(f"replace_all must be a boolean, got {type(raw_replace_all).__name__}")
            replace_all = raw_replace_all

            # The container's own shell reads and writes the target, so its owner, mode and links stay
            # as they are. Only copies in a private directory cross to the host.
            quoted = shlex.quote(path)
            with file_changes, tempfile.TemporaryDirectory(prefix="edit-", dir=self.logs_dir) as host_dir:
                staged = _shell_answer(_STAGE_EDIT.format(target=quoted), f"cannot open {path}")
                if not staged.startswith("/"):
                    raise ValueError(f"{path} {_STAGE_REFUSALS.get(staged, f'could not be staged: {staged}')}")
                stage = shlex.quote(staged)
                try:
                    downloaded = Path(host_dir) / "original"
                    self._run_coro_sync(environment.download_file(f"{staged}/original", downloaded), timeout=60)
                    updated, replaced = _replace_text(
                        _read_regular_file(downloaded, path), path, old_string, new_string, replace_all
                    )
                    updated_bytes = updated.encode("utf-8")
                    upload = Path(host_dir) / "updated"
                    upload.write_bytes(updated_bytes)
                    upload.chmod(0o644)  # the container user that reads it need not own it
                    self._run_coro_sync(environment.upload_file(upload, f"{staged}/updated"), timeout=60)
                    try:
                        outcome = _shell_answer(
                            _COMMIT_EDIT.format(target=quoted, stage=stage), f"cannot write {path}"
                        )
                    except TimeoutError as exc:
                        raise TimeoutError(
                            f"writing {path} did not finish in time; read the file before editing it again"
                        ) from exc
                    if outcome != "written":
                        raise ValueError(f"{path} {_COMMIT_REFUSALS.get(outcome, f'was not written: {outcome}')}")
                finally:
                    # A leftover copy in the container's temporary directory must not hide the edit's result.
                    with contextlib.suppress(Exception):
                        self._run_coro_sync(environment.exec(command=f"rm -rf -- {stage}", timeout_sec=15), timeout=25)
            return (
                f"Replaced {replaced} occurrence(s) in {path} ({len(updated_bytes)} bytes total; "
                "file contents are current in context, no need to read it back)."
            )

        def _list_directory(args: dict[str, Any]) -> str:
            path = str(args.get("path") or ".")
            cmd = f"ls -la {shlex.quote(path)}"
            result = self._run_coro_sync(environment.exec(command=cmd, timeout_sec=30), timeout=45)
            if result.return_code != 0:
                return format_exec_output(result.return_code, result.stdout, result.stderr)
            return truncate_output_middle(
                result.stdout or result.stderr or "",
                hint="list a specific subdirectory or filter with harbor_env_env_exec",
            )

        proxy.register(
            name="env_exec",
            description=(
                "Execute a shell command inside the target container and return plain-text output "
                "(prepends 'Exit code N' only on non-zero exit; long outputs are middle-truncated)."
            ),
            input_schema={
                "type": "object",
                "properties": {
                    "command": {"type": "string", "description": "Shell command to execute in the target container."},
                    "cwd": {"type": "string", "description": "Optional working directory inside the container."},
                    "timeout_sec": {"type": "integer", "description": "Command timeout in seconds (default 120)."},
                },
                "required": ["command"],
            },
            handler=_exec_shell,
            read_only=False,
        )
        proxy.register(
            name="env_read_file",
            description="Read a line range from a file inside the target container.",
            input_schema={
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Path inside the target container."},
                    "start_line": {"type": "integer", "description": "1-indexed start line (default 1)."},
                    "end_line": {"type": "integer", "description": "1-indexed inclusive end line."},
                },
                "required": ["path"],
            },
            handler=_read_file,
            read_only=True,
        )
        proxy.register(
            name="env_edit_file",
            description=(
                "Edit an existing UTF-8 text file inside the target container by replacing an exact substring "
                "(must match uniquely unless replace_all is true)."
            ),
            input_schema={
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Path to the existing file inside the target container."},
                    "old_string": {"type": "string", "description": "Exact existing text to replace."},
                    "new_string": {"type": "string", "description": "Replacement text."},
                    "replace_all": {
                        "type": "boolean",
                        "description": "Replace every occurrence instead of requiring a unique match (default false).",
                    },
                },
                "required": ["path", "old_string", "new_string"],
            },
            handler=_edit_file,
            read_only=False,
        )
        proxy.register(
            name="env_write_file",
            description="Create or overwrite a UTF-8 text file inside the target container.",
            input_schema={
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Destination path inside the target container."},
                    "content": {"type": "string", "description": "Complete file contents."},
                },
                "required": ["path", "content"],
            },
            handler=_write_file,
            read_only=False,
        )
        proxy.register(
            name="env_list_dir",
            description="List directory entries inside the target container.",
            input_schema={
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Directory path (default '.')."},
                },
            },
            handler=_list_directory,
            read_only=True,
        )

    async def _cleanup_runtime(self) -> None:
        server = self._server
        proxy = self._proxy
        self._server = None
        self._proxy = None
        try:
            if server is not None:
                await asyncio.to_thread(server.stop, True)
        finally:
            if proxy is not None:
                proxy.stop()

    def _write_arm_record(self) -> None:
        (self.logs_dir / "masc-arm.json").write_text(
            json.dumps(
                {"arm": self._arm, "masc_timeout_sec": self._timeout_sec, "masc_settings": self._settings_record},
                ensure_ascii=False,
            )
            + "\n",
            encoding="utf-8",
        )

    async def setup(self, environment: BaseEnvironment) -> None:
        self._loop = asyncio.get_running_loop()
        self.logs_dir.mkdir(parents=True, exist_ok=True)
        # masc-turn.json is written only after a finished turn, so record the arm
        # first for trials that Harbor cancels or that fail during setup.
        self._write_arm_record()
        self._proxy = LoopbackMcpToolProxy(server_name="harbor-env-bridge")
        self._register_environment_tools(self._proxy, environment)
        self._proxy.start()

        try:
            raw_binary = self._get_env("MASC_BENCH_BINARY")
            masc_binary = Path(raw_binary) if raw_binary and raw_binary.strip() else None
            settings = KeeperSettings.from_env(self._get_env)
            self._settings_record = settings.harbor_record()
            self._write_arm_record()
            raw_capture_dir = self._get_env("MASC_BENCH_CAPTURE_PROVIDER_INPUTS_DIR")
            capture_provider_inputs_dir = (
                Path(raw_capture_dir) if raw_capture_dir and raw_capture_dir.strip() else None
            )

            enable_otel = bool(self._get_env("MASC_BENCH_OTEL_ENDPOINT"))
            self._server = IsolatedMascServer(
                models=[self._arm],
                work_dir=self.logs_dir / "masc-isolated",
                masc_binary=masc_binary,
                enable_otel=enable_otel,
                otel_endpoint=self._get_env("MASC_BENCH_OTEL_ENDPOINT"),
                prompt_override_path=settings.prompt_override_path,
                tools_allow=settings.tools_allow,
                extra_deny_tools=settings.tools_deny,
                attached_loading=settings.attached_loading,
                disable_skills=settings.disable_skills,
                capture_provider_inputs_dir=capture_provider_inputs_dir,
                settings_env={},  # _get_env already chose between --ae and the environment
            )
            await asyncio.to_thread(self._server.start)

            provider_id = "harbor_env"
            self._server.declare_loopback_mcp_provider(
                provider_id=provider_id,
                label="Harbor Target Environment",
                mcp_url=self._proxy.url,
                read_tools=self._proxy.read_only_tool_names(),
            )

            self._keeper_name = f"harbor-{uuid.uuid4().hex[:10]}"
            instructions = (
                "You are a MASC Keeper solving an autonomous software engineering and terminal task inside an "
                "isolated target container. All task files, build state, and commands live inside that container "
                "and are accessed exclusively through the attached `harbor_env_*` tools "
                "(`harbor_env_env_exec`, `harbor_env_env_read_file`, `harbor_env_env_edit_file`, "
                "`harbor_env_env_write_file`, `harbor_env_env_list_dir`) — ignore the host workspace path.\n"
                "Work efficiently:\n"
                "- Batch independent inspections, file reads, and edits in a single turn rather than one tool call "
                "per turn; combine related shell checks with `&&` or `;` in one `harbor_env_env_exec` call.\n"
                "- Prefer targeted `harbor_env_env_edit_file` changes over rewriting whole files with "
                "`harbor_env_env_write_file`. Do not re-read a file right after writing or editing it.\n"
                "- Keep shell output concise (filter or bound noisy output instead of dumping large logs or binary data).\n"
                "- Once your changes are in place, run one consolidated verification command covering all requirements "
                "and edge cases inside the container, fix any failures, and report the verified result concisely."
            )
            await asyncio.to_thread(
                self._server.create_keeper,
                name=self._keeper_name,
                arm=self._arm,
                instructions=instructions,
                network_mode="none",
                disable_native_tools=True,
                disable_web_tools=True,
                attached_allow=None,
            )
            await asyncio.to_thread(self._server.attach_identity_provider, self._keeper_name, provider_id)
        except BaseException:
            await self._cleanup_runtime()
            raise

    async def run(
        self,
        instruction: str,
        environment: BaseEnvironment,
        context: AgentContext,
    ) -> None:
        assert self._server is not None and self._proxy is not None
        try:
            turn = await asyncio.to_thread(
                self._server.send_and_wait,
                keeper_name=self._keeper_name,
                message=instruction,
                timeout_sec=self._timeout_sec,
            )
            events = self._proxy.recorded_events()
            context.n_input_tokens = turn.input_tokens
            context.n_output_tokens = turn.output_tokens
            context.cost_usd = turn.cost_usd
            context.metadata = {
                "masc_arm": self._arm,
                "masc_keeper": self._keeper_name,
                "masc_operation_id": turn.operation_id,
                "masc_status": turn.status,
                "masc_duration_ms": turn.duration_ms,
                "masc_timeout_sec": self._timeout_sec,
                "masc_settings": self._settings_record,
                "masc_binary_sha256": self._server.binary_sha256,
                "masc_commit_sha": self._server.masc_commit_sha,
                "tool_call_count": len(events),
                "error": turn.error,
            }
            atif = export_atif_trajectory(
                session_id=self.session_id or self._keeper_name,
                agent_name=self.name(),
                agent_version=self.version() or "dev",
                model_name=self.model_name,
                instruction=instruction,
                reply_text=turn.reply_text,
                tool_events=events,
                input_tokens=turn.input_tokens,
                output_tokens=turn.output_tokens,
                cost_usd=turn.cost_usd,
            )
            (self.logs_dir / "trajectory.json").write_text(
                json.dumps(atif, indent=2, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )
            (self.logs_dir / "masc-turn.json").write_text(
                json.dumps(
                    {
                        "arm": self._arm,
                        "masc_settings": self._settings_record,
                        "operation_id": turn.operation_id,
                        "status": turn.status,
                        "duration_ms": turn.duration_ms,
                        "input_tokens": turn.input_tokens,
                        "output_tokens": turn.output_tokens,
                        "cost_usd": turn.cost_usd,
                        "masc_commit_sha": self._server.masc_commit_sha,
                        "masc_binary_sha256": self._server.binary_sha256,
                        "reply_text": turn.reply_text,
                        "error": turn.error,
                        "tool_events": events,
                    },
                    indent=2,
                    ensure_ascii=False,
                )
                + "\n",
                encoding="utf-8",
            )
        finally:
            await self._cleanup_runtime()
