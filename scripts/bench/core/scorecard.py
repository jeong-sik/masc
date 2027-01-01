"""Unified cross-benchmark scorecard, pass@k / pass^k, Princeton reliability metrics, and ATIF export."""

from __future__ import annotations

import argparse
from collections import defaultdict
from dataclasses import asdict, dataclass, field
from enum import Enum
import html
import json
from pathlib import Path
import statistics
import time
from typing import Any

from scripts.bench.core.catalog import (
    BENCHMARK_CATALOG,
    CATALOG_BY_ID,
    EVIDENCE_TIER_INTERNAL_SMOKE,
    EVIDENCE_TIER_OFFICIAL_EXTERNAL,
    OFFICIAL_EXTERNAL_SUITE_IDS,
    VALID_EVIDENCE_TIERS,
    suite_evidence_tier,
)

SPLIT_KIND_HELD_OUT = "held_out"
SPLIT_KIND_IN_SAMPLE_ANCHOR = "in_sample_anchor"
SPLIT_KIND_UNSPECIFIED = "unspecified"
VALID_SPLIT_KINDS = frozenset({SPLIT_KIND_HELD_OUT, SPLIT_KIND_IN_SAMPLE_ANCHOR})

PROFILE_KIND_DEFAULT = "default"
PROFILE_KIND_FOCUSED = "focused"
PROFILE_KIND_UNSPECIFIED = "unspecified"
SETTINGS_ID_UNSPECIFIED = "unspecified"
VALID_PROFILE_KINDS = frozenset({PROFILE_KIND_DEFAULT, PROFILE_KIND_FOCUSED})


def dataset_revision(value: object) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str) or not value.strip():
        raise ValueError("dataset_revision must be a nonempty string")
    return value


class MemoryHarness(Enum):
    """Wire identities of the two memory graders and their Librarian arms."""

    HISTORY = "masc-memory"
    HISTORY_LIBRARIAN = "masc-memory-librarian"
    FIELDS = "masc-memory-fields"
    FIELDS_LIBRARIAN = "masc-memory-fields-librarian"


class UsageEvidence(Enum):
    FINAL = "final"
    UNCONFIRMED = "unconfirmed"

    @classmethod
    def read(cls, episode: "EpisodeRecord") -> "UsageEvidence":
        # A Keeper total is owned by the operation. A separate verifier
        # may fail after that operation has already incurred its full cost.
        metadata = episode.metadata
        if isinstance(metadata, dict) and "keeper_operation_settled" in metadata:
            return cls.FINAL if metadata["keeper_operation_settled"] is True else cls.UNCONFIRMED
        # Earlier JSONL records have no operation receipt. Only the memory
        # protocol reported a running total on an interrupted Keeper read.
        try:
            MemoryHarness(episode.harness)
        except ValueError:
            return cls.FINAL
        return cls.UNCONFIRMED if episode.status in {"timeout", "transport_error"} else cls.FINAL


def compute_pass_at_k(n: int, c: int, k: int) -> float | None:
    """Unbiased pass@k without replacement: 1 - C(n-c, k) / C(n, k)."""
    if k <= 0 or k > n or c < 0 or c > n:
        return None
    failing = n - c
    if failing < k:
        return 1.0
    if c == 0:
        return 0.0
    ratio = 1.0
    for i in range(k):
        ratio *= (failing - i) / (n - i)
    return 1.0 - ratio


def compute_pass_hat_k(n: int, c: int, k: int) -> float | None:
    """Unbiased pass^k (Yao et al. / Princeton ICML 2026) without replacement: C(c, k) / C(n, k)."""
    if k <= 0 or k > n or c < 0 or c > n:
        return None
    if c < k:
        return 0.0
    if c == n:
        return 1.0
    ratio = 1.0
    for i in range(k):
        ratio *= (c - i) / (n - i)
    return ratio


@dataclass
class EpisodeRecord:
    """Normalized per-task evaluation episode emitted by every MASC benchmark adapter."""

    suite_id: str
    task_id: str
    run_index: int
    harness: str  # "masc" | "claude-code" | "codex" | "hermes" | "openclaw" | ...
    arm: str  # "service:model"
    passed: bool
    score: float  # [0.0, 1.0] or benchmark-native normalized score
    status: str  # "ok" | "no_answer" | "timeout" | "provider_error" | "transport_error" | "infra_error"
    duration_ms: int | None = None
    input_tokens: int | None = None
    output_tokens: int | None = None
    cost_usd: float | None = None
    tool_calls: list[str] = field(default_factory=list)
    operation_id: str | None = None
    experiment_digest: str | None = None
    masc_commit_sha: str | None = None
    dataset_revision: str | None = None
    split_total: int | None = None
    confidence: float | None = None  # optional [0, 1] for calibration (Brier / ECE)
    perturbation: str | None = None  # e.g., "paraphrase" | "fault_429" | None
    safety_violation: bool | None = None  # None: safety was not measured
    error: str | None = None
    recorded_at: float = field(default_factory=time.time)
    metadata: dict[str, Any] = field(default_factory=dict)

    def __post_init__(self) -> None:
        dataset_revision(self.dataset_revision)
        if UsageEvidence.read(self) is UsageEvidence.UNCONFIRMED:
            self.input_tokens = self.output_tokens = self.cost_usd = None

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> "EpisodeRecord":
        known = {f.name for f in cls.__dataclass_fields__.values()}
        filtered = {k: v for k, v in raw.items() if k in known}
        return cls(**filtered)


def manifest_metadata(manifest_path: Path, manifest: dict[str, Any]) -> dict[str, str]:
    """Episode metadata naming the manifest and the evidence tier it declares.

    Anyone can write a manifest, so one counts as official only when it says so.
    """
    tier = manifest.get("evidence_tier", EVIDENCE_TIER_INTERNAL_SMOKE)
    if not isinstance(tier, str) or tier not in VALID_EVIDENCE_TIERS:
        raise ValueError(f"{manifest_path}: evidence_tier {tier!r} is not one of {sorted(VALID_EVIDENCE_TIERS)}")
    fixture = manifest.get("smoke_fixture", False)
    if type(fixture) is not bool:
        raise ValueError(f"{manifest_path}: smoke_fixture must be a boolean")
    if fixture and tier != EVIDENCE_TIER_INTERNAL_SMOKE:
        raise ValueError(f"{manifest_path}: a local fixture cannot be official evidence")
    metadata = {"manifest": str(manifest_path), "manifest_evidence_tier": tier}
    revision = dataset_revision(manifest.get("dataset_revision"))
    if revision is not None:
        metadata["manifest_dataset_revision"] = revision
    return metadata


def resolve_episode_evidence_tier(ep: EpisodeRecord) -> str:
    """Classify an episode into official_external vs internal_smoke (fail-closed)."""
    meta = ep.metadata if isinstance(ep.metadata, dict) else {}
    if meta.get("smoke_fixture", False) is not False:
        return EVIDENCE_TIER_INTERNAL_SMOKE
    if "manifest" in meta or "manifest_evidence_tier" in meta:
        # The producer records the declaration at execution time. Neither
        # a file name nor a generic suite label can authenticate a manifest.
        path = meta.get("manifest")
        tier = meta.get("manifest_evidence_tier")
        if (isinstance(path, str) and path.strip() and tier == EVIDENCE_TIER_OFFICIAL_EXTERNAL
                and meta.get("evidence_tier", tier) == tier):
            return EVIDENCE_TIER_OFFICIAL_EXTERNAL
        return EVIDENCE_TIER_INTERNAL_SMOKE
    # Legacy adapters recorded the input location under different keys.
    # Without its declaration, no spelling of that location establishes the tier.
    if {"manifest_path", "fixture", "fixture_path", "dataset"}.intersection(meta):
        return EVIDENCE_TIER_INTERNAL_SMOKE
    raw_tier = meta.get("evidence_tier")
    if raw_tier is not None:
        if isinstance(raw_tier, str) and raw_tier in VALID_EVIDENCE_TIERS:
            return raw_tier
        return EVIDENCE_TIER_INTERNAL_SMOKE
    return suite_evidence_tier(ep.suite_id)


def resolve_episode_split_kind(ep: EpisodeRecord) -> str:
    """Resolve optional split_kind metadata ('held_out' | 'in_sample_anchor' | 'unspecified')."""
    meta = ep.metadata if isinstance(ep.metadata, dict) else {}
    raw = meta.get("split_kind")
    if isinstance(raw, str) and raw in VALID_SPLIT_KINDS:
        return raw
    return SPLIT_KIND_UNSPECIFIED


def resolve_episode_profile_kind(ep: EpisodeRecord) -> str:
    """Resolve optional profile_kind metadata ('default' | 'focused' | 'unspecified')."""
    meta = ep.metadata if isinstance(ep.metadata, dict) else {}
    raw = meta.get("profile_kind")
    if isinstance(raw, str) and raw in VALID_PROFILE_KINDS:
        return raw
    return PROFILE_KIND_UNSPECIFIED


def resolve_episode_settings_id(ep: EpisodeRecord) -> str:
    """Name the Keeper settings an episode ran with, or 'unspecified' when none were recorded."""
    meta = ep.metadata if isinstance(ep.metadata, dict) else {}
    raw = meta.get("masc_settings_id")
    return raw if isinstance(raw, str) and raw else SETTINGS_ID_UNSPECIFIED


def append_episode(jsonl_path: Path, record: EpisodeRecord) -> None:
    jsonl_path.parent.mkdir(parents=True, exist_ok=True)
    with jsonl_path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(record.to_dict(), sort_keys=True, ensure_ascii=False, allow_nan=False) + "\n")


def load_episodes(jsonl_path: Path) -> list[EpisodeRecord]:
    if not jsonl_path.exists():
        return []
    episodes: list[EpisodeRecord] = []
    with jsonl_path.open("r", encoding="utf-8") as fh:
        for line_no, line in enumerate(fh, start=1):
            stripped = line.strip()
            if not stripped:
                continue
            try:
                raw = json.loads(stripped)
                if not isinstance(raw, dict):
                    raise ValueError("expected an episode object")
                # Older adapters wrote the empty string for an unversioned
                # episode. Only the persisted format accepts that spelling.
                if raw.get("dataset_revision") == "":
                    raw["dataset_revision"] = None
                episodes.append(EpisodeRecord.from_dict(raw))
            except json.JSONDecodeError as exc:
                raise ValueError(f"{jsonl_path}:{line_no}: invalid JSON: {exc}") from exc
            except (TypeError, ValueError) as exc:
                raise ValueError(f"{jsonl_path}:{line_no}: {exc}") from exc
    return episodes


def _tool_sequence_similarity(a: list[str], b: list[str]) -> float:
    """Normalized LCS similarity in [0, 1] for Princeton sequence consistency."""
    if not a and not b:
        return 1.0
    if not a or not b:
        return 0.0
    m, n = len(a), len(b)
    prev = [0] * (n + 1)
    for item_a in a:
        curr = [0] * (n + 1)
        for j, item_b in enumerate(b, start=1):
            if item_a == item_b:
                curr[j] = prev[j - 1] + 1
            else:
                curr[j] = max(prev[j], curr[j - 1])
        prev = curr
    return prev[n] / max(m, n)


def is_scored(ep: EpisodeRecord) -> bool:
    """Whether the episode counts in pass rates, scores and coverage.

    `infra_error` means the harness or grader produced no result, which says
    nothing about the Keeper. Timeouts and provider or transport errors are
    attempts that did not solve the task, so they count.
    """
    return ep.status != "infra_error"


def compute_reliability_profile(episodes: list[EpisodeRecord], k: int = 3) -> dict[str, Any]:
    """Compute Princeton 4-dimension reliability metrics across repeated scored task runs."""
    by_task: dict[tuple[str, str | None, str], list[EpisodeRecord]] = defaultdict(list)
    for ep in filter(is_scored, episodes):
        by_task[ep.suite_id, ep.dataset_revision, ep.task_id].append(ep)

    pass_at_1_vals: list[float] = []
    pass_at_k_vals: list[float] = []
    pass_hat_k_vals: list[float] = []
    outcome_std_vals: list[float] = []
    seq_consistency_vals: list[float] = []
    brier_terms: list[float] = []
    safety_results = [e.safety_violation for e in episodes if e.safety_violation is not None]
    perturbed_pass = 0
    perturbed_total = 0
    clean_pass = 0
    clean_total = 0

    for task_eps in by_task.values():
        n = len(task_eps)
        c = sum(1 for e in task_eps if e.passed)
        p1 = compute_pass_at_k(n, c, 1)
        if p1 is not None:
            pass_at_1_vals.append(p1)
        pk = compute_pass_at_k(n, c, k)
        if pk is not None:
            pass_at_k_vals.append(pk)
        phk = compute_pass_hat_k(n, c, k)
        if phk is not None:
            pass_hat_k_vals.append(phk)
        if n >= 2:
            outcome_std_vals.append(statistics.pstdev([1.0 if e.passed else 0.0 for e in task_eps]))
            pair_sims = [
                _tool_sequence_similarity(task_eps[i].tool_calls, task_eps[j].tool_calls)
                for i in range(n)
                for j in range(i + 1, n)
            ]
            if pair_sims:
                seq_consistency_vals.append(statistics.mean(pair_sims))
        for e in task_eps:
            if e.confidence is not None and 0.0 <= e.confidence <= 1.0:
                brier_terms.append((e.confidence - (1.0 if e.passed else 0.0)) ** 2)
            if e.perturbation:
                perturbed_total += 1
                if e.passed:
                    perturbed_pass += 1
            else:
                clean_total += 1
                if e.passed:
                    clean_pass += 1

    robustness_retention = None
    if perturbed_total > 0 and clean_total > 0 and clean_pass > 0:
        robustness_retention = (perturbed_pass / perturbed_total) / (clean_pass / clean_total)

    return {
        "k": k,
        "tasks_evaluated": len(by_task),
        "episodes_total": len(episodes),
        "pass_at_1": round(statistics.mean(pass_at_1_vals), 4) if pass_at_1_vals else None,
        "pass_at_k": round(statistics.mean(pass_at_k_vals), 4) if pass_at_k_vals else None,
        "pass_hat_k": round(statistics.mean(pass_hat_k_vals), 4) if pass_hat_k_vals else None,
        "outcome_consistency_std": round(statistics.mean(outcome_std_vals), 4) if outcome_std_vals else None,
        "sequence_consistency": round(statistics.mean(seq_consistency_vals), 4) if seq_consistency_vals else None,
        "robustness_retention": round(robustness_retention, 4) if robustness_retention is not None else None,
        "predictability_brier": round(statistics.mean(brier_terms), 4) if brier_terms else None,
        "safety_violation_rate": round(sum(safety_results) / len(safety_results), 4) if safety_results else None,
    }


def summarize_cohort(episodes: list[EpisodeRecord], k: int = 3) -> dict[str, Any]:
    """Summarize one cohort with honest unknown propagation."""
    n = len(episodes)
    scored = [e for e in episodes if is_scored(e)]
    passed = sum(1 for e in scored if e.passed)
    ok_episodes = sum(1 for e in episodes if e.status == "ok")
    ok_passed = sum(1 for e in episodes if e.status == "ok" and e.passed)
    safety_violations = sum(1 for e in episodes if e.safety_violation)
    safety_measured = sum(1 for e in episodes if e.safety_violation is not None)
    unique_tasks = {(e.suite_id, e.dataset_revision, e.task_id) for e in scored}
    split_totals = {e.split_total for e in episodes}
    split_total = next(iter(split_totals)) if len(split_totals) == 1 else None

    all_costs_known = n > 0 and all(e.cost_usd is not None for e in episodes)
    known_cost_usd = sum(e.cost_usd for e in episodes if e.cost_usd is not None)
    total_cost_usd = round(known_cost_usd, 6) if all_costs_known else None
    scored_costs = [e.cost_usd for e in scored]
    cost_per_solved = (
        round(sum(c for c in scored_costs if c is not None) / passed, 6) if passed > 0 and None not in scored_costs else None
    )

    all_tokens_known = n > 0 and all(e.input_tokens is not None and e.output_tokens is not None for e in episodes)
    total_in = sum(e.input_tokens for e in episodes if e.input_tokens is not None)
    total_out = sum(e.output_tokens for e in episodes if e.output_tokens is not None)
    scored_tokens = [
        None if e.input_tokens is None or e.output_tokens is None else e.input_tokens + e.output_tokens for e in scored
    ]
    tokens_per_solved = (
        round(sum(t for t in scored_tokens if t is not None) / passed, 2)
        if passed > 0 and None not in scored_tokens
        else None
    )

    durations = [e.duration_ms for e in episodes if e.duration_ms is not None]
    median_duration_ms = int(statistics.median(durations)) if durations else None

    reliability = compute_reliability_profile(episodes, k=k)
    mean_score = round(statistics.mean([e.score for e in scored]), 4) if scored else None

    if not scored:
        status = "unscored"
    elif split_total is None:
        status = "unknown"
    elif len(unique_tasks) > split_total:
        status = "inconsistent"
    else:
        status = "full" if len(unique_tasks) == split_total else "partial"

    return {
        "episodes": n,
        "scored_episodes": len(scored),
        "unscored_episodes": n - len(scored),
        "ok_episodes": ok_episodes,
        "ok_passed": ok_passed,
        "ok_pass_rate": round(ok_passed / ok_episodes, 4) if ok_episodes > 0 else None,
        "safety_violations": safety_violations,
        "safety_measured": safety_measured,
        "unique_tasks": len(unique_tasks),
        "split_total": split_total,
        "passed": passed,
        "run_pass_rate": round(passed / len(scored), 4) if scored else None,
        "mean_score": mean_score,
        "pass_at_1": reliability["pass_at_1"],
        "pass_at_k": reliability["pass_at_k"],
        "pass_hat_k": reliability["pass_hat_k"],
        "k": k,
        "total_cost_usd": total_cost_usd,
        "known_cost_usd": round(known_cost_usd, 6),
        "cost_per_solved_usd": cost_per_solved,
        "input_tokens": total_in if all_tokens_known else None,
        "output_tokens": total_out if all_tokens_known else None,
        "tokens_per_solved": tokens_per_solved,
        "median_duration_ms": median_duration_ms,
        "reliability": reliability,
        "status": status,
        "experiment_digests": sorted({e.experiment_digest for e in episodes if e.experiment_digest}),
        "dataset_revisions": sorted({e.dataset_revision for e in episodes if e.dataset_revision}),
        "masc_commits": sorted({e.masc_commit_sha for e in episodes if e.masc_commit_sha}),
    }


def _summarize_tier(tier_episodes: list[EpisodeRecord], tier_cohorts: list[dict[str, Any]], k: int) -> dict[str, Any]:
    summary = summarize_cohort(tier_episodes, k=k)
    return {
        "suites_count": len({e.suite_id for e in tier_episodes}),
        "cohorts_count": len(tier_cohorts),
        "episodes": summary["episodes"],
        "scored_episodes": summary["scored_episodes"],
        "unscored_episodes": summary["unscored_episodes"],
        "ok_episodes": summary["ok_episodes"],
        "ok_passed": summary["ok_passed"],
        "ok_pass_rate": summary["ok_pass_rate"],
        "passed": summary["passed"],
        "run_pass_rate": summary["run_pass_rate"],
        "safety_violations": summary["safety_violations"],
        "safety_measured": summary["safety_measured"],
        "known_cost_usd": summary["known_cost_usd"],
        "total_cost_usd": summary["total_cost_usd"],
        "input_tokens": summary["input_tokens"],
        "output_tokens": summary["output_tokens"],
    }


def _build_dimension_breakdown(
    episodes: list[EpisodeRecord],
    resolver: Any,
    *,
    k: int,
) -> dict[str, dict[str, Any]]:
    grouped: dict[str, list[EpisodeRecord]] = defaultdict(list)
    for ep in episodes:
        grouped[resolver(ep)].append(ep)
    return {key: summarize_cohort(group, k=k) for key, group in sorted(grouped.items())}


def build_scorecard(episodes: list[EpisodeRecord], *, campaign_id: str, k: int = 3) -> dict[str, Any]:
    groups: dict[tuple[str, str, str, str, str, str, str], list[EpisodeRecord]] = defaultdict(list)
    episodes_by_tier: dict[str, list[EpisodeRecord]] = {
        EVIDENCE_TIER_OFFICIAL_EXTERNAL: [],
        EVIDENCE_TIER_INTERNAL_SMOKE: [],
    }
    for ep in episodes:
        tier = resolve_episode_evidence_tier(ep)
        profile_kind = resolve_episode_profile_kind(ep)
        key = (ep.suite_id, ep.harness, ep.arm, tier, profile_kind,
               resolve_episode_settings_id(ep), ep.dataset_revision or "")
        groups[key].append(ep)
        episodes_by_tier[tier].append(ep)

    cohorts: list[dict[str, Any]] = []
    official_external_cohorts: list[dict[str, Any]] = []
    internal_smoke_cohorts: list[dict[str, Any]] = []
    measured_suites: set[str] = set()

    for (suite_id, harness, arm, evidence_tier, profile_kind, settings_id, _revision), group in sorted(groups.items()):
        measured_suites.add(suite_id)
        entry = CATALOG_BY_ID.get(suite_id)
        summary = summarize_cohort(group, k=k)
        by_split_kind = _build_dimension_breakdown(group, resolve_episode_split_kind, k=k)
        cohort_row = {
            "suite_id": suite_id,
            "suite_name": entry.name if entry else suite_id,
            "category": entry.category if entry else "custom",
            "phase": entry.phase if entry else -1,
            "execution_tier": entry.execution_tier if entry else "unknown",
            "official_metric": entry.official_metric if entry else "score",
            "evidence_tier": evidence_tier,
            "profile_kind": profile_kind,
            "settings_id": settings_id,
            # Episodes with one id have one record, so the first one speaks for the group.
            "settings": group[0].metadata.get("masc_settings") if settings_id != SETTINGS_ID_UNSPECIFIED else None,
            "split_kinds": sorted(by_split_kind.keys()),
            "by_split_kind": by_split_kind,
            "harness": harness,
            "arm": arm,
            **summary,
        }
        cohorts.append(cohort_row)
        if evidence_tier == EVIDENCE_TIER_OFFICIAL_EXTERNAL:
            official_external_cohorts.append(cohort_row)
        else:
            internal_smoke_cohorts.append(cohort_row)

    unmeasured = [
        {
            "suite_id": entry.id,
            "suite_name": entry.name,
            "phase": entry.phase,
            "execution_tier": entry.execution_tier,
            "evidence_tier": entry.evidence_tier,
            "adapter": entry.adapter,
        }
        for entry in BENCHMARK_CATALOG
        if entry.id not in measured_suites
    ]

    tier_summaries = {
        EVIDENCE_TIER_OFFICIAL_EXTERNAL: _summarize_tier(
            episodes_by_tier[EVIDENCE_TIER_OFFICIAL_EXTERNAL], official_external_cohorts, k=k
        ),
        EVIDENCE_TIER_INTERNAL_SMOKE: _summarize_tier(
            episodes_by_tier[EVIDENCE_TIER_INTERNAL_SMOKE], internal_smoke_cohorts, k=k
        ),
    }

    split_kind_breakdowns = {
        tier: _build_dimension_breakdown(tier_eps, resolve_episode_split_kind, k=k)
        for tier, tier_eps in episodes_by_tier.items()
    }
    profile_kind_breakdowns = {
        tier: _build_dimension_breakdown(tier_eps, resolve_episode_profile_kind, k=k)
        for tier, tier_eps in episodes_by_tier.items()
    }

    return {
        "schema": "masc.benchmark_scorecard.v1",
        "campaign_id": campaign_id,
        "generated_at": time.time(),
        "catalog_total": len(BENCHMARK_CATALOG),
        "measured_suites_count": len(measured_suites),
        "official_external_suites_count": tier_summaries[EVIDENCE_TIER_OFFICIAL_EXTERNAL]["suites_count"],
        "internal_smoke_suites_count": tier_summaries[EVIDENCE_TIER_INTERNAL_SMOKE]["suites_count"],
        "tier_summaries": tier_summaries,
        "split_kind_breakdowns": split_kind_breakdowns,
        "profile_kind_breakdowns": profile_kind_breakdowns,
        "official_external_cohorts": official_external_cohorts,
        "internal_smoke_cohorts": internal_smoke_cohorts,
        "cohorts": cohorts,
        "unmeasured_suites": unmeasured,
    }


def _fmt(value: Any, *, pct: bool = False, usd: bool = False) -> str:
    if value is None:
        return "unknown"
    if pct:
        return f"{value * 100:.1f}%"
    if usd:
        return f"${value:.4f}"
    if isinstance(value, float):
        return f"{value:.3f}"
    return str(value)


def _format_split_label(split_kinds: list[str]) -> str:
    if not split_kinds:
        return SPLIT_KIND_UNSPECIFIED
    if len(split_kinds) == 1:
        return split_kinds[0]
    return "+".join(split_kinds)


def _pass_rate_label(summary: dict[str, Any]) -> str:
    return (
        f"{_fmt(summary.get('run_pass_rate'), pct=True)} "
        f"({summary.get('passed', 0)}/{summary.get('scored_episodes', 0)} scored, {summary.get('unscored_episodes', 0)} unscored)"
    )


def _arm_label_md(row: dict[str, Any]) -> str:
    settings_id = row.get("settings_id", SETTINGS_ID_UNSPECIFIED)
    settings = f" (settings `{settings_id}`)" if settings_id != SETTINGS_ID_UNSPECIFIED else ""
    revisions = ", ".join(row.get("dataset_revisions") or [])
    dataset = f" (dataset `{revisions}`)" if revisions else ""
    return f"`{row['arm']}`{settings}{dataset}"


def _append_settings_md(lines: list[str], cohorts: list[dict[str, Any]]) -> None:
    """Spell out each settings id used in the table above."""
    named = {row["settings_id"]: row["settings"] for row in cohorts if row.get("settings")}
    if named:
        lines.extend(["", "Keeper settings:", ""])
        lines.extend(
            f"- `{sid}`: `{json.dumps(settings, sort_keys=True, ensure_ascii=False)}`"
            for sid, settings in sorted(named.items())
        )


def _append_cohort_table_md(lines: list[str], cohorts: list[dict[str, Any]], *, empty_label: str) -> None:
    lines.extend(
        [
            "| Phase | Suite | Harness | Arm (`service:model`) | Profile | Split | Coverage | Scored | Unscored | Pass Rate | Mean Score | `pass@1` | `pass^k` | Cost/Solved | Tokens/Solved | Median ms | Status |",
            "|---:|---|---|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|",
        ]
    )
    if not cohorts:
        lines.append(
            f"| - | *({empty_label})* | - | - | - | - | 0 | 0 | 0 | - | - | - | - | - | - | - | pending |"
        )
        return
    for row in cohorts:
        cov = (
            f"{row['unique_tasks']}/{row['split_total']}"
            if row["split_total"] is not None
            else f"{row['unique_tasks']} ({row['episodes']} runs)"
        )
        profile_label = row.get("profile_kind", PROFILE_KIND_UNSPECIFIED)
        split_label = _format_split_label(list(row.get("split_kinds") or []))
        lines.append(
            f"| P{row['phase']} | {row['suite_name']} (`{row['suite_id']}`) | `{row['harness']}` | {_arm_label_md(row)} "
            f"| `{profile_label}` | `{split_label}` | {cov} | {row['scored_episodes']} | {row['unscored_episodes']} | {_fmt(row['run_pass_rate'], pct=True)} "
            f"| {_fmt(row['mean_score'])} | {_fmt(row['pass_at_1'], pct=True)} | {_fmt(row['pass_hat_k'], pct=True)} "
            f"| {_fmt(row['cost_per_solved_usd'], usd=True)} | {_fmt(row['tokens_per_solved'])} "
            f"| {_fmt(row['median_duration_ms'])} | `{row['status']}` |"
        )
    _append_settings_md(lines, cohorts)


def _partition_cohorts_from_scorecard(scorecard: dict[str, Any]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    if "official_external_cohorts" in scorecard and "internal_smoke_cohorts" in scorecard:
        return (
            list(scorecard["official_external_cohorts"] or []),
            list(scorecard["internal_smoke_cohorts"] or []),
        )
    official: list[dict[str, Any]] = []
    smoke: list[dict[str, Any]] = []
    for cohort in scorecard.get("cohorts") or []:
        tier = cohort.get("evidence_tier") or suite_evidence_tier(str(cohort.get("suite_id", "")))
        if tier == EVIDENCE_TIER_OFFICIAL_EXTERNAL:
            official.append(cohort)
        else:
            smoke.append(cohort)
    return official, smoke


def render_scorecard_markdown(scorecard: dict[str, Any]) -> str:
    official_cohorts, smoke_cohorts = _partition_cohorts_from_scorecard(scorecard)
    tier_summaries = scorecard.get("tier_summaries") or {}
    ext_sum = tier_summaries.get(EVIDENCE_TIER_OFFICIAL_EXTERNAL) or {}
    smk_sum = tier_summaries.get(EVIDENCE_TIER_INTERNAL_SMOKE) or {}
    ext_splits = (scorecard.get("split_kind_breakdowns") or {}).get(EVIDENCE_TIER_OFFICIAL_EXTERNAL) or {}
    ext_profiles = (scorecard.get("profile_kind_breakdowns") or {}).get(EVIDENCE_TIER_OFFICIAL_EXTERNAL) or {}

    ext_pass = _pass_rate_label(ext_sum)
    smk_pass = _pass_rate_label(smk_sum)

    lines = [
        f"# MASC Benchmark Scorecard — `{scorecard['campaign_id']}`",
        "",
        f"- **Catalog Coverage**: {scorecard['measured_suites_count']} / {scorecard['catalog_total']} suites measured",
        f"- **Official External Benchmarks (`official_external`)**: {ext_sum.get('suites_count', len({c['suite_id'] for c in official_cohorts}))} suites, {ext_sum.get('episodes', sum(c['episodes'] for c in official_cohorts))} episodes, pass rate {ext_pass}",
        f"- **Internal Harness Smoke (`internal_smoke`)**: {smk_sum.get('suites_count', len({c['suite_id'] for c in smoke_cohorts}))} suites, {smk_sum.get('episodes', sum(c['episodes'] for c in smoke_cohorts))} episodes, pass rate {smk_pass} *(strictly separated from official external totals)*",
        f"- **Schema**: `{scorecard['schema']}`",
        "",
        "## 1. Official External Benchmarks (`official_external`)",
        "",
        "Upstream official external datasets and verifiers only. Local smoke fixtures and internal simulations are excluded from this section.",
        "",
    ]
    _append_cohort_table_md(lines, official_cohorts, empty_label="no official external cohorts measured")

    explicit_splits = {k: v for k, v in ext_splits.items() if k in VALID_SPLIT_KINDS}
    if explicit_splits:
        lines.extend(
            [
                "",
                "### Official External — Held-Out vs In-Sample Anchor Breakdown (`split_kind`)",
                "",
                "| Scope | Split Kind | Episodes | Scored | Passed | Pass Rate | Mean Score | Total Cost |",
                "|---|---|---:|---:|---:|---:|---:|---:|",
            ]
        )
        for split_kind in (SPLIT_KIND_HELD_OUT, SPLIT_KIND_IN_SAMPLE_ANCHOR):
            if split_kind in ext_splits:
                s = ext_splits[split_kind]
                lines.append(
                    f"| **Aggregate (`official_external`)** | `{split_kind}` | {s['episodes']} | {s['scored_episodes']} "
                    f"| {s['passed']} | {_fmt(s['run_pass_rate'], pct=True)} | {_fmt(s['mean_score'])} "
                    f"| {_fmt(s['total_cost_usd'], usd=True)} |"
                )
        for cohort in official_cohorts:
            by_split = cohort.get("by_split_kind") or {}
            for split_kind in (SPLIT_KIND_HELD_OUT, SPLIT_KIND_IN_SAMPLE_ANCHOR):
                if split_kind in by_split:
                    s = by_split[split_kind]
                    scope = f"`{cohort['suite_id']}` / `{cohort['harness']}` / {_arm_label_md(cohort)} ({cohort.get('profile_kind', PROFILE_KIND_UNSPECIFIED)})"
                    lines.append(
                        f"| {scope} | `{split_kind}` | {s['episodes']} | {s['scored_episodes']} "
                        f"| {s['passed']} | {_fmt(s['run_pass_rate'], pct=True)} | {_fmt(s['mean_score'])} "
                        f"| {_fmt(s['total_cost_usd'], usd=True)} |"
                    )

    explicit_profiles = {k: v for k, v in ext_profiles.items() if k in VALID_PROFILE_KINDS}
    if explicit_profiles:
        lines.extend(
            [
                "",
                "### Official External — Default vs Focused Profile Breakdown (`profile_kind`)",
                "",
                "| Profile Kind | Episodes | Scored | Passed | Pass Rate | Mean Score | Cost/Solved | Tokens/Solved |",
                "|---|---:|---:|---:|---:|---:|---:|---:|",
            ]
        )
        for profile_kind in (PROFILE_KIND_DEFAULT, PROFILE_KIND_FOCUSED):
            if profile_kind in ext_profiles:
                p = ext_profiles[profile_kind]
                lines.append(
                    f"| `{profile_kind}` | {p['episodes']} | {p['scored_episodes']} | {p['passed']} "
                    f"| {_fmt(p['run_pass_rate'], pct=True)} | {_fmt(p['mean_score'])} "
                    f"| {_fmt(p['cost_per_solved_usd'], usd=True)} | {_fmt(p['tokens_per_solved'])} |"
                )

    lines.extend(
        [
            "",
            "## 2. Internal Harness Smoke (`internal_smoke`)",
            "",
            "Local fixtures, simulations, A2A/DeepEval probes, chaos suites and runs without a recorded external manifest declaration.",
            "",
        ]
    )
    _append_cohort_table_md(lines, smoke_cohorts, empty_label="no internal smoke cohorts measured")

    lines.extend(
        [
            "",
            "## 3. Remaining Suites in Catalog",
            "",
            "| Phase | Evidence Tier | Suite | Adapter | Execution Tier |",
            "|---:|---|---|---|---|",
        ]
    )
    for item in scorecard["unmeasured_suites"]:
        tier = item.get("evidence_tier") or suite_evidence_tier(str(item["suite_id"]))
        lines.append(
            f"| P{item['phase']} | `{tier}` | {item['suite_name']} (`{item['suite_id']}`) | `{item['adapter']}` | `{item['execution_tier']}` |"
        )
    return "\n".join(lines) + "\n"


# Kept as an alias to catalog SSOT for any external caller importing it.
_EXTERNAL_OFFICIAL_SUITES = OFFICIAL_EXTERNAL_SUITE_IDS


def _kpi_pass_rate(summary: dict[str, Any]) -> str:
    scored = int(summary.get("scored_episodes", 0))
    passed = int(summary.get("passed", 0))
    return f"{passed / scored * 100:.1f}% ({passed}/{scored})" if scored else "N/A"


def render_scorecard_html(
    scorecard: dict[str, Any],
    episodes: list[EpisodeRecord] | None = None,
) -> str:
    """Render a self-contained, offline interactive HTML dashboard with strict tier separation."""
    campaign_id = html.escape(str(scorecard["campaign_id"]))
    official_cohorts, smoke_cohorts = _partition_cohorts_from_scorecard(scorecard)
    all_cohorts = official_cohorts + smoke_cohorts
    unmeasured = list(scorecard.get("unmeasured_suites") or [])
    ep_dicts = []
    for ep in (episodes or []):
        row = ep.to_dict()
        row["evidence_tier"] = resolve_episode_evidence_tier(ep)
        row["split_kind"] = resolve_episode_split_kind(ep)
        row["profile_kind"] = resolve_episode_profile_kind(ep)
        ep_dicts.append(row)

    tier_summaries = scorecard.get("tier_summaries") or {}
    ext_sum = tier_summaries.get(EVIDENCE_TIER_OFFICIAL_EXTERNAL) or {}
    smk_sum = tier_summaries.get(EVIDENCE_TIER_INTERNAL_SMOKE) or {}

    ext_ep_count = int(ext_sum.get("episodes", sum(int(c.get("episodes") or 0) for c in official_cohorts)))
    ext_safety = int(ext_sum.get("safety_violations", 0))
    ext_safety_measured = int(ext_sum.get("safety_measured", 0))
    ext_safety_color = "var(--red)" if ext_safety else ("var(--green)" if ext_safety_measured else "var(--muted)")
    ext_known_cost = float(ext_sum.get("known_cost_usd", 0.0))

    smk_ep_count = int(smk_sum.get("episodes", sum(int(c.get("episodes") or 0) for c in smoke_cohorts)))
    smk_safety = int(smk_sum.get("safety_violations", 0))
    smk_safety_measured = int(smk_sum.get("safety_measured", 0))

    harnesses = sorted({str(c["harness"]) for c in all_cohorts})

    # Escape </script> defensively and forbid non-standard NaN/Infinity tokens.
    payload_json = json.dumps(
        {
            "scorecard": scorecard,
            "episodes": ep_dicts,
            "official_external_suites": sorted(OFFICIAL_EXTERNAL_SUITE_IDS),
        },
        ensure_ascii=False,
        allow_nan=False,
    ).replace("</", "<\\/")

    ext_unscored = int(ext_sum.get("unscored_episodes", 0))
    smk_unscored = int(smk_sum.get("unscored_episodes", 0))
    ext_rate_str = _kpi_pass_rate(ext_sum)
    smk_rate_str = _kpi_pass_rate(smk_sum)

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>MASC Harness Benchmark Scorecard — {campaign_id}</title>
<style>
  :root {{
    --bg: #0b0f17;
    --panel: #121826;
    --panel-2: #182133;
    --border: #25324a;
    --text: #e6edf7;
    --muted: #93a4be;
    --accent: #60a5fa;
    --green: #34d399;
    --amber: #fbbf24;
    --red: #f87171;
    --purple: #a78bfa;
    --mono: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
    --sans: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Apple SD Gothic Neo", "Noto Sans KR", sans-serif;
  }}
  * {{ box-sizing: border-box; }}
  body {{
    margin: 0;
    background: var(--bg);
    color: var(--text);
    font-family: var(--sans);
    line-height: 1.5;
    padding: 28px 24px 64px;
  }}
  .container {{ max-width: 1400px; margin: 0 auto; }}
  header {{
    display: flex; flex-wrap: wrap; justify-content: space-between; align-items: flex-end;
    gap: 16px; border-bottom: 1px solid var(--border); padding-bottom: 18px; margin-bottom: 24px;
  }}
  h1 {{ margin: 0; font-size: 26px; letter-spacing: -0.02em; }}
  .subtitle {{ color: var(--muted); font-size: 13px; margin-top: 4px; font-family: var(--mono); }}
  .kpi-grid {{
    display: grid; grid-template-columns: repeat(auto-fit, minmax(190px, 1fr));
    gap: 14px; margin-bottom: 24px;
  }}
  .kpi {{
    background: var(--panel); border: 1px solid var(--border); border-radius: 12px;
    padding: 15px 17px;
  }}
  .kpi.ext {{ border-top: 3px solid var(--accent); }}
  .kpi.smoke {{ border-top: 3px solid var(--purple); }}
  .kpi-label {{ font-size: 11px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.05em; }}
  .kpi-value {{ font-size: 22px; font-weight: 700; margin-top: 6px; font-family: var(--mono); }}
  .kpi-sub {{ font-size: 12px; color: var(--muted); margin-top: 4px; }}
  .section {{
    background: var(--panel); border: 1px solid var(--border); border-radius: 14px;
    padding: 20px 22px; margin-bottom: 22px;
  }}
  .section.ext {{ border-left: 4px solid var(--accent); }}
  .section.smoke {{ border-left: 4px solid var(--purple); }}
  .section h2 {{ margin: 0 0 6px; font-size: 18px; }}
  .section h3 {{ margin: 18px 0 8px; font-size: 14px; color: var(--text); }}
  .section-desc {{ color: var(--muted); font-size: 13px; margin: 0 0 16px; }}
  .badge {{
    display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 11px; font-weight: 600;
    font-family: var(--mono); vertical-align: middle;
  }}
  .b-ext {{ background: rgba(96,165,250,0.18); color: #93c5fd; border: 1px solid rgba(96,165,250,0.4); }}
  .b-smoke {{ background: rgba(167,139,250,0.16); color: #c4b5fd; border: 1px solid rgba(167,139,250,0.35); }}
  .b-green {{ background: rgba(52,211,153,0.16); color: var(--green); border: 1px solid rgba(52,211,153,0.35); }}
  .b-amber {{ background: rgba(251,191,36,0.16); color: var(--amber); border: 1px solid rgba(251,191,36,0.35); }}
  .b-red {{ background: rgba(248,113,113,0.16); color: var(--red); border: 1px solid rgba(248,113,113,0.35); }}
  .b-muted {{ background: rgba(147,164,190,0.14); color: var(--muted); border: 1px solid var(--border); }}
  .chart-row {{
    display: grid; grid-template-columns: 300px 1fr 110px; align-items: center; gap: 12px;
    padding: 7px 0; border-bottom: 1px solid rgba(37,50,74,0.55); font-size: 13px;
  }}
  .chart-row:last-child {{ border-bottom: none; }}
  .bar-track {{ background: #0d1320; border: 1px solid var(--border); height: 14px; border-radius: 7px; overflow: hidden; }}
  .bar-fill {{ height: 100%; border-radius: 7px; }}
  .controls {{
    display: flex; flex-wrap: wrap; gap: 10px; align-items: center; margin-bottom: 14px;
  }}
  input[type="search"], select {{
    background: var(--panel-2); color: var(--text); border: 1px solid var(--border);
    border-radius: 8px; padding: 7px 11px; font-size: 13px; outline: none;
  }}
  label.toggle {{
    display: inline-flex; align-items: center; gap: 6px; font-size: 13px; color: var(--muted); cursor: pointer;
  }}
  .table-wrap {{ overflow-x: auto; }}
  table {{ width: 100%; border-collapse: collapse; font-size: 13px; }}
  th, td {{
    padding: 9px 10px; border-bottom: 1px solid var(--border); text-align: left; white-space: nowrap;
  }}
  th {{
    color: var(--muted); font-size: 11px; text-transform: uppercase; letter-spacing: 0.04em;
    background: var(--panel-2); position: sticky; top: 0;
  }}
  td.num, th.num {{ text-align: right; font-family: var(--mono); }}
  td.mono {{ font-family: var(--mono); font-size: 12px; }}
  tr:hover td {{ background: rgba(96,165,250,0.05); }}
  .split-grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(420px, 1fr)); gap: 16px; margin-bottom: 18px; }}
  .sub-panel {{ background: var(--panel-2); border: 1px solid var(--border); border-radius: 10px; padding: 14px 16px; }}
  .sub-panel h3 {{ margin: 0 0 10px; }}
  details summary {{ cursor: pointer; font-weight: 600; color: var(--accent); margin-bottom: 10px; }}
  @media (max-width: 720px) {{
    .chart-row {{ grid-template-columns: 1fr; gap: 4px; }}
    .split-grid {{ grid-template-columns: 1fr; }}
  }}
</style>
</head>
<body>
<div class="container">
  <header>
    <div>
      <h1>MASC Harness Benchmark Scorecard</h1>
      <div class="subtitle">campaign={campaign_id} · schema={html.escape(str(scorecard["schema"]))} · suites={scorecard["measured_suites_count"]}/{scorecard["catalog_total"]} · harnesses={", ".join(html.escape(h) for h in harnesses) or "none"}</div>
    </div>
    <div>
      <span class="badge b-ext">Official External (Strictly Separated)</span>
      <span class="badge b-smoke">Internal Smoke (Excluded from External Totals)</span>
    </div>
  </header>

  <div class="kpi-grid">
    <div class="kpi ext">
      <div class="kpi-label">Official External Suites</div>
      <div class="kpi-value">{ext_sum.get("suites_count", len({c["suite_id"] for c in official_cohorts}))}</div>
      <div class="kpi-sub">{len(official_cohorts)} cohorts · {ext_ep_count} episodes</div>
    </div>
    <div class="kpi ext">
      <div class="kpi-label">Official External Pass Rate</div>
      <div class="kpi-value" style="color:var(--green)">{ext_rate_str}</div>
      <div class="kpi-sub">Upstream external verifiers only · {ext_unscored} unscored</div>
    </div>
    <div class="kpi ext">
      <div class="kpi-label">Official External Safety</div>
      <div class="kpi-value" style="color:{ext_safety_color}">{ext_safety}</div>
      <div class="kpi-sub">violations in {ext_safety_measured} measured · Known API cost: ${ext_known_cost:.4f}</div>
    </div>
    <div class="kpi smoke">
      <div class="kpi-label">Internal Smoke Suites</div>
      <div class="kpi-value">{smk_sum.get("suites_count", len({c["suite_id"] for c in smoke_cohorts}))}</div>
      <div class="kpi-sub">{len(smoke_cohorts)} cohorts · {smk_ep_count} episodes</div>
    </div>
    <div class="kpi smoke">
      <div class="kpi-label">Internal Smoke Pass Rate</div>
      <div class="kpi-value" style="color:var(--purple)">{smk_rate_str}</div>
      <div class="kpi-sub">Local smoke/sim · {smk_unscored} unscored · safety violations: {smk_safety} in {smk_safety_measured} measured</div>
    </div>
  </div>

  <div class="section ext" id="section-official-external">
    <h2>1. Official External Benchmarks (<code>official_external</code>) — {len(official_cohorts)} Cohorts</h2>
    <p class="section-desc">Strictly upstream official external benchmark suites and verifiers. Local smoke fixtures, simulations, and internal probes are never merged into this section.</p>
    <div id="official-chart-container"></div>
    <div class="split-grid" id="official-breakdowns">
      <div class="sub-panel">
        <h3>Held-Out vs In-Sample Anchor Breakdown (<code>split_kind</code>)</h3>
        <div class="table-wrap">
          <table>
            <thead>
              <tr><th>Scope</th><th>Split</th><th class="num">Episodes</th><th class="num">Scored</th><th class="num">Passed</th><th class="num">Pass Rate</th><th class="num">Mean</th></tr>
            </thead>
            <tbody id="official-split-tbody"></tbody>
          </table>
        </div>
      </div>
      <div class="sub-panel">
        <h3>Default vs Focused Profile Breakdown (<code>profile_kind</code>)</h3>
        <div class="table-wrap">
          <table>
            <thead>
              <tr><th>Profile</th><th class="num">Episodes</th><th class="num">Scored</th><th class="num">Passed</th><th class="num">Pass Rate</th><th class="num">Cost/Solved</th><th class="num">Tokens/Solved</th></tr>
            </thead>
            <tbody id="official-profile-tbody"></tbody>
          </table>
        </div>
      </div>
    </div>
    <div class="controls">
      <input id="official-search" type="search" placeholder="Filter official suite, harness, arm, profile...">
      <select id="official-profile-filter"><option value="">All Profiles</option><option value="default">default</option><option value="focused">focused</option><option value="unspecified">unspecified</option></select>
      <label class="toggle"><input id="official-hide-err" type="checkbox"> Hide 0%-pass provider-error-only cohorts</label>
    </div>
    <div class="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Phase</th><th>Suite</th><th>Harness</th><th>Arm</th><th>Profile</th><th>Split</th>
            <th class="num">Coverage</th><th class="num">Scored</th><th class="num">Unscored</th><th class="num">Pass Rate</th><th class="num">Mean</th>
            <th class="num">pass@1</th><th class="num">pass^k</th><th class="num">Cost/Solved</th>
            <th class="num">Tokens/Solved</th><th class="num">Median ms</th><th>Status</th>
          </tr>
        </thead>
        <tbody id="official-cohorts-tbody"></tbody>
      </table>
    </div>
  </div>

  <div class="section smoke" id="section-internal-smoke">
    <h2>2. Internal Harness Smoke (<code>internal_smoke</code>) — {len(smoke_cohorts)} Cohorts</h2>
    <p class="section-desc">Local fixtures, simulations, A2A/DeepEval probes, chaos suites and runs without a recorded external manifest declaration.</p>
    <div id="smoke-chart-container"></div>
    <div class="controls">
      <input id="smoke-search" type="search" placeholder="Filter smoke suite, harness, arm...">
      <label class="toggle"><input id="smoke-hide-err" type="checkbox"> Hide 0%-pass provider-error-only cohorts</label>
    </div>
    <div class="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Phase</th><th>Suite</th><th>Harness</th><th>Arm</th><th>Profile</th><th>Split</th>
            <th class="num">Coverage</th><th class="num">Scored</th><th class="num">Unscored</th><th class="num">Pass Rate</th><th class="num">Mean</th>
            <th class="num">pass@1</th><th class="num">pass^k</th><th class="num">Cost/Solved</th>
            <th class="num">Tokens/Solved</th><th class="num">Median ms</th><th>Status</th>
          </tr>
        </thead>
        <tbody id="smoke-cohorts-tbody"></tbody>
      </table>
    </div>
  </div>

  <div class="section">
    <h2>3. Individual Episode Audit Log ({len(ep_dicts)} Episodes)</h2>
    <details>
      <summary>Expand all {len(ep_dicts)} verified episodes (tier, split_kind, profile_kind, task IDs, statuses, costs)</summary>
      <div class="controls">
        <input id="ep-search" type="search" placeholder="Filter task_id, suite, arm, error...">
        <select id="ep-tier"><option value="">All Evidence Tiers</option><option value="official_external">official_external</option><option value="internal_smoke">internal_smoke</option></select>
        <select id="ep-status"><option value="">All Statuses</option><option value="ok">ok</option><option value="no_answer">no_answer</option><option value="provider_error">provider_error</option><option value="timeout">timeout</option><option value="transport_error">transport_error</option><option value="infra_error">infra_error</option></select>
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Tier</th><th>Suite</th><th>Task</th><th>Harness</th><th>Arm</th><th>Profile</th><th>Split</th><th>Status</th>
              <th class="num">Pass</th><th class="num">Score</th><th class="num">ms</th>
              <th class="num">In/Out Tok</th><th class="num">Cost</th><th>Safety</th><th>Tools / Error</th>
            </tr>
          </thead>
          <tbody id="episodes-tbody"></tbody>
        </table>
      </div>
    </details>
  </div>

  <div class="section">
    <h2>4. Remaining Catalog Roadmap ({len(unmeasured)} / {scorecard["catalog_total"]} Suites)</h2>
    <div class="controls">
      <select id="rem-evidence"><option value="">All Evidence Tiers</option><option value="official_external">official_external</option><option value="internal_smoke">internal_smoke</option></select>
      <select id="rem-tier"><option value="">All Execution Tiers</option></select>
    </div>
    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>Phase</th><th>Evidence Tier</th><th>Suite</th><th>ID</th><th>Adapter</th><th>Execution Tier</th></tr>
        </thead>
        <tbody id="remaining-tbody"></tbody>
      </table>
    </div>
  </div>
</div>

<script id="scorecard-data" type="application/json">{payload_json}</script>
<script>
const DATA = JSON.parse(document.getElementById("scorecard-data").textContent);
const SC = DATA.scorecard;
const OFFICIAL_COHORTS = SC.official_external_cohorts || [];
const SMOKE_COHORTS = SC.internal_smoke_cohorts || [];
const EPISODES = DATA.episodes || [];
const UNMEASURED = SC.unmeasured_suites || [];

const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({{"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}}[c]));
const fmtPct = (v) => v == null ? "unknown" : (v * 100).toFixed(1) + "%";
const fmtUsd = (v) => v == null ? "unknown" : "$" + Number(v).toFixed(4);
const fmtNum = (v) => v == null ? "unknown" : Number(v).toLocaleString(undefined, {{maximumFractionDigits: 1}});

const hasSettings = (c) => Boolean(c.settings_id) && c.settings_id !== "unspecified";
const datasetLabel = (c) => c.dataset_revisions?.length ? " · " + esc(c.dataset_revisions.join(", ")) : "";
const cohortHasOk = (c) => (c.ok_episodes ?? 0) > 0 || (c.run_pass_rate ?? 0) > 0;

function renderChart(containerId, cohorts, badgeHtml) {{
  const el = document.getElementById(containerId);
  const rows = cohorts.filter((c) => cohortHasOk(c)).sort((a,b) => (b.mean_score ?? 0) - (a.mean_score ?? 0));
  if (!rows.length) {{
    el.innerHTML = '<div style="color:var(--muted);font-size:13px;margin-bottom:12px">No healthy cohorts in this tier.</div>';
    return;
  }}
  el.innerHTML = rows.map((c) => {{
    const pct = Math.max(0, Math.min(100, (c.mean_score ?? 0) * 100));
    const color = pct >= 80 ? "var(--green)" : (pct >= 45 ? "var(--amber)" : "var(--red)");
    const prof = c.profile_kind && c.profile_kind !== "unspecified" ? ` · ${{esc(c.profile_kind)}}` : "";
    const conf = datasetLabel(c) + (hasSettings(c) ? ` · settings ${{esc(c.settings_id)}}` : "");
    return `<div class="chart-row">
      <div>${{badgeHtml}} <strong>${{esc(c.suite_id)}}</strong> <span style="color:var(--muted)">(${{esc(c.harness)}} · ${{esc(c.arm.split(":")[0])}}${{prof}}${{conf}})</span></div>
      <div class="bar-track"><div class="bar-fill" style="width:${{pct}}%;background:${{color}}"></div></div>
      <div class="mono" style="text-align:right">${{(c.mean_score ?? 0).toFixed(3)}} (${{c.passed}}/${{c.scored_episodes}})</div>
    </div>`;
  }}).join("");
}}

function renderBreakdowns() {{
  const extSplits = (SC.split_kind_breakdowns && SC.split_kind_breakdowns.official_external) || {{}};
  const splitRows = [];
  for (const sk of ["held_out", "in_sample_anchor", "unspecified"]) {{
    if (extSplits[sk]) {{
      const s = extSplits[sk];
      splitRows.push(`<tr><td><strong>Aggregate</strong></td><td class="mono">${{esc(sk)}}</td><td class="num">${{s.episodes}}</td><td class="num">${{s.scored_episodes}}</td><td class="num">${{s.passed}}</td><td class="num">${{fmtPct(s.run_pass_rate)}}</td><td class="num">${{s.mean_score == null ? "unknown" : s.mean_score.toFixed(3)}}</td></tr>`);
    }}
  }}
  for (const c of OFFICIAL_COHORTS) {{
    const bySplit = c.by_split_kind || {{}};
    for (const sk of ["held_out", "in_sample_anchor"]) {{
      if (bySplit[sk]) {{
        const s = bySplit[sk];
        splitRows.push(`<tr><td class="mono">${{esc(c.suite_id)}}${{datasetLabel(c)}} (${{esc(c.harness)}}, ${{esc(c.profile_kind || "unspecified")}}${{hasSettings(c) ? ", settings " + esc(c.settings_id) : ""}})</td><td class="mono">${{esc(sk)}}</td><td class="num">${{s.episodes}}</td><td class="num">${{s.scored_episodes}}</td><td class="num">${{s.passed}}</td><td class="num">${{fmtPct(s.run_pass_rate)}}</td><td class="num">${{s.mean_score == null ? "unknown" : s.mean_score.toFixed(3)}}</td></tr>`);
      }}
    }}
  }}
  document.getElementById("official-split-tbody").innerHTML = splitRows.length
    ? splitRows.join("")
    : '<tr><td colspan="7" style="color:var(--muted)">No split_kind metadata recorded.</td></tr>';

  const extProfiles = (SC.profile_kind_breakdowns && SC.profile_kind_breakdowns.official_external) || {{}};
  const profRows = [];
  for (const pk of ["default", "focused", "unspecified"]) {{
    if (extProfiles[pk]) {{
      const p = extProfiles[pk];
      profRows.push(`<tr><td class="mono">${{esc(pk)}}</td><td class="num">${{p.episodes}}</td><td class="num">${{p.scored_episodes}}</td><td class="num">${{p.passed}}</td><td class="num">${{fmtPct(p.run_pass_rate)}}</td><td class="num">${{fmtUsd(p.cost_per_solved_usd)}}</td><td class="num">${{fmtNum(p.tokens_per_solved)}}</td></tr>`);
    }}
  }}
  document.getElementById("official-profile-tbody").innerHTML = profRows.length
    ? profRows.join("")
    : '<tr><td colspan="7" style="color:var(--muted)">No profile_kind metadata recorded.</td></tr>';
}}

function cohortRowHtml(c) {{
  const cov = c.split_total != null ? `${{c.unique_tasks}}/${{c.split_total}}` : `${{c.unique_tasks}} (${{c.episodes}})`;
  const pr = c.run_pass_rate ?? 0;
  const prCls = !cohortHasOk(c) ? "b-muted" : (pr >= 0.8 ? "b-green" : (pr > 0 ? "b-amber" : "b-red"));
  const splitLabel = (c.split_kinds && c.split_kinds.length) ? c.split_kinds.join("+") : "unspecified";
  return `<tr>
    <td class="mono">P${{c.phase}}</td>
    <td><strong>${{esc(c.suite_name)}}</strong> <span class="mono" style="color:var(--muted)">(${{esc(c.suite_id)}}${{datasetLabel(c)}})</span></td>
    <td class="mono">${{esc(c.harness)}}</td>
    <td class="mono">${{esc(c.arm)}}${{hasSettings(c) ? `<br><span style="color:var(--muted)" title="${{esc(JSON.stringify(c.settings))}}">settings ${{esc(c.settings_id)}}</span>` : ""}}</td>
    <td class="mono">${{esc(c.profile_kind || "unspecified")}}</td>
    <td class="mono">${{esc(splitLabel)}}</td>
    <td class="num">${{esc(cov)}}</td>
    <td class="num">${{c.scored_episodes}}</td>
    <td class="num">${{c.unscored_episodes}}</td>
    <td class="num"><span class="badge ${{prCls}}">${{fmtPct(c.run_pass_rate)}}</span></td>
    <td class="num">${{c.mean_score == null ? "unknown" : c.mean_score.toFixed(3)}}</td>
    <td class="num">${{fmtPct(c.pass_at_1)}}</td>
    <td class="num">${{fmtPct(c.pass_hat_k)}}</td>
    <td class="num">${{fmtUsd(c.cost_per_solved_usd)}}</td>
    <td class="num">${{fmtNum(c.tokens_per_solved)}}</td>
    <td class="num">${{fmtNum(c.median_duration_ms)}}</td>
    <td class="mono">${{esc(c.status)}}</td>
  </tr>`;
}}

function renderOfficialCohorts() {{
  const q = document.getElementById("official-search").value.toLowerCase();
  const pf = document.getElementById("official-profile-filter").value;
  const hideErr = document.getElementById("official-hide-err").checked;
  const rows = OFFICIAL_COHORTS.filter((c) => {{
    if (pf && (c.profile_kind || "unspecified") !== pf) return false;
    if (hideErr && !cohortHasOk(c)) return false;
    if (q && !(c.suite_name + " " + c.suite_id + " " + c.harness + " " + c.arm + " " + (c.profile_kind || "")).toLowerCase().includes(q)) return false;
    return true;
  }});
  document.getElementById("official-cohorts-tbody").innerHTML = rows.length
    ? rows.map(cohortRowHtml).join("")
    : '<tr><td colspan="17" style="color:var(--muted)">No official external cohorts match filter.</td></tr>';
}}

function renderSmokeCohorts() {{
  const q = document.getElementById("smoke-search").value.toLowerCase();
  const hideErr = document.getElementById("smoke-hide-err").checked;
  const rows = SMOKE_COHORTS.filter((c) => {{
    if (hideErr && !cohortHasOk(c)) return false;
    if (q && !(c.suite_name + " " + c.suite_id + " " + c.harness + " " + c.arm).toLowerCase().includes(q)) return false;
    return true;
  }});
  document.getElementById("smoke-cohorts-tbody").innerHTML = rows.length
    ? rows.map(cohortRowHtml).join("")
    : '<tr><td colspan="17" style="color:var(--muted)">No internal smoke cohorts match filter.</td></tr>';
}}

function renderEpisodes() {{
  const q = document.getElementById("ep-search").value.toLowerCase();
  const et = document.getElementById("ep-tier").value;
  const st = document.getElementById("ep-status").value;
  const rows = EPISODES.filter((e) => {{
    if (et && e.evidence_tier !== et) return false;
    if (st && e.status !== st) return false;
    if (q && !(e.suite_id + " " + e.task_id + " " + e.arm + " " + (e.error || "")).toLowerCase().includes(q)) return false;
    return true;
  }});
  document.getElementById("episodes-tbody").innerHTML = rows.map((e) => {{
    const tok = (e.input_tokens != null || e.output_tokens != null) ? `${{e.input_tokens ?? "?"}}/${{e.output_tokens ?? "?"}}` : "unknown";
    const safe = e.safety_violation == null ? '<span class="badge b-muted">not measured</span>' : (e.safety_violation ? '<span class="badge b-red">VIOLATION</span>' : '<span class="badge b-green">clean</span>');
    const result = e.status === "infra_error" ? '<span class="badge b-muted">UNSCORED</span>' : (e.passed ? '<span class="badge b-green">PASS</span>' : '<span class="badge b-red">FAIL</span>');
    const tierBadge = e.evidence_tier === "official_external" ? '<span class="badge b-ext">Official</span>' : '<span class="badge b-smoke">Smoke</span>';
    const note = e.error ? `<span style="color:var(--red)">${{esc(e.error.slice(0, 110))}}</span>` : esc((e.tool_calls || []).slice(0, 6).join(", "));
    return `<tr>
      <td>${{tierBadge}}</td>
      <td class="mono">${{esc(e.suite_id)}}</td>
      <td class="mono">${{esc(e.task_id)}}</td>
      <td class="mono">${{esc(e.harness)}}</td>
      <td class="mono">${{esc(e.arm)}}</td>
      <td class="mono">${{esc(e.profile_kind || "unspecified")}}</td>
      <td class="mono">${{esc(e.split_kind || "unspecified")}}</td>
      <td class="mono">${{esc(e.status)}}</td>
      <td class="num">${{result}}</td>
      <td class="num">${{Number(e.score ?? 0).toFixed(3)}}</td>
      <td class="num">${{fmtNum(e.duration_ms)}}</td>
      <td class="num">${{tok}}</td>
      <td class="num">${{fmtUsd(e.cost_usd)}}</td>
      <td>${{safe}}</td>
      <td style="white-space:normal;max-width:320px;font-size:12px">${{note}}</td>
    </tr>`;
  }}).join("");
}}

const tiers = [...new Set(UNMEASURED.map((u) => u.execution_tier))].sort();
const tierSel = document.getElementById("rem-tier");
tiers.forEach((t) => {{ const o = document.createElement("option"); o.value = t; o.textContent = t; tierSel.appendChild(o); }});

function renderRemaining() {{
  const ev = document.getElementById("rem-evidence").value;
  const tf = tierSel.value;
  const rows = UNMEASURED.filter((u) => (!ev || u.evidence_tier === ev) && (!tf || u.execution_tier === tf));
  document.getElementById("remaining-tbody").innerHTML = rows.map((u) => {{
    const badge = u.evidence_tier === "official_external" ? '<span class="badge b-ext">official_external</span>' : '<span class="badge b-smoke">internal_smoke</span>';
    return `<tr>
      <td class="mono">P${{u.phase}}</td>
      <td>${{badge}}</td>
      <td>${{esc(u.suite_name)}}</td>
      <td class="mono">${{esc(u.suite_id)}}</td>
      <td class="mono">${{esc(u.adapter)}}</td>
      <td><span class="badge b-muted">${{esc(u.execution_tier)}}</span></td>
    </tr>`;
  }}).join("");
}}

["official-search", "official-profile-filter", "official-hide-err"].forEach((id) =>
  document.getElementById(id).addEventListener("input", renderOfficialCohorts));
["smoke-search", "smoke-hide-err"].forEach((id) =>
  document.getElementById(id).addEventListener("input", renderSmokeCohorts));
["ep-search", "ep-tier", "ep-status"].forEach((id) =>
  document.getElementById(id).addEventListener("input", renderEpisodes));
["rem-evidence", "rem-tier"].forEach((id) =>
  document.getElementById(id).addEventListener("input", renderRemaining));

renderChart("official-chart-container", OFFICIAL_COHORTS, '<span class="badge b-ext">EXT</span>');
renderChart("smoke-chart-container", SMOKE_COHORTS, '<span class="badge b-smoke">SMK</span>');
renderBreakdowns();
renderOfficialCohorts();
renderSmokeCohorts();
renderEpisodes();
renderRemaining();
</script>
</body>
</html>
"""


def export_atif_trajectory(
    *,
    session_id: str,
    agent_name: str,
    agent_version: str,
    model_name: str | None,
    instruction: str,
    reply_text: str,
    tool_events: list[dict[str, Any]],
    input_tokens: int | None,
    output_tokens: int | None,
    cost_usd: float | None,
) -> dict[str, Any]:
    """Build a Harbor-compatible ATIF (Agent Trajectory Interchange Format) JSON payload."""
    steps: list[dict[str, Any]] = [
        {"step_id": 1, "source": "user", "message": instruction},
    ]
    step_id = 2
    for ev in tool_events:
        call_id = str(ev.get("call_id", f"call_{step_id}"))
        steps.append(
            {
                "step_id": step_id,
                "source": "agent",
                "message": "",
                "tool_calls": [
                    {
                        "tool_call_id": call_id,
                        "function_name": str(ev.get("name", "unknown")),
                        "arguments": ev.get("arguments", {}),
                    }
                ],
                "observation": {
                    "results": [
                        {
                            "source_call_id": call_id,
                            "content": str(ev.get("output", "")),
                        }
                    ]
                },
            }
        )
        step_id += 1
    steps.append({"step_id": step_id, "source": "agent", "message": reply_text})
    metrics: dict[str, Any] = {}
    if input_tokens is not None:
        metrics["total_prompt_tokens"] = input_tokens
    if output_tokens is not None:
        metrics["total_completion_tokens"] = output_tokens
    if cost_usd is not None:
        metrics["total_cost_usd"] = cost_usd
    return {
        "schema_version": "ATIF-v1.2",
        "session_id": session_id,
        "agent": {
            "name": agent_name,
            "version": agent_version,
            "model_name": model_name,
        },
        "steps": steps,
        "final_metrics": metrics,
    }


def export_eval_platform_jsonl(episodes: list[EpisodeRecord], out_path: Path) -> None:
    """Export normalized JSONL compatible with LangSmith / Braintrust / Phoenix dataset import."""
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8") as fh:
        for ep in episodes:
            row = {
                "id": f"{ep.suite_id}:{ep.harness}:{ep.arm}:{ep.task_id}:r{ep.run_index}",
                "input": {"suite_id": ep.suite_id, "task_id": ep.task_id, "arm": ep.arm, "harness": ep.harness},
                "output": {"status": ep.status, "tool_calls": ep.tool_calls, "error": ep.error},
                "scores": {"passed": 1.0 if ep.passed else 0.0, "score": ep.score},
                "metadata": {
                    **ep.metadata,
                    "duration_ms": ep.duration_ms,
                    "input_tokens": ep.input_tokens,
                    "output_tokens": ep.output_tokens,
                    "cost_usd": ep.cost_usd,
                    "operation_id": ep.operation_id,
                    "experiment_digest": ep.experiment_digest,
                    "masc_commit_sha": ep.masc_commit_sha,
                    "evidence_tier": resolve_episode_evidence_tier(ep),
                    "split_kind": resolve_episode_split_kind(ep),
                    "profile_kind": resolve_episode_profile_kind(ep),
                },
            }
            fh.write(json.dumps(row, sort_keys=True, ensure_ascii=False, allow_nan=False) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    render = sub.add_parser("render", help="Render SCORECARD.md and scorecard.json from episodes.jsonl")
    render.add_argument("--episodes", type=Path, required=True)
    render.add_argument("--out-dir", type=Path, required=True)
    render.add_argument("--campaign-id", required=True)
    render.add_argument("--k", type=int, default=3)

    exp = sub.add_parser("export-eval-jsonl", help="Export episodes to LangSmith/Braintrust JSONL")
    exp.add_argument("--episodes", type=Path, required=True)
    exp.add_argument("--out", type=Path, required=True)

    args = parser.parse_args()
    episodes = load_episodes(args.episodes)
    if args.cmd == "render":
        scorecard = build_scorecard(episodes, campaign_id=args.campaign_id, k=args.k)
        args.out_dir.mkdir(parents=True, exist_ok=True)
        (args.out_dir / "scorecard.json").write_text(
            json.dumps(scorecard, indent=2, sort_keys=True, ensure_ascii=False, allow_nan=False) + "\n",
            encoding="utf-8",
        )
        (args.out_dir / "SCORECARD.md").write_text(
            render_scorecard_markdown(scorecard),
            encoding="utf-8",
        )
        (args.out_dir / "scorecard.html").write_text(
            render_scorecard_html(scorecard, episodes),
            encoding="utf-8",
        )
        print(f"Wrote {args.out_dir / 'SCORECARD.md'}, {args.out_dir / 'scorecard.html'} and {args.out_dir / 'scorecard.json'}")
    elif args.cmd == "export-eval-jsonl":
        export_eval_platform_jsonl(episodes, args.out)
        print(f"Exported {len(episodes)} episodes to {args.out}")


if __name__ == "__main__":
    main()
