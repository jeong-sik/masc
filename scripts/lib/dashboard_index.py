"""Compare the installed and served dashboard under the per-response style policy."""
import re


def render_installed_index(bundle_index: bytes, policy: str) -> bytes:
    # The account dashboard inserts one response-local meta tag before the
    # first </head>. Bind it to style-src on the same response and compare
    # every byte, including the placement of the tag.
    _, *style_sources = next((directive.split() for directive in policy.split(";")
                              if directive.split()[:1] == ["style-src"]), [""])
    nonce_sources = [source for source in style_sources if source.startswith("'nonce-")]
    if not nonce_sources:
        return bundle_index  # Releases before per-response preview nonces.
    if len(nonce_sources) != 1 or not re.fullmatch(r"'nonce-[0-9a-f]{64}'", nonce_sources[0]):
        raise SystemExit("served dashboard has an invalid style nonce")
    nonce = nonce_sources[0][7:-1].encode("ascii")
    meta = b'<meta property="csp-nonce" nonce="' + nonce + b'">'
    return bundle_index.replace(b"</head>", meta + b"</head>", 1)
