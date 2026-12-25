#!/usr/bin/env python3
# pyright: strict
"""Optional changelog fragments: check them, fold them into CHANGELOG.md.

Changelog fragments under `changelog.d/` are optional per pull request. Add a
descriptive `.md` file (for example `changelog.d/fix-timeout.md`) when a change
warrants a user-facing release note; omit it for docs, tests, chores, or
internal refactors.

A fragment is one or more `### <Section>` headings, each followed by bullets.
A bullet starts with `- ` and may continue on following non-blank lines. Legacy
PR-numbered filenames (`changelog.d/<PR>.md`) and legacy `### Exempt` files
remain accepted so existing fragments fold or clean up cleanly at release.

Modes:
  check [--dir D]                      refuse a malformed fragment
  check-files [FRAGMENT ...]           refuse a listed fragment that is malformed
  assemble [--dir D] [--changelog C] [--into V]
                                       fold fragments into [Unreleased], delete
                                       them; with --into V, fold them — and
                                       whatever [Unreleased] still holds —
                                       into the existing [V] section instead
  folded [--dir D] [--changelog C] [--delete] [--strict]
                                       list fragments whose entries already
                                       appear in CHANGELOG.md; --delete removes
                                       them, --strict exits 3 while any remain
                                       (exit 3, not 1: a crash is 1)
  unfolded [--dir D]                   exit 3 while a release fragment is left.
                                       The release candidate runs it, so an
                                       entry merged after the version bump is
                                       not lost from the release notes
"""

import argparse
import os
import pathlib
import re
import sys

FRAGMENT_DIR = "changelog.d"
CHANGELOG = "CHANGELOG.md"
UNRELEASED = "## [Unreleased]"

# The headings CHANGELOG.md releases already use, in the order a release
# section lists them.
SECTIONS = (
    "Upgrade notes",
    "Fresh state required",
    "Known issues",
    "Added",
    "Changed",
    "Deprecated",
    "Removed",
    "Fixed",
    "Performance",
    "Documentation",
    "Internal",
)

# Legacy exemption section still accepted for existing files in changelog.d/
# and silently discarded during `assemble`. New PRs simply omit a fragment.
EXEMPT_SECTION = "Exempt"
VALID_SECTIONS = (*SECTIONS, EXEMPT_SECTION)

FRAGMENT_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.md$")
PR_FRAGMENT_NAME = re.compile(r"^([1-9][0-9]*)\.md$")
SECTION_HEADING = "## [{}]"
# The terminal citation of a CHANGELOG entry line: "(#N)" or "(#N, ...)",
# where N is the entry's owner, optionally closed by sentence punctuation.
OWNER_CITE = re.compile(r"\(#([1-9][0-9]*)(?:, [^)]*)?\)\s*[.!]?\s*$")
# A bullet that ends with its PR number written bare ("… receipts. #58432").
BARE_OWNER_TAIL = re.compile(r"(?<=\s)#([1-9][0-9]*)([.!?]?)$")
# A bare fence line ("  ```" or "~~~"); group 1 is its indentation.
CODE_FENCE = re.compile(r"^([ \t]*)(?:`{3,}|~{3,})[ \t]*$")


# {section heading: [bullet text]}; a bullet keeps its continuation lines.
Sections = dict[str, list[str]]
EntryLocation = tuple[int, str]  # 1-based line and release heading
ReleaseEntries = dict[tuple[str, str], EntryLocation]


class FragmentError(Exception):
    pass


def is_exempt(sections: Sections) -> bool:
    """Return True when a parsed fragment uses the legacy `### Exempt` section."""
    return len(sections) == 1 and EXEMPT_SECTION in sections


def parse_fragment_text(path: pathlib.Path, content: str) -> Sections:
    """Return {section: [bullet text]} from fragment text or raise FragmentError."""
    if FRAGMENT_NAME.match(path.name) is None:
        raise FragmentError(
            f"{path}: a fragment must be a .md file in {FRAGMENT_DIR}/, "
            f"e.g. changelog.d/fix-timeout.md"
        )
    sections: Sections = {}
    section: str | None = None
    bullet: list[str] | None = None

    def close_bullet() -> None:
        if bullet is None or section is None:
            return
        text = "\n".join(bullet).rstrip()
        sections[section].append(text)

    for lineno, raw in enumerate(content.splitlines(), 1):
        line = raw.rstrip()
        if re.match(r"^#+ ", line):
            close_bullet()
            bullet = None
            heading = re.match(r"^### (.+)$", line)
            if heading is None or heading.group(1) not in VALID_SECTIONS:
                raise FragmentError(
                    f"{path}:{lineno}: expected '### <Section>' with Section one of "
                    f"{', '.join(SECTIONS)}; got {line!r}"
                )
            name: str = heading.group(1)
            if name in sections:
                raise FragmentError(f"{path}:{lineno}: section {name!r} appears twice")
            if (name == EXEMPT_SECTION and sections) or EXEMPT_SECTION in sections:
                raise FragmentError(
                    f"{path}:{lineno}: section {EXEMPT_SECTION!r} cannot be combined "
                    f"with release sections"
                )
            sections[name] = []
            section = name
        elif line.startswith("- "):
            if section is None:
                raise FragmentError(f"{path}:{lineno}: bullet before any '### <Section>'")
            close_bullet()
            bullet = [line]
        elif line == "":
            close_bullet()
            bullet = None
        else:
            if bullet is None:
                raise FragmentError(f"{path}:{lineno}: text outside a bullet: {line!r}")
            bullet.append(line)
    close_bullet()

    if not any(sections.values()):
        raise FragmentError(f"{path}: no bullets")
    empty = [name for name, bullets in sections.items() if not bullets]
    if empty:
        raise FragmentError(f"{path}: section without bullets: {', '.join(empty)}")
    return sections


def parse_fragment(path: pathlib.Path) -> Sections:
    """Return {section: [bullet text]} or raise FragmentError."""
    return parse_fragment_text(path, path.read_text(encoding="utf-8"))


def fragment_paths(directory: pathlib.Path) -> list[pathlib.Path]:
    if not directory.is_dir():
        return []

    def order(path: pathlib.Path) -> tuple[int, int, str]:
        # Misnamed files sort first so `check` surfaces them early; legacy
        # numeric fragments sort in PR order, followed by descriptive names.
        if FRAGMENT_NAME.match(path.name) is None:
            return (-1, 0, path.name)
        pr_match = PR_FRAGMENT_NAME.match(path.name)
        if pr_match is not None:
            return (0, int(pr_match.group(1)), path.name)
        return (1, 0, path.name)

    return sorted(
        (p for p in directory.iterdir() if p.is_file() and p.name != "README.md"),
        key=order,
    )


def load_all(directory: pathlib.Path) -> list[tuple[pathlib.Path, Sections]]:
    """[(path, sections)] in deterministic order, or raise listing every error."""
    loaded: list[tuple[pathlib.Path, Sections]] = []
    errors: list[str] = []
    for path in fragment_paths(directory):
        try:
            loaded.append((path, parse_fragment(path)))
        except FragmentError as err:
            errors.append(str(err))
    if errors:
        raise FragmentError("\n".join(errors))
    return loaded


def split_section(lines: list[str], heading: str) -> tuple[list[str], list[str], list[str]]:
    """Return (before, section body, after) around the first `## [<heading>]`."""
    wanted = re.escape(SECTION_HEADING.format(heading))
    match = re.compile(rf"^{wanted}(?: - .*)?$")
    start = next((i for i, line in enumerate(lines) if match.match(line.strip())), None)
    if start is None:
        raise FragmentError(f"{CHANGELOG}: no section '{SECTION_HEADING.format(heading)}'")
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("## [")),
               len(lines))
    return lines[: start + 1], lines[start + 1 : end], lines[end:]


def split_unreleased(lines: list[str]) -> tuple[list[str], list[str], list[str]]:
    """Return (before, unreleased body, after) around the [Unreleased] section."""
    releases = [i for i, line in enumerate(lines) if line.startswith("## [")]
    if not releases or lines[releases[0]].rstrip() != UNRELEASED:
        raise FragmentError(f"{CHANGELOG}: the first release heading must be '{UNRELEASED}'")
    return split_section(lines, "Unreleased")


def parse_body(body: list[str]) -> tuple[list[str], list[tuple[str, list[str]]]]:
    """Split a section body into (preamble, [(heading, [bullet text])])."""
    preamble: list[str] = []
    sections: list[tuple[str, list[list[str]]]] = []
    current: tuple[str, list[list[str]]] | None = None
    for line in body:
        heading = re.match(r"^### (.+)$", line.rstrip())
        if heading:
            current = (heading.group(1), [])
            sections.append(current)
        elif current is None:
            preamble.append(line)
        elif line.startswith("- "):
            current[1].append([line.rstrip()])
        elif line.strip() == "":
            continue
        elif current[1]:
            current[1][-1].append(line.rstrip())
        else:
            current[1].append([line.rstrip()])
    return preamble, [(name, ["\n".join(b) for b in bullets]) for name, bullets in sections]


def single_terminal_citation(bullet: str, number: str) -> str:
    """Return `bullet` carrying its own `(#number)` citation only at the end."""
    bare = BARE_OWNER_TAIL.search(bullet)
    if bare is not None and bare.group(1) == number:
        bullet = f"{bullet[:bare.start()]}(#{number}){bare.group(2)}"
    owner = OWNER_CITE.search(bullet)
    if owner is not None and owner.group(1) != number:
        close = bullet.index(")", owner.start())
        items = bullet[owner.start() + 1:close].split(", ")
        own = f"#{number}"
        if own in items:
            items = [own, *(item for item in items if item != own)]
            bullet = f"{bullet[:owner.start()]}({', '.join(items)}){bullet[close + 1:]}"
            owner = OWNER_CITE.search(bullet)
    terminal = (
        owner.start()
        if owner is not None and owner.group(1) == number
        else len(bullet)
    )
    earlier = re.compile(
        rf"(?:^|(?<=[^\s]))[ \t]*\(#{number}\)(?=$|[\s.!?,;:])"
    )
    return earlier.sub("", bullet[:terminal]).lstrip(" ") + bullet[terminal:]


def entries_to_fold(path: pathlib.Path, sections: Sections,
                    already_written: set[tuple[str, str]]) -> Sections:
    """Prepare fragment entries for folding into CHANGELOG.md.

    PR-numbered fragments (`12345.md`) normalize or append a terminal `(#12345)`
    citation so the PR identity survives deletion. Descriptive filenames
    (`fix-timeout.md`) keep each bullet verbatim as written.
    """
    pr_match = PR_FRAGMENT_NAME.match(path.name)
    if pr_match is None:
        return {heading: list(bullets) for heading, bullets in sections.items()}
    number = pr_match.group(1)
    result: Sections = {}
    for heading, bullets in sections.items():
        result[heading] = []
        for bullet in bullets:
            bullet = single_terminal_citation(bullet, number)
            owner = OWNER_CITE.search(bullet)
            if ((owner is None or owner.group(1) != number)
                    and (heading, bullet) not in already_written):
                last = bullet.rsplit("\n", 1)[-1]
                fence = CODE_FENCE.match(last)
                if fence is not None:
                    bullet = f"{bullet}\n{fence.group(1)}(#{number})"
                else:
                    bullet = f"{bullet} (#{number})"
            result[heading].append(bullet)
    return result


def assemble(directory: pathlib.Path, changelog: pathlib.Path,
             into: str | None = None) -> int:
    fragments = load_all(directory)
    if into is None and not fragments:
        print(f"no fragments in {directory}; {changelog} unchanged")
        return 0
    lines = changelog.read_text(encoding="utf-8").splitlines()
    # Validate the changelog layout before unlinking any fragment.
    unrel_before, unrel_body, _ = split_unreleased(lines)
    if into is None:
        before, body, after = split_unreleased(lines)
        moved_preamble: list[str] = []
        moved: list[tuple[str, list[str]]] = []
    else:
        before, body, after = split_section(lines, into)
        if len(before) <= len(unrel_before) + len(unrel_body):
            raise FragmentError(
                f"{CHANGELOG}: section '{SECTION_HEADING.format(into)}' must come "
                f"after '{UNRELEASED}' - refusing to fold"
            )
        moved_preamble, moved = parse_body(unrel_body)
    moved_count = sum(len(bullets) for _, bullets in moved)
    if not fragments and not moved_count:
        print(f"no fragments in {directory}; {changelog} unchanged")
        return 0
    preamble, existing = parse_body(body)
    already_written = {(heading, bullet)
                       for heading, bullets in existing + moved for bullet in bullets}
    release_fragments = [entries_to_fold(path, sections, already_written)
                         for path, sections in fragments if not is_exempt(sections)]
    exempt_fragments = [path for path, sections in fragments if is_exempt(sections)]
    if not release_fragments and not moved_count:
        for path in exempt_fragments:
            path.unlink()
        print(
            f"removed {len(exempt_fragments)} exempt fragment(s); "
            f"{changelog} unchanged"
        )
        return 0
    if into is None:
        merged: Sections = {}
        order: list[str] = []
        seen: dict[str, set[str]] = {}
        sources: list[Sections] = [{name: bullets} for name, bullets in existing]
        sources += release_fragments
        for sections in sources:
            for name, bullets in sections.items():
                if name not in merged:
                    merged[name], seen[name] = [], set()
                    order.append(name)
                for bullet in bullets:
                    if bullet not in seen[name]:
                        seen[name].add(bullet)
                        merged[name].append(bullet)

        rank = {name: i for i, name in enumerate(SECTIONS)}
        known = sorted((n for n in order if n in rank), key=rank.__getitem__)
        extra = [n for n in order if n not in rank]
        out_body = [line for line in preamble if line.strip()]
        for name in known + extra:
            if not merged[name]:
                continue
            out_body += ["", f"### {name}", ""]
            out_body += [line for bullet in merged[name] for line in bullet.split("\n")]
    else:
        merged = {name: list(bullets) for name, bullets in existing}
        order = [name for name, _ in existing]
        seen = {name: set(bullets) for name, bullets in existing}
        new_order: list[str] = []
        sources = [{name: bullets} for name, bullets in moved]
        sources += release_fragments
        for sections in sources:
            for name, bullets in sections.items():
                if name not in merged:
                    merged[name], seen[name] = [], set()
                    new_order.append(name)
                for bullet in bullets:
                    if bullet not in seen[name]:
                        seen[name].add(bullet)
                        merged[name].append(bullet)
        rank = {name: i for i, name in enumerate(SECTIONS)}
        new_order.sort(key=lambda name: rank.get(name, len(rank)))
        out_body = [line for line in preamble if line.strip()]
        for name in order + new_order:
            bullets = merged[name]
            if all(bullet == "- TBD" for bullet in bullets):
                if not bullets:
                    continue
            else:
                bullets = [b for b in bullets if b != "- TBD"]
            out_body += ["", f"### {name}", ""]
            out_body += [line for bullet in bullets for line in bullet.split("\n")]
        out_body += [line for line in moved_preamble if line.strip()]

    if into is None:
        text = "\n".join(before + out_body + ([""] if after else []) + after) + "\n"
    else:
        head = unrel_before
        gap = before[len(unrel_before) + len(unrel_body):]
        text = "\n".join(
            head + ([""] if gap else []) + gap
            + out_body + ([""] if after else []) + after
        ) + "\n"
    # Replace CHANGELOG.md atomically; fragments are unlinked only after success.
    tmp = changelog.with_name(changelog.name + ".tmp")
    try:
        tmp.write_text(text, encoding="utf-8")
        os.replace(tmp, changelog)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise
    for path, _ in fragments:
        path.unlink()
    suffix = f" ({len(exempt_fragments)} exempt removed)" if exempt_fragments else ""
    target = UNRELEASED if into is None else SECTION_HEADING.format(into)
    moved_note = f", moved {moved_count} [Unreleased] bullet(s)" if moved_count else ""
    print(
        f"folded {len(release_fragments)} fragment(s) into {target} "
        f"of {changelog}{suffix}{moved_note}"
    )
    return 0


def index_entries(lines: list[str]) -> tuple[dict[int, EntryLocation], list[ReleaseEntries]]:
    """Index terminal owner citations and the full text of release entries."""
    section = "(top)"
    heading = ""
    owners: dict[int, tuple[int, str]] = {}
    releases: list[ReleaseEntries] = []
    entries: ReleaseEntries | None = None
    bullet: list[str] = []
    for lineno, line in enumerate([*lines, ""], 1):
        line = line.rstrip()
        starts_bullet = line.startswith("- ")
        if not line or starts_bullet or line.startswith("#"):
            if bullet:
                match = OWNER_CITE.search(bullet[-1])
                if match:
                    owners.setdefault(int(match.group(1)), (lineno - 1, section))
                if entries is not None:
                    entries.setdefault((heading, "\n".join(bullet)), (lineno - 1, section))
                bullet = []
            if line.startswith("## "):
                section, heading = line, ""
                entries = None
                if line.startswith("## ["):
                    entries = {}
                    releases.append(entries)
            elif line.startswith("### "):
                heading = line[4:]
        if starts_bullet or bullet:
            bullet.append(line)
    return owners, releases


def copied_fragment_location(fragment: Sections, releases: list[ReleaseEntries]) -> EntryLocation | None:
    """Locate a complete verbatim fold under its headings in one release."""
    keys = [(heading, bullet)
            for heading, bullets in fragment.items() for bullet in bullets]
    for entries in releases:
        if all(key in entries for key in keys):
            return entries[keys[0]]
    return None


def folded(directory: pathlib.Path, changelog: pathlib.Path,
           delete: bool = False, strict: bool = False) -> int:
    """Report (and with --delete remove) fragments already in CHANGELOG.md."""
    owners, releases = index_entries(changelog.read_text(encoding="utf-8").splitlines())
    stale: list[tuple[pathlib.Path, int, str]] = []
    kept = 0
    for path in fragment_paths(directory):
        if FRAGMENT_NAME.match(path.name) is None:
            continue  # `check` is the mode that refuses a misnamed file
        pr_match = PR_FRAGMENT_NAME.match(path.name)
        owner = owners.get(int(pr_match.group(1))) if pr_match is not None else None
        if owner is None:
            try:
                fragment = parse_fragment(path)
            except FragmentError:
                fragment = None  # check reports invalid input; keep this file.
            if fragment is not None and not is_exempt(fragment):
                owner = copied_fragment_location(fragment, releases)
        if owner is None:
            kept += 1
            continue
        stale.append((path, owner[0], owner[1]))
    for path, lineno, section in stale:
        note = f"  ->  {changelog}:{lineno} {section}"
        if delete:
            path.unlink()
            print(f"deleted {path}{note}")
        else:
            print(f"{path}{note}")
    print(
        f"{len(stale)} fragment(s) already folded into {changelog}, "
        f"{kept} not folded"
    )
    if strict and stale:
        # Exit 3, not 1: callers must distinguish findings from a crash.
        return 3
    return 0


def unfolded(directory: pathlib.Path) -> int:
    """Refuse a release tree that still holds entries no release section has."""
    left = [path for path, sections in load_all(directory) if not is_exempt(sections)]
    for path in left:
        print(path)
    print(f"{len(left)} fragment(s) not folded into {CHANGELOG}")
    # Exit 3, not 1: callers must distinguish findings from a crash.
    return 3 if left else 0


def _escape_annotation_data(value: str) -> str:
    """Escape a workflow-command message like actions/toolkit `escapeData`."""
    return value.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def _escape_annotation_property(value: str) -> str:
    """Escape a workflow-command property like actions/toolkit `escapeProperty`."""
    return (
        value.replace("%", "%25")
        .replace("\r", "%0D")
        .replace("\n", "%0A")
        .replace(":", "%3A")
        .replace(",", "%2C")
    )


def workflow_error(message: str) -> str:
    """Render one diagnostic as a GitHub Actions error annotation command."""
    match = re.match(r"^(changelog\.d/[^\s:]+)(?::(\d+))?: (.*)$", message, re.S)
    if match is None:
        return f"::error::{_escape_annotation_data(message)}"
    filepart, line, detail = match.groups()
    location = f"file={_escape_annotation_property(filepart)}"
    if line is not None:
        location += f",line={line}"
    return f"::error {location}::{_escape_annotation_data(detail)}"


def check_files(names: list[str]) -> int:
    """Validate only the listed fragments changed by a pull request."""
    errors: list[str] = []
    checked = 0
    for name in names:
        rel = pathlib.PurePosixPath(name)
        if len(rel.parts) != 2 or rel.parts[0] != FRAGMENT_DIR:
            errors.append(f"{name}: not a {FRAGMENT_DIR}/<name>.md path")
            continue
        if rel.name == "README.md":
            continue
        if not pathlib.Path(name).is_file():
            errors.append(f"{name}: not in the tree (deleted or renamed away?)")
            continue
        try:
            parse_fragment(pathlib.Path(name))
        except FragmentError as err:
            errors.append(str(err))
            continue
        checked += 1
    if errors:
        for message in errors:
            print(workflow_error(message))
        raise FragmentError("\n".join(errors))
    if checked == 0:
        print("no fragment to check")
    else:
        print(f"{checked} changed fragment(s) OK")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Optional changelog fragments.")
    sub = parser.add_subparsers(dest="mode", required=True)
    check = sub.add_parser("check")
    check.add_argument("--dir", default=FRAGMENT_DIR)
    fold = sub.add_parser("assemble")
    fold.add_argument("--dir", default=FRAGMENT_DIR)
    fold.add_argument("--changelog", default=CHANGELOG)
    fold.add_argument("--into", metavar="VERSION", default=None,
                       help="fold into the existing [VERSION] section (with what "
                            "[Unreleased] holds) instead of into [Unreleased]")
    stale = sub.add_parser("folded")
    stale.add_argument("--dir", default=FRAGMENT_DIR)
    stale.add_argument("--changelog", default=CHANGELOG)
    stale.add_argument("--delete", action="store_true",
                        help="delete the fragment files already folded into CHANGELOG.md")
    stale.add_argument("--strict", action="store_true",
                        help="exit 3 while any already-folded fragment remains")
    left = sub.add_parser("unfolded")
    left.add_argument("--dir", default=FRAGMENT_DIR)
    listed = sub.add_parser("check-files")
    listed.add_argument("files", nargs="*", metavar="FRAGMENT")
    args = parser.parse_args()
    try:
        if args.mode == "check":
            loaded = load_all(pathlib.Path(args.dir))
            print(f"{len(loaded)} changelog fragment(s) OK")
            return 0
        if args.mode == "check-files":
            return check_files(args.files)
        if args.mode == "assemble":
            return assemble(pathlib.Path(args.dir), pathlib.Path(args.changelog),
                            into=args.into)
        if args.mode == "unfolded":
            return unfolded(pathlib.Path(args.dir))
        return folded(pathlib.Path(args.dir), pathlib.Path(args.changelog),
                      delete=args.delete, strict=args.strict)
    except FragmentError as err:
        print(err, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
