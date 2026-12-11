#!/usr/bin/env python3
"""Prepare an immutable native Radio DJ package for one MASC workspace."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import tomllib

SOURCE = Path(__file__).resolve().parents[1] / "addons"
PACKAGE = SOURCE / "radio-dj"


def prepare(base_path, catalog, keeper, voice):
    if sys.version_info < (3, 11) or sys.platform != "darwin":
        raise ValueError("Radio DJ requires macOS and Python 3.11 or later")
    sys.dont_write_bytecode = True
    sys.path[:0] = [str(PACKAGE), str(SOURCE)]
    from radio import Catalog, MacPlayer, text

    text(keeper, "keeper")
    if keeper != keeper.strip():
        raise ValueError("Use the exact Keeper name")
    if voice is not None:
        text(voice, "voice")
    MacPlayer(voice)
    library = Catalog(catalog)
    for track in library.read().values():
        library.audio_path(track)

    workspace = base_path / ".masc"
    config_value = os.environ.get("MASC_CONFIG_DIR", "").strip()
    config = base_path / Path(config_value).expanduser() if config_value else workspace / "config"
    if not config.is_dir():
        raise ValueError("Initialize the target MASC workspace before installation")

    manifest = (PACKAGE / "lane.toml").read_text()
    command = tomllib.loads(manifest)["command"]
    command[0] = str(Path(sys.executable).resolve())
    command += ["--catalog", str(catalog), "--keeper", keeper]
    if voice is not None:
        command += ["--voice", voice]
    manifest = "\n".join("command = " + json.dumps(command, ensure_ascii=False)
                         if line.startswith("command = ") else line for line in manifest.splitlines()) + "\n"
    files = {"lane.toml": manifest.encode(),
             "protocol.py": (SOURCE / "protocol.py").read_bytes(),
             "radio.py": (PACKAGE / "radio.py").read_bytes(),
             "server.py": (PACKAGE / "server.py").read_bytes(),
             "skills/radio-dj/SKILL.md": (PACKAGE / "skills/radio-dj/SKILL.md").read_bytes()}
    digest = hashlib.sha256()
    for name, value in sorted(files.items()):
        digest.update(name.encode() + b"\x00" + value + b"\x00")
    revision = digest.hexdigest()
    manifest = manifest.replace('revision = "' + tomllib.loads(manifest)["revision"] + '"', f'revision = "{revision}"', 1)
    files["lane.toml"] = manifest.encode()

    packages = workspace / "packages" / "radio-dj"
    packages.mkdir(parents=True, exist_ok=True)
    target = packages / revision
    with tempfile.TemporaryDirectory(dir=packages, prefix=".prepare-") as scratch:
        stage = Path(scratch) / "package"
        for name, value in files.items():
            path = stage / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(value)
        try:
            stage.rename(target)
        except OSError:
            if not target.is_dir():
                raise
    if target.is_symlink() or any((target / name).is_symlink() or (target / name).read_bytes() != value
                                  for name, value in files.items()):
        raise ValueError("The installed Radio DJ package differs from its revision")

    declaration = ('id = "radio-dj"\nrun_id = "radio-dj"\noperator_authority = true\n'
                   + "manifest_path = " + json.dumps(str(target / "lane.toml"), ensure_ascii=False)
                   + "\n\n[binding]\nsources = []\n")
    return config / "lane-addons" / "radio-dj.toml", declaration


def install(path, declaration):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent, prefix=".radio-") as scratch:
        staged = Path(scratch) / path.name
        staged.write_text(declaration, encoding="utf-8")
        try:
            os.link(staged, path)
        except FileExistsError:
            if path.is_symlink() or path.read_text(encoding="utf-8") != declaration:
                raise ValueError(f"{path} already exists. Apply the prepared declaration through the MASC operator editor.") from None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", required=True, type=Path)
    parser.add_argument("--catalog", required=True, type=Path)
    parser.add_argument("--keeper", default="radio-dj")
    parser.add_argument("--voice", help="Installed macOS voice. Defaults to the system voice.")
    parser.add_argument("--write", action="store_true", help="Install a new declaration. Otherwise print it.")
    args = parser.parse_args()
    os.umask(0o077)
    try:
        path, declaration = prepare(args.base_path.expanduser().resolve(),
                                    args.catalog.expanduser().resolve(strict=True), args.keeper, args.voice)
        if args.write:
            install(path, declaration)
            print(f"Saved {path}", file=sys.stderr)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    print(declaration, end="")


if __name__ == "__main__":
    main()
