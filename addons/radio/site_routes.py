"""Public station files. Dune reads this same table for the OCaml listener."""

from collections.abc import Mapping
import json
from types import MappingProxyType


_PAGE = ("index.html", "text/html; charset=utf-8")
_SCRIPTS = (
    "app.js",
    "report.js",
    "listening.js",
    "mixer.js",
    "weather.js",
    "provider_apis.js",
    "apple_music.js",
    "mini.js",
    "nacre.js",
    "replay.js",
    "player.js",
)

# Being present in the installed package does not make a file public.
STATIC_FILES: Mapping[str, tuple[str, str]] = MappingProxyType({
    "/": _PAGE,
    "/index.html": _PAGE,
    "/dial.css": ("dial.css", "text/css; charset=utf-8"),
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
