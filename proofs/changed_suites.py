"""Find the suites a change can affect, so that verify.sh can leave the others out.

`since COMMIT` runs where Git is. It prints the inputs of the verifier that
differ from COMMIT, the folder of each suite whose registry row differs, and
the modules of each folder that got another namespace.
`plan WORK` reads that list beside the prover. It writes, for each step of
verify.sh, the suites the step is for: the ones that changed, the ones that
load a changed module, directly or through other suites, and for the proving
steps also the ones whose modules these load.
`state` names the inputs of a run on every suite. Main keeps the report of
such a run under this name and does not repeat the run while it holds.
"""

from collections.abc import Iterable, Mapping
from hashlib import sha256
from pathlib import Path
import subprocess
import sys

REGISTRY = "proofs/suites.tsv"
# No step reads the documents beside the proofs.
INPUTS = (":(glob)proofs/**", ":(exclude,glob)proofs/**/*.md",
          ":(glob)lib/**/*_laws.ml", ":(glob)lib/**/*_laws.mli")
# A run on every suite goes through these as well.
TESTS = ":(glob)scripts/ci/tests/test_rocq_*.py"


def since(root: Path, commit: str) -> set[str]:
    """What differs between a commit and the files on disk, committed or not."""
    def git(*args: str) -> str:
        return subprocess.run(["git", *args], cwd=root, check=True,
                              stdout=subprocess.PIPE, text=True).stdout

    base = git("rev-parse", "--verify", "--end-of-options", f"{commit}^{{commit}}").strip()
    names = git("diff", "--name-only", "--no-renames", "-z", base, "--", *INPUTS)
    names += git("ls-files", "--others", "--exclude-standard", "-z", "--", *INPUTS)
    changed = {name for name in names.split("\0") if name}
    before = git("show", f"{base}:{REGISTRY}").splitlines()
    namespaces = [row.split("\t")[:2] for row in before]
    for row in (root / REGISTRY).read_text(encoding="utf-8").splitlines():
        directory, logical, main, *_ = row.split("\t")
        if row not in before:
            changed.add(directory + "/")
        if [directory, logical] not in namespaces:
            # Other suites load these modules by the namespace. It used to lead
            # them to other files, or nowhere, even if these files are old.
            changed |= {f"{directory}/{main}", f"{directory}/Composition.v"}
    return changed


def state(root: Path) -> str:
    """One name for the path, kind and content of all that a run on every suite reads."""
    def listed(*paths: str) -> list[str]:
        return subprocess.run(["git", "ls-files", "--stage", "-z", "--", *paths], cwd=root, check=True,
                              stdout=subprocess.PIPE, text=True).stdout.split("\0")[:-1]

    # proof_inventory.files_below takes nothing but regular files under these
    # two, whatever their names are.
    linked = [entry for entry in listed("proofs", "lib") if not entry.startswith("100")]
    return sha256("\0".join([*listed(*INPUTS, TESTS), *linked]).encode()).hexdigest()


def loads(root: Path, rows: Iterable[str]) -> dict[str, set[str]]:
    """The modules each proof file loads from the suites, as the prover lists them."""
    folders: list[str] = []
    sources: list[str] = []
    for row in rows:
        directory, logical, main, *_ = row.split("|")
        folders += ["-Q", directory, logical]
        units = (f"{directory}/{unit}" for unit in (main, "Composition.v", "Assumptions.v", "Extract.v"))
        sources += [unit for unit in units if (root / unit).is_file()]
    listing = subprocess.run(["rocq", "dep", "-w", "+module-not-found", *folders, *sources],
                             cwd=root, check=True, stdout=subprocess.PIPE, text=True).stdout
    uses: dict[str, set[str]] = {}
    for line in listing.splitlines():
        made, _, needs = line.partition(":")
        uses[made.split()[0]] = {name for name in needs.split() if name.endswith(".vo")}
    modules = {source + "o" for source in sources}
    if uses.keys() != modules or not set().union(*uses.values()) <= modules:
        raise ValueError("rocq dep did not list exactly the modules of the registered suites")
    return uses


def folder(name: str) -> str:
    return name[:name.rindex("/") + 1]


def reach(start: Iterable[str], edges: Mapping[str, set[str]]) -> set[str]:
    """Everything the edges lead to from the start, which is included."""
    found = set(start)
    todo = list(found)
    while todo:
        new = edges.get(todo.pop(), set()) - found
        found |= new
        todo.extend(new)
    return found


def plan(rows: list[str], changed: set[str], uses: Mapping[str, set[str]]) -> dict[str, list[str]]:
    """The rows each step is for, in registry order, and which of them changed."""
    place = {row.split("|")[0] + "/": number for number, row in enumerate(rows)}
    users: dict[str, set[str]] = {}
    for module, needs in uses.items():
        for need in needs:
            # A row that moved changes no file, but verify.sh finds a module
            # only in the suites registered before the one that loads it.
            if place[folder(need)] > place[folder(module)]:
                raise ValueError(f"{module} loads {need}, which is registered after it")
            users.setdefault(need, set()).add(module)

    touched = {folder(name) for name in changed}
    if "proofs/" in {folder(name) for name in changed - {REGISTRY}}:
        touched = set(place)  # A part of the verifier itself.
    for row in rows:
        directory, _, _, base, target, _ = row.split("|")
        if changed & {f"{target}/{base}.ml", f"{target}/{base}.mli"}:
            touched.add(directory + "/")
    affected = touched | {folder(module) for module in reach({name + "o" for name in changed}, users)}
    needed = reach({module for module in uses if folder(module) in affected}, uses)

    steps: dict[str, list[str]] = {
        "changed": [], "prove_decision": [], "prove_composition": [], "check_suite": []}
    for row in rows:
        directory, _, main, *_ = row.split("|")
        composition = f"{directory}/Composition.vo" in needed
        if directory + "/" in touched:
            steps["changed"].append(row)
        if composition or f"{directory}/{main}o" in needed:
            steps["prove_decision"].append(row)
        if composition:
            steps["prove_composition"].append(row)
        if directory + "/" in affected:
            steps["check_suite"].append(row)
    return steps


def main() -> None:
    root = Path(__file__).resolve().parents[1]
    match sys.argv[1:]:
        case ["since", commit]:
            print("\n".join(sorted(since(root, commit))))
        case ["state"]:
            print(state(root))
        case ["plan", folder_of_run]:
            work = Path(folder_of_run)
            rows = (work / "suites").read_text(encoding="utf-8").splitlines()
            steps = plan(rows, set(sys.stdin.read().split("\n")) - {""}, loads(root, rows))
            changed = steps.pop("changed")
            for step, chosen in steps.items():
                (work / step).write_text("".join(row + "\n" for row in chosen), encoding="utf-8")
            checked = steps["check_suite"]
            print(f"{len(checked)} of {len(rows)} suites can be affected")
            for title, group in (("changed", changed),
                                 ("loads a changed module", [row for row in checked if row not in changed])):
                for row in group:
                    print(f"  {row.split('|')[0]} ({title})")
        case _:
            sys.exit("usage: changed_suites.py since COMMIT | plan WORK | state")


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"changed suites: {error}")
