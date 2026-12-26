"""What the radio tests need to run the page's scripts in Node."""
from __future__ import annotations

from pathlib import Path

SITE = Path(__file__).resolve().parent.parent / "radio" / "site"
# player.js and the scripts it needs, in the order of the page.
PLAYER_SCRIPTS = [SITE / name for name in ("provider_apis.js", "apple_music.js", "mini.js", "player.js")]
