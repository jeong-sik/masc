#!/usr/bin/env python3
# pyright: strict
"""Count the keeper health words the server emits and the words each reader takes.

RFC health-wire-words-are-one-closed-set, D1. The server publishes the
`health` of a keeper row from `Keeper_status_runtime.keeper_health`. The TUI
decoder and the Dashboard components each carry their own list of words. This
script reads those lists out of the sources and prints one table, so a word a
reader takes but the server never emits shows up as a count instead of a guess.

It reads source files only and prints a Markdown table. It exits 2 when a place
it reads from has moved, and never prints an empty column in that case.

    python3 scripts/health-words-table.py [repo-root]
"""

from __future__ import annotations

import re
import sys
from dataclasses import dataclass
from pathlib import Path

SERVER_FILE = "lib/keeper/keeper_status_runtime.ml"
TUI_FILE = "lib/masc_tui/protocol/wire_fleet.ml"
GROUP_BAR_FILE = "dashboard/src/workspaces/keepers/keeper-group-bar.ts"
DIAGNOSTICS_FILE = "dashboard/src/api/keeper-diagnostics.ts"
PULSE_FILE = "dashboard/src/workspaces/pulse/pulse-model.ts"
ROSTER_FILE = "dashboard/src/workspaces/keepers/keepers-api.ts"

# Where a TypeScript function reads its keeper's health word.
_TS_HEALTH_BINDING = "const h = k.health.toLowerCase()"


class AnchorMoved(Exception):
    """A place this script reads from is no longer where it was."""


@dataclass(frozen=True, slots=True)
class Readings:
    """The words each side carries, read from one tree."""

    server: tuple[str, ...]
    tui: tuple[tuple[str, str], ...]  # (word, variant it folds into)
    group_bar: tuple[str, ...]
    diagnostics: tuple[str, ...]
    pulse: tuple[str, ...]
    dashboard_fills: tuple[str, ...]  # words the Dashboard writes itself


def _read(root: Path, relative: str) -> str:
    path = root / relative
    if not path.is_file():
        raise AnchorMoved(f"{relative}: file not found")
    return path.read_text(encoding="utf-8")


def server_words(text: str) -> tuple[str, ...]:
    match = re.search(
        r'let keeper_health_to_string = function\n((?:[ \t]*\| KH_\w+ -> "[a-z_]+"\n)+)', text
    )
    if match is None:
        raise AnchorMoved(f"{SERVER_FILE}: keeper_health_to_string")
    return tuple(re.findall(r'"([a-z_]+)"', match.group(1)))


def tui_words(text: str) -> tuple[tuple[str, str], ...]:
    start = text.find("let keeper_health_of_string raw =")
    end = text.find("| _ -> None", start) if start >= 0 else -1
    if start < 0 or end < 0:
        raise AnchorMoved(f"{TUI_FILE}: keeper_health_of_string")
    pairs: list[tuple[str, str]] = []
    for arm in re.finditer(r'((?:"[a-z_]+"\s*\|?\s*)+)->\s*Some\s+(\w+)', text[start:end]):
        for word in re.findall(r'"([a-z_]+)"', arm.group(1)):
            pairs.append((word, arm.group(2)))
    if not pairs:
        raise AnchorMoved(f"{TUI_FILE}: no arm in keeper_health_of_string")
    return tuple(pairs)


def ts_function_words(
    text: str, relative: str, signature: str, health_binding: str = _TS_HEALTH_BINDING
) -> tuple[str, ...]:
    """The words compared with the local health value in the named function."""
    first = text.find(signature)
    body = text.find("): boolean {", first) if first >= 0 else -1
    close = text.find("\n}", body) if body >= 0 else -1
    binding = text.find(health_binding, body, close) if close >= 0 else -1
    if binding < 0:
        raise AnchorMoved(f"{relative}: {signature}")
    words = tuple(re.findall(r"\bh (?:===|!==) '([a-z_]+)'", text[binding:close]))
    if not words:
        raise AnchorMoved(f"{relative}: no health comparison in {signature}")
    return words


def pulse_words(text: str) -> tuple[str, ...]:
    severity = re.findall(r"severity: k\.health\.toLowerCase\(\) === '([a-z_]+)'", text)
    if not severity:
        raise AnchorMoved(f"{PULSE_FILE}: no `.health.toLowerCase() ===` comparison")
    binding = "const h = keeper.health.toLowerCase()"
    resting = ts_function_words(text, PULSE_FILE, "export function isKeeperPathResting(", binding)
    active = ts_function_words(text, PULSE_FILE, "export function isKeeperActive(", binding)
    return tuple(dict.fromkeys((*severity, *resting, *active)))


def dashboard_fills(text: str) -> tuple[str, ...]:
    match = re.search(r"asStr\(raw\.health\) \?\? \(issue \? '([a-z_]+)' : '([a-z_]+)'\)", text)
    if match is None:
        raise AnchorMoved(f"{ROSTER_FILE}: asStr(raw.health) ?? (...)")
    return (match.group(1), match.group(2))


def read_all(root: Path) -> Readings:
    return Readings(
        server=server_words(_read(root, SERVER_FILE)),
        tui=tui_words(_read(root, TUI_FILE)),
        group_bar=ts_function_words(
            _read(root, GROUP_BAR_FILE), GROUP_BAR_FILE, "function isKeeperFaulted("
        ),
        diagnostics=ts_function_words(
            _read(root, DIAGNOSTICS_FILE), DIAGNOSTICS_FILE, "export function isKeeperHealthFailing("
        ),
        pulse=pulse_words(_read(root, PULSE_FILE)),
        dashboard_fills=dashboard_fills(_read(root, ROSTER_FILE)),
    )


def _mark(present: bool) -> str:
    return "●" if present else ""


def _not_emitted(words: tuple[str, ...], readings: Readings) -> list[str]:
    """Words a reader compares that the server never emits and the Dashboard never fills in."""
    return sorted(set(words) - set(readings.server) - set(readings.dashboard_fills))


def render(readings: Readings) -> str:
    tui = dict(readings.tui)
    server = set(readings.server)
    columns: tuple[tuple[str, frozenset[str]], ...] = (
        ("서버가 내보냄", frozenset(server)),
        ("TUI 가 받음", frozenset(tui)),
        ("그룹 바", frozenset(readings.group_bar)),
        ("진단", frozenset(readings.diagnostics)),
        ("Pulse", frozenset(readings.pulse)),
        ("Dashboard 가 채움", frozenset(readings.dashboard_fills)),
    )
    ordered = list(readings.server)
    seen = set(ordered)
    for _, words in columns[1:]:
        for word in sorted(words - seen):
            ordered.append(word)
            seen.add(word)
    lines = [
        "| 낱말 | " + " | ".join(name for name, _ in columns) + " |",
        "|---|" + "---|" * len(columns),
    ]
    for word in ordered:
        cells = " | ".join(_mark(word in words) for _, words in columns)
        lines.append(f"| `{word}` | {cells} |")
    server_unknown_to_tui = sorted(server - set(tui))
    lines += [
        "",
        f"- 서버가 내보내는 낱말: {len(server)}개",
        f"- TUI 가 받는 낱말: {len(tui)}개, 그중 서버가 안 내보내는 것: {len(set(tui) - server)}개",
        f"- TUI 가 받는 낱말이 접히는 변형: {len(set(tui.values()))}개, "
        f"서버 낱말에서 올 수 있는 변형: {len({tui[w] for w in server if w in tui})}개",
        f"- 서버가 내보내는데 TUI 가 모르는 낱말: {len(server_unknown_to_tui)}개"
        + (f" ({', '.join(server_unknown_to_tui)})" if server_unknown_to_tui else ""),
        f"- 그룹 바가 비교하는 낱말 {len(set(readings.group_bar))}개 중 서버·Dashboard 채움에 없는 것: "
        f"{len(_not_emitted(readings.group_bar, readings))}개",
        f"- 진단이 비교하는 낱말 {len(set(readings.diagnostics))}개 중 서버·Dashboard 채움에 없는 것: "
        f"{len(_not_emitted(readings.diagnostics, readings))}개",
        f"- Pulse 가 비교하는 낱말 {len(set(readings.pulse))}개 중 서버·Dashboard 채움에 없는 것: "
        f"{len(_not_emitted(readings.pulse, readings))}개",
    ]
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parents[1]
    try:
        readings = read_all(root)
    except AnchorMoved as moved:
        print(f"health-words-table: a place it reads from moved: {moved}", file=sys.stderr)
        return 2
    sys.stdout.write(render(readings))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
