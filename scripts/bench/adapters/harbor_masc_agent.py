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
import json
import math
import os
from pathlib import Path
import shlex
import uuid
from typing import Any

from harbor.agents.base import BaseAgent
from harbor.environments.base import BaseEnvironment
from harbor.models.agent.context import AgentContext

from scripts.bench.core.masc_session import (
    IsolatedMascServer,
    git_head_sha,
    parse_attached_loading,
    parse_optional_csv,
)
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


def resolve_masc_timeout_sec(raw: str | None) -> float | None:
    """Parse MASC_BENCH_TIMEOUT_SEC; None leaves the limit to Harbor's per-task agent timeout."""
    if not raw:
        return None
    seconds = float(raw)
    if not math.isfinite(seconds) or seconds <= 0:
        raise ValueError(f"MASC_BENCH_TIMEOUT_SEC must be a positive number of seconds, got {raw!r}")
    return seconds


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
        self._loop: asyncio.AbstractEventLoop | None = None

    @staticmethod
    def name() -> str:
        return "masc-keeper"

    def version(self) -> str | None:
        sha = git_head_sha()
        return sha[:12] if sha else "dev"

    def _run_coro_sync(self, coro: Any, timeout: float = 120.0) -> Any:
        assert self._loop is not None
        fut = asyncio.run_coroutine_threadsafe(coro, self._loop)
        return fut.result(timeout=timeout)

    def _register_environment_tools(self, proxy: LoopbackMcpToolProxy, environment: BaseEnvironment) -> None:
        def _exec_shell(args: dict[str, Any]) -> str:
            command = str(args.get("command", ""))
            cwd = args.get("cwd")
            timeout_sec = int(args.get("timeout_sec") or 120)
            result = self._run_coro_sync(
                environment.exec(command=command, cwd=cwd, timeout_sec=timeout_sec),
                timeout=timeout_sec + 15,
            )
            return json.dumps(
                {
                    "return_code": result.return_code,
                    "stdout": result.stdout or "",
                    "stderr": result.stderr or "",
                },
                ensure_ascii=False,
            )

        def _read_file(args: dict[str, Any]) -> str:
            path = str(args["path"])
            start_line = int(args.get("start_line") or 1)
            end_line = int(args.get("end_line") or (start_line + 399))
            cmd = f"sed -n '{start_line},{end_line}p' {shlex.quote(path)}"
            result = self._run_coro_sync(environment.exec(command=cmd, timeout_sec=30), timeout=45)
            if result.return_code != 0:
                raise RuntimeError(result.stderr or f"failed to read {path}")
            return result.stdout or ""

        def _write_file(args: dict[str, Any]) -> str:
            path = str(args["path"])
            content = str(args["content"])
            host_tmp = self.logs_dir / f"upload-{uuid.uuid4().hex[:8]}.tmp"
            host_tmp.write_text(content, encoding="utf-8")
            try:
                self._run_coro_sync(environment.upload_file(host_tmp, path), timeout=60)
            finally:
                host_tmp.unlink(missing_ok=True)
            return f"Wrote {len(content.encode('utf-8'))} bytes to {path}"

        def _list_directory(args: dict[str, Any]) -> str:
            path = str(args.get("path") or ".")
            cmd = f"ls -la {shlex.quote(path)}"
            result = self._run_coro_sync(environment.exec(command=cmd, timeout_sec=30), timeout=45)
            return result.stdout or result.stderr or ""

        proxy.register(
            name="env_exec",
            description="Execute a shell command inside the benchmark target container and return exit code, stdout, and stderr.",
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
            description="Read a line range from a file inside the benchmark target container.",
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
            name="env_write_file",
            description="Write UTF-8 text content to a file inside the benchmark target container.",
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
            description="List directory entries inside the benchmark target container.",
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

    async def setup(self, environment: BaseEnvironment) -> None:
        self._loop = asyncio.get_running_loop()
        self.logs_dir.mkdir(parents=True, exist_ok=True)
        # masc-turn.json is written only after a finished turn, so record the arm
        # first for trials that Harbor cancels or that fail during setup.
        (self.logs_dir / "masc-arm.json").write_text(
            json.dumps({"arm": self._arm, "masc_timeout_sec": self._timeout_sec}) + "\n", encoding="utf-8"
        )
        self._proxy = LoopbackMcpToolProxy(server_name="harbor-env-bridge")
        self._register_environment_tools(self._proxy, environment)
        self._proxy.start()

        try:
            raw_binary = self._get_env("MASC_BENCH_BINARY")
            masc_binary = Path(raw_binary) if raw_binary and raw_binary.strip() else None
            raw_prompt_override = self._get_env("MASC_BENCH_PROMPT_OVERRIDE")
            prompt_override_path = (
                Path(raw_prompt_override) if raw_prompt_override and raw_prompt_override.strip() else None
            )
            tools_allow = parse_optional_csv(self._get_env("MASC_BENCH_TOOLS_ALLOW"))
            raw_deny = self._get_env("MASC_BENCH_TOOLS_DENY")
            extra_deny_tools = parse_optional_csv(raw_deny) if raw_deny is not None else None
            attached_loading = parse_attached_loading(
                self._get_env("MASC_BENCH_ATTACHED_LOADING"),
                allow_blank=True,
            )
            raw_disable_skills = self._get_env("MASC_BENCH_DISABLE_SKILLS")
            disable_skills = (
                raw_disable_skills.strip().lower() in ("1", "true", "yes")
                if raw_disable_skills is not None
                else None
            )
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
                prompt_override_path=prompt_override_path,
                tools_allow=tools_allow,
                extra_deny_tools=extra_deny_tools,
                attached_loading=attached_loading,
                disable_skills=disable_skills,
                capture_provider_inputs_dir=capture_provider_inputs_dir,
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
                "You are a MASC Keeper solving an autonomous software engineering / terminal task inside an isolated "
                "benchmark container. Use the attached harbor_env tools (`env_exec`, `env_read_file`, `env_write_file`, "
                "`env_list_dir`) to inspect the container, apply changes, and run verification checks until the task is "
                "completely solved. Verify your work inside the container before giving your final summary."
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
