"""Scores settle rules against the key traces dos_settle_replay wrote.

    python3 score.py TRACES.jsonl...

A trace is one key and what the screen did for a long window with no further
input, read once per run of `chunk` steps. A rule sees those readings in order
and stops; it stopped early when the screen still had to change after that."""
from __future__ import annotations

import json
import sys
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from statistics import median

BUDGET_STEPS = 4_000_000  # Dos_lane.max_steps_per_call
TAIL = 80                 # readings at the window's end that show the resting screen
REST_SHARE = 0.1          # a resting frame fills at least this share of the tail
PASSING = 2               # readings a passing frame (a clock tick) may last


@dataclass(frozen=True, slots=True)
class Trace:
    before: int
    screens: tuple[int, ...]
    asked: tuple[bool, ...]
    chunk: int
    ran_before_next: int


def witnessed_keys(paths: list[str]) -> Iterator[dict]:
    """Each append ends in a witness for just that replay's preceding keys."""
    def omitted(segment: tuple[str, str], count: int) -> None:
        print(f'left out {segment[0]} -> {segment[1]}: {count} keys without an equal witness',
              file=sys.stderr)

    for path in paths:
        pending: dict[tuple[str, str], list[dict]] = {}
        with open(path) as lines:
            for line in lines:
                r = json.loads(line)
                segment = (r['from'], r['to'])
                if r['kind'] == 'key':
                    pending.setdefault(segment, []).append(r)
                elif r['kind'] == 'witness':
                    keys = pending.pop(segment, [])
                    count = r['keys']
                    # A previous replay may have been interrupted before
                    # writing its witness, leaving extra keys in the file.
                    if r['bytes_equal'] and 0 < count <= len(keys):
                        yield from keys[-count:]
                        keys = keys[:-count]
                    if keys:
                        omitted(segment, len(keys))
        for segment, keys in pending.items():
            omitted(segment, len(keys))


def read_traces(paths: list[str]) -> Iterator[Trace]:
    for r in witnessed_keys(paths):
        if r['exited'] is not None:
            continue
        changes: dict[int, int] = {i: screen for i, screen in r['changes']}
        asked = {i for a, b in r['asked'] for i in range(a, b + 1)}
        screens: list[int] = []
        for i in range(r['runs']):
            screens.append(changes.get(i, screens[-1] if screens else r['digest0']))
        yield Trace(
            before=r['digest0'], screens=tuple(screens),
            asked=tuple(i in asked for i in range(r['runs'])),
            chunk=r['chunk'], ran_before_next=r['ran_before_next'])


def readings_to_rest(t: Trace) -> int | None:
    """Readings a caller needs for the last one to show the resting screen; None when it never rests.

    The resting cycle is the screens that fill at least REST_SHARE of the tail: one for
    a still screen, two for a blinking prompt. Up to PASSING readings away from the cycle,
    after it and before it or the window's end, count as rest."""
    tail = t.screens[-TAIL:]
    cycle = {s for s in set(tail) if tail.count(s) >= REST_SHARE * len(tail)}
    if sum(s in cycle for s in tail) < (1 - REST_SHARE) * len(tail):
        return None
    first = None  # index of the first reading of the stretch at rest
    away = 0
    for i, s in enumerate(t.screens):
        if s not in cycle:
            away += 1
            continue
        if first is None or away > PASSING:
            first = i
        away = 0
    return None if first is None or away > PASSING else first + 1


type Rule = Callable[[Trace], tuple[int, bool]]


def budget(t: Trace) -> int:
    return min(BUDGET_STEPS // t.chunk, len(t.screens))


def unchanged(k: int) -> Rule:
    """k readings in a row with a keyboard poll and the screen of the reading before.
    k=1 is Dos_lane's Next_key, which also ended a call before rest_readings."""
    def rule(t: Trace) -> tuple[int, bool]:
        previous, streak = t.before, 0
        for i in range(budget(t)):
            streak = streak + 1 if t.asked[i] and t.screens[i] == previous else 0
            previous = t.screens[i]
            if streak >= k:
                return i + 1, True
        return budget(t), False
    return rule


def no_new_screen(k: int) -> Rule:
    """k readings with a keyboard poll since the last screen not shown since the key.
    k=Dos_lane.rest_readings is At_rest."""
    def rule(t: Trace) -> tuple[int, bool]:
        shown, quiet = {t.before}, 0
        for i in range(budget(t)):
            if t.screens[i] not in shown:
                shown.add(t.screens[i])
                quiet = 0
            elif t.asked[i]:
                quiet += 1
            if quiet >= k:
                return i + 1, True
        return budget(t), False
    return rule


RULES: tuple[tuple[str, Rule], ...] = (
    *((f'unchanged {k}', unchanged(k)) for k in (1, 2, 3, 4)),
    *((f'no new screen {k}', no_new_screen(k)) for k in (6, 8, 16, 20, 22, 24, 28)),
)


def share(n: int, total: int) -> str:
    return f'{n}/{total} ({100 * n / total:.1f}%)'


def main() -> None:
    traces = list(read_traces(sys.argv[1:]))
    rests = [readings_to_rest(t) for t in traces]
    rested = sum(r is not None for r in rests)
    if not rested:
        sys.exit('no key in these traces came to rest in its window')
    print(f'{len(traces)} keys, {rested} came to rest in the window')
    cut = sum(r is not None and t.ran_before_next < r * t.chunk for t, r in zip(traces, rests))
    print(f'the recorded run went on before the screen was at rest: {share(cut, rested)}')
    print('stopped early: of the keys that came to rest, the rule stopped on an earlier screen')
    print('never stopped: of all keys, the rule ran to the call ceiling')
    print(f"{'rule':18} {'stopped early':>18} {'never stopped':>18} {'p50':>6} {'p90':>5} {'mean':>6}  readings")
    for label, rule in RULES:
        ends = [(*rule(t), r) for t, r in zip(traces, rests)]
        early = sum(stopped and r is not None and n < r for n, stopped, r in ends)
        ran = sorted(n for n, _, _ in ends)
        print(f'{label:18} {share(early, rested):>18}'
              f' {share(sum(not stopped for _, stopped, _ in ends), len(ends)):>18}'
              f' {median(ran):>6} {ran[int(0.9 * (len(ran) - 1))]:>5} {sum(ran) / len(ran):>6.1f}')


main()
