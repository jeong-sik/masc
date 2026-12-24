#!/usr/bin/env python3
"""Prepare the native Music Studio Lane and print its workspace declaration."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import tomllib


def _normalize_homebrew_cellar(path: Path) -> Path:
    """Map a versioned Homebrew Cellar executable back to its stable bin/ or opt/ symlink."""
    # A venv python is a symlink to its base interpreter, so samefile() matches
    # <prefix>/bin/python3 too. That path has lost pyvenv.cfg, which Python looks
    # for beside the executable or one directory up (PEP 405). Keep the venv path.
    if (path.parent / "pyvenv.cfg").is_file() or (path.parent.parent / "pyvenv.cfg").is_file():
        return path
    parts = path.parts
    if len(parts) < 6 or parts[-2] != "bin":
        return path
    exe_name = parts[-1]
    for idx in range(1, len(parts) - 3):
        if parts[idx] == "Cellar":
            prefix = Path(*parts[:idx])
            formula = parts[idx + 1]
            for stable in (prefix / "bin" / exe_name, prefix / "opt" / formula / "bin" / exe_name):
                try:
                    if stable.is_file() and os.access(stable, os.X_OK) and os.path.samefile(stable, path):
                        return stable
                except OSError:
                    continue
            break
    return path


def _stable_executable_path(raw_path: str, label: str) -> str:
    """Return an absolute executable path without dereferencing symlinks into versioned Cellar dirs."""
    abs_path = Path(os.path.abspath(os.path.expanduser(raw_path)))
    try:
        parent_resolved = abs_path.parent.resolve(strict=True)
    except OSError as exc:
        raise ValueError(f"{label} is not an executable file: {raw_path}") from exc
    preserved = parent_resolved / abs_path.name
    if not preserved.is_file() or not os.access(preserved, os.X_OK):
        raise ValueError(f"{label} is not an executable file: {raw_path}")
    return str(_normalize_homebrew_cellar(preserved))


def package_files(companion, project_root):
    source = Path(__file__).resolve().parents[1] / "addons"
    package = source / "music-studio"
    node = shutil.which("node")
    if not node:
        raise ValueError("Install Node.js and the Music Studio companion first")
    stable_node = _stable_executable_path(node, "node")
    stable_python = _stable_executable_path(sys.executable, "python")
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
    argv = [stable_python, "-B", "server.py", "--node", stable_node,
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
    files = {
        "lane.toml": manifest.encode(),
        "protocol.py": (source / "protocol.py").read_bytes(),
        "lane_worker_wire.py": (source / "lane_worker_wire.py").read_bytes(),
        "studio_diagnostics.py": diagnostic_module,
    }
    for path in sorted(package.rglob("*")):
        if path.is_symlink():
            raise ValueError(f"Refusing symlinked Music Studio package file: {path}")
        if not path.is_file():
            continue
        rel = path.relative_to(package)
        if ("__pycache__" in rel.parts
                or path.suffix in (".pyc", ".pyo")
                or path.name == ".DS_Store"
                or rel.as_posix() == "lane.toml"
                or (len(rel.parts) == 1 and path.suffix == ".md")):
            continue
        files[rel.as_posix()] = path.read_bytes()
    return files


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
            dest = stage / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(data)
        try:
            stage.rename(target)
        except OSError:
            if not target.is_dir():
                raise
    if target.is_symlink() or {
        p.relative_to(target).as_posix() for p in target.rglob("*") if p.is_file()
    } != set(files):
        raise ValueError(f"Unexpected files in Music Studio Lane package at {target}")
    if any((target / name).is_symlink() or (target / name).read_bytes() != data
           for name, data in files.items()):
        raise ValueError(f"Existing package does not match its revision at {target}")
    return target / "lane.toml"


def lane_addons_directory(workspace):
    return workspace / "config" / "lane-addons"


def default_declaration_text(manifest):
    return (
        'id = "music-studio"\n'
        'run_id = "music-studio"\n'
        'operator_authority = true\n'
        "manifest_path = " + json.dumps(str(manifest), ensure_ascii=False) + "\n"
        "\n[binding]\nsources = []\n"
    )


def find_existing_declaration(directory):
    if directory.is_symlink():
        raise ValueError(f"Refusing symlinked declaration directory: {directory}")
    if not directory.exists():
        return None
    if not directory.is_dir():
        raise ValueError(f"Configuration path is not a directory: {directory}")
    matches = []
    for entry in sorted(directory.iterdir(), key=lambda path: path.name):
        if not entry.name.endswith(".toml"):
            continue
        if entry.is_symlink() or not entry.is_file():
            if entry.name == "music-studio.toml":
                raise ValueError(f"Refusing non-regular declaration file: {entry}")
            continue
        text = entry.read_text(encoding="utf-8")
        try:
            parsed = tomllib.loads(text)
        except tomllib.TOMLDecodeError as error:
            if entry.name == "music-studio.toml":
                raise ValueError(f"Cannot parse {entry}: {error}") from error
            continue
        if parsed.get("id") == "music-studio":
            matches.append((entry, text, parsed))
    if len(matches) > 1:
        raise ValueError('Multiple Lane declarations claim id = "music-studio"')
    return matches[0] if matches else None


def is_workspace_managed_declaration(directory, workspace, parsed):
    if (
        parsed.get("id") != "music-studio"
        or parsed.get("run_id") != "music-studio"
        or parsed.get("operator_authority") is not True
        or not isinstance(parsed.get("manifest_path"), str)
    ):
        return False
    raw = Path(parsed["manifest_path"])
    resolved = raw.resolve(strict=False) if raw.is_absolute() else (directory / raw).resolve(strict=False)
    packages_root = workspace / "packages" / "music-studio"
    return (
        resolved.name == "lane.toml"
        and resolved.parent.parent == packages_root
        and bool(re.fullmatch(r"[0-9a-f]{64}", resolved.parent.name))
    )


def rewrite_manifest_path(source_text, parsed, manifest):
    table_match = re.search(r"(?m)^[ \t]*\[", source_text)
    head = source_text[: table_match.start()] if table_match else source_text
    tail = source_text[table_match.start() :] if table_match else ""
    replacement = json.dumps(str(manifest), ensure_ascii=False)
    new_head, count = re.subn(
        r"(?m)^([ \t]*manifest_path[ \t]*=[ \t]*).*$",
        lambda match: match.group(1) + replacement,
        head,
    )
    if count != 1:
        raise ValueError("Music Studio declaration lacks a single top-level manifest_path line")
    updated = new_head + tail
    if not updated.endswith("\n"):
        updated += "\n"
    updated_parsed = tomllib.loads(updated)
    if updated_parsed.get("manifest_path") != str(manifest) or {
        key: value for key, value in updated_parsed.items() if key != "manifest_path"
    } != {key: value for key, value in parsed.items() if key != "manifest_path"}:
        raise ValueError("Updated Music Studio declaration altered fields other than manifest_path")
    return updated


def write_declaration_atomic(target, content):
    parent = target.parent
    if parent.is_symlink():
        raise ValueError(f"Refusing symlinked declaration directory: {parent}")
    if target.is_symlink():
        raise ValueError(f"Refusing symlinked declaration file: {target}")
    parent.mkdir(parents=True, exist_ok=True)
    mode = None
    if target.exists():
        if not target.is_file():
            raise ValueError(f"Refusing non-regular declaration file: {target}")
        mode = stat.S_IMODE(target.stat().st_mode)
        if target.read_text(encoding="utf-8") == content:
            return False
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", prefix=".music-studio-", suffix=".tmp", dir=parent, delete=False
        ) as handle:
            tmp_path = Path(handle.name)
            handle.write(content.encode("utf-8"))
            handle.flush()
            os.fsync(handle.fileno())
        if mode is not None:
            os.chmod(tmp_path, mode)
        os.replace(tmp_path, target)
        tmp_path = None
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink()
            except OSError:
                pass
    dir_fd = os.open(parent, os.O_RDONLY)
    try:
        try:
            os.fsync(dir_fd)
        except OSError:
            pass
    finally:
        os.close(dir_fd)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", type=Path, required=True, help="workspace containing .masc")
    parser.add_argument("--companion", type=Path, help="installed masc-alphatex launcher (default: from PATH)")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--write",
        action="store_true",
        help="write or update the workspace music-studio declaration TOML atomically",
    )
    mode.add_argument(
        "--update-existing",
        action="store_true",
        help="refresh an existing workspace-managed music-studio declaration in place; no-op when absent",
    )
    args = parser.parse_args()
    executable = args.companion or shutil.which("masc-alphatex")
    if not executable:
        parser.error("Run scripts/install-alphatex.sh or specify --companion")
    workspace = (args.base_path.expanduser() / ".masc").resolve()
    if not workspace.is_dir():
        parser.error(f"No MASC workspace at {workspace}")
    try:
        directory = lane_addons_directory(workspace)
        if args.update_existing:
            existing = find_existing_declaration(directory)
            if existing is None:
                return
            decl_path, source_text, parsed = existing
            if not is_workspace_managed_declaration(directory, workspace, parsed):
                raise ValueError(f"Refusing to auto-update custom Music Studio declaration at {decl_path}")
            files = package_files(Path(executable).expanduser(), workspace / "music" / "projects")
            manifest = publish(workspace / "packages" / "music-studio", files)
            updated = rewrite_manifest_path(source_text, parsed, manifest)
            if write_declaration_atomic(decl_path, updated):
                print(f"Updated Music Studio declaration: {decl_path}", file=sys.stderr)
            return

        existing = None
        if args.write:
            existing = find_existing_declaration(directory)
            if existing is not None:
                decl_path, source_text, parsed = existing
                if not is_workspace_managed_declaration(directory, workspace, parsed):
                    raise ValueError(f"Refusing to overwrite custom Music Studio declaration at {decl_path}")
            else:
                decl_path = directory / "music-studio.toml"
                if decl_path.exists() or decl_path.is_symlink():
                    raise ValueError(f"Refusing to overwrite unrelated file at {decl_path}")

        files = package_files(Path(executable).expanduser(), workspace / "music" / "projects")
        manifest = publish(workspace / "packages" / "music-studio", files)
        if args.write:
            declaration_text = (
                rewrite_manifest_path(source_text, parsed, manifest)
                if existing is not None
                else default_declaration_text(manifest)
            )
            write_declaration_atomic(decl_path, declaration_text)
            sys.stdout.write(declaration_text)
            return
    except (ValueError, OSError) as error:
        parser.exit(1, f"{error}\n")
    sys.stdout.write(default_declaration_text(manifest))


if __name__ == "__main__":
    main()
