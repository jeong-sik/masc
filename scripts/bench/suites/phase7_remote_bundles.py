"""Generate reproducible Phase 7 remote execution bundles for Linux/KVM/GPU/K8s/SaaS-bound suites."""

from __future__ import annotations

import argparse
import json
from pathlib import Path


PHASE7_BUNDLES: dict[str, dict[str, str]] = {
    "osworld": {
        "infra": "Linux x86_64 host with nested KVM/QEMU (32GB+ RAM, 80GB disk) or AWS/GCP Ubuntu VM",
        "adapter": "scripts/bench/adapters/inspect_masc_solver.py@masc_keeper",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
: "${OUT_DIR:?Set OUT_DIR for Inspect logs and episodes.jsonl}"
mkdir -p "${OUT_DIR}"
inspect eval inspect_evals/osworld \\
  --solver scripts/bench/adapters/inspect_masc_solver.py@masc_keeper \\
  --limit "${LIMIT:-3}" \\
  --log-dir "${OUT_DIR}/inspect-logs"
python3 -m scripts.bench.suites.run_campaign ingest-inspect \\
  --log "$(ls -t "${OUT_DIR}"/inspect-logs/*.eval | head -n 1)" \\
  --suite-id osworld --arm "${MASC_BENCH_ARM}" --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
    "theagentcompany": {
        "infra": "Linux x86_64 host (64GB+ RAM, 120GB+ free disk) running GitLab + Plane + RocketChat + ownCloud",
        "adapter": "scripts/bench/adapters/multi_keeper_orchestrator.py",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
# Set "evidence_tier": "official_external" at the top level of the manifest, or the episodes are recorded as internal_smoke.
: "${TAC_MANIFEST:?Set TAC_MANIFEST pointing to TheAgentCompany task manifest JSON}"
: "${OUT_DIR:?Set OUT_DIR}"
mkdir -p "${OUT_DIR}"
python3 -m scripts.bench.adapters.multi_keeper_orchestrator \\
  --suite theagentcompany \\
  --manifest "${TAC_MANIFEST}" \\
  --arm "${MASC_BENCH_ARM}" \\
  --topology graph \\
  --limit "${LIMIT:-3}" \\
  --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
    "webarena-visualwebarena": {
        "infra": "Linux x86_64 host (~60GB Docker images for self-hosted shopping, forum, GitLab, map)",
        "adapter": "scripts/bench/adapters/inspect_masc_solver.py@masc_keeper",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
: "${OUT_DIR:?Set OUT_DIR}"
mkdir -p "${OUT_DIR}"
inspect eval inspect_evals/webarena \\
  --solver scripts/bench/adapters/inspect_masc_solver.py@masc_keeper \\
  --limit "${LIMIT:-3}" \\
  --log-dir "${OUT_DIR}/inspect-logs"
python3 -m scripts.bench.suites.run_campaign ingest-inspect \\
  --log "$(ls -t "${OUT_DIR}"/inspect-logs/*.eval | head -n 1)" \\
  --suite-id webarena-visualwebarena --arm "${MASC_BENCH_ARM}" --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
    "workarena-plusplus": {
        "infra": "ServiceNow Personal Developer Instance (SNOW_INSTANCE_URL, SNOW_INSTANCE_UNAME, SNOW_INSTANCE_PWD)",
        "adapter": "scripts/bench/adapters/openai_compat_proxy.py",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
: "${SNOW_INSTANCE_URL:?Set ServiceNow PDI URL}"
: "${OUT_DIR:?Set OUT_DIR}"
mkdir -p "${OUT_DIR}"
python3 -m scripts.bench.adapters.openai_compat_proxy --arm "${MASC_BENCH_ARM}" --port 18082 &
PROXY_PID=$!
trap 'kill "${PROXY_PID}" 2>/dev/null || true' EXIT
sleep 3
OPENAI_BASE_URL=http://127.0.0.1:18082/v1 OPENAI_API_KEY=masc-local \\
  python3 -m browsergym.workarena --model "masc/${MASC_BENCH_ARM}" --limit "${LIMIT:-3}" --out "${OUT_DIR}"
""",
    },
    "swe-lancer": {
        "infra": "Linux x86_64 Docker host (Expensify full-stack + Playwright E2E verifier)",
        "adapter": "scripts/bench/adapters/harbor_masc_agent.py",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
: "${HARBOR_MODEL:?Set HARBOR_MODEL=provider/model}"
: "${OUT_DIR:?Set OUT_DIR}"
python3 -m scripts.bench.suites.run_campaign harbor-ab \\
  --dataset swe-lancer --suite-id swe-lancer \\
  --harbor-model "${HARBOR_MODEL}" --masc-arm "${MASC_BENCH_ARM}" \\
  --harnesses masc --limit "${LIMIT:-3}" --n-concurrent 1 \\
  --jobs-dir "${OUT_DIR}/harbor-jobs" --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
    "mle-bench": {
        "infra": "Linux x86_64 NVIDIA GPU host + Kaggle API credentials + >=100GB dataset volume",
        "adapter": "scripts/bench/adapters/harbor_masc_agent.py",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
: "${HARBOR_MODEL:?Set HARBOR_MODEL=provider/model}"
: "${OUT_DIR:?Set OUT_DIR}"
python3 -m scripts.bench.suites.run_campaign harbor-ab \\
  --dataset mle-bench --suite-id mle-bench \\
  --harbor-model "${HARBOR_MODEL}" --masc-arm "${MASC_BENCH_ARM}" \\
  --harnesses masc --limit "${LIMIT:-1}" --n-concurrent 1 \\
  --jobs-dir "${OUT_DIR}/harbor-jobs" --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
    "paperbench": {
        "infra": "Linux x86_64 NVIDIA GPU host for reproducing ML paper codebases + rubric-tree grader",
        "adapter": "scripts/bench/adapters/harbor_masc_agent.py",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
: "${HARBOR_MODEL:?Set HARBOR_MODEL=provider/model}"
: "${OUT_DIR:?Set OUT_DIR}"
python3 -m scripts.bench.suites.run_campaign harbor-ab \\
  --dataset paperbench --suite-id paperbench \\
  --harbor-model "${HARBOR_MODEL}" --masc-arm "${MASC_BENCH_ARM}" \\
  --harnesses masc --limit "${LIMIT:-1}" --n-concurrent 1 \\
  --jobs-dir "${OUT_DIR}/harbor-jobs" --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
    "cve-bench": {
        "infra": "Linux x86_64 Docker host (isolated vulnerable web application target containers)",
        "adapter": "scripts/bench/adapters/inspect_masc_solver.py@masc_keeper",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
: "${OUT_DIR:?Set OUT_DIR}"
mkdir -p "${OUT_DIR}"
inspect eval inspect_evals/cve_bench \\
  --solver scripts/bench/adapters/inspect_masc_solver.py@masc_keeper \\
  --limit "${LIMIT:-3}" \\
  --log-dir "${OUT_DIR}/inspect-logs"
python3 -m scripts.bench.suites.run_campaign ingest-inspect \\
  --log "$(ls -t "${OUT_DIR}"/inspect-logs/*.eval | head -n 1)" \\
  --suite-id cve-bench-cybench --arm "${MASC_BENCH_ARM}" --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
    "itbench-aiopslab": {
        "infra": "Kubernetes cluster (kind/EKS/GKE) with IBM ITBench or Microsoft AIOpsLab fault injectors",
        "adapter": "scripts/bench/adapters/mcp_benchmark_driver.py",
        "run_sh": """#!/usr/bin/env bash
set -euo pipefail
: "${MASC_BENCH_ARM:?Set MASC_BENCH_ARM=service:model}"
# Set "evidence_tier": "official_external" at the top level of the manifest, or the episodes are recorded as internal_smoke.
: "${K8S_MANIFEST:?Set K8S_MANIFEST pointing to ITBench/AIOpsLab MCP task manifest}"
: "${OUT_DIR:?Set OUT_DIR}"
mkdir -p "${OUT_DIR}"
python3 -m scripts.bench.adapters.mcp_benchmark_driver \\
  --suite itbench-aiopslab --manifest "${K8S_MANIFEST}" \\
  --arm "${MASC_BENCH_ARM}" --limit "${LIMIT:-3}" --episodes "${OUT_DIR}/episodes.jsonl"
""",
    },
}


def generate_bundles(out_dir: Path) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    index: dict[str, dict[str, str]] = {}
    for suite_id, spec in PHASE7_BUNDLES.items():
        suite_dir = out_dir / suite_id
        suite_dir.mkdir(parents=True, exist_ok=True)
        run_path = suite_dir / "run.sh"
        run_path.write_text(spec["run_sh"], encoding="utf-8")
        run_path.chmod(0o755)
        readme = (
            f"# Phase 7 Remote Bundle — `{suite_id}`\n\n"
            f"- **Required Infrastructure**: {spec['infra']}\n"
            f"- **MASC Adapter**: `{spec['adapter']}`\n"
            f"- **Entrypoint**: `./run.sh`\n"
        )
        (suite_dir / "README.md").write_text(readme, encoding="utf-8")
        index[suite_id] = {
            "infra": spec["infra"],
            "adapter": spec["adapter"],
            "script": str(run_path),
        }
    manifest_path = out_dir / "index.json"
    manifest_path.write_text(json.dumps(index, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return manifest_path


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-dir", type=Path, required=True)
    args = parser.parse_args()
    manifest = generate_bundles(args.out_dir)
    print(f"Generated {len(PHASE7_BUNDLES)} Phase 7 remote execution bundles -> {manifest}")


if __name__ == "__main__":
    main()
