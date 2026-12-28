"""Does a task on the dashboard, through dashboard_tasks.mjs."""

from __future__ import annotations

import json
import os
import subprocess
from collections.abc import Mapping
from pathlib import Path

from hands import Hand, Save
from server import SESSION_COOKIE, Server
from world import TIMEZONE

SCRIPT = Path(__file__).resolve().parent / "dashboard_tasks.mjs"
TIMEOUT_S = 240
KEPT = ("PATH", "HOME", "LANG", "PLAYWRIGHT_BROWSERS_PATH", "ACCEPTANCE_CHROMIUM", "MODELS_BROWSER")


def perform(server: Server, task: str, want: Mapping[str, object], shot: Path, *, language: str = "ko", scale: int = 1,
            fonts: Path | None = None) -> Hand:
    """`fonts` is a folder whose fonts/ the browser finds too. The tasks do without: another font moves what is in view."""
    ask = {"origin": server.origin, "cookie": {"name": SESSION_COOKIE, "value": server.session},
           "task": task, "want": dict(want), "shot": str(shot), "timezone": TIMEZONE, "language": language, "scale": scale}
    done = subprocess.run(["node", str(SCRIPT)], input=json.dumps(ask), text=True, capture_output=True,
                          timeout=TIMEOUT_S, check=False,
                          env={name: os.environ[name] for name in KEPT if name in os.environ}
                          | ({"XDG_DATA_HOME": str(fonts)} if fonts else {}))
    if done.returncode != 0:
        raise RuntimeError(f"dashboard_tasks.mjs ended with {done.returncode}: {done.stderr[-1500:]}")
    told = json.loads(done.stdout.splitlines()[-1])
    return Hand(
        clicks=told["clicks"], fields=told["fields"], letters=told["letters"], ops=tuple(told["ops"]),
        drags=told["drags"], scrolls=told["scrolls"], screens=told["screens"], said=told["said"] or {},
        saves=tuple(Save(status=save["status"], ms=save["ms"], changes=tuple(save["changes"]), code=save["code"],
                         refusals=tuple(save["refusals"]), warnings=tuple(save["warnings"]),
                         keys_left=tuple(save["keys_left"])) for save in told["saves"]),
        error=told["error"], problems=tuple(told["problems"]), seen=told["seen"])
