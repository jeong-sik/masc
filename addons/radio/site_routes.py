"""Public station files. Dune reads this same table for the OCaml listener."""

from collections.abc import Mapping
import json
from types import MappingProxyType


_PAGE = ("index.html", "text/html; charset=utf-8")
_SCRIPTS = (
    "listening.js",
    "mixer.js",
    "weather.js",
    "provider_apis.js",
    "voice_files.js",
    "station_audio.js",
    "level_meter.js",
    "embeds.js",
    "spotify.js",
    "apple_music.js",
    "apple_player.js",
    "youtube_frame.js",
    "youtube_player.js",
    "mini.js",
    "studio_watch.js",
    "air_screen.mjs",
    "director.mjs",
    "booth.mjs",
    "nacre.js",
    "replay.js",
    "notes.js",
    "live_tools.js",
    "live_peer.js",
    "live_audio.js",
    "live_preview.js",
    "live_room.js",
    "request_receipts.js",
    "request_inbox.js",
    "sha256.mjs",
    "sha256_shared.mjs",
    "player.js",
    "report.js",
    "app.js",
)

# Being present in the installed package does not make a file public.
STATIC_FILES: Mapping[str, tuple[str, str]] = MappingProxyType({
    "/": _PAGE,
    "/index.html": _PAGE,
    "/dial.css": ("dial.css", "text/css; charset=utf-8"),
    "/request_inbox.css": ("request_inbox.css", "text/css; charset=utf-8"),
    "/live.css": ("live.css", "text/css; charset=utf-8"),
    "/studio_watch.css": ("studio_watch.css", "text/css; charset=utf-8"),
    # The receiver paints its own picture from the existing on-air read.
    # No console, private feed, optional effects or output routes are relayed.
    "/art.js": ("studio_art.js", "application/javascript; charset=utf-8"),
    "/frame.mjs": ("studio_frame.mjs", "application/javascript; charset=utf-8"),
    "/layers.mjs": ("studio_layers.mjs", "application/javascript; charset=utf-8"),
    **{f"/{name}": (name, "application/javascript; charset=utf-8") for name in _SCRIPTS},
    "/mark.svg": ("mark.svg", "image/svg+xml"),
})


if __name__ == "__main__":
    # The OCaml server dispatches on the segment after the leading slash.
    print("let names = [")
    for route, (name, mime) in STATIC_FILES.items():
        fields = (route.removeprefix("/"), name, mime)
        print("  (" + ", ".join(json.dumps(field) for field in fields) + ");")
    print("]")
