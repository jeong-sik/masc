#!/usr/bin/env python3
"""Publish the TRPG table Lane Add-on into a MASC workspace.

The package is published as it is in the repository (scripts/lib/trpg_table_package.py).
Its worker runs as a host process, so the published package directory is the
installed worker and its log is a plain file in the state directory the host names.

Without a mode flag this prints the plan and writes nothing. `--write`
publishes the package and writes the declaration and the Patchbay patch.
`--update-existing` moves a declaration this script wrote to the current
package revision.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
import tomllib

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import trpg_table_package as package  # noqa: E402

INSTALLATION, OUTPUT = package.INSTALLATION, "scene"
SLUG = re.compile(r"[a-z0-9]+(-[a-z0-9]+)*")
NARRATE_LANE = """[runtime.addon_exact_lanes.trpg-table.narrate]
slots = ["<runtime id>.<model id>"]
max_output_tokens = 8192
"""


def slug(value: str, label: str) -> str:
    if not SLUG.fullmatch(value) or len(value) > 64:
        raise ValueError(f"{label} is lowercase letters, digits and single hyphens: {value!r}")
    return value


def config_dir(base_path: Path, workspace: Path, explicit: Path | None) -> Path:
    if explicit is not None:
        return explicit.expanduser().resolve()
    raw = os.environ.get("MASC_CONFIG_DIR", "").strip()
    if not raw:
        return workspace / "config"
    candidate = Path(raw).expanduser()
    base = base_path.expanduser().resolve()
    return candidate if candidate.is_absolute() else base / candidate


def find_declaration(directory: Path) -> tuple[Path, str, dict[str, object]] | None:
    """The one declaration that claims this installation, or None."""
    if directory.is_symlink():
        raise ValueError(f"Refusing symlinked declaration directory: {directory}")
    if not directory.exists():
        return None
    if not directory.is_dir():
        raise ValueError(f"Configuration path is not a directory: {directory}")
    own = directory / f"{INSTALLATION}.toml"
    matches: list[tuple[Path, str, dict[str, object]]] = []
    for entry in sorted(directory.iterdir(), key=lambda path: path.name):
        if not entry.name.endswith(".toml"):
            continue
        if entry.is_symlink() or not entry.is_file():
            if entry == own:
                raise ValueError(f"Refusing non-regular declaration file: {entry}")
            continue
        text = entry.read_text(encoding="utf-8")
        try:
            parsed = tomllib.loads(text)
        except tomllib.TOMLDecodeError as error:
            if entry == own:
                raise ValueError(f"Cannot parse {entry}: {error}") from error
            continue
        if parsed.get("id") == INSTALLATION:
            matches.append((entry, text, parsed))
    if len(matches) > 1:
        raise ValueError(f"Multiple Lane declarations claim id = {INSTALLATION!r}")
    return matches[0] if matches else None


def is_managed(workspace: Path, directory: Path, parsed: dict[str, object]) -> bool:
    """Only a declaration this script wrote is replaced or moved by this script."""
    raw = parsed.get("manifest_path")
    if parsed.get("operator_authority") is not True or not isinstance(raw, str):
        return False
    path = Path(raw)
    resolved = path.resolve(strict=False) if path.is_absolute() else (directory / path).resolve(strict=False)
    return (resolved.name == "lane.toml" and resolved.parent.parent == workspace / "packages" / INSTALLATION
            and bool(re.fullmatch(r"[0-9a-f]{64}", resolved.parent.name)))


def rewrite_manifest_path(source: str, parsed: dict[str, object], manifest: Path) -> str:
    """The same declaration naming the new manifest, and nothing else changed."""
    table = re.search(r"(?m)^[ \t]*\[", source)
    head, tail = (source[: table.start()], source[table.start():]) if table else (source, "")
    replacement = json.dumps(str(manifest), ensure_ascii=False)
    head, count = re.subn(r"(?m)^([ \t]*manifest_path[ \t]*=[ \t]*).*$", lambda match: match.group(1) + replacement, head)
    if count != 1:
        raise ValueError(f"The {INSTALLATION} declaration lacks a single top-level manifest_path line")
    updated = head + tail
    if not updated.endswith("\n"):
        updated += "\n"
    reparsed = tomllib.loads(updated)
    without = lambda text: {key: value for key, value in text.items() if key != "manifest_path"}  # noqa: E731
    if reparsed.get("manifest_path") != str(manifest) or without(reparsed) != without(parsed):
        raise ValueError(f"Updating the {INSTALLATION} declaration altered fields other than manifest_path")
    return updated


def write_atomic(target: Path, content: str) -> bool:
    """Replace the file whole. False when it already held this content."""
    parent = target.parent
    if parent.is_symlink() or target.is_symlink():
        raise ValueError(f"Refusing symlinked path: {target}")
    parent.mkdir(parents=True, exist_ok=True)
    mode = None
    if target.exists():
        if not target.is_file():
            raise ValueError(f"Refusing non-regular file: {target}")
        mode = stat.S_IMODE(target.stat().st_mode)
        if target.read_text(encoding="utf-8") == content:
            return False
    temporary: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(mode="wb", prefix=f".{INSTALLATION}-", suffix=".tmp", dir=parent,
                                         delete=False) as handle:
            temporary = Path(handle.name)
            handle.write(content.encode("utf-8"))
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary, mode if mode is not None else 0o600)
        os.replace(temporary, target)
        temporary = None
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    descriptor = os.open(parent, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    except OSError:
        pass
    finally:
        os.close(descriptor)
    return True


def declaration_text(manifest: Path, run_id: str) -> str:
    return (f'id = "{INSTALLATION}"\nrun_id = "{run_id}"\noperator_authority = true\n'
            f'manifest_path = {json.dumps(str(manifest), ensure_ascii=False)}\n\n[binding]\nsources = []\n')


def patch_text(run_id: str, players: list[str]) -> str:
    """One cable per player, from the scene output to that Keeper's inbox."""
    source = f"addon:{run_id}/{INSTALLATION}.out.{OUTPUT}"
    cables = "".join(f'\n[[cables]]\nid = "{OUTPUT}-to-{player}"\nfrom = "{source}"\nto = "keeper:{player}.in.inbox"\n'
                     'wake = "now"\nwhen = "any"\nexclude_actor = false\n' for player in players)
    return f'[patch]\nname = "TRPG table"\nenabled = true\n{cables}'


def install(args: argparse.Namespace, addons: Path) -> int:
    workspace = (args.base_path.expanduser() / ".masc").resolve()
    if not workspace.is_dir():
        raise ValueError(f"No MASC workspace at {workspace}")
    config = config_dir(args.base_path, workspace, args.config_dir)
    directory, patch_path = config / "lane-addons", config / "patches" / f"{INSTALLATION}.toml"
    existing = find_declaration(directory)
    packages = workspace / "packages" / INSTALLATION
    if args.update_existing:
        if existing is None:
            return 0
        path, text, parsed = existing
        if not is_managed(workspace, directory, parsed):
            raise ValueError(f"Refusing to auto-update a hand-written declaration at {path}")
        if write_atomic(path, rewrite_manifest_path(text, parsed, package.publish(packages, package.package_files(addons)))):
            print(f"Updated {path}", file=sys.stderr)
        return 0

    files = package.package_files(addons)
    run_id = slug(args.run_id, "--run-id")
    for player in args.player:
        slug(player, "--player")
    if existing is None:
        path = directory / f"{INSTALLATION}.toml"
        if path.exists() or path.is_symlink():
            raise ValueError(f"Refusing to overwrite unrelated file at {path}")
        declaration = declaration_text(packages / package.digest_of(files) / "lane.toml", run_id)
    else:
        path, text, parsed = existing
        if not is_managed(workspace, directory, parsed):
            raise ValueError(f"Refusing to overwrite a hand-written declaration at {path}")
        declaration = rewrite_manifest_path(text, parsed, packages / package.digest_of(files) / "lane.toml")
        declared = parsed.get("run_id")
        run_id = declared if isinstance(declared, str) else run_id
    patch = patch_text(run_id, args.player)
    missing = [player for player in args.player if not (config / "keepers" / f"{player}.toml").is_file()]
    if patch_path.exists() and (not patch_path.is_file() or patch_path.read_text(encoding="utf-8") != patch):
        raise ValueError(f"Refusing to replace a patch that differs from this plan at {patch_path}")

    if not args.write:
        print(f"# Plan for {workspace}. Nothing is written without --write.")
        print(f"# {len(files)} files -> {packages / package.digest_of(files)}")
        if missing:
            print(f"# No Keeper declaration yet for {', '.join(missing)}; --write needs one under {config / 'keepers'}")
        print()
        print(declaration)
        players = f" for {', '.join(args.player)}" if args.player else " with no cable: pass --player"
        print(f"# {patch_path}{players}\n{patch}")
        print(f"# Add to {config / 'runtime.toml'}; this script does not edit it:\n{NARRATE_LANE}")
        return 0

    if missing:
        raise ValueError(f"No Keeper declaration for {', '.join(missing)} under {config / 'keepers'}")
    manifest = package.publish(packages, files)
    if patch_path.exists() or args.player:
        write_atomic(patch_path, patch)
    write_atomic(path, declaration)
    print(f"Published {manifest.parent}\nDeclaration {path}\nPatch {patch_path}", file=sys.stderr)
    print(f"Add to {config / 'runtime.toml'}:\n{NARRATE_LANE}", file=sys.stderr)
    return 0


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base-path", type=Path, required=True, help="workspace containing .masc")
    parser.add_argument("--config-dir", type=Path, help="MASC config dir (default <base>/.masc/config)")
    parser.add_argument("--run-id", default=INSTALLATION, help="run id, for the Patchbay address of the installation")
    parser.add_argument("--player", action="append", default=[], metavar="KEEPER",
                        help="a Keeper woken when a scene is narrated; repeat for each player")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--write", action="store_true", help="publish the package, write the declaration and the patch")
    mode.add_argument("--update-existing", action="store_true",
                      help="move a declaration this script wrote to the current package; no-op when absent")
    args = parser.parse_args()
    try:
        sys.exit(install(args, Path(__file__).resolve().parents[1] / "addons"))
    except (ValueError, OSError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
