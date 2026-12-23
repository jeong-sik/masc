#!/usr/bin/env python3
"""Publish the TRPG table Lane Add-on into a MASC workspace.

The package is published as it is in the repository (scripts/lib/trpg_table_package.py)
and the patch is scripts/lib/trpg_table_patch.py.
Its worker runs as a host process, so the published package directory is the
installed worker and its log is a plain file in the state directory the host
names.

Without a mode flag this prints the plan, with what would be refused, and
writes nothing. `--write` publishes the package and writes the declaration
and the Patchbay patch. `--update-existing` moves a declaration this script
wrote to the current package revision. Only what this script wrote is
replaced: a declaration or a patch someone edited by hand is refused.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import stat
import sys
import tempfile
import tomllib

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import trpg_table_package as package  # noqa: E402
import trpg_table_patch as patch_module  # noqa: E402

INSTALLATION = package.INSTALLATION
SLUG = re.compile(r"[a-z0-9]+(-[a-z0-9]+)*")
# The models the package asks: the narrator of each scene, and the painter of
# its picture in a campaign opened with pictures. Without the draw table the host
# keeps trying the oldest picture, one record per try. The same model may do both.
# A model that thinks before it answers spent 8,570 to 13,964 tokens on each
# picture it answered, and one in ten ran out at 16384 before answering (RFC
# §6.1): draw takes twice that.
MODEL_TABLES = """[runtime.addon_exact_lanes.trpg-table.narrate]
steps = [{ service = "<service>", model = "<model>" }]
max_output_tokens = 8192

[runtime.addon_exact_lanes.trpg-table.draw]
steps = [{ service = "<service>", model = "<model>" }]
max_output_tokens = 32768
"""
# A picture is asked beside the next narration, so the host runs two model
# outputs at once: one alone would hold the narration behind each picture.
IN_FLIGHT = 2
NO_PATCH = "No patch written: pass --player to wake a Keeper when a scene is narrated."
# What the server refuses a player Keeper without: docker and microvm name an image, remote_ssh an
# endpoint, microvm on Linux a backend, and every profile a network mode.
KEEPER_CREATE = (
    "masc keeper-create --base-path {workspace} --name <keeper> --activation-mode on_demand "
    "--sandbox-profile <docker|microvm|remote_ssh> --sandbox-image <image> "
    "--network-mode <none|inherit|policy> "
    f"--skill {package.PLAYER_SKILL} --instructions \"<what this character is and does>\""
)
KEEPER_CREATE_OTHER_CONFIG_DIR = (
    "Declare it under that config dir: masc keeper-create writes through the running server, "
    "which does not read --config-dir.")


def slug(value: str, label: str) -> str:
    if not SLUG.fullmatch(value) or len(value) > 64:
        raise ValueError(f"{label} is lowercase letters, digits and single hyphens: {value!r}")
    return value


def player_name(value: str) -> str:
    """A Keeper identity follows Keeper_id.Keeper_name, including dots in Patchbay addresses."""
    reserved = {".", "..", "tool_usage", ".shutdown-operations", ".configuration-removals"}
    if not re.fullmatch(r"[a-z0-9._-]{1,128}", value) or value in reserved:
        raise ValueError(f"Invalid Keeper name for --player: {value!r}")
    return value


def config_dir(workspace: Path, explicit: Path | None) -> Path:
    if explicit is not None:
        return explicit.expanduser().resolve()
    return workspace / "config"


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
        try:
            text = entry.read_bytes().decode("utf-8")
            parsed = tomllib.loads(text)
        except (UnicodeDecodeError, tomllib.TOMLDecodeError) as error:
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


def rewrite_manifest_path(source: str, parsed: dict[str, object], manifest: Path, where: Path) -> str:
    """The same declaration naming the new manifest and running at least
    IN_FLIGHT model outputs at once, and nothing else changed. An operator's
    larger number stays as it is."""
    table = re.search(r"(?m)^[ \t]*\[", source)
    head, tail = (source[: table.start()], source[table.start():]) if table else (source, "")
    replacement = json.dumps(str(manifest), ensure_ascii=False)
    head, count = re.subn(r"(?m)^([ \t]*manifest_path[ \t]*=[ \t]*).*$", lambda match: match.group(1) + replacement, head)
    if count != 1:
        raise ValueError(f"Cannot move {where}: it lacks a single top-level manifest_path line")
    declared = parsed.get("max_exact_in_flight")
    in_flight = declared if isinstance(declared, int) and not isinstance(declared, bool) and declared >= IN_FLIGHT \
        else IN_FLIGHT
    if declared is None:
        head = re.sub(r"(?m)^([ \t]*manifest_path[ \t]*=.*)$",
                      lambda match: f"{match.group(1)}\nmax_exact_in_flight = {IN_FLIGHT}", head)
    elif declared != in_flight:
        head, count = re.subn(r'(?m)^([ \t]*"?max_exact_in_flight"?[ \t]*=[ \t]*)[^#\r\n]*?([ \t]*(#.*)?)$',
                              lambda match: f"{match.group(1)}{IN_FLIGHT}{match.group(2)}", head)
        if count != 1:
            raise ValueError(f"Cannot move {where}: it lacks a single top-level max_exact_in_flight line")
    updated = head + tail
    if not updated.endswith("\n"):
        updated += "\n"
    try:
        reparsed = tomllib.loads(updated)
    except tomllib.TOMLDecodeError as error:
        raise ValueError(f"Cannot move {where}: its manifest_path or max_exact_in_flight line would not parse "
                         f"({error})") from error
    managed = ("manifest_path", "max_exact_in_flight")
    without = lambda text: {key: value for key, value in text.items() if key not in managed}  # noqa: E731
    if (reparsed.get("manifest_path"), reparsed.get("max_exact_in_flight")) != (str(manifest), in_flight) \
            or without(reparsed) != without(parsed):
        raise ValueError(f"Cannot move {where}: that would alter fields other than {' and '.join(managed)}")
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


def keeper_create(base_path: Path, config_from_flag: bool) -> str:
    """How to declare a player. The command goes through the running server, which reads the
    workspace's config dir and never this script's --config-dir."""
    if config_from_flag:
        return KEEPER_CREATE_OTHER_CONFIG_DIR
    # A path through a symlink followed by ".." must reach the same workspace as install().
    workspace = shlex.quote(str(base_path.expanduser().absolute()))
    return ("For remote_ssh, add --remote-endpoint <name>. For microvm on Linux, add "
            "--microvm-backend <backend>. With the server running, first run "
            + KEEPER_CREATE.format(workspace=workspace))


def declaration_text(manifest: Path, run_id: str) -> str:
    return (f'id = "{INSTALLATION}"\nrun_id = "{run_id}"\noperator_authority = true\n'
            f'manifest_path = {json.dumps(str(manifest), ensure_ascii=False)}\nmax_exact_in_flight = {IN_FLIGHT}\n\n'
            '[binding]\nsources = []\n')


def install(args: argparse.Namespace, addons: Path) -> int:
    workspace = (args.base_path.expanduser() / ".masc").resolve()
    if not workspace.is_dir():
        raise ValueError(f"No MASC workspace at {workspace}")
    config = config_dir(workspace, args.config_dir)
    directory, patch_path = config / "lane-addons", config / "patches" / f"{INSTALLATION}.toml"
    packages = workspace / "packages" / INSTALLATION
    existing = find_declaration(directory)
    if args.update_existing and existing is None:
        return 0

    files = package.package_files(addons)
    manifest = packages / package.digest_of(files) / "lane.toml"
    # A Keeper named twice gets one cable: the host refuses a patch with a duplicate cable id.
    players = list(dict.fromkeys(player_name(player) for player in args.player))
    run_id = INSTALLATION if args.run_id is None else slug(args.run_id, "--run-id")
    refused: list[str] = []
    if existing is None:
        path = directory / f"{INSTALLATION}.toml"
        if path.exists() or path.is_symlink():
            refused.append(f"Refusing to overwrite unrelated file at {path}")
        declaration = declaration_text(manifest, run_id)
    else:
        path, text, parsed = existing
        declared = parsed.get("run_id")
        if not is_managed(workspace, directory, parsed):
            refused.append(f"Refusing to replace a hand-written declaration at {path}")
        if args.run_id is not None and declared != run_id:
            refused.append(f"The declaration at {path} has run_id {declared!r}. --run-id {run_id!r} would move its "
                           "Patchbay addresses: edit the declaration by hand.")
        run_id = declared if isinstance(declared, str) else run_id
        declaration = rewrite_manifest_path(text, parsed, manifest, path)

    old_patch = None
    if players and patch_path.parent.is_symlink():
        refused.append(f"Refusing symlinked patch directory: {patch_path.parent}")
    elif players and patch_path.parent.exists() and not patch_path.parent.is_dir():
        refused.append(f"Expected a patch directory at {patch_path.parent}")
    elif patch_path.is_symlink():
        refused.append(f"Refusing symlinked patch file: {patch_path}")
    elif patch_path.exists() and not patch_path.is_file():
        refused.append(f"Refusing non-regular patch file: {patch_path}")
    elif patch_path.is_file():
        old_patch = patch_path.read_text(encoding="utf-8")
    own = old_patch is not None and patch_module.is_own_patch(old_patch, run_id)
    if players:
        patch = patch_module.patch_text(run_id, players,
                                      patch_module.patch_enabled(old_patch) if old_patch is not None and own
                                      else True)
        if old_patch is not None and not own and old_patch != patch:
            refused.append(f"Refusing to replace a patch that differs from this plan at {patch_path}")
    else:
        patch = old_patch if own else None   # what this script wrote stays; nothing else is touched
    missing = [player for player in players if not (config / "keepers" / f"{player}.toml").is_file()]
    if missing:
        refused.append(f"No Keeper declaration for {', '.join(missing)} under {config / 'keepers'}. "
                       f"{keeper_create(args.base_path, args.config_dir is not None)}")

    if not (args.write or args.update_existing):
        if manifest.parent.exists() or manifest.parent.is_symlink():
            try:
                package.check_published(manifest.parent, files)
            except ValueError as error:
                refused.append(str(error))
        print(f"# Plan for {workspace}. Nothing is written without --write or --update-existing.")
        print(f"# {len(files)} files -> {manifest.parent}")
        for line in refused:
            print(f"# Would be refused: {line}")
        print(f"\n{declaration}")
        if patch is None:
            print(f"# {NO_PATCH}\n")
        else:
            print(f"# {patch_path}{' (changed)' if patch != old_patch else ''}\n{patch}")
        print(f"# Add to {config / 'runtime.toml'}; this script does not edit it:\n{MODEL_TABLES}")
        return 1 if refused else 0
    if refused:
        raise ValueError("\n".join(refused))

    published = package.publish(packages, files)
    report = [f"Published {published.parent}"]
    if args.update_existing:
        if write_atomic(path, declaration):
            report.append(f"Updated {path}")
    else:
        write_atomic(path, declaration)
        report.append(f"Declaration {path}")
    if patch is None:
        report.append(NO_PATCH)
    else:
        report.append(f"Patch {patch_path}" if write_atomic(patch_path, patch) else f"Patch {patch_path} (unchanged)")
    report.append(f"Add to {config / 'runtime.toml'}:\n{MODEL_TABLES}")
    print("\n".join(report), file=sys.stderr)
    return 0


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base-path", type=Path, required=True, help="workspace containing .masc")
    parser.add_argument("--config-dir", type=Path, help="MASC config dir (default <base>/.masc/config)")
    parser.add_argument("--run-id", help="run id, for the Patchbay address of the installation "
                                         "(default trpg-table, or what an existing declaration says)")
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
