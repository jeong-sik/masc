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
            and main not in ("Assumptions.v", "Composition.v", "Extract.v")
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
    raw = (stage / f"{unit}.v").read_bytes()
    checked = []
    for line in glob_lines(stage / f"{unit}.glob", f"{logical}.{unit}"):
        if line.startswith("prf "):
            raise ValueError(f"{unit}.v contains a proof outside the decision or composition unit")
        if not line.startswith("R") or not line.endswith(" thm"):
            continue
        span, module, scope, name, _ = line.split()
        offset = int(span[1:].split(":")[0])
        if not re.search(rb"\bPrint\s+Assumptions\s+$", raw[:offset]):
            raise ValueError(f"{unit}.v: {name} is not a Print Assumptions reference")
        checked.append(qualified(module, scope, name))
    unique(checked, "assumption check")
    if len(checked) != expected:
        raise ValueError(f"{unit}.v: expected {expected} proof references, got {len(checked)}")
    return set(checked)


def supplement(stage, logical, main, expected):
    modules, names = declarations(stage, logical, main)
    checked = checked_names(stage, logical, "Assumptions", expected)
    foreign = checked.difference(names)
    if foreign:
        raise ValueError(f"{logical}: references outside this suite: {sorted(foreign)}")
    remaining = [name for name in names if name not in checked]
    # The source tree stays untouched. Fully qualified references also
    # distinguish Composition from the extracted decision module.
    (stage / "Supplement.v").write_text(
        "".join(f"Require {module}.\n" for module in modules)
        + "".join(f"Print Assumptions {name}.\n" for name in remaining),
        encoding="utf-8",
    )
    return len(remaining)


def complete(stage, logical, main, expected, extra):
    _, declarations_in_suite = declarations(stage, logical, main)
    listed = checked_names(stage, logical, "Assumptions", expected)
    additional = checked_names(stage, logical, "Supplement", extra) if extra else set()
    if listed & additional or listed | additional != set(declarations_in_suite):
        raise ValueError(f"{logical}: compiler declarations and assumption checks differ")
    for line in glob_lines(stage / "Extract.glob", f"{logical}.Extract"):
        if line.startswith("prf "):
            raise ValueError(f"{logical}: move proofs out of the extraction directive")


def main():
    parser = ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    registry = modes.add_parser("registry")
    registry.add_argument("--bless", action="store_true")
    registry.add_argument("rows", nargs="+")
    for name in ("supplement", "complete"):
        proof = modes.add_parser(name)
        proof.add_argument("logical")
        proof.add_argument("main")
        proof.add_argument("expected", type=int)
        if name == "complete":
            proof.add_argument("extra", type=int)
    args = parser.parse_args()
    if args.mode == "registry":
        check_registry(Path(__file__).resolve().parents[1], args.rows, bless=args.bless)
    elif args.mode == "supplement":
        print(supplement(Path.cwd(), args.logical, args.main, args.expected))
    else:
        complete(Path.cwd(), args.logical, args.main, args.expected, args.extra)


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"proof inventory: {error}")
