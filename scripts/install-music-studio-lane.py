#!/usr/bin/env python3
"""Prepare the native Music Studio Lane and print its workspace declaration."""
import argparse
import hashlib
import json
import re
from pathlib import Path
import shutil
import sys
import tempfile
import tomllib


def package_files(companion, project_root):
    source = Path(__file__).resolve().parents[1] / "addons"
    package = source / "music-studio"
    node = shutil.which("node")
    if not node:
        raise ValueError("Install Node.js and the Music Studio companion first")
    runtime = companion.resolve(strict=True).parent
    if (not (runtime / ".installed").is_file() or not (runtime / "studio-command.mjs").is_file()
            or not (runtime / "viewer.mjs").samefile(companion)):
        raise ValueError("Select the installed masc-alphatex launcher from scripts/install-alphatex.sh")
    if not re.fullmatch(r"[0-9a-f]{64}", runtime.name):
        raise ValueError("Music Studio requires a revisioned companion installation")
    diagnostic_module = (source.parent / "tools" / "alphatex" / "studio_diagnostics.py").read_bytes()
    installed_module = runtime / "studio_diagnostics.py"
    if not installed_module.is_file() or installed_module.read_bytes() != diagnostic_module:
        raise ValueError("Update the installed Music Studio companion to match this Lane's diagnostic protocol")
    argv = [sys.executable, "-B", "server.py", "--node", str(Path(node).resolve()),
            "--companion", str(runtime), "--project-root", str(project_root)]
    template = (package / "lane.toml").read_text()
    old = 'command = ["python3", "server.py"]'
    if template.splitlines().count(old) != 1:
        raise ValueError("Music Studio Lane manifest lacks its expected entry point")
    manifest = template.replace(old, "command = " + json.dumps(argv, ensure_ascii=False))
    manifest = manifest.replace('revision = "' + tomllib.loads(template)["revision"] + '"',
                                'revision = "' + runtime.name + '"', 1)
    metadata = tomllib.loads(manifest)
    if metadata["command"] != argv or metadata["revision"] != runtime.name:
        raise ValueError("Cannot encode worker paths in the Lane manifest")
    return {"lane.toml": manifest.encode(), "protocol.py": (source / "protocol.py").read_bytes(),
            "server.py": (package / "server.py").read_bytes(),
            "arrangement_requests.py": (package / "arrangement_requests.py").read_bytes(),
            "keeper_access.py": (package / "keeper_access.py").read_bytes(),
            "studio_diagnostics.py": diagnostic_module,
            "studio-action.mjs": (package / "studio-action.mjs").read_bytes()}


def publish(root, files):
    digest = hashlib.sha256()
    for name, data in sorted(files.items()):
        digest.update(name.encode() + b"\0" + data + b"\0")
    target = root / digest.hexdigest()
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".prepare-", dir=root) as temporary:
        stage = Path(temporary) / "package"
        stage.mkdir()
        for name, data in files.items():
            (stage / name).write_bytes(data)
        try:
            stage.rename(target)
        except OSError:
            if not target.is_dir():
                raise
    if target.is_symlink() or {file.name for file in target.iterdir()} != set(files):
        raise ValueError(f"Unexpected files in Music Studio Lane package at {target}")
    if any((target / name).is_symlink() or (target / name).read_bytes() != data
           for name, data in files.items()):
        raise ValueError(f"Existing package does not match its revision at {target}")
    return target / "lane.toml"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", type=Path, required=True, help="workspace containing .masc")
    parser.add_argument("--companion", type=Path, help="installed masc-alphatex launcher (default: from PATH)")
    args = parser.parse_args()
    executable = args.companion or shutil.which("masc-alphatex")
    if not executable:
        parser.error("Run scripts/install-alphatex.sh or specify --companion")
    workspace = (args.base_path.expanduser() / ".masc").resolve()
    if not workspace.is_dir():
        parser.error(f"No MASC workspace at {workspace}")
    try:
        files = package_files(Path(executable).expanduser(), workspace / "music" / "projects")
        manifest = publish(workspace / "packages" / "music-studio", files)
    except (ValueError, OSError) as error:
        parser.exit(1, f"{error}\n")
    print('id = "music-studio"')
    print('run_id = "music-studio"')
    print('operator_authority = true')
    print("manifest_path = " + json.dumps(str(manifest), ensure_ascii=False))
    print('\n[binding]\nsources = []')


if __name__ == "__main__":
    main()
