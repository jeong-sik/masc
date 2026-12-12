#!/usr/bin/env python3
"""Package the booking desk without creating, starting or replacing any Keeper."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import tomllib

ADDONS = Path(__file__).resolve().parents[1] / "addons"
HERE = ADDONS / "radio-live"
DJ = ADDONS / "radio-dj"
sys.dont_write_bytecode = True
sys.path[:0] = [str(HERE), str(DJ), str(ADDONS)]

from booking import MANAGERS
from peer import read_peers
from exchange import directory, handle, workspace_root
from patchbay_signal import signing_key
from radio_plan import Plan, plain
from worker import NAME, binding, ledger_binding

SOURCES = ("radio_plan.py", "booking.py", "exchange.py", "microphone.py", "worker.py",
           "peer.py", "panel_link.py", "peers.toml", "formats.toml", "presenters.toml", "skills/radio-live/SKILL.md")


def routes(guests, peers=()):
    outputs = ""
    hooks = ""
    patch = '[patch]\nname = "생방송 진행 섭외"\nenabled = true\noperator_authority = false\n'
    deliveries = [(name, binding(name, name in peers), "now") for name in [*guests, *peers]]
    if peers:
        deliveries += [(name, ledger_binding(name), "carry") for name in guests]
    for name, key, wake in deliveries:
        # A generic Patchbay webhook notice names its output. The add-on's
        # actual inbox belongs in that name, with zero listener payload.
        output = key + "-keeper_peer_inbox" if name in peers else key
        outputs += f'\n[world.outputs.{output}]\nlanes = ["live/{output}"]\n'
        hooks += (f'\n[[webhooks]]\nid = "{key}"\ndirection = "inbound"\nprotocol = "masc_v1"\n'
                  f'identity = {{ kind = "installation" }}\noutput_id = "{output}"\nsecret_name = "signing"\n')
        patch += (f'\n[[cables]]\nid = "{key}"\nfrom = "addon:{NAME}/{NAME}.out.{output}"\n'
                  f'to = "keeper:{name}.in.inbox"\nwake = "{wake}"\nwhen = "any"\nexclude_actor = false\n')
    return outputs, hooks, patch


def prepare(base, port, exchange, *, source=HERE, panel=None):
    return _prepare(base, workspace_root(base), port, exchange, source=source, panel=panel)


def _prepare(base, workspace, port, exchange, *, source=HERE, panel=None):
    if not (workspace / "config").is_dir() or not 0 < port <= 65535:
        raise ValueError("Check the MASC workspace and port")
    folder = directory(exchange)
    Plan.load(source / "formats.toml")
    guests = tomllib.loads((source / "presenters.toml").read_text())["presenters"]
    if not guests or set(guests).intersection(MANAGERS):
        raise ValueError("Select at least one outside presenter")
    for name, credit in guests.items():
        handle(name)
        plain(credit, 40)
    panel = panel or source / "peers.toml"
    _, peers = read_peers(panel)
    if set(peers).intersection((*MANAGERS, *guests)):
        raise ValueError("A guest panelist must be a separate Keeper")
    outputs, hooks, patch = routes(guests, peers)
    manifest = (source / "lane.toml").read_text()
    command = tomllib.loads(manifest)["command"]
    command[0] = str(Path(sys.executable).resolve())
    command += ["--base-path", str(base), "--masc-port", str(port), "--exchange", str(folder)]
    template = "\n".join("command = " + json.dumps(command, ensure_ascii=False)
                         if line.startswith("command = ") else line for line in manifest.splitlines()) + "\n" + outputs
    payload = {f: (source / f).read_bytes() for f in SOURCES}
    payload["peers.toml"] = panel.read_bytes()
    payload["protocol.py"] = (ADDONS / "protocol.py").read_bytes()
    for name in ("inputs.py", "radio_mcp.py", "patchbay_signal.py"):
        payload[name] = (DJ / name).read_bytes()
    payload["lane.toml"] = template.encode()
    h = hashlib.sha256()
    for name, raw in sorted(payload.items()):
        h.update(name.encode() + b"\0" + hashlib.sha256(raw).digest())
    revision = h.hexdigest()
    payload["lane.toml"] = template.replace('revision = "0.1.0"', f'revision = "{revision}"', 1).encode()
    if tomllib.loads(payload["lane.toml"].decode())["revision"] != revision:
        raise ValueError("Unexpected Lane template")
    packages = directory(workspace / "packages" / NAME)
    target = packages / revision
    if not target.exists():
        with tempfile.TemporaryDirectory(dir=packages) as staging:
            temp = Path(staging) / "desk"
            for name, raw in payload.items():
                path = temp / name
                path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                path.write_bytes(raw)
            temp.rename(target)
    if target.is_symlink() or any(p.is_symlink() for p in target.rglob("*")):
        raise ValueError("The installed package must contain regular files only")
    actual = {p.relative_to(target).as_posix(): p.read_bytes() for p in target.rglob("*") if p.is_file()}
    if actual != payload:
        raise ValueError("Installed package mismatch")
    declaration = (f'id = "{NAME}"\nrun_id = "{NAME}"\noperator_authority = true\n'
                   f'manifest_path = {json.dumps(str(target / "lane.toml"), ensure_ascii=False)}\n'
                   f'{hooks}\n[binding]\nsources = []\n')
    for body in (declaration, patch):
        tomllib.loads(body)
    return guests, declaration, patch


def provision(workspace, guests, peers=()):
    for presenter in [*guests, *peers]:
        signing_key(workspace, NAME, binding(presenter, presenter in peers), create=True)
    if peers:
        for presenter in guests:
            signing_key(workspace, NAME, ledger_binding(presenter), create=True)


def install(args):
    base = args.base_path.resolve(strict=True)
    workspace = workspace_root(base)
    guests, declaration, patch = _prepare(base, workspace, args.masc_port,
                                          args.exchange.expanduser().absolute(), panel=args.peers)
    config = base / Path(os.environ.get("MASC_CONFIG_DIR") or workspace / "config").expanduser()
    files = {config / kind / f"{NAME}.toml": body for kind, body in
             (("patches", patch), ("lane-addons", declaration))}
    # Use the reviewed package even if an operator edits the source list concurrently.
    staged = Path(tomllib.loads(declaration)["manifest_path"]).with_name("peers.toml")
    if args.provision_only:
        provision(workspace, guests, read_peers(staged)[1])
        return
    if args.write:
        for path, text in files.items():
            if path.is_symlink() or (path.exists() and path.read_text() != text):
                raise ValueError(f"Existing declaration differs. Review with the operator editor at {path}")
        provision(workspace, guests, read_peers(staged)[1])
        for path, body in files.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            if not path.exists():
                with tempfile.TemporaryDirectory(dir=path.parent) as staging:
                    temp = Path(staging) / path.name
                    temp.write_text(body)
                    os.link(temp, path)
    else:
        for path, body in files.items():
            print(f"# {path}\n{body}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", type=Path, required=True)
    parser.add_argument("--masc-port", type=int, required=True)
    parser.add_argument("--exchange", type=Path, required=True)
    parser.add_argument("--peers", type=Path, help="Optional invited panelists and agreed KST slots")
    change = parser.add_mutually_exclusive_group()
    change.add_argument("--write", action="store_true", help="Provision keys and install fresh declarations")
    change.add_argument("--provision-only", action="store_true",
                        help="Provision missing webhook keys without changing existing bindings or declarations")
    os.umask(0o077)
    try:
        install(parser.parse_args())
    except (ValueError, OSError) as error:
        parser.error(str(error))
