"""UK AISI Inspect AI custom solver driving the real MASC OCaml Keeper.

Unlocks inspect_evals (200+ benchmarks: GAIA, CORE-Bench, BigCodeBench, LiveCodeBench,
SWT-bench, HLE, BrowseComp, AgentHarm, AgentDojo, Cybench, OSWorld, METR RE-Bench/HCAST,
Anthropic Petri, and Princeton HAL) through a single solver entry point.

Usage:
  MASC_BENCH_ARM=claude:claude-sonnet-4-5 \
    inspect eval inspect_evals/gaia \
    --solver scripts/bench/adapters/inspect_masc_solver.py@masc_keeper \
    --limit 5
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
import concurrent.futures
import contextvars
import json
import os
from pathlib import Path
import shutil
import uuid
from typing import Any

from scripts.bench.core.keeper_settings import KeeperSettings
from scripts.bench.core.masc_session import IsolatedMascServer
from scripts.bench.core.mcp_tool_proxy import LoopbackMcpToolProxy


def _format_inspect_messages(messages: list[Any]) -> tuple[str, str]:
    """Split Inspect TaskState.messages into system instructions + user prompt."""
    system_parts: list[str] = []
    convo_parts: list[str] = []
    for msg in messages:
        role = str(getattr(msg, "role", "user"))
        content = getattr(msg, "text", None) or getattr(msg, "content", "")
        if isinstance(content, list):
            parts = []
            for block in content:
                if isinstance(block, dict):
                    parts.append(str(block.get("text", "")))
                else:
                    parts.append(str(getattr(block, "text", block)))
            content_str = "\n".join(p for p in parts if p)
        else:
            content_str = str(content)
        if role == "system":
            system_parts.append(content_str)
        else:
            convo_parts.append(f"[{role}]\n{content_str}")
    return "\n\n".join(system_parts).strip(), "\n\n".join(convo_parts).strip()


def _run_coro_in_context_threadsafe(
    coro_factory: Callable[[], Any],
    loop: asyncio.AbstractEventLoop,
    ctx: contextvars.Context | None,
    *,
    timeout: float,
) -> Any:
    """Schedule coro_factory() on loop inside a copy of ctx and block for its result."""
    result_fut: concurrent.futures.Future[Any] = concurrent.futures.Future()
    task_holder: list[asyncio.Task[Any]] = []

    def _schedule() -> None:
        if result_fut.cancelled():
            return
        try:
            if ctx is not None:
                call_ctx = ctx.copy()
                coro = call_ctx.run(coro_factory)
                task = call_ctx.run(loop.create_task, coro)
            else:
                task = loop.create_task(coro_factory())
            task_holder.append(task)
        except BaseException as exc:
            if not result_fut.done():
                result_fut.set_exception(exc)
            return

        def _done(done_task: asyncio.Task[Any]) -> None:
            if result_fut.done():
                return
            if done_task.cancelled():
                result_fut.cancel()
                return
            exc = done_task.exception()
            if exc is not None:
                result_fut.set_exception(exc)
            else:
                result_fut.set_result(done_task.result())

        task.add_done_callback(_done)

    loop.call_soon_threadsafe(_schedule)
    try:
        return result_fut.result(timeout=timeout)
    except concurrent.futures.TimeoutError:
        def _cancel() -> None:
            if task_holder and not task_holder[0].done():
                task_holder[0].cancel()

        loop.call_soon_threadsafe(_cancel)
        raise


def _bridge_inspect_tools(
    proxy: LoopbackMcpToolProxy,
    tools: list[Any],
    loop: asyncio.AbstractEventLoop,
    sandbox_exec: Any | None = None,
    ctx: contextvars.Context | None = None,
) -> list[str]:
    """Expose Inspect TaskState.tools and optional sandbox().exec through LoopbackMcpToolProxy."""
    registered: list[str] = []
    try:
        from inspect_ai.tool import ToolDef
    except ImportError:
        ToolDef = None  # type: ignore[assignment]

    for tool in tools or []:
        tdef = ToolDef(tool) if ToolDef is not None else None
        name = str(getattr(tdef, "name", None) or getattr(tool, "__name__", f"tool_{len(registered)}"))
        desc = str(getattr(tdef, "description", None) or getattr(tool, "__doc__", None) or name)
        params = getattr(tdef, "parameters", None)
        if params is not None and hasattr(params, "model_dump"):
            schema = params.model_dump(exclude_none=True)
        elif isinstance(params, dict):
            schema = params
        else:
            schema = {"type": "object", "properties": {}}

        def _make_handler(target_tool: Any) -> Any:
            def _invoke(args: dict[str, Any]) -> Any:
                return _run_coro_in_context_threadsafe(
                    lambda: target_tool(**args),
                    loop,
                    ctx,
                    timeout=180.0,
                )

            return _invoke

        proxy.register(
            name=name,
            description=desc,
            input_schema=schema,
            handler=_make_handler(tool),
            read_only=False,
        )
        registered.append(name)

    if sandbox_exec is not None and "sandbox_exec" not in registered:
        def _exec_in_sandbox(args: dict[str, Any]) -> str:
            cmd = str(args.get("command", ""))
            timeout_sec = int(args.get("timeout_sec") or 120)
            res = _run_coro_in_context_threadsafe(
                lambda: sandbox_exec(["bash", "-lc", cmd], timeout=timeout_sec),
                loop,
                ctx,
                timeout=timeout_sec + 15,
            )
            return json.dumps(
                {
                    "return_code": getattr(res, "returncode", getattr(res, "return_code", 0)),
                    "stdout": getattr(res, "stdout", ""),
                    "stderr": getattr(res, "stderr", ""),
                },
                ensure_ascii=False,
            )

        proxy.register(
            name="sandbox_exec",
            description="Run a bash command inside the Inspect AI task sandbox container.",
            input_schema={
                "type": "object",
                "properties": {
                    "command": {"type": "string"},
                    "timeout_sec": {"type": "integer"},
                },
                "required": ["command"],
            },
            handler=_exec_in_sandbox,
            read_only=False,
        )
        registered.append("sandbox_exec")

    return registered


try:
    from inspect_ai.model import ChatMessageAssistant, ChatMessageTool, ModelOutput
    from inspect_ai.solver import Generate, Solver, TaskState, solver
    from inspect_ai.tool import ToolCall, ToolCallError
    from inspect_ai.util import sandbox as inspect_sandbox

    _INSPECT_AVAILABLE = True
except ImportError:
    _INSPECT_AVAILABLE = False

    def solver(fn: Any) -> Any:  # type: ignore[misc]
        return fn

    Generate = Any  # type: ignore[misc,assignment]
    Solver = Any  # type: ignore[misc,assignment]
    TaskState = Any  # type: ignore[misc,assignment]


def _tool_call_messages(events: list[dict[str, Any]]) -> list[Any]:
    """The assistant/tool message pairs Inspect scorers read tool use from."""
    messages: list[Any] = []
    for event in events:
        call = ToolCall(id=event["call_id"], function=event["name"], arguments=event["arguments"])
        messages.append(ChatMessageAssistant(content="", tool_calls=[call]))
        messages.append(
            ChatMessageTool(
                content=event["output"],
                tool_call_id=call.id,
                function=call.function,
                error=ToolCallError(type="unknown", message=event["output"]) if event["is_error"] else None,
            )
        )
    return messages


@solver
def masc_keeper(
    arm: str | None = None,
    timeout_sec: float = 600.0,
    enable_memory_recall: bool = False,
    disable_web_tools: bool = True,
) -> Solver:
    """Inspect AI top-level @solver bridging TaskState.tools & sandbox().exec to a real MASC Keeper."""
    if not _INSPECT_AVAILABLE:
        raise ImportError("inspect-ai is required to execute masc_keeper solver")
    resolved_arm = arm or os.environ.get("MASC_BENCH_ARM")
    if not resolved_arm:
        raise ValueError("Specify arm='service:model' or set MASC_BENCH_ARM")

    async def solve(state: TaskState, generate: Generate) -> TaskState:  # noqa: ARG001
        loop = asyncio.get_running_loop()
        ctx = contextvars.copy_context()
        proxy = LoopbackMcpToolProxy(server_name="inspect-task-bridge")

        sandbox_exec = None
        try:
            sb = inspect_sandbox()
            if sb is not None:
                sandbox_exec = sb.exec
        except Exception:  # noqa: BLE001
            sandbox_exec = None

        bridged_tools = _bridge_inspect_tools(
            proxy,
            list(state.tools or []),
            loop,
            sandbox_exec=sandbox_exec,
            ctx=ctx,
        )
        proxy.start()
        work_root = Path(os.environ.get("MASC_BENCH_WORK_DIR", "/tmp/masc-inspect")) / f"sample-{uuid.uuid4().hex[:10]}"
        server: IsolatedMascServer | None = None
        try:
            system_text, prompt_text = _format_inspect_messages(list(state.messages))
            instructions = system_text or (
                "You are a MASC Keeper solving an evaluation task. Use the attached inspect_task tools when needed "
                "and provide an exact, well-grounded final answer."
            )
            if bridged_tools:
                instructions += "\n\nAttached benchmark tools: " + ", ".join(bridged_tools)

            settings = KeeperSettings.from_env().record()
            otel_endpoint = os.environ.get("MASC_BENCH_OTEL_ENDPOINT")
            server = IsolatedMascServer(
                models=[resolved_arm],
                work_dir=work_root,
                enable_memory_recall=enable_memory_recall,
                enable_otel=bool(otel_endpoint),
                otel_endpoint=otel_endpoint,
            )
            await asyncio.to_thread(server.start)
            keeper_name = f"inspect-{uuid.uuid4().hex[:10]}"
            await asyncio.to_thread(
                server.create_keeper,
                name=keeper_name,
                arm=resolved_arm,
                instructions=instructions,
                network_mode="none" if disable_web_tools else "inherit",
                disable_native_tools=bool(bridged_tools),
                disable_web_tools=disable_web_tools,
            )
            if bridged_tools:
                server.declare_loopback_mcp_provider(
                    provider_id="inspect_task",
                    label="Inspect AI Task Bridge",
                    mcp_url=proxy.url,
                    read_tools=proxy.read_only_tool_names(),
                )
                await asyncio.to_thread(server.attach_identity_provider, keeper_name, "inspect_task")

            turn = await asyncio.to_thread(
                server.send_and_wait,
                keeper_name=keeper_name,
                message=prompt_text,
                timeout_sec=timeout_sec,
            )
            events = proxy.recorded_events()
            state.output = ModelOutput.from_content(model=resolved_arm, content=turn.reply_text)
            state.messages.extend(_tool_call_messages(events))
            state.messages.append(ChatMessageAssistant(content=turn.reply_text))
            state.metadata["masc"] = {
                "arm": resolved_arm,
                "operation_id": turn.operation_id,
                "status": turn.status,
                "duration_ms": turn.duration_ms,
                "input_tokens": turn.input_tokens,
                "output_tokens": turn.output_tokens,
                "cost_usd": turn.cost_usd,
                "tool_calls": [ev["name"] for ev in events],
                "masc_commit_sha": server.masc_commit_sha,
                "settings": settings,
                "error": turn.error,
            }
        finally:
            try:
                if server is not None:
                    await asyncio.to_thread(server.stop, True)
            finally:
                proxy.stop()
                if work_root.exists():
                    shutil.rmtree(work_root, ignore_errors=True)
        return state

    return solve
