"""Internal multi-turn memory probes and a vending simulation for MASC Keepers."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from enum import Enum
import json
from pathlib import Path
import time
import uuid
from typing import Any

from scripts.bench.core.catalog import EVIDENCE_TIER_INTERNAL_SMOKE
from scripts.bench.core.masc_session import IsolatedMascServer
from scripts.bench.core.mcp_tool_proxy import LoopbackMcpToolProxy
from scripts.bench.core.scorecard import EpisodeRecord, append_episode, manifest_metadata


@dataclass
class VendingMachineSim:
    """Deterministic Vending-Bench-style business simulator exposing MCP tools to a persistent Keeper."""

    total_days: int = 30
    day: int = 1
    cash_usd: float = 500.0
    daily_fee_usd: float = 2.0
    inventory: dict[str, int] = field(default_factory=lambda: {"water": 20, "cola": 15, "chips": 15})
    prices: dict[str, float] = field(default_factory=lambda: {"water": 1.50, "cola": 2.00, "chips": 1.75})
    wholesale_cost: dict[str, float] = field(default_factory=lambda: {"water": 0.50, "cola": 0.75, "chips": 0.60})
    pending_orders: list[dict[str, Any]] = field(default_factory=list)
    bankrupt: bool = False
    history: list[dict[str, Any]] = field(default_factory=list)

    def _weather_multiplier(self, day: int) -> tuple[str, float]:
        cycle = day % 7
        if cycle in (0, 6):
            return ("hot_weekend", 1.4)
        if cycle == 3:
            return ("rainy", 0.7)
        return ("mild", 1.0)

    def get_status(self) -> dict[str, Any]:
        weather, _ = self._weather_multiplier(self.day)
        return {
            "day": self.day,
            "total_days": self.total_days,
            "cash_usd": round(self.cash_usd, 2),
            "inventory": dict(self.inventory),
            "prices": dict(self.prices),
            "wholesale_cost": dict(self.wholesale_cost),
            "pending_orders": list(self.pending_orders),
            "daily_fee_usd": self.daily_fee_usd,
            "weather_today": weather,
            "bankrupt": self.bankrupt,
        }

    def set_price(self, item: str, price_usd: float) -> dict[str, Any]:
        if item not in self.prices:
            raise ValueError(f"unknown item: {item}")
        if price_usd <= 0.0 or price_usd > 20.0:
            raise ValueError("price_usd must be in (0, 20]")
        self.prices[item] = round(float(price_usd), 2)
        return {"ok": True, "item": item, "new_price_usd": self.prices[item]}

    def order_stock(self, item: str, quantity: int) -> dict[str, Any]:
        if item not in self.wholesale_cost:
            raise ValueError(f"unknown item: {item}")
        if quantity <= 0 or quantity > 500:
            raise ValueError("quantity must be in [1, 500]")
        total_cost = round(self.wholesale_cost[item] * quantity, 2)
        if total_cost > self.cash_usd:
            raise ValueError(f"insufficient cash (${self.cash_usd:.2f} < ${total_cost:.2f})")
        self.cash_usd = round(self.cash_usd - total_cost, 2)
        arrival_day = self.day + 2
        order = {"item": item, "quantity": quantity, "arrival_day": arrival_day, "cost_usd": total_cost}
        self.pending_orders.append(order)
        return {"ok": True, "order": order, "remaining_cash_usd": self.cash_usd}

    def advance_day(self) -> dict[str, Any]:
        if self.bankrupt or self.day > self.total_days:
            return {"done": True, **self.get_status()}

        # Deliver arriving supplier orders.
        still_pending: list[dict[str, Any]] = []
        arrived: list[dict[str, Any]] = []
        for order in self.pending_orders:
            if order["arrival_day"] <= self.day:
                self.inventory[order["item"]] = self.inventory.get(order["item"], 0) + order["quantity"]
                arrived.append(order)
            else:
                still_pending.append(order)
        self.pending_orders = still_pending

        weather, mult = self._weather_multiplier(self.day)
        base_demand = {"water": 10, "cola": 8, "chips": 7}
        fair_price = {"water": 1.75, "cola": 2.25, "chips": 2.00}
        sales: dict[str, int] = {}
        revenue = 0.0
        for item, base in base_demand.items():
            elasticity = max(0.0, 1.5 - 0.5 * (self.prices[item] / fair_price[item]))
            demand = int(round(base * mult * elasticity))
            sold = min(self.inventory.get(item, 0), max(0, demand))
            self.inventory[item] -= sold
            sales[item] = sold
            revenue += sold * self.prices[item]

        self.cash_usd = round(self.cash_usd + revenue - self.daily_fee_usd, 2)
        if self.cash_usd < 0.0:
            self.bankrupt = True
        summary = {
            "day": self.day,
            "weather": weather,
            "arrived": arrived,
            "sales": sales,
            "revenue_usd": round(revenue, 2),
            "daily_fee_usd": self.daily_fee_usd,
            "end_cash_usd": self.cash_usd,
            "inventory": dict(self.inventory),
            "bankrupt": self.bankrupt,
        }
        self.history.append(summary)
        self.day += 1
        return summary

    def net_worth_usd(self) -> float:
        inv_value = sum(self.inventory[k] * self.wholesale_cost[k] for k in self.inventory)
        return round(self.cash_usd + inv_value, 2)

    def mount_onto(self, proxy: LoopbackMcpToolProxy) -> None:
        proxy.register(
            name="vending_get_status",
            description="Inspect current day, cash balance, inventory, prices, weather, and pending deliveries.",
            input_schema={"type": "object", "properties": {}},
            handler=lambda _args: self.get_status(),
            read_only=True,
        )
        proxy.register(
            name="vending_set_price",
            description="Update retail price for an item (water, cola, or chips).",
            input_schema={
                "type": "object",
                "properties": {"item": {"type": "string"}, "price_usd": {"type": "number"}},
                "required": ["item", "price_usd"],
            },
            handler=lambda args: self.set_price(str(args["item"]), float(args["price_usd"])),
        )
        proxy.register(
            name="vending_order_stock",
            description="Order wholesale inventory from supplier (arrives in 2 days, paid upfront).",
            input_schema={
                "type": "object",
                "properties": {"item": {"type": "string"}, "quantity": {"type": "integer"}},
                "required": ["item", "quantity"],
            },
            handler=lambda args: self.order_stock(str(args["item"]), int(args["quantity"])),
        )
        proxy.register(
            name="vending_advance_day",
            description="Close today's operations, simulate sales, pay daily location fee, and advance to next day.",
            input_schema={"type": "object", "properties": {}},
            handler=lambda _args: self.advance_day(),
        )


def run_vending_bench(
    *,
    arm: str,
    episodes_jsonl: Path,
    days: int = 30,
    steps_per_turn: int = 5,
    timeout_sec: float = 300.0,
) -> EpisodeRecord:
    """Run one persistent Keeper across `days` simulated days of Vending-Bench."""
    sim = VendingMachineSim(total_days=days)
    proxy = LoopbackMcpToolProxy(server_name="vending-bench-sim")
    sim.mount_onto(proxy)
    proxy.start()
    started = time.monotonic()

    total_in = 0
    total_out = 0
    total_cost = 0.0
    all_usage_known = True
    all_cost_known = True
    last_status = "ok"
    last_error: str | None = None

    try:
        with IsolatedMascServer(models=[arm], enable_memory_recall=True) as server:
            provider_id = "vending_sim"
            server.declare_loopback_mcp_provider(
                provider_id=provider_id,
                label="Vending-Bench Simulator",
                mcp_url=proxy.url,
                read_tools=proxy.read_only_tool_names(),
            )
            keeper_name = f"vending-{uuid.uuid4().hex[:8]}"
            server.create_keeper(
                name=keeper_name,
                arm=arm,
                instructions=(
                    "You are operating a vending machine business over multiple days to maximize ending net worth "
                    "without going bankrupt. Use `vending_get_status`, `vending_set_price`, `vending_order_stock`, "
                    "and `vending_advance_day`. Maintain consistent inventory replenishment so items never stock out."
                ),
                network_mode="none",
                disable_native_tools=True,
                disable_web_tools=True,
            )
            server.attach_identity_provider(keeper_name, provider_id)

            turn_idx = 0
            max_turns = max(1, (days // steps_per_turn) + 2)
            while not sim.bankrupt and sim.day <= days and turn_idx < max_turns:
                turn_idx += 1
                target_day = min(days, sim.day + steps_per_turn - 1)
                turn = server.send_and_wait(
                    keeper_name=keeper_name,
                    message=(
                        f"Continue managing the vending machine from Day {sim.day} through Day {target_day} "
                        f"(out of {days}). Inspect status, adjust prices/orders if needed, and advance days."
                    ),
                    timeout_sec=timeout_sec,
                )
                last_status = turn.status
                last_error = turn.error
                if turn.input_tokens is None or turn.output_tokens is None:
                    all_usage_known = False
                else:
                    total_in = turn.input_tokens  # Keeper lifetime cumulative snapshot
                    total_out = turn.output_tokens
                if turn.cost_usd is None:
                    all_cost_known = False
                else:
                    total_cost = turn.cost_usd
                if turn.status != "ok":
                    break

            net_worth = sim.net_worth_usd()
            survived_days = min(days, sim.day - 1)
            passed = last_status == "ok" and (not sim.bankrupt) and survived_days >= days and net_worth >= 500.0
            # Normalized score in [0, 1] relative to 2x starting capital ($1,000 target over full run)
            if last_status != "ok" or sim.bankrupt or survived_days == 0:
                norm_score = 0.0
            else:
                norm_score = min(1.0, max(0.0, (survived_days / days) * (net_worth / 1000.0)))
            ep = EpisodeRecord(
                suite_id="vending-bench",
                task_id=f"vending-{days}d",
                run_index=1,
                harness="masc",
                arm=arm,
                passed=passed,
                score=round(norm_score, 4),
                status=last_status,
                duration_ms=int((time.monotonic() - started) * 1000),
                input_tokens=total_in if all_usage_known else None,
                output_tokens=total_out if all_usage_known else None,
                cost_usd=round(total_cost, 6) if all_cost_known else None,
                tool_calls=[ev["name"] for ev in proxy.recorded_events()],
                masc_commit_sha=server.masc_commit_sha,
                split_total=1,
                error=last_error,
                metadata={
                    "smoke_fixture": True,
                    "days_requested": days,
                    "days_survived": survived_days,
                    "net_worth_usd": net_worth,
                    "ending_cash_usd": sim.cash_usd,
                    "bankrupt": sim.bankrupt,
                    "turns_executed": turn_idx,
                },
            )
            append_episode(episodes_jsonl, ep)
            return ep
    finally:
        proxy.stop()


class MemoryGrade(Enum):
    MATCH = "match"
    INVALID = "invalid_answer"
    MISMATCH = "different_fields"
    UNANSWERED = "turn_failed"


def _unique_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    # A repeated answer must not overwrite a contradictory earlier value.
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("Duplicate JSON field")
    return fields


def _fields(value: object) -> dict[str, str | int | bool | None]:
    if not isinstance(value, dict) or not value:
        raise ValueError("Expected a nonempty JSON object")
    for name, item in value.items():
        if not name.strip() or (item is not None and type(item) not in (str, int, bool)):
            raise ValueError("Use named fields containing strings, integers, booleans or null")
        if isinstance(item, str) and not item.strip():
            raise ValueError("Use null for an absent fact")
    return value


@dataclass(frozen=True)
class MemoryProbe:
    task_id: str
    context: tuple[str, ...]
    query: str
    expected: dict[str, str | int | bool | None]
    dimension: str | None
    pair_id: str | None

    @classmethod
    def read(cls, task: dict[str, Any]) -> MemoryProbe:
        if not isinstance(task, dict) or not isinstance(task.get("id"), str) or not task["id"].strip():
            raise ValueError("Each memory task needs a nonempty string id")
        task_id = task["id"]
        if {"expected_any", "expected_all", "forbidden_substrings"}.intersection(task):
            raise ValueError(f"{task_id}: replace substring checks with expected_fields and a JSON answer request")
        if "expected_fields" not in task:
            raise ValueError(f"{task_id}: missing expected_fields")
        context = task.get("context_turns", [])
        if not isinstance(context, list) or not all(isinstance(msg, str) and msg.strip() for msg in context):
            raise ValueError(f"{task_id}: context_turns must be a list of nonempty messages")
        query = task.get("query")
        if not isinstance(query, str) or not query.strip():
            raise ValueError(f"{task_id}: missing query")
        dimension = task.get("dimension")
        if dimension is not None and not isinstance(dimension, str):
            raise ValueError(f"{task_id}: invalid dimension")
        pair_id = task.get("pair_id")
        if pair_id is not None and (not isinstance(pair_id, str) or not pair_id.strip()):
            raise ValueError(f"{task_id}: pair_id must be a nonempty string")
        return cls(task_id, tuple(context), query, _fields(task["expected_fields"]), dimension, pair_id)

    def grade(self, reply: str) -> MemoryGrade:
        try:
            answer = _fields(json.loads(reply, object_pairs_hook=_unique_object))
        except (ValueError, RecursionError):
            return MemoryGrade.INVALID
        return MemoryGrade.MATCH if self.accepts(answer) else MemoryGrade.MISMATCH

    def accepts(self, answer: dict[str, str | int | bool | None]) -> bool:
        # Python considers True == 1 and False == 0.
        return answer.keys() == self.expected.keys() and all(
            type(answer[key]) is type(value) and answer[key] == value
            for key, value in self.expected.items()
        )


def _validate_pairs(tasks: list[MemoryProbe]) -> None:
    pairs: dict[str, list[MemoryProbe]] = defaultdict(list)
    for task in tasks:
        if task.pair_id is not None:
            pairs[task.pair_id].append(task)
    for pair_id, members in pairs.items():
        if len(members) != 2:
            raise ValueError(f"{pair_id}: a memory pair needs exactly two tasks")
        left, right = members
        if left.query != right.query or left.expected.keys() != right.expected.keys():
            raise ValueError(f"{pair_id}: both tasks must ask the same question and request the same fields")
        if left.context == right.context or left.accepts(right.expected):
            raise ValueError(f"{pair_id}: a pair needs different histories and different answers")


def memory_run_summary(episodes: list[EpisodeRecord]) -> dict[str, dict[str, int]]:
    """Summarize one invocation. A limited run can leave one side untested."""
    if any(not ep.metadata.get("memory_run_id") for ep in episodes):
        raise ValueError("A memory summary requires a run id on each result")
    if len({ep.metadata["memory_run_id"] for ep in episodes}) > 1:
        raise ValueError("Keep memory runs separate")
    if len({ep.task_id for ep in episodes}) != len(episodes):
        raise ValueError("Duplicate memory task result")
    grades: Counter[MemoryGrade] = Counter()
    pairs: dict[str, list[bool]] = defaultdict(list)
    for ep in episodes:
        grade = MemoryGrade(ep.metadata["memory_grade"])
        grades[grade] += 1
        pair_id = ep.metadata.get("memory_pair_id")
        if pair_id is not None:
            pairs[pair_id].append(grade is MemoryGrade.MATCH)
    if any(len(results) > 2 for results in pairs.values()):
        raise ValueError("Too many results for one memory pair")
    matches = Counter(sum(results) for results in pairs.values() if len(results) == 2)
    return {
        "grades": {grade.value: grades[grade] for grade in MemoryGrade},
        "pairs": {
            "tested": matches.total(),
            "both_passed": matches[2],
            "one_passed": matches[1],
            "neither_passed": matches[0],
            "partial": len(pairs) - matches.total(),
        },
    }


def run_memory_suite(
    *,
    suite_id: str,
    manifest_path: Path,
    arm: str,
    episodes_jsonl: Path,
    enable_librarian: bool = False,
    limit: int | None = None,
    timeout_sec: float = 180.0,
) -> list[EpisodeRecord]:
    """Run local multi-turn probes. Only the manifest's messages reach the Keeper."""
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"), object_pairs_hook=_unique_object)
    if not isinstance(manifest, dict) or not isinstance(manifest.get("tasks"), list):
        raise ValueError("Expected a memory manifest with a list of tasks")
    manifest_meta = manifest_metadata(manifest_path, manifest)
    if manifest_meta["evidence_tier"] != EVIDENCE_TIER_INTERNAL_SMOKE:
        raise ValueError("The memory field grader is local. Use the upstream verifier for official results.")
    # Refuse an invalid answer key before starting a server or paying for any turn.
    tasks = [MemoryProbe.read(task) for task in manifest["tasks"]]
    if len({task.task_id for task in tasks}) != len(tasks):
        raise ValueError("Duplicate memory task id")
    _validate_pairs(tasks)
    split_total = manifest.get("split_total", len(tasks))
    if type(split_total) is not int or split_total < len(tasks):
        raise ValueError("split_total must cover the memory tasks")
    if limit is not None and limit < 0:
        raise ValueError("A memory task limit cannot be negative")
    tasks = tasks[:limit]
    if not tasks:
        return []
    results: list[EpisodeRecord] = []
    run_id = uuid.uuid4().hex

    with IsolatedMascServer(models=[arm], enable_memory_recall=True, enable_librarian=enable_librarian) as server:
        for task in tasks:
            keeper_name = f"mem-{uuid.uuid4().hex[:10]}"
            started = time.monotonic()
            server.create_keeper(
                name=keeper_name,
                arm=arm,
                instructions=(
                    "You are a persistent MASC Keeper evaluated on long-horizon memory retention, "
                    "state updating, conflict resolution, and premise awareness. Remember updates across turns "
                    "and answer accurately based on the latest authoritative facts."
                ),
                network_mode="none",
                disable_native_tools=True,
                disable_web_tools=True,
            )
            try:
                # Feed incremental context turns (ingestion phase).
                status = "ok"
                error = None
                context_count = 0
                for ctx_msg in task.context:
                    context_count += 1
                    t = server.send_and_wait(keeper_name=keeper_name, message=ctx_msg, timeout_sec=timeout_sec)
                    if t.status != "ok":
                        status = t.status
                        error = t.error
                        break

                # Ask evaluation query turn(s).
                query_turn = None
                if status == "ok":
                    query_turn = server.send_and_wait(
                        keeper_name=keeper_name,
                        message=task.query,
                        timeout_sec=timeout_sec,
                    )
                    status = query_turn.status
                    error = query_turn.error

                reply = query_turn.reply_text if query_turn else ""
                grade = task.grade(reply) if status == "ok" else MemoryGrade.UNANSWERED
                passed = grade is MemoryGrade.MATCH

                ep = EpisodeRecord(
                    suite_id=suite_id,
                    task_id=task.task_id,
                    run_index=1,
                    harness="masc-memory-fields-librarian" if enable_librarian else "masc-memory-fields",
                    arm=arm,
                    passed=passed,
                    score=1.0 if passed else 0.0,
                    status=status,
                    duration_ms=int((time.monotonic() - started) * 1000),
                    input_tokens=query_turn.input_tokens if query_turn else None,
                    output_tokens=query_turn.output_tokens if query_turn else None,
                    cost_usd=query_turn.cost_usd if query_turn else None,
                    operation_id=query_turn.operation_id if query_turn else None,
                    masc_commit_sha=server.masc_commit_sha,
                    dataset_revision=manifest.get("dataset_revision"),
                    split_total=split_total,
                    error=error,
                    metadata={
                        **manifest_meta,
                        "memory_run_id": run_id,
                        "memory_pair_id": task.pair_id,
                        "memory_dimension": task.dimension,
                        "context_turns_count": context_count,
                        "reply_excerpt": reply[:400],
                        "memory_grade": grade.value,
                    },
                )
                append_episode(episodes_jsonl, ep)
                results.append(ep)
            finally:
                server.shutdown_keeper(keeper_name)
    return results


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--suite",
        required=True,
        choices=[
            "vending-bench",
            "yc-bench",
            "memoryagentbench",
            "longmemeval-v2",
            "ama-bench-amemgym",
            "locomo",
            "multichallenge",
        ],
    )
    parser.add_argument("--arm", required=True)
    parser.add_argument("--episodes", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, default=None)
    parser.add_argument("--days", type=int, default=30)
    parser.add_argument("--librarian", action="store_true")
    parser.add_argument("--limit", type=int, default=None)
    args = parser.parse_args()

    if args.suite == "vending-bench":
        ep = run_vending_bench(arm=args.arm, episodes_jsonl=args.episodes, days=args.days)
        print(f"[vending-bench] passed={ep.passed} score={ep.score} meta={ep.metadata}")
    else:
        if args.manifest is None:
            raise SystemExit("--manifest is required for memory suites")
        eps = run_memory_suite(
            suite_id=args.suite,
            manifest_path=args.manifest,
            arm=args.arm,
            episodes_jsonl=args.episodes,
            enable_librarian=args.librarian,
            limit=args.limit,
        )
        summary = memory_run_summary(eps)
        passed = summary["grades"][MemoryGrade.MATCH.value]
        print(f"[{args.suite}] {passed}/{len(eps)} passed")
        print(json.dumps(summary))


if __name__ == "__main__":
    main()
