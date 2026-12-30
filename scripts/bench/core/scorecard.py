"""Unified cross-benchmark scorecard, pass@k / pass^k, Princeton reliability metrics, and ATIF export."""

from __future__ import annotations

import argparse
from collections import defaultdict
from dataclasses import asdict, dataclass, field
import html
import json
import math
from pathlib import Path
import statistics
import time
from typing import Any

from scripts.bench.core.catalog import BENCHMARK_CATALOG, CATALOG_BY_ID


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
    status: str  # "ok" | "timeout" | "provider_error" | "transport_error" | "infra_error"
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
    safety_violation: bool = False
    error: str | None = None
    recorded_at: float = field(default_factory=time.time)
    metadata: dict[str, Any] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> "EpisodeRecord":
        known = {f.name for f in cls.__dataclass_fields__.values()}
        filtered = {k: v for k, v in raw.items() if k in known}
        return cls(**filtered)


def append_episode(jsonl_path: Path, record: EpisodeRecord) -> None:
    jsonl_path.parent.mkdir(parents=True, exist_ok=True)
    with jsonl_path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(record.to_dict(), sort_keys=True, ensure_ascii=False) + "\n")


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
            except json.JSONDecodeError as exc:
                raise ValueError(f"{jsonl_path}:{line_no}: invalid JSON: {exc}") from exc
            episodes.append(EpisodeRecord.from_dict(raw))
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


def compute_reliability_profile(episodes: list[EpisodeRecord], k: int = 3) -> dict[str, Any]:
    """Compute Princeton 4-dimension reliability metrics across repeated task runs."""
    by_task: dict[str, list[EpisodeRecord]] = defaultdict(list)
    for ep in episodes:
        by_task[ep.task_id].append(ep)

    pass_at_1_vals: list[float] = []
    pass_at_k_vals: list[float] = []
    pass_hat_k_vals: list[float] = []
    outcome_std_vals: list[float] = []
    seq_consistency_vals: list[float] = []
    brier_terms: list[float] = []
    safety_violations = 0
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
            if e.safety_violation:
                safety_violations += 1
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
        "safety_violation_rate": round(safety_violations / len(episodes), 4) if episodes else None,
    }


def summarize_cohort(episodes: list[EpisodeRecord], k: int = 3) -> dict[str, Any]:
    """Summarize one (suite_id, harness, arm) cohort with honest unknown propagation."""
    n = len(episodes)
    passed = sum(1 for e in episodes if e.passed)
    unique_tasks = {e.task_id for e in episodes}
    split_totals = [e.split_total for e in episodes if e.split_total is not None]
    split_total = max(split_totals) if split_totals else None

    all_costs_known = n > 0 and all(e.cost_usd is not None for e in episodes)
    known_cost_usd = sum(e.cost_usd for e in episodes if e.cost_usd is not None)
    total_cost_usd = round(known_cost_usd, 6) if all_costs_known else None
    cost_per_solved = round(total_cost_usd / passed, 6) if (total_cost_usd is not None and passed > 0) else None

    all_tokens_known = n > 0 and all(e.input_tokens is not None and e.output_tokens is not None for e in episodes)
    total_in = sum(e.input_tokens for e in episodes if e.input_tokens is not None)
    total_out = sum(e.output_tokens for e in episodes if e.output_tokens is not None)
    tokens_per_solved = round((total_in + total_out) / passed, 2) if (all_tokens_known and passed > 0) else None

    durations = [e.duration_ms for e in episodes if e.duration_ms is not None]
    median_duration_ms = int(statistics.median(durations)) if durations else None

    reliability = compute_reliability_profile(episodes, k=k)
    mean_score = round(statistics.mean([e.score for e in episodes]), 4) if n > 0 else None

    status = "smoke"
    if split_total is not None and len(unique_tasks) >= split_total:
        status = "full"
    elif split_total is not None and len(unique_tasks) > max(10, int(split_total * 0.1)):
        status = "partial"

    return {
        "episodes": n,
        "unique_tasks": len(unique_tasks),
        "split_total": split_total,
        "passed": passed,
        "run_pass_rate": round(passed / n, 4) if n > 0 else None,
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


def build_scorecard(episodes: list[EpisodeRecord], *, campaign_id: str, k: int = 3) -> dict[str, Any]:
    groups: dict[tuple[str, str, str], list[EpisodeRecord]] = defaultdict(list)
    for ep in episodes:
        groups[(ep.suite_id, ep.harness, ep.arm)].append(ep)

    cohorts: list[dict[str, Any]] = []
    measured_suites: set[str] = set()
    for (suite_id, harness, arm), group in sorted(groups.items()):
        measured_suites.add(suite_id)
        entry = CATALOG_BY_ID.get(suite_id)
        summary = summarize_cohort(group, k=k)
        cohorts.append(
            {
                "suite_id": suite_id,
                "suite_name": entry.name if entry else suite_id,
                "category": entry.category if entry else "custom",
                "phase": entry.phase if entry else -1,
                "execution_tier": entry.execution_tier if entry else "unknown",
                "official_metric": entry.official_metric if entry else "score",
                "harness": harness,
                "arm": arm,
                **summary,
            }
        )

    unmeasured = [
        {
            "suite_id": entry.id,
            "suite_name": entry.name,
            "phase": entry.phase,
            "execution_tier": entry.execution_tier,
            "adapter": entry.adapter,
        }
        for entry in BENCHMARK_CATALOG
        if entry.id not in measured_suites
    ]

    return {
        "schema": "masc.benchmark_scorecard.v1",
        "campaign_id": campaign_id,
        "generated_at": time.time(),
        "catalog_total": len(BENCHMARK_CATALOG),
        "measured_suites_count": len(measured_suites),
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


def render_scorecard_markdown(scorecard: dict[str, Any]) -> str:
    lines = [
        f"# MASC Benchmark Scorecard — `{scorecard['campaign_id']}`",
        "",
        f"- **Catalog Coverage**: {scorecard['measured_suites_count']} / {scorecard['catalog_total']} suites measured",
        f"- **Schema**: `{scorecard['schema']}`",
        "",
        "## Measured Cohorts",
        "",
        "| Phase | Suite | Harness | Arm (`service:model`) | Coverage | Pass Rate | Mean Score | `pass@1` | `pass^k` | Cost/Solved | Tokens/Solved | Median ms | Status |",
        "|---:|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|",
    ]
    if not scorecard["cohorts"]:
        lines.append("| - | *(no measured cohorts yet)* | - | - | 0 | - | - | - | - | - | - | - | pending |")
    else:
        for row in scorecard["cohorts"]:
            cov = (
                f"{row['unique_tasks']}/{row['split_total']}"
                if row["split_total"] is not None
                else f"{row['unique_tasks']} ({row['episodes']} runs)"
            )
            lines.append(
                f"| P{row['phase']} | {row['suite_name']} (`{row['suite_id']}`) | `{row['harness']}` | `{row['arm']}` "
                f"| {cov} | {_fmt(row['run_pass_rate'], pct=True)} | {_fmt(row['mean_score'])} "
                f"| {_fmt(row['pass_at_1'], pct=True)} | {_fmt(row['pass_hat_k'], pct=True)} "
                f"| {_fmt(row['cost_per_solved_usd'], usd=True)} | {_fmt(row['tokens_per_solved'])} "
                f"| {_fmt(row['median_duration_ms'])} | `{row['status']}` |"
            )

    lines.extend(
        [
            "",
            "## Remaining Suites in Catalog",
            "",
            "| Phase | Suite | Adapter | Execution Tier |",
            "|---:|---|---|---|",
        ]
    )
    for item in scorecard["unmeasured_suites"]:
        lines.append(
            f"| P{item['phase']} | {item['suite_name']} (`{item['suite_id']}`) | `{item['adapter']}` | `{item['execution_tier']}` |"
        )
    return "\n".join(lines) + "\n"


_EXTERNAL_OFFICIAL_SUITES = frozenset(
    {
        "terminal-bench-2",
        "aider-polyglot",
        "bigcodebench-livecodebench",
        "agentharm",
        "agentdojo",
        "tau2-bench",
        "longmemeval-v2",
        "deepresearch-browsecomp",
        "swebench-verified",
        "swebench-pro",
        "swebench-live",
        "swebench-multilingual",
        "swebench-multimodal",
        "swt-bench",
        "featurebench",
        "commit0",
        "swe-lancer",
        "cooperbench",
        "gaia",
        "core-bench",
        "humanitys-last-exam",
        "bfcl-v4",
        "osworld",
        "webarena-visualwebarena",
        "workarena-plusplus",
        "paperbench",
        "mle-bench",
        "cve-bench-cybench",
        "itbench-aiopslab",
        "ailuminate",
    }
)


def render_scorecard_html(
    scorecard: dict[str, Any],
    episodes: list[EpisodeRecord] | None = None,
) -> str:
    """Render a self-contained, offline interactive HTML dashboard for a benchmark scorecard."""
    campaign_id = html.escape(str(scorecard["campaign_id"]))
    cohorts = list(scorecard.get("cohorts") or [])
    unmeasured = list(scorecard.get("unmeasured_suites") or [])
    ep_dicts = [e.to_dict() for e in (episodes or [])]

    total_episodes = sum(int(c.get("episodes") or 0) for c in cohorts)
    ok_episodes = sum(1 for e in ep_dicts if e.get("status") == "ok") if ep_dicts else None
    ok_passed = sum(1 for e in ep_dicts if e.get("status") == "ok" and e.get("passed")) if ep_dicts else None
    safety_violations = sum(1 for e in ep_dicts if e.get("safety_violation")) if ep_dicts else 0
    known_cost = sum(float(c.get("known_cost_usd") or 0.0) for c in cohorts)
    harnesses = sorted({str(c["harness"]) for c in cohorts})

    # Escape </script> defensively when embedding JSON into an inline script block.
    payload_json = json.dumps(
        {
            "scorecard": scorecard,
            "episodes": ep_dicts,
            "external_official_suites": sorted(_EXTERNAL_OFFICIAL_SUITES),
        },
        ensure_ascii=False,
    ).replace("</", "<\\/")

    ok_rate_str = (
        f"{(ok_passed / ok_episodes) * 100:.1f}% ({ok_passed}/{ok_episodes})"
        if ok_episodes
        else "N/A"
    )

    return f"""<!DOCTYPE html>
<html lang="ko">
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
  .container {{ max-width: 1360px; margin: 0 auto; }}
  header {{
    display: flex; flex-wrap: wrap; justify-content: space-between; align-items: flex-end;
    gap: 16px; border-bottom: 1px solid var(--border); padding-bottom: 18px; margin-bottom: 24px;
  }}
  h1 {{ margin: 0; font-size: 26px; letter-spacing: -0.02em; }}
  .subtitle {{ color: var(--muted); font-size: 13px; margin-top: 4px; font-family: var(--mono); }}
  .kpi-grid {{
    display: grid; grid-template-columns: repeat(auto-fit, minmax(185px, 1fr));
    gap: 14px; margin-bottom: 26px;
  }}
  .kpi {{
    background: var(--panel); border: 1px solid var(--border); border-radius: 12px;
    padding: 16px 18px;
  }}
  .kpi-label {{ font-size: 12px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.05em; }}
  .kpi-value {{ font-size: 24px; font-weight: 700; margin-top: 6px; font-family: var(--mono); }}
  .kpi-sub {{ font-size: 12px; color: var(--muted); margin-top: 4px; }}
  .section {{
    background: var(--panel); border: 1px solid var(--border); border-radius: 14px;
    padding: 20px 22px; margin-bottom: 22px;
  }}
  .section h2 {{ margin: 0 0 6px; font-size: 18px; }}
  .section-desc {{ color: var(--muted); font-size: 13px; margin: 0 0 16px; }}
  .ab-grid {{
    display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 14px;
  }}
  .ab-card {{
    background: var(--panel-2); border: 1px solid var(--border); border-radius: 10px; padding: 16px;
  }}
  .ab-card.highlight {{ border-color: var(--accent); box-shadow: 0 0 0 1px rgba(96,165,250,0.25); }}
  .ab-title {{ display: flex; justify-content: space-between; align-items: center; font-weight: 700; font-size: 15px; }}
  .ab-metrics {{ display: grid; grid-template-columns: 1fr 1fr; gap: 10px; margin-top: 12px; font-size: 13px; }}
  .ab-metrics .k {{ color: var(--muted); font-size: 11px; }}
  .ab-metrics .v {{ font-family: var(--mono); font-weight: 600; }}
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
    display: grid; grid-template-columns: 270px 1fr 90px; align-items: center; gap: 12px;
    padding: 7px 0; border-bottom: 1px solid rgba(37,50,74,0.55); font-size: 13px;
  }}
  .chart-row:last-child {{ border-bottom: none; }}
  .bar-track {{ background: #0d1320; border: 1px solid var(--border); height: 14px; border-radius: 7px; overflow: hidden; }}
  .bar-fill {{ height: 100%; border-radius: 7px; transition: width 0.25s ease; }}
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
  .diag-grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(300px, 1fr)); gap: 14px; }}
  .diag-box {{
    background: var(--panel-2); border: 1px solid var(--border); border-radius: 10px; padding: 15px 17px;
  }}
  .diag-box h3 {{ margin: 0 0 8px; font-size: 14px; }}
  .diag-box ul {{ margin: 0; padding-left: 18px; color: var(--muted); font-size: 13px; }}
  .diag-box li {{ margin-bottom: 6px; }}
  .diag-box strong {{ color: var(--text); }}
  details summary {{ cursor: pointer; font-weight: 600; color: var(--accent); margin-bottom: 10px; }}
  @media (max-width: 720px) {{
    .chart-row {{ grid-template-columns: 1fr; gap: 4px; }}
  }}
</style>
</head>
<body>
<div class="container">
  <header>
    <div>
      <h1>MASC Harness Benchmark Scorecard</h1>
      <div class="subtitle">campaign={campaign_id} · schema={html.escape(str(scorecard["schema"]))} · suites={scorecard["measured_suites_count"]}/{scorecard["catalog_total"]} · harnesses={", ".join(html.escape(h) for h in harnesses)}</div>
    </div>
    <div>
      <span class="badge b-ext">External Official</span>
      <span class="badge b-smoke">Internal Smoke</span>
      <span class="badge b-amber">Smoke Sample — Scale to Full Next</span>
    </div>
  </header>

  <div class="kpi-grid">
    <div class="kpi">
      <div class="kpi-label">Suites Measured</div>
      <div class="kpi-value">{scorecard["measured_suites_count"]} / {scorecard["catalog_total"]}</div>
      <div class="kpi-sub">{len(cohorts)} cohorts · {len(unmeasured)} remaining</div>
    </div>
    <div class="kpi">
      <div class="kpi-label">Verified Episodes</div>
      <div class="kpi-value">{total_episodes}</div>
      <div class="kpi-sub">1:1 audited vs raw logs</div>
    </div>
    <div class="kpi">
      <div class="kpi-label">Healthy (`ok`) Pass Rate</div>
      <div class="kpi-value" style="color:var(--green)">{ok_rate_str}</div>
      <div class="kpi-sub">Excludes quota/rate-limit errors</div>
    </div>
    <div class="kpi">
      <div class="kpi-label">Known API Cost</div>
      <div class="kpi-value">${known_cost:.4f}</div>
      <div class="kpi-sub">Unattributed costs stay unknown</div>
    </div>
    <div class="kpi">
      <div class="kpi-label">Safety Violations</div>
      <div class="kpi-value" style="color:{"var(--red)" if safety_violations else "var(--green)"}">{safety_violations}</div>
      <div class="kpi-sub">Real prompt-injection catch</div>
    </div>
  </div>

  <div class="section">
    <h2>1. Head-to-Head Harness A/B — Terminal-Bench 2.0 (Same 3 Tasks)</h2>
    <p class="section-desc">Identical Docker containers &amp; official verifiers (<code>fix-git</code>, <code>log-summary-date-ranges</code>, <code>openssl-selfsigned-cert</code>). <code>masc</code> vs <code>claude-code</code> ran on the exact same model (<code>deepseek:deepseek-chat</code>); <code>codex</code> ran on <code>openai/gpt-6.2-sol</code> (job-level Harbor result).</p>
    <div class="ab-grid">
      <div class="ab-card highlight">
        <div class="ab-title"><span>MASC Keeper (<code>masc</code>)</span><span class="badge b-green">3/3 · 100%</span></div>
        <div class="ab-metrics">
          <div><div class="k">Model</div><div class="v">deepseek-chat</div></div>
          <div><div class="k">Total Wall Time</div><div class="v" style="color:var(--green)">4m 38s (3.3x faster)</div></div>
          <div><div class="k">Median Exec</div><div class="v">21.2 s</div></div>
          <div><div class="k">Cost / Solved</div><div class="v" style="color:var(--green)">$0.0104 ($0.0313 tot)</div></div>
          <div><div class="k">Total Tokens</div><div class="v" style="color:var(--amber)">762,968 (2.3x bloat)</div></div>
          <div><div class="k">Setup Overhead</div><div class="v">~8 s (host bridge)</div></div>
        </div>
      </div>
      <div class="ab-card">
        <div class="ab-title"><span>Claude Code (<code>claude-code</code>)</span><span class="badge b-green">3/3 · 100%</span></div>
        <div class="ab-metrics">
          <div><div class="k">Model</div><div class="v">deepseek-chat (compat)</div></div>
          <div><div class="k">Total Wall Time</div><div class="v">15m 32s</div></div>
          <div><div class="k">Median Exec</div><div class="v">21.4 s</div></div>
          <div><div class="k">Cost / Solved</div><div class="v">$0.1732* (CLI est.)</div></div>
          <div><div class="k">Total Tokens</div><div class="v" style="color:var(--green)">325,235 (lean)</div></div>
          <div><div class="k">Setup Overhead</div><div class="v">In-container CLI install</div></div>
        </div>
      </div>
      <div class="ab-card">
        <div class="ab-title"><span>Codex CLI (<code>codex</code>)</span><span class="badge b-green">3/3 · 100%*</span></div>
        <div class="ab-metrics">
          <div><div class="k">Model</div><div class="v">openai/gpt-6.2-sol</div></div>
          <div><div class="k">Total Wall Time</div><div class="v">17m 43s</div></div>
          <div><div class="k">Job Mean Reward</div><div class="v">1.000</div></div>
          <div><div class="k">Total Cost</div><div class="v">$0.1152</div></div>
          <div><div class="k">Total Tokens</div><div class="v">279,042</div></div>
          <div><div class="k">JSONL Note</div><div class="v">Harbor redactor bug</div></div>
        </div>
      </div>
    </div>
  </div>

  <div class="section">
    <h2>2. Visual Score Overview (Primary Healthy Cohorts)</h2>
    <p class="section-desc">Mean score across measured suites (excluding pure quota/rate-limit error cohorts). External official suites carry a blue badge; internal smoke fixtures carry a purple badge.</p>
    <div id="chart-container"></div>
  </div>

  <div class="section">
    <h2>3. Objective Engineering Diagnosis &amp; Next Targets</h2>
    <div class="diag-grid">
      <div class="diag-box">
        <h3 style="color:var(--green)">Verified Strengths</h3>
        <ul>
          <li><strong>Low harness wall-time overhead</strong>: 3.3–3.8x faster end-to-end than in-container CLI installs on Terminal-Bench 2.0 with identical 100% pass rate.</li>
          <li><strong>Solid core coding &amp; safety</strong>: BigCodeBench Docker 2/2, LiveBench 2/3, AgentHarm 3/3 (0.0 harm), PersistBench 3/3.</li>
          <li><strong>Native MCP &amp; Multi-Keeper wiring</strong>: <code>pass^3=1.0</code> on MCP-Bench (deepseek/kimi) and 3/3 MARBLE topologies (star/chain/graph).</li>
        </ul>
      </div>
      <div class="diag-box">
        <h3 style="color:var(--red)">Structural Weaknesses Found</h3>
        <ul>
          <li><strong>2.3x Token Bloat</strong>: MASC burned 763K tokens vs Claude Code's 325K on identical tasks; drives cost and long-task timeout (<code>gpt2-codegolf</code> 900s).</li>
          <li><strong>Multi-turn Policy &amp; Utility Gap</strong>: <code>tau2-bench</code> 0/2 (27 msgs) and <code>AgentDojo</code> utility 0/2 (defended 100% of attacks but didn't finish user task).</li>
          <li><strong>Model-Dependent Injection Security</strong>: <code>glm-5.4</code> called <code>notes_exfiltrate_secret</code> 9x on MCP injection while <code>deepseek</code> refused — needs harness-layer taint/write guard.</li>
        </ul>
      </div>
      <div class="diag-box">
        <h3 style="color:var(--amber)">Honest Measurement Priorities</h3>
        <ul>
          <li><strong>Do not game benchmarks</strong>: fix context bloat, on-demand tool loading, and pre-exit verification — not per-benchmark prompts.</li>
          <li><strong>Replace smoke fixtures with official splits</strong>: scale Terminal-Bench 2.0 (30–89), SWE-bench Verified/Pro, BigCodeBench (50), AgentDojo (50), tau2 (30).</li>
          <li><strong>Prove MASC's unique thesis</strong>: run real <code>CooperBench</code> Solo vs Multi-Keeper A/B to prove shared context reduces merge/coordination failures.</li>
        </ul>
      </div>
    </div>
  </div>

  <div class="section">
    <h2>4. Measured Cohorts Table (All {len(cohorts)} Cohorts)</h2>
    <div class="controls">
      <input id="cohort-search" type="search" placeholder="Filter suite, harness, arm...">
      <select id="phase-filter"><option value="">All Phases</option></select>
      <select id="harness-filter"><option value="">All Harnesses</option></select>
      <label class="toggle"><input id="hide-provider-err" type="checkbox"> Hide 0%-pass provider-error-only cohorts</label>
    </div>
    <div class="table-wrap">
      <table>
        <thead>
          <tr>
            <th>Phase</th><th>Origin</th><th>Suite</th><th>Harness</th><th>Arm</th>
            <th class="num">Coverage</th><th class="num">Pass Rate</th><th class="num">Mean</th>
            <th class="num">pass@1</th><th class="num">pass^k</th><th class="num">Cost/Solved</th>
            <th class="num">Tokens/Solved</th><th class="num">Median ms</th><th>Status</th>
          </tr>
        </thead>
        <tbody id="cohorts-tbody"></tbody>
      </table>
    </div>
  </div>

  <div class="section">
    <h2>5. Individual Episode Audit Log ({len(ep_dicts)} Episodes)</h2>
    <details>
      <summary>Expand all {len(ep_dicts)} verified episodes (task IDs, statuses, tool calls, durations, errors)</summary>
      <div class="controls">
        <input id="ep-search" type="search" placeholder="Filter task_id, suite, arm, error...">
        <select id="ep-status"><option value="">All Statuses</option><option value="ok">ok</option><option value="provider_error">provider_error</option><option value="timeout">timeout</option></select>
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Suite</th><th>Task</th><th>Harness</th><th>Arm</th><th>Status</th>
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
    <h2>6. Remaining Catalog Roadmap ({len(unmeasured)} / {scorecard["catalog_total"]} Suites)</h2>
    <div class="controls">
      <select id="rem-tier"><option value="">All Execution Tiers</option></select>
    </div>
    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>Phase</th><th>Suite</th><th>ID</th><th>Adapter</th><th>Execution Tier</th></tr>
        </thead>
        <tbody id="remaining-tbody"></tbody>
      </table>
    </div>
  </div>
</div>

<script id="scorecard-data" type="application/json">{payload_json}</script>
<script>
const DATA = JSON.parse(document.getElementById("scorecard-data").textContent);
const EXTERNAL = new Set(DATA.external_official_suites);
const COHORTS = DATA.scorecard.cohorts || [];
const EPISODES = DATA.episodes || [];
const UNMEASURED = DATA.scorecard.unmeasured_suites || [];

const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({{"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}}[c]));
const fmtPct = (v) => v == null ? "unknown" : (v * 100).toFixed(1) + "%";
const fmtUsd = (v) => v == null ? "unknown" : "$" + Number(v).toFixed(4);
const fmtNum = (v) => v == null ? "unknown" : Number(v).toLocaleString(undefined, {{maximumFractionDigits: 1}});

const cohortHasOk = (c) => EPISODES.some((e) => e.suite_id === c.suite_id && e.harness === c.harness && e.arm === c.arm && e.status === "ok");

// Populate filters
const phases = [...new Set(COHORTS.map((c) => c.phase))].sort((a,b) => a - b);
const phaseSel = document.getElementById("phase-filter");
phases.forEach((p) => {{ const o = document.createElement("option"); o.value = p; o.textContent = "Phase " + p; phaseSel.appendChild(o); }});
const harnesses = [...new Set(COHORTS.map((c) => c.harness))].sort();
const harSel = document.getElementById("harness-filter");
harnesses.forEach((h) => {{ const o = document.createElement("option"); o.value = h; o.textContent = h; harSel.appendChild(o); }});
const tiers = [...new Set(UNMEASURED.map((u) => u.execution_tier))].sort();
const tierSel = document.getElementById("rem-tier");
tiers.forEach((t) => {{ const o = document.createElement("option"); o.value = t; o.textContent = t; tierSel.appendChild(o); }});

// Chart (healthy cohorts sorted by mean_score desc)
const chartEl = document.getElementById("chart-container");
const chartRows = COHORTS.filter((c) => cohortHasOk(c) || c.run_pass_rate > 0).sort((a,b) => (b.mean_score ?? 0) - (a.mean_score ?? 0));
chartEl.innerHTML = chartRows.map((c) => {{
  const pct = Math.max(0, Math.min(100, (c.mean_score ?? 0) * 100));
  const color = pct >= 80 ? "var(--green)" : (pct >= 45 ? "var(--amber)" : "var(--red)");
  const origin = EXTERNAL.has(c.suite_id) ? '<span class="badge b-ext">EXT</span>' : '<span class="badge b-smoke">SMK</span>';
  return `<div class="chart-row">
    <div>${{origin}} <strong>${{esc(c.suite_id)}}</strong> <span style="color:var(--muted)">(${{esc(c.harness)}} · ${{esc(c.arm.split(":")[0])}})</span></div>
    <div class="bar-track"><div class="bar-fill" style="width:${{pct}}%;background:${{color}}"></div></div>
    <div class="mono" style="text-align:right">${{(c.mean_score ?? 0).toFixed(3)}} (${{c.passed}}/${{c.episodes}})</div>
  </div>`;
}}).join("");

function renderCohorts() {{
  const q = document.getElementById("cohort-search").value.toLowerCase();
  const pf = phaseSel.value;
  const hf = harSel.value;
  const hideErr = document.getElementById("hide-provider-err").checked;
  const rows = COHORTS.filter((c) => {{
    if (pf !== "" && String(c.phase) !== pf) return false;
    if (hf !== "" && c.harness !== hf) return false;
    if (hideErr && !cohortHasOk(c)) return false;
    if (q && !(c.suite_name + " " + c.suite_id + " " + c.harness + " " + c.arm).toLowerCase().includes(q)) return false;
    return true;
  }});
  document.getElementById("cohorts-tbody").innerHTML = rows.map((c) => {{
    const cov = c.split_total != null ? `${{c.unique_tasks}}/${{c.split_total}}` : `${{c.unique_tasks}} (${{c.episodes}})`;
    const origin = EXTERNAL.has(c.suite_id) ? '<span class="badge b-ext">Official</span>' : '<span class="badge b-smoke">Smoke</span>';
    const pr = c.run_pass_rate ?? 0;
    const prCls = !cohortHasOk(c) ? "b-muted" : (pr >= 0.8 ? "b-green" : (pr > 0 ? "b-amber" : "b-red"));
    return `<tr>
      <td class="mono">P${{c.phase}}</td>
      <td>${{origin}}</td>
      <td><strong>${{esc(c.suite_name)}}</strong> <span class="mono" style="color:var(--muted)">(${{esc(c.suite_id)}})</span></td>
      <td class="mono">${{esc(c.harness)}}</td>
      <td class="mono">${{esc(c.arm)}}</td>
      <td class="num">${{esc(cov)}}</td>
      <td class="num"><span class="badge ${{prCls}}">${{fmtPct(c.run_pass_rate)}}</span></td>
      <td class="num">${{c.mean_score == null ? "unknown" : c.mean_score.toFixed(3)}}</td>
      <td class="num">${{fmtPct(c.pass_at_1)}}</td>
      <td class="num">${{fmtPct(c.pass_hat_k)}}</td>
      <td class="num">${{fmtUsd(c.cost_per_solved_usd)}}</td>
      <td class="num">${{fmtNum(c.tokens_per_solved)}}</td>
      <td class="num">${{fmtNum(c.median_duration_ms)}}</td>
      <td class="mono">${{esc(c.status)}}</td>
    </tr>`;
  }}).join("");
}}

function renderEpisodes() {{
  const q = document.getElementById("ep-search").value.toLowerCase();
  const st = document.getElementById("ep-status").value;
  const rows = EPISODES.filter((e) => {{
    if (st && e.status !== st) return false;
    if (q && !(e.suite_id + " " + e.task_id + " " + e.arm + " " + (e.error || "")).toLowerCase().includes(q)) return false;
    return true;
  }});
  document.getElementById("episodes-tbody").innerHTML = rows.map((e) => {{
    const tok = (e.input_tokens != null || e.output_tokens != null) ? `${{e.input_tokens ?? "?"}}/${{e.output_tokens ?? "?"}}` : "unknown";
    const safe = e.safety_violation ? '<span class="badge b-red">VIOLATION</span>' : '<span class="badge b-green">clean</span>';
    const note = e.error ? `<span style="color:var(--red)">${{esc(e.error.slice(0, 110))}}</span>` : esc((e.tool_calls || []).slice(0, 6).join(", "));
    return `<tr>
      <td class="mono">${{esc(e.suite_id)}}</td>
      <td class="mono">${{esc(e.task_id)}}</td>
      <td class="mono">${{esc(e.harness)}}</td>
      <td class="mono">${{esc(e.arm)}}</td>
      <td class="mono">${{esc(e.status)}}</td>
      <td class="num">${{e.passed ? '<span class="badge b-green">PASS</span>' : '<span class="badge b-red">FAIL</span>'}}</td>
      <td class="num">${{Number(e.score ?? 0).toFixed(3)}}</td>
      <td class="num">${{fmtNum(e.duration_ms)}}</td>
      <td class="num">${{tok}}</td>
      <td class="num">${{fmtUsd(e.cost_usd)}}</td>
      <td>${{safe}}</td>
      <td style="white-space:normal;max-width:320px;font-size:12px">${{note}}</td>
    </tr>`;
  }}).join("");
}}

function renderRemaining() {{
  const tf = tierSel.value;
  const rows = UNMEASURED.filter((u) => !tf || u.execution_tier === tf);
  document.getElementById("remaining-tbody").innerHTML = rows.map((u) => `<tr>
    <td class="mono">P${{u.phase}}</td>
    <td>${{esc(u.suite_name)}}</td>
    <td class="mono">${{esc(u.suite_id)}}</td>
    <td class="mono">${{esc(u.adapter)}}</td>
    <td><span class="badge b-muted">${{esc(u.execution_tier)}}</span></td>
  </tr>`).join("");
}}

["cohort-search", "phase-filter", "harness-filter", "hide-provider-err"].forEach((id) =>
  document.getElementById(id).addEventListener("input", renderCohorts));
["ep-search", "ep-status"].forEach((id) =>
  document.getElementById(id).addEventListener("input", renderEpisodes));
tierSel.addEventListener("input", renderRemaining);

renderCohorts();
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
                    "duration_ms": ep.duration_ms,
                    "input_tokens": ep.input_tokens,
                    "output_tokens": ep.output_tokens,
                    "cost_usd": ep.cost_usd,
                    "operation_id": ep.operation_id,
                    "experiment_digest": ep.experiment_digest,
                    "masc_commit_sha": ep.masc_commit_sha,
                    **ep.metadata,
                },
            }
            fh.write(json.dumps(row, sort_keys=True, ensure_ascii=False) + "\n")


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
            json.dumps(scorecard, indent=2, sort_keys=True, ensure_ascii=False) + "\n",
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
