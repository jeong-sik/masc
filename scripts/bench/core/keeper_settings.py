"""The MASC_BENCH_* settings that change what a Keeper sees, and the identity they give a run.

Two runs of one model with different settings are different measurements, so the
settings are recorded with every episode and separate cohorts and job directories.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
from typing import Any

from scripts.bench.core.masc_session import parse_attached_loading, parse_optional_csv

# Largest tool result that the Harbor adapter returns to the Keeper without cutting its middle.
HARBOR_MAX_INLINE_OUTPUT_BYTES: int = 10 * 1024


@dataclass(frozen=True)
class KeeperSettings:
    tools_allow: list[str] | None  # None: the server's own tool set. []: no tools.
    tools_deny: list[str]
    attached_loading: str | None
    disable_skills: bool
    prompt_override_path: Path | None

    @classmethod
    def from_env(cls, get: Callable[[str], str | None] = os.environ.get) -> KeeperSettings:
        prompt = (get("MASC_BENCH_PROMPT_OVERRIDE") or "").strip()
        return cls(
            tools_allow=parse_optional_csv(get("MASC_BENCH_TOOLS_ALLOW")),
            tools_deny=parse_optional_csv(get("MASC_BENCH_TOOLS_DENY")) or [],
            attached_loading=parse_attached_loading(get("MASC_BENCH_ATTACHED_LOADING"), allow_blank=True),
            disable_skills=(get("MASC_BENCH_DISABLE_SKILLS") or "").strip().lower() in ("1", "true", "yes"),
            prompt_override_path=Path(prompt) if prompt else None,
        )

    def record(self) -> dict[str, Any]:
        """What to store with an episode. The prompt is recorded by content, because a path can be rewritten."""
        prompt_sha256 = None
        if self.prompt_override_path is not None:
            if not self.prompt_override_path.is_file():
                raise FileNotFoundError(f"MASC_BENCH_PROMPT_OVERRIDE not found: {self.prompt_override_path}")
            prompt_sha256 = hashlib.sha256(self.prompt_override_path.read_bytes()).hexdigest()
        return {
            "tools_allow": None if self.tools_allow is None else sorted(set(self.tools_allow)),
            "tools_deny": sorted(set(self.tools_deny)),
            "attached_loading": self.attached_loading,
            "disable_skills": self.disable_skills,
            "prompt_override_sha256": prompt_sha256,
        }

    def harbor_record(self) -> dict[str, Any]:
        return {**self.record(), "max_inline_output_bytes": HARBOR_MAX_INLINE_OUTPUT_BYTES}


def settings_id(record: dict[str, Any]) -> str:
    """A short name for one set of recorded settings: equal records have equal names."""
    canonical = json.dumps(record, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()[:12]
