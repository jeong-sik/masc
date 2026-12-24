#!/usr/bin/env python3
"""Check the running installed binary and its actual public dashboard bytes."""
import argparse
from contextlib import closing
import hashlib
from html.parser import HTMLParser
from http.client import HTTPConnection
import json
from pathlib import Path
import re
import urllib.error
import urllib.parse
import urllib.request
import os
import subprocess
import sys
import time


def loopback_port(value):
    try:
        port = urllib.parse.urlsplit(value).port
    except ValueError:
        port = None
    if not port or value.rstrip("/") != f"http://127.0.0.1:{port}":
        raise argparse.ArgumentTypeError("Use a local server at http://127.0.0.1:PORT.")
    return port


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--binary", type=Path, required=True)
parser.add_argument("--base-url", dest="port", type=loopback_port, metavar="HTTP_URL", required=True)
parser.add_argument("--base-path", type=Path, required=True,
                    help="Workspace of the running server; its local operator reads /health")
parser.add_argument("--expected-source", help="Require the installed and running source commit")
parser.add_argument("--exercise-corruption", action="store_true",
                    help="Corrupt and restore files; use only on an isolated install-smoke fixture")
args = parser.parse_args()
port = args.port
base_url = f"http://127.0.0.1:{port}"
binary = args.binary.resolve(strict=True)
receipt = json.loads((binary.parent / "release.json").read_text())
if args.expected_source is not None and receipt["source_commit"] != args.expected_source:
    raise SystemExit("installed receipt differs from expected source")
files = {entry["path"]: entry for entry in receipt["files"]}


def get(route):
    with urllib.request.urlopen(base_url + route, timeout=10) as response:
        return response.read()


def operator_session():
    """`/health` names the build only to a signed-in caller: sign in as the
    local operator with `masc login`. A GET needs no CSRF token."""
    subprocess.run([str(binary), "login", "--base-path", str(args.base_path), "--port", str(port)],
                   check=True, stdout=subprocess.DEVNULL, timeout=90)
    session = (args.base_path / ".masc/auth/local-operator.session").read_text().strip()
    return {"Cookie": "__Host-masc_session=" + session}


def signed_in_health():
    # The operator session stays on the same loopback origin as masc login.
    with closing(HTTPConnection("127.0.0.1", port, timeout=10)) as connection:
        connection.request("GET", "/health", headers=operator)
        with connection.getresponse() as response:
            if response.status != 200:
                raise SystemExit(f"installed server refused its health (HTTP {response.status})")
            return json.load(response)


def get_dashboard():
    with urllib.request.urlopen(base_url + "/dashboard", timeout=10) as response:
        return response.read(), response.status, response.headers


def render_installed_index(bundle_index, policy):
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


readiness = json.loads(get("/health/ready"))
if not isinstance(readiness, dict) or readiness.get("ready") is not True:
    raise SystemExit("installed server is not ready for dashboard verification")
operator = operator_session()
health = signed_in_health()
if not isinstance(health, dict) or "build" not in health:
    raise SystemExit("server answered the public health probe, which names no build")
if health["build"]["binary_commit"] != receipt["source_commit"]:
    raise SystemExit("running binary commit differs from installed receipt")
if Path(health["build"]["executable_path"]).resolve() != binary:
    raise SystemExit("smoke is not running the installed binary")
if hashlib.sha256(binary.read_bytes()).hexdigest() != receipt["binary_sha256"]:
    raise SystemExit("installed binary digest differs")
installed = health["dashboard_surface"]["installed_release"]
if installed["kind"] != "installed_release" or installed["status"] != "verified":
    print("installed_release diagnostics: " + json.dumps(installed, sort_keys=True), file=sys.stderr)
    raise SystemExit("runtime did not select a verified installed release")
if Path(installed["release_root"]) != binary.parent:
    raise SystemExit("runtime selected another installed release root")
if installed["receipt_sha256"] != hashlib.sha256((binary.parent / "release.json").read_bytes()).hexdigest():
    raise SystemExit("runtime receipt differs from installed receipt")
index_path = binary.parent / "assets/dashboard/index.html"
bundle_index = index_path.read_bytes()
bundle_index_sha256 = hashlib.sha256(bundle_index).hexdigest()
if bundle_index_sha256 != files["index.html"]["sha256"]:
    raise SystemExit("installed dashboard index differs from receipt")


def verify_served_index():
    index, dashboard_status, dashboard_headers = get_dashboard()
    expected_index = render_installed_index(bundle_index, dashboard_headers.get("Content-Security-Policy", ""))
    if index == expected_index:
        return index

    print("installed dashboard mismatch diagnostics:", file=sys.stderr)
    print(f"HTTP status: {dashboard_status}", file=sys.stderr)
    print(f"HTTP headers: {json.dumps(dict(dashboard_headers.items()), sort_keys=True)}", file=sys.stderr)
    print(f"served body: length={len(index)} sha256={hashlib.sha256(index).hexdigest()}", file=sys.stderr)
    print(f"expected body: length={len(expected_index)} sha256={hashlib.sha256(expected_index).hexdigest()}", file=sys.stderr)
    print(f"served body first 200 bytes: {index[:200]!r}", file=sys.stderr)
    raise SystemExit("served dashboard index differs from installed bundle")


class References(HTMLParser):
    def __init__(self):
        super().__init__()
        self.paths = set()

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        value = attrs.get("src") if tag == "script" else attrs.get("href") if tag == "link" else None
        if value and value.startswith("/dashboard/assets/"):
            self.paths.add(value.removeprefix("/dashboard/"))


references = References()
references.feed(verify_served_index().decode())
if not references.paths:
    raise SystemExit("dashboard references no packaged assets")
for relative in references.paths:
    if relative not in files or hashlib.sha256(get("/dashboard/" + relative)).hexdigest() != files[relative]["sha256"]:
        raise SystemExit("served dashboard resource differs from installed bundle")
if health["dashboard_surface"]["status"] != "ok":
    raise SystemExit("installed dashboard health is not ok; do not fabricate freshness")
if not args.exercise_corruption:
    print(json.dumps({
        "scope": "Read-only installed binary, readiness and served dashboard binding; no Item behavior check",
        "source_commit": receipt["source_commit"],
        "binary_sha256": receipt["binary_sha256"],
        "receipt_sha256": installed["receipt_sha256"],
        "dashboard_index_sha256": bundle_index_sha256,
        "referenced_assets_checked": len(references.paths),
        "passed": True,
    }, sort_keys=True))
    raise SystemExit(0)
# Deliberately corrupt only the isolated installed fixture. Every response must
# fail closed even if a same-named unbound fallback is available in cwd.
fixture = Path.cwd() / "assets/dashboard"
fixture.mkdir(parents=True)
(fixture / "index.html").write_bytes(b"wrong cwd fallback")
original_stat = index_path.stat()
receipt_path = binary.parent / "release.json"
original_receipt = receipt_path.read_bytes()


def primed():
    # Read health while the release is intact, so both the surface cache and the
    # response cache hold "ok" when the fixture is broken next. The pause lets the
    # restored files settle enough to be cached.
    time.sleep(0.2)
    for _ in range(2):
        surface = signed_in_health()["dashboard_surface"]
        if surface["status"] != "ok":
            raise SystemExit("intact installed release health is not ok: " + json.dumps(surface, sort_keys=True))


def unavailable(case):
    try:
        get("/dashboard")
    except urllib.error.HTTPError as error:
        if error.code != 503:
            raise SystemExit("invalid installed binding did not return 503")
    else:
        raise SystemExit("invalid installed binding served dashboard bytes")
    surface = signed_in_health()["dashboard_surface"]
    if surface["status"] != "unavailable" or surface["installed_release"]["status"] != "unavailable":
        print(f"dashboard_surface after {case}: {json.dumps(surface, sort_keys=True)}", file=sys.stderr)
        raise SystemExit(f"invalid installed binding lacks unavailable evidence ({case})")


try:
    primed()
    index_path.write_bytes(b"corrupt installed index")
    unavailable("corrupt index")
finally:
    index_path.write_bytes(bundle_index)
    os.utime(index_path, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns))
try:
    primed()
    receipt_path.unlink()
    unavailable("missing receipt")
finally:
    receipt_path.write_bytes(original_receipt)
verify_served_index()
print(f"install-smoke: actual installed commit/index and {len(references.paths)} assets match; corruption and missing receipt fail closed")
