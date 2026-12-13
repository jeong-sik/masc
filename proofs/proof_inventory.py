"""Verify the registry and enumerate proofs using the pinned compiler's .glob files."""

from argparse import ArgumentParser
from collections import Counter
from pathlib import Path
import re
import sys


def unique(names, label):
    repeated = sorted(name for name, n in Counter(names).items() if n > 1)
    if repeated:
        raise ValueError(f"duplicate {label}: {', '.join(repeated)}")


def code(text):
    """Mask nested comments without joining keywords or parsing quoted comments."""
    masked = list(text)
    depth, i = 0, 0
    quoted = False
    while i < len(text):
        if not quoted and text.startswith("(*", i):
            depth += 1
            masked[i:i + 2] = "  "
            i += 2
        elif not quoted and depth and text.startswith("*)", i):
            depth -= 1
            masked[i:i + 2] = "  "
            i += 2
        elif quoted and text.startswith('""', i):
            masked[i:i + 2] = "  "
            i += 2
        else:
            if text[i] == '"':
                quoted = not quoted
                if depth:
                    masked[i] = " "
            elif quoted or depth:
                masked[i] = " "
            i += 1
    if quoted:
        raise ValueError("unterminated proof string")
    if depth:
        raise ValueError("unterminated proof comment")
    return "".join(masked)


def check_source(path):
    forbidden = r"(?<![\w'])(Admitted|admit|Axioms?|Parameters?|Conjecture)(?![\w'])"
    found = re.search(forbidden, code(path.read_text(encoding="utf-8")))
    if found:
        raise ValueError(f"forbidden token {found[0]!r} in {path}")


def check_registry(root, rows, *, bless=False):
    """Check both directions before doing any work, including a partial bless."""
    sources = set()
    outputs = set()
    suites, namespaces, modules = [], [], []
    for row in rows:
        directory, logical, main, base, target, expected = row.split("|")
        if not (
            re.fullmatch(r"proofs/[a-z][a-z0-9_]*", directory)
            and re.fullmatch(r"[A-Z][A-Za-z0-9_]*", logical)
            and re.fullmatch(r"[A-Z][A-Za-z0-9_]*\.v", main)
            and main.casefold() not in ("assumptions.v", "composition.v", "extract.v", "allassumptions.v")
            and re.fullmatch(r"[a-z][a-z0-9_]*_laws", base)
            and re.fullmatch(r"lib(?:/[a-z][a-z0-9_]*)+", target)
            and re.fullmatch(r"[1-9][0-9]*", expected)
        ):
            raise ValueError(f"invalid suite: {row!r}")
        suites.append(directory)
        namespaces.append(logical)
        modules.append(base)
        folder = root / directory
        sources.update(folder / name for name in (main, "Assumptions.v", "Extract.v"))
        if (folder / "Composition.v").is_file():
            sources.add(folder / "Composition.v")
        outputs.update(root / target / f"{base}.{ext}" for ext in ("ml", "mli"))
    if not suites:
        raise ValueError("empty proof registry")
    unique(suites, "suite")
    unique(namespaces, "namespace")
    unique(modules, "extraction")

    actual = set((root / "proofs").rglob("*.v"))
    if sources != actual:
        raise ValueError(f"unregistered or missing proof source: {sorted(sources ^ actual)}")
    for source in sorted(sources):
        check_source(source)
    generated = {
        path for path in (root / "lib").rglob("*_laws.ml*") if path.suffix in (".ml", ".mli")
    }
    if generated - outputs or (not bless and outputs - generated):
        raise ValueError(f"unregistered or missing extraction: {sorted(outputs ^ generated)}")


def glob_lines(path, module):
    lines = path.read_text(encoding="utf-8").splitlines()
    if len(lines) < 2 or lines[1] != "F" + module:
        raise ValueError(f"{path}: expected compiler index for {module}")
    return lines[2:]


def qualified(module, scope, name):
    return ".".join(x for x in (module, scope, name) if x != "<>")


def declarations(stage, logical, main):
    modules, names = [], []
    units = [Path(main).stem]
    if (stage / "Composition.v").is_file():
        units.append("Composition")
    for unit in units:
        module = f"{logical}.{unit}"
        modules.append(module)
        for line in glob_lines(stage / f"{unit}.glob", module):
            # A proof definition is a prf record. A use of one has kind
            # thm. Keep the module path even when two lemmas share a name.
            if line.startswith("prf "):
                _, _, scope, name = line.split()
                names.append(qualified(module, scope, name))
    if not names:
        raise ValueError(f"{logical}: no proof declarations in compiler index")
    unique(names, "proof declaration")
    return modules, names


def checked_names(stage, logical, unit, expected):
    """A repeated Print, Check, or import must not stand in for another proof."""
    source = code((stage / f"{unit}.v").read_text(encoding="utf-8"))
    # Keep inventory files declarative. Only the fresh, canonical queries
    # below supply output to the closure check.
    allowed = (
        r"(?:(?:From\s+[\w.']+\s+)?Require\s+(?:Import\s+)?[\w.']+"
        r"|Set\s+Printing\s+All|Print\s+Assumptions\s+[\w.']+)\."
    )
    commands = re.split(r"(?<=\.)\s+", source.strip())
    if any(not re.fullmatch(allowed, command) for command in commands):
        raise ValueError(f"{unit}.v: expected imports and Print Assumptions queries")
    if sum(command.startswith("Print") for command in commands) != expected:
        raise ValueError(f"{unit}.v: expected {expected} queries")
    checked = []
    for line in glob_lines(stage / f"{unit}.glob", f"{logical}.{unit}"):
        if line.startswith("prf "):
            raise ValueError(f"{unit}.v contains a proof outside the decision or composition unit")
        if not line.startswith("R") or not line.endswith(" thm"):
            continue
        _, module, scope, name, _ = line.split()
        checked.append(qualified(module, scope, name))
    unique(checked, "assumption check")
    if len(checked) != expected:
        raise ValueError(f"{unit}.v: expected {expected} proof references, got {len(checked)}")
    return set(checked)


def generate(stage, logical, main, expected):
    modules, names = declarations(stage, logical, main)
    checked = checked_names(stage, logical, "Assumptions", expected)
    foreign = checked.difference(names)
    if foreign:
        raise ValueError(f"{logical}: references outside this suite: {sorted(foreign)}")
    # The source tree stays untouched. Fully qualified references also
    # distinguish Composition from the extracted decision module.
    with (stage / "AllAssumptions.v").open("x", encoding="utf-8") as queries:
        for module in modules:
            queries.write(f"Require {module}.\n")
        for name in names:
            queries.write(f"Print Assumptions {name}.\n")
    return len(names)


def complete(stage, logical, main, total, base):
    _, declarations_in_suite = declarations(stage, logical, main)
    audited = checked_names(stage, logical, "AllAssumptions", total)
    if audited != set(declarations_in_suite):
        raise ValueError(f"{logical}: compiler declarations and assumption checks differ")
    for line in glob_lines(stage / "Extract.glob", f"{logical}.Extract"):
        if line.startswith("prf "):
            raise ValueError(f"{logical}: move proofs out of the extraction directive")

    expected = {stage / f"{base}.{ext}" for ext in ("ml", "mli")}
    emitted = {path for path in stage.rglob("*") if path.suffix in (".ml", ".mli")}
    if emitted != expected or any(not p.is_file() or p.is_symlink() for p in emitted):
        raise ValueError(f"{logical}: expected only the extracted pair for {base}")


def main():
    parser = ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    registry = modes.add_parser("registry")
    registry.add_argument("--bless", action="store_true")
    registry.add_argument("rows", nargs="+")
    for name in ("generate", "complete"):
        proof = modes.add_parser(name)
        proof.add_argument("logical")
        proof.add_argument("main")
        proof.add_argument("expected", type=int)
        if name == "complete":
            proof.add_argument("base")
    args = parser.parse_args()
    if args.mode == "registry":
        check_registry(Path(__file__).resolve().parents[1], args.rows, bless=args.bless)
    elif args.mode == "generate":
        print(generate(Path.cwd(), args.logical, args.main, args.expected))
    else:
        complete(Path.cwd(), args.logical, args.main, args.expected, args.base)


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"proof inventory: {error}")
