"""Compile one proof suite and list every failing proof in one run.

A failing proof is cut at the sentence that fails, its goal is printed, and the
rest of the file goes on. Only for a scratch branch.
"""

import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

SUITE, SPACE, FILE, MODULE = sys.argv[2:6]
REPO = Path("/repo/proofs") / SUITE
OUT = Path(sys.argv[1])
STAGE = Path("/tmp/stage")
NAME = FILE
LIMIT = 900.0
started = time.monotonic()


def say(text: str) -> None:
    print(text, flush=True)
    with (OUT / "report.txt").open("a") as f:
        f.write(text + "\n")


def run(*command: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, cwd=STAGE, capture_output=True, text=True)


def sentences(text: str, start: int, end: int) -> list[tuple[int, int]]:
    """The sentences of a proof as (start, end) offsets."""
    found: list[tuple[int, int]] = []
    i = start
    while True:
        while i < end and text[i].isspace():
            i += 1
        if i >= end:
            return found
        first = i
        if text[i] in "{}":
            i += 1
            found.append((first, i))
            continue
        bullet = re.compile(r"[-+*]+(?=\s)").match(text, i)
        if bullet:
            i = bullet.end()
            found.append((first, i))
            continue
        depth = 0
        quoted = False
        while i < end:
            if quoted:
                quoted = text[i] != '"'
            elif text.startswith("(*", i):
                depth += 1
                i += 1
            elif text.startswith("*)", i) and depth:
                depth -= 1
                i += 1
            elif depth:
                pass
            elif text[i] == '"':
                quoted = True
            elif text[i] == "." and (i + 1 >= end or text[i + 1].isspace()):
                i += 1
                break
            i += 1
        found.append((first, i))


def compile_all() -> bool:
    failed = 0
    cut: set[str] = set()
    while True:
        began = time.monotonic()
        done = run("rocq", "compile", "-q", "-w", "+deprecated", "-Q", ".", SPACE, NAME)
        if done.returncode == 0:
            say(done.stdout.strip())
            say(f"== compiled in {time.monotonic() - began:.0f}s, {failed} proofs cut")
            return failed == 0
        text = (STAGE / NAME).read_text()
        where = re.search(r'line (\d+), characters (\d+)-(\d+)', done.stderr)
        if where is None:
            say(done.stdout.strip())
            say("== no location\n" + done.stderr)
            return False
        lines = text.splitlines(keepends=True)
        before = "".join(lines[: int(where[1]) - 1])
        line = lines[int(where[1]) - 1].encode()
        at = len(before) + len(line[: int(where[2])].decode(errors="ignore"))
        opened = text.rfind("\nProof.", 0, at)
        closed = text.find("Qed.", max(opened, 0))
        statement = text.rfind("\n\n", 0, max(opened, 0))
        title = re.search(r"(Theorem|Lemma|Corollary)\s+(\w+)", text[max(statement, 0) : max(opened, 0)])
        name = title[2] if title else "?"
        say(f"==== {name} (line {where[1]} of the stage copy)")
        say(done.stderr.strip()[:6000])
        if opened < 0 or closed < 0 or at > closed + 4:
            say("== the error is outside a proof")
            say(done.stdout.strip())
            return False
        body = opened + len("\nProof.")
        if name in cut:
            text = text[:body] + " Admitted." + text[closed + 4 :]
            (STAGE / NAME).write_text(text)
            continue
        cut.add(name)
        for first, last in sentences(text, body, closed + 4):
            if first <= at < last:
                say("at: " + " ".join(text[first:last].split())[:300])
                shown = f'idtac "#### {name}". Show. Admitted.'
                text = text[:first] + shown + text[closed + 4 :]
                break
        else:
            say("== no sentence found")
            return False
        (STAGE / NAME).write_text(text)
        failed += 1
        if time.monotonic() - started > LIMIT:
            say("== out of time")
            say(done.stdout.strip())
            return False


def main() -> int:
    shutil.copytree(REPO, STAGE)
    proved = compile_all()
    if not (STAGE / (Path(FILE).stem + ".vo")).exists():
        return 1
    timed = run("rocq", "compile", "-time", "-q", "-w", "+deprecated", "-Q", ".", SPACE, NAME)
    text = (STAGE / NAME).read_bytes()
    spent = [(float(m[3]), int(m[1]), int(m[2])) for m in re.finditer(r"Chars (\d+) - (\d+) \[.*?\] ([\d.]+) secs", timed.stdout)]
    for seconds, a, b in sorted(spent, reverse=True)[:14]:
        say(f"-- {seconds:.1f}s line {text[:a].count(10) + 1}: " + " ".join(text[a:b].decode().split())[:90])
    listed = (STAGE / "Assumptions.v").read_text()
    (STAGE / "Listed.v").write_text(listed)
    done = run("rocq", "compile", "-q", "-w", "+deprecated", "-Q", ".", SPACE, "Listed.v")
    say(f"== assumptions: exit {done.returncode}, closed {done.stdout.count('Closed under the global context')}")
    if done.returncode or "Axioms:" in done.stdout:
        say((done.stdout + done.stderr)[-3000:])
    done = run("rocq", "compile", "-q", "-w", "+deprecated", "-Q", ".", SPACE, "Extract.v")
    say(f"== extraction: exit {done.returncode}\n{done.stdout[-3000:]}\n{done.stderr[-3000:]}")
    if done.returncode:
        return 1
    for name in (MODULE + ".ml", MODULE + ".mli"):
        shutil.copy(STAGE / name, OUT / name)
    say("== Obj.magic: " + str((STAGE / (MODULE + ".ml")).read_text().count("Obj.magic")))
    for name in (MODULE + ".mli", MODULE + ".ml"):
        done = run("ocamlopt", "-w", "+4+32+69", "-w", "+33+37", "-warn-error", "+a", "-c", name)
        say(f"== ocamlopt {name}: exit {done.returncode}\n{done.stderr[-4000:]}")
    return 0 if proved else 1


sys.exit(main())
