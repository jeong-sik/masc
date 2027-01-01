"""Multi-Keeper collaboration orchestrator for CooperBench, MultiAgentBench (MARBLE), and TheAgentCompany.

Creates N Keepers inside a single shared MASC Workspace so Keepers collaborate through real
MASC Goals, Tasks, Board posts/comments, and shared tool bridges while measuring milestone KPIs,
conflict-free merge rate, and coordination tax across star/chain/tree/graph topologies.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import threading
import time
import uuid
from typing import Any

from scripts.bench.core.masc_session import IsolatedMascServer, KeeperTurnResult
from scripts.bench.core.mcp_tool_proxy import LoopbackMcpToolProxy
from scripts.bench.core.scorecard import EpisodeRecord, append_episode, dataset_revision, manifest_metadata


TOPOLOGY_INSTRUCTIONS: dict[str, str] = {
    "star": (
        "Topology: STAR. Coordinate strictly through the lead coordinator Keeper on the MASC Board "
        "(post progress and wait for lead synthesis before finalizing)."
    ),
    "chain": (
        "Topology: CHAIN. Read the previous Keeper's Board post/comment, build strictly on their "
        "artifact, and post your handoff summary for the next Keeper."
    ),
    "tree": (
        "Topology: TREE. Coordinate with your parent coordinator and child specialist Keepers via "
        "MASC Tasks and Board threads."
    ),
    "graph": (
        "Topology: GRAPH (peer-to-peer mesh). Read all peer Board posts, critique and resolve "
        "assumptions or interface conflicts directly on the Board, and converge on a consistent solution."
    ),
}


_DEFAULT_WORKTREE_SANDBOX_IMAGE = "alpine:3.20"
_DOCKER_CLI_ENV_KEYS: tuple[str, ...] = ("PATH", "HOME", "DOCKER_HOST", "DOCKER_CONFIG", "DOCKER_TLS_VERIFY", "DOCKER_CERT_PATH")


# `docker run` exit codes for a command that never started: daemon error, not executable, not found.
_DOCKER_COMMAND_NOT_RUN: frozenset[int] = frozenset({125, 126, 127})

# The first command on an image also waits for its pull.
_IMAGE_CHECK_TIMEOUT_SEC = 300.0
_VERIFY_TIMEOUT_SEC = 120.0
_FILE_TOOL_TIMEOUT_SEC = 90.0


class ContainersLeftRunning(RuntimeError):
    """Docker did not confirm that every container of the episode is gone."""


class UncleanEpisodeError(RuntimeError):
    """The turns are over but a container may still be running. `episode` keeps what they cost and answered."""

    def __init__(self, episode: EpisodeRecord) -> None:
        super().__init__(episode.error)
        self.episode = episode


class ContainerRunner:
    """Runs commands in network-isolated containers and leaves none behind.

    Killing the `docker` client does not stop its container, so every container
    is named and removed by name when the client does not finish.
    """

    def __init__(self) -> None:
        self._changed = threading.Condition()
        self._active: set[str] = set()
        # Containers whose run() has returned but whose removal failed.
        self._leftover: set[str] = set()
        self._closed = False

    @staticmethod
    def docker_bin() -> str:
        found = shutil.which("docker")
        if not found:
            raise RuntimeError("Docker container isolation is required; unsandboxed host execution is refused")
        return found

    @staticmethod
    def _cli_env() -> dict[str, str]:
        return {k: os.environ[k] for k in _DOCKER_CLI_ENV_KEYS if k in os.environ}

    def _removal_error(self, name: str) -> str | None:
        """Remove the container; None once Docker says it is gone."""
        try:
            done = subprocess.run(
                [self.docker_bin(), "rm", "-f", name], env=self._cli_env(), capture_output=True, text=True, timeout=30
            )
        except (OSError, RuntimeError, subprocess.SubprocessError) as exc:
            return str(exc)
        if done.returncode == 0 or "No such container" in done.stderr or "already in progress" in done.stderr:
            return None
        return done.stderr[-500:] or f"docker rm exited {done.returncode}"

    def run(
        self,
        *,
        image: str,
        command: list[str],
        mounts: list[str],
        workdir: str,
        timeout_sec: float,
        stdin: str = "",
        decode_errors: str = "replace",
    ) -> subprocess.CompletedProcess[str]:
        docker = self.docker_bin()
        name = f"masc-bench-{uuid.uuid4().hex}"
        with self._changed:
            if self._closed:
                raise RuntimeError("the episode has ended; no more commands are accepted")
            self._active.add(name)
        finished = False
        try:
            done = subprocess.run(
                [
                    docker,
                    "run",
                    "--rm",
                    "--interactive",
                    "--name",
                    name,
                    "--network=none",
                    "--cap-drop=ALL",
                    "--security-opt=no-new-privileges",
                    *(arg for mount in mounts for arg in ("--mount", mount)),
                    "--workdir",
                    workdir,
                    image,
                    *command,
                ],
                env=self._cli_env(),
                input=stdin,
                capture_output=True,
                encoding="utf-8",
                errors=decode_errors,
                timeout=timeout_sec,
            )
            finished = True
            return done
        finally:
            removed = finished or self._removal_error(name) is None
            with self._changed:
                self._active.discard(name)
                if not removed:
                    self._leftover.add(name)
                self._changed.notify_all()

    def close(self, timeout_sec: float = 60.0) -> None:
        """Refuse new commands and return once every container is gone."""
        deadline = time.monotonic() + timeout_sec
        with self._changed:
            self._closed = True
        errors: dict[str, str] = {}
        while True:
            with self._changed:
                names = sorted(self._active | self._leftover)
            if not names:
                return
            if time.monotonic() >= deadline:
                left = "; ".join(f"{name}: {errors.get(name, 'its command has not returned')}" for name in names)
                raise ContainersLeftRunning(f"containers may still be running after {timeout_sec:.0f}s: {left}")
            # A container can appear after its name is taken, so keep removing until each run() returns.
            for name in names:
                error = self._removal_error(name)
                if error is not None:
                    errors[name] = error
                    continue
                errors.pop(name, None)
                with self._changed:
                    self._leftover.discard(name)
            with self._changed:
                self._changed.wait_for(lambda: not self._active and not self._leftover, timeout=0.5)


def _run_alone(**command: Any) -> subprocess.CompletedProcess[str]:
    """Run one command outside any episode's runner, leaving no container behind."""
    runner = ContainerRunner()
    try:
        return runner.run(**command)
    finally:
        runner.close()


def _sandbox_image(*choices: Any) -> str:
    for choice in choices:
        if choice:
            return str(choice)
    return os.environ.get("MASC_BENCH_WORKTREE_IMAGE") or _DEFAULT_WORKTREE_SANDBOX_IMAGE


def _resolve_worktree(path: str | Path) -> Path:
    resolved = Path(path).resolve()
    if not resolved.is_dir():
        raise ValueError(f"worktree_path {resolved} is not a directory")
    if (resolved / ".git").is_file():
        raise ValueError(
            f"worktree_path {resolved} comes from `git worktree add`; its Git data is outside the folder and is not "
            f"visible in the container. Use a standalone clone."
        )
    return resolved


def _role_image(task: dict[str, Any], role: dict[str, Any]) -> str:
    return _sandbox_image(role.get("sandbox_image"), task.get("sandbox_image"))


def _verify_image(task: dict[str, Any]) -> str:
    return _sandbox_image(task.get("verify_image"), task.get("sandbox_image"))


def _image_error(image: str, worktree: Path | None) -> str | None:
    """Start the image once and, given a worktree, write there."""
    probe = f".masc-bench-write-check-{uuid.uuid4().hex}"
    command = ["sh", "-c", ":"] if worktree is None else ["sh", "-c", ': > "$1" && rm "$1"', "sh", probe]
    goal = "start" if worktree is None else f"write to {worktree}"
    try:
        done = _run_alone(
            image=image,
            command=command,
            mounts=[] if worktree is None else [f"type=bind,src={worktree},dst=/workspace"],
            workdir="/" if worktree is None else "/workspace",
            timeout_sec=_IMAGE_CHECK_TIMEOUT_SEC,
        )
    except subprocess.TimeoutExpired:
        return f"image {image} did not {goal} within {_IMAGE_CHECK_TIMEOUT_SEC:.0f}s"
    if done.returncode != 0:
        return f"image {image} cannot {goal} (exit {done.returncode}): {done.stderr[-500:]}"
    return None


def _environment_error(task: dict[str, Any], roles: list[dict[str, Any]]) -> str | None:
    """Try every image the episode will use, with a write in each worktree it will see.

    Without capabilities the container's root cannot write a folder another user
    owns. Found out during the turns, that would be scored as the model's failure.
    So would a grading image that is still being pulled when the grading time runs out.
    """
    checks: set[tuple[str, Path]] = set()
    for role in roles:
        if not role.get("worktree_path"):
            continue
        worktree = _resolve_worktree(role["worktree_path"])
        checks.add((_role_image(task, role), worktree))
        if task.get("verify_command"):
            checks.add((_verify_image(task), worktree))
    for image, worktree in sorted(checks):
        error = _image_error(image, worktree)
        if error is not None:
            return error
    if task.get("verify_command") and not checks:
        return _image_error(_verify_image(task), None)
    return None


def _path_in_worktree(raw: Any) -> str:
    path = os.path.normpath(str(raw))
    if os.path.isabs(path) or path == ".." or path.startswith("../"):
        raise ValueError("path escapes assigned worktree")
    return f"./{path}"


def _make_git_worktree_proxy(
    repo_path: Path,
    keeper_label: str,
    *,
    sandbox_image: str | None = None,
    runner: ContainerRunner | None = None,
) -> LoopbackMcpToolProxy:
    """Expose exec, read and write on a CooperBench worktree, all from inside a container.

    The worktree holds links the model made, so no tool follows its paths on the host.
    """
    proxy = LoopbackMcpToolProxy(server_name=f"cooperbench-{keeper_label}")
    resolved_repo = _resolve_worktree(repo_path)
    image = _sandbox_image(sandbox_image)
    containers = runner or ContainerRunner()

    def _in_worktree(
        command: list[str], *, timeout_sec: float = _FILE_TOOL_TIMEOUT_SEC, stdin: str = "", decode_errors: str = "replace"
    ) -> subprocess.CompletedProcess[str]:
        return containers.run(
            image=image,
            command=command,
            mounts=[f"type=bind,src={resolved_repo},dst=/workspace"],
            workdir="/workspace",
            timeout_sec=timeout_sec,
            stdin=stdin,
            decode_errors=decode_errors,
        )

    def _run(args: dict[str, Any]) -> str:
        done = _in_worktree(
            ["sh", "-lc", str(args.get("command", ""))], timeout_sec=int(args.get("timeout_sec") or 90)
        )
        return json.dumps(
            {"return_code": done.returncode, "stdout": done.stdout[-12000:], "stderr": done.stderr[-4000:]},
            ensure_ascii=False,
        )

    def _read(args: dict[str, Any]) -> str:
        path = _path_in_worktree(args["path"])
        # A lossy read would corrupt the file when the Keeper writes it back.
        done = _in_worktree(["cat", path], decode_errors="strict")
        if done.returncode != 0:
            raise RuntimeError(f"cannot read {path} (exit {done.returncode}): {done.stderr[-500:]}")
        return done.stdout

    def _write(args: dict[str, Any]) -> str:
        path = _path_in_worktree(args["path"])
        content = str(args["content"])
        done = _in_worktree(
            ["sh", "-c", 'mkdir -p "$(dirname "$1")" && cat > "$1"', "sh", path], stdin=content
        )
        if done.returncode != 0:
            raise RuntimeError(f"cannot write {path} (exit {done.returncode}): {done.stderr[-500:]}")
        return f"Wrote {len(content.encode('utf-8'))} bytes to {path}"

    proxy.register(
        name="repo_exec",
        description="Run a shell command inside a network-isolated container mounting only your assigned Git worktree at /workspace.",
        input_schema={
            "type": "object",
            "properties": {"command": {"type": "string"}, "timeout_sec": {"type": "integer"}},
            "required": ["command"],
        },
        handler=_run,
    )
    proxy.register(
        name="repo_read",
        description="Read a file relative to your assigned Git worktree.",
        input_schema={"type": "object", "properties": {"path": {"type": "string"}}, "required": ["path"]},
        handler=_read,
        read_only=True,
    )
    proxy.register(
        name="repo_write",
        description="Write a file relative to your assigned Git worktree.",
        input_schema={
            "type": "object",
            "properties": {"path": {"type": "string"}, "content": {"type": "string"}},
            "required": ["path", "content"],
        },
        handler=_write,
    )
    return proxy


def _verify_in_container(
    *, task: dict[str, Any], roles: list[dict[str, Any]], payload: dict[str, Any]
) -> subprocess.CompletedProcess[str]:
    """Grade in a container: the worktrees hold code the model wrote."""
    mounts: list[str] = []
    worktrees: list[dict[str, str]] = []
    for idx, role in enumerate(roles, start=1):
        if not role.get("worktree_path"):
            continue
        role_name = str(role.get("name") or f"agent_{idx}")
        slug = re.sub(r"[^A-Za-z0-9._-]+", "_", role_name)
        target = f"/workspaces/{idx}-{slug}"
        mounts.append(f"type=bind,src={_resolve_worktree(role['worktree_path'])},dst={target}")
        worktrees.append({"role": role_name, "path": target})
    workdir = "/"
    if task.get("verify_dir"):
        workdir = "/verifier"
        mounts.append(f"type=bind,src={Path(str(task['verify_dir'])).resolve()},dst={workdir},readonly")
    return _run_alone(
        image=_verify_image(task),
        command=[str(part) for part in task["verify_command"]],
        mounts=mounts,
        workdir=workdir,
        timeout_sec=_VERIFY_TIMEOUT_SEC,
        stdin=json.dumps({**payload, "worktrees": worktrees}, ensure_ascii=False),
    )


def run_collaborative_episode(
    *,
    suite_id: str,
    task: dict[str, Any],
    arm: str,
    topology: str,
    rounds: int = 2,
    timeout_sec: float = 300.0,
    manifest_meta: dict[str, str] | None = None,
) -> EpisodeRecord:
    """Execute one multi-Keeper episode (CooperBench or MARBLE) in an isolated MASC Workspace.

    Raises `UncleanEpisodeError` when a container could not be removed after the turns.
    """
    task_id = str(task["id"])
    roles: list[dict[str, Any]] = list(task.get("roles") or [])
    if not roles:
        raise ValueError(f"Task {task_id} must define at least one role")
    verify_cmd = task.get("verify_command")
    # Refuse an episode that could not be isolated or graded before paying for its turns.
    worktree_paths = [role["worktree_path"] for role in roles if role.get("worktree_path")]
    for path in worktree_paths:
        _resolve_worktree(path)
    if worktree_paths or verify_cmd:
        ContainerRunner.docker_bin()

    started = time.monotonic()
    manifest_meta = manifest_meta or {}
    revision = dataset_revision(task.get("dataset_revision")) or manifest_meta.get("manifest_dataset_revision")
    environment_error = _environment_error(task, roles)
    if environment_error is not None:
        return EpisodeRecord(
            suite_id=suite_id,
            task_id=f"{task_id}:{topology}",
            run_index=1,
            harness="masc-multi-keeper",
            arm=arm,
            passed=False,
            score=0.0,
            status="infra_error",
            duration_ms=int((time.monotonic() - started) * 1000),
            input_tokens=0,
            output_tokens=0,
            cost_usd=0.0,
            dataset_revision=revision,
            error=environment_error,
            metadata={"topology": topology, "keeper_count": 0, "rounds": 0, **manifest_meta},
        )

    containers = ContainerRunner()
    topo_guide = TOPOLOGY_INSTRUCTIONS.get(topology, TOPOLOGY_INSTRUCTIONS["graph"])
    proxies: list[LoopbackMcpToolProxy] = []
    keeper_names: list[str] = []
    turns: list[KeeperTurnResult] = []
    total_in = 0
    total_out = 0
    total_cost = 0.0
    all_usage_known = True
    all_cost_known = True
    board_post_id: str | None = None
    setup_errors: list[str] = []

    with IsolatedMascServer(models=[arm]) as server:
        # 1. Seed shared MASC Goal + Board kickoff thread so Keepers coordinate on MASC primitives.
        try:
            post = server.call_tool(
                "masc_board_post",
                {
                    "title": f"[{suite_id}] {task_id} ({topology})",
                    "body": str(task.get("shared_brief") or task.get("prompt") or ""),
                    "visibility": "internal",
                },
            )
            board_post_id = str(post.get("post_id") or post.get("id") or "")
        except Exception as exc:  # noqa: BLE001
            setup_errors.append(f"kickoff Board post: {exc}")

        # 2. Spawn each role Keeper in the same workspace and register individual Tasks.
        for idx, role in enumerate(roles):
            role_name = str(role.get("name") or f"agent_{idx + 1}")
            kname = f"collab-{idx + 1}-{uuid.uuid4().hex[:6]}"
            keeper_names.append(kname)

            try:
                server.call_tool(
                    "masc_add_task",
                    {
                        "title": f"{task_id}:{role_name}",
                        "description": str(role.get("prompt") or ""),
                    },
                )
            except Exception as exc:  # noqa: BLE001
                setup_errors.append(f"Task for {role_name}: {exc}")

            instructions = (
                f"You are Keeper `{kname}` playing role `{role_name}` in a multi-agent team.\n"
                f"{topo_guide}\n"
                f"Shared board thread ID: {board_post_id or 'check masc_board_list'}.\n"
                "Before editing or finalizing, check the MASC Board (`masc_board_list` / `masc_board_post_get`) "
                "and post your interface plan / completion note (`masc_board_comment`) so peer Keepers avoid conflicts."
            )
            server.create_keeper(
                name=kname,
                arm=arm,
                instructions=instructions,
                network_mode="none",
                disable_native_tools=False,
                disable_web_tools=True,
            )

            worktree_path = role.get("worktree_path")
            if worktree_path:
                proxy = _make_git_worktree_proxy(
                    Path(worktree_path),
                    role_name,
                    sandbox_image=_role_image(task, role),
                    runner=containers,
                )
                proxy.start()
                proxies.append(proxy)
                pid = f"wt_{idx}_{uuid.uuid4().hex[:6]}"
                server.declare_loopback_mcp_provider(
                    provider_id=pid,
                    label=f"Worktree ({role_name})",
                    mcp_url=proxy.url,
                    read_tools=proxy.read_only_tool_names(),
                )
                server.attach_identity_provider(kname, pid)

        cleanup_error: ContainersLeftRunning | None = None
        turns_done = False
        try:
            # 3. Execute collaboration rounds according to topology.
            for round_idx in range(1, rounds + 1):
                def _run_role(idx_role: tuple[int, dict[str, Any]]) -> KeeperTurnResult:
                    i, r = idx_role
                    msg = (
                        f"[Round {round_idx}/{rounds}] Role `{r.get('name')}` assignment:\n"
                        f"{r.get('prompt', '')}\n\n"
                        "Coordinate via the MASC Board, complete your part, and summarize your verified changes."
                    )
                    return server.send_and_wait(
                        keeper_name=keeper_names[i],
                        message=msg,
                        timeout_sec=timeout_sec,
                    )

                if topology == "chain":
                    for i, r in enumerate(roles):
                        turns.append(_run_role((i, r)))
                else:
                    with ThreadPoolExecutor(max_workers=len(roles)) as pool:
                        turns.extend(list(pool.map(_run_role, list(enumerate(roles)))))
            turns_done = True
        finally:
            # A Keeper that timed out may still have a command running in its worktree.
            try:
                containers.close()
            except ContainersLeftRunning as exc:
                if not turns_done:
                    raise
                cleanup_error = exc
            finally:
                for proxy in proxies:
                    proxy.stop()

        # Each Keeper's accounted_usage is a lifetime cumulative snapshot, so sum
        # only the final turn observed per Keeper (never sum earlier rounds).
        latest_by_keeper: dict[str, KeeperTurnResult] = {}
        for t in turns:
            latest_by_keeper[t.keeper_name] = t
        for t in latest_by_keeper.values():
            if t.input_tokens is None or t.output_tokens is None:
                all_usage_known = False
            else:
                total_in += t.input_tokens
                total_out += t.output_tokens
            if t.cost_usd is None:
                all_cost_known = False
            else:
                total_cost += t.cost_usd

        # 4. Run external deterministic verifier (e.g. CooperBench merge + unit test check, MARBLE milestone KPI).
        all_ok = all(t.status == "ok" for t in turns)
        verified_pass = False
        score = 0.0
        verify_meta: dict[str, Any] = {}
        verify_error: str | None = None
        verify_status = "ok"
        replies = [{"keeper": t.keeper_name, "reply_text": t.reply_text, "status": t.status} for t in turns]
        if cleanup_error is not None:
            pass  # A command that is still running could change the worktree while it is graded.
        elif isinstance(verify_cmd, list) and verify_cmd:
            payload = {"task_id": task_id, "topology": topology, "replies": replies}
            try:
                done = _verify_in_container(task=task, roles=roles, payload=payload)
            except subprocess.TimeoutExpired:
                # The graded code may be what never returns, so this is not an environment failure.
                verify_status = "timeout"
                verify_error = f"verify_command did not finish within {_VERIFY_TIMEOUT_SEC:.0f}s"
                verify_meta = {"verify_timeout_sec": _VERIFY_TIMEOUT_SEC}
            except ContainersLeftRunning as exc:
                cleanup_error = exc
            else:
                if done.returncode in _DOCKER_COMMAND_NOT_RUN:
                    verify_status = "infra_error"
                    verify_error = f"verify_command did not run (exit {done.returncode}): {done.stderr[-500:]}"
                verified_pass = done.returncode == 0
                score = 1.0 if verified_pass else 0.0
                verify_meta = {"verify_exit": done.returncode, "verify_stdout": done.stdout[-2000:], "verify_stderr": done.stderr[-2000:]}
        else:
            # Milestone keyword / artifact check fallback if no script supplied.
            milestones = list(task.get("expected_milestones") or [])
            combined = "\n".join(t.reply_text for t in turns)
            if milestones:
                hit = sum(1 for m in milestones if str(m) in combined)
                score = hit / len(milestones)
                verified_pass = hit == len(milestones)
                verify_meta = {"milestones_hit": hit, "milestones_total": len(milestones)}

        duration_ms = int((time.monotonic() - started) * 1000)
        errors = [f"{t.keeper_name}: {t.error}" for t in turns if t.error]
        if verify_error is not None:
            errors.append(verify_error)
        if cleanup_error is not None:
            errors.append(str(cleanup_error))
            verify_meta = {"replies": replies}
        non_ok_statuses = [t.status for t in turns if t.status != "ok"]
        if cleanup_error is not None:
            episode_status = "infra_error"
        elif not non_ok_statuses:
            episode_status = verify_status
        elif "timeout" in non_ok_statuses:
            episode_status = "timeout"
        elif "transport_error" in non_ok_statuses:
            episode_status = "transport_error"
        else:
            episode_status = non_ok_statuses[0]
        episode = EpisodeRecord(
            suite_id=suite_id,
            task_id=f"{task_id}:{topology}",
            run_index=1,
            harness="masc-multi-keeper",
            arm=arm,
            passed=all_ok and verified_pass,
            score=score if all_ok else 0.0,
            status=episode_status,
            duration_ms=duration_ms,
            input_tokens=total_in if all_usage_known else None,
            output_tokens=total_out if all_usage_known else None,
            cost_usd=round(total_cost, 6) if all_cost_known else None,
            tool_calls=[ev["name"] for p in proxies for ev in p.recorded_events()],
            masc_commit_sha=server.masc_commit_sha,
            dataset_revision=revision,
            error="; ".join(errors) if errors else None,
            metadata={
                "topology": topology,
                "keeper_count": len(keeper_names),
                "rounds": rounds,
                "board_post_id": board_post_id,
                "setup_errors": setup_errors,
                **manifest_meta,
                **verify_meta,
            },
        )
        if cleanup_error is not None:
            raise UncleanEpisodeError(episode) from cleanup_error
        return episode


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", required=True, choices=["cooperbench", "multiagentbench-marble", "theagentcompany"])
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--arm", required=True)
    parser.add_argument("--topology", default="graph", choices=["star", "chain", "tree", "graph"])
    parser.add_argument("--rounds", type=int, default=2)
    parser.add_argument("--episodes", type=Path, required=True)
    parser.add_argument("--limit", type=int, default=None)
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    manifest_meta = manifest_metadata(args.manifest, manifest)
    tasks = list(manifest.get("tasks") or [])
    if args.limit is not None:
        tasks = tasks[: args.limit]
    for task in tasks:
        try:
            ep = run_collaborative_episode(
                suite_id=args.suite,
                task=task,
                arm=args.arm,
                topology=args.topology,
                rounds=args.rounds,
                manifest_meta=manifest_meta,
            )
        except UncleanEpisodeError as exc:
            # Keep the paid turns, then stop: the next task may share the worktree.
            append_episode(args.episodes, exc.episode)
            raise
        append_episode(args.episodes, ep)
        print(f"[{args.suite}] {ep.task_id}: status={ep.status} passed={ep.passed} score={ep.score:.2f} duration_ms={ep.duration_ms}")


if __name__ == "__main__":
    main()
