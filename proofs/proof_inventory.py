"""Verify the registry and enumerate proofs using the pinned compiler's .glob files."""

from argparse import ArgumentParser
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import re
import sys


CONTROL = ("proofs/suites.tsv", "proofs/verify.sh", "proofs/proof_inventory.py",
           "proofs/verification_report.py", "proofs/composition_report.py")
DECLARATIONS = {"prf", "def", "inst"}


def files_below(root):
    """Enumerate regular verification inputs without traversing aliases."""
    def fail(error):
        raise error

    if root.is_symlink() or not root.is_dir():
        raise ValueError(f"expected a directory: {root}")
    for path, directories, files in os.walk(root, followlinks=False, onerror=fail):
        folder = Path(path)
        for name in directories:
            if (folder / name).is_symlink():
                raise ValueError(f"linked directory in verification tree: {folder / name}")
        for name in files:
            item = folder / name
            if item.is_symlink() or not item.is_file():
                raise ValueError(f"expected a regular file: {item}")
            yield item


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


def check_source(path, *, extraction=None):
    raw = path.read_text(encoding="utf-8")
    text = code(raw)
    forbidden = r"(?<![\w'])(Admitted|admit|give_up|Axioms?|Parameters?|Conjectures?|Redirect|Cd)(?![\w'])"
    found = re.search(forbidden, text)
    if found:
        raise ValueError(f"forbidden token {found[0]!r} in {path}")
    # `rocq dep` tells which suites a change can affect. It lists what a
    # Require at the start of a sentence loads, not one behind a prefix or a
    # bullet, and nothing that the Load command reads.
    for sentence in re.split(r"(?<=\.)\s+", text.strip()):
        if re.match(r"(?:From\s+[\w.']+\s+)?Require\s", sentence):
            continue
        if (re.search(r"(?<![\w'])Require(?![\w'])", sentence)
                or re.match(r'(?:(?:Time|Timeout|Fail|Succeed|Instructions|Profile|\d+|" *")\s+)*Load\s', sentence)):
            raise ValueError(f"expected a plain Require sentence in {path}: {sentence[:80]!r}")
    if extraction is None:
        if re.search(r"(?<![\w'])Extraction(?![\w'])", text):
            raise ValueError(f"expected extraction directives only in Extract.v: {path}")
        return

    # Comments and quoted contents are blanked without changing offsets.
    # Only this suite's Extract.v may name a file, and only its declared pair.
    outputs, imports, targets = [], [], []
    for match in re.finditer(r'\S.*?(?:\.(?=\s|$)|\Z)', text, re.S):
        command = match[0]
        if re.fullmatch(
            r"(?:From\s+[\w.']+\s+Require\s+Import\s+[\w.'\s]+"
            r"|Extraction\s+Language\s+OCaml|Unset\s+Extraction\s+Optimize"
            r"|Extract\s+(?:Inductive|Inlined\s+Constant)\s+[\w.']+\s*=>\s*[^.]+)\.",
            command,
        ):
            if not outputs and command.startswith("From"):
                imports.append(command)
            continue
        quoted = re.search(r'" *"', command)
        if quoted:
            value = raw[match.start() + quoted.start() + 1:match.start() + quoted.end() - 1]
            if re.fullmatch(r'Set\s+Extraction\s+Output\s+Directory\s+" *"\.', command) and value == ".":
                continue
            if re.fullmatch(r"""Extraction\s+" *"\s+[\w.']+(?:\s+[\w.']+)*\.""", command):
                outputs.append(value)
                targets.extend(command[quoted.end():-1].split())
                continue
        raise ValueError(f"unexpected extraction directive in {path}")
    if outputs != [extraction + ".ml"]:
        raise ValueError(f"expected only {extraction}.ml in {path}")
    return imports, targets


def check_registry(root, rows, *, bless=False):
    """Check both directions before doing any work, including a partial bless."""
    sources = set()
    extractions = {}
    outputs = set()
    # A suite whose callers live outside lib/ keeps its extraction in its
    # own directory, beside the proof. The root dune leaves proofs/ out, so
    # no build reads it there.
    beside = set()
    suites, namespaces, modules = [], [], []
    for row in rows:
        directory, logical, main, base, target, expected = row.split("|")
        if not (
            re.fullmatch(r"proofs/[a-z][a-z0-9_]*", directory)
            and re.fullmatch(r"[A-Z][A-Za-z0-9_]*", logical)
            and re.fullmatch(r"[A-Z][A-Za-z0-9_]*\.v", main)
            and main.casefold() not in ("assumptions.v", "composition.v", "extract.v", "allassumptions.v")
            and re.fullmatch(r"[a-z][a-z0-9_]*_laws", base)
            and (re.fullmatch(r"lib(?:/[a-z][a-z0-9_]*)+", target) or target == directory)
            and re.fullmatch(r"[1-9][0-9]*", expected)
        ):
            raise ValueError(f"invalid suite: {row!r}")
        suites.append(directory)
        if target == directory:
            beside.add(root / directory)
        namespaces.append(logical)
        modules.append(base)
        folder = root / directory
        extractions[folder / "Extract.v"] = base
        sources.update(folder / name for name in (main, "Assumptions.v", "Extract.v"))
        if (folder / "Composition.v").is_file():
            sources.add(folder / "Composition.v")
        outputs.update(root / target / f"{base}.{ext}" for ext in ("ml", "mli"))
    if not suites:
        raise ValueError("empty proof registry")
    unique(suites, "suite")
    unique(namespaces, "namespace")
    unique(modules, "extraction")

    actual = {p for p in files_below(root / "proofs") if p.name.endswith(".v")}
    for name in CONTROL:
        if not (root / name).is_file():
            raise ValueError(f"missing verifier input: {name}")
    # Bash read can silently drop embedded NUL bytes. All modes must use
    # exactly the same TSV, with or without a single final newline.
    expected_rows = "\n".join(row.replace("|", "\t") for row in rows).encode("ascii")
    if (root / CONTROL[0]).read_bytes() not in (expected_rows, expected_rows + b"\n"):
        raise ValueError("the verifier and suite registry disagree")
    if sources != actual:
        raise ValueError(f"unregistered or missing proof source: {sorted(sources ^ actual)}")
    for source in sorted(sources):
        check_source(source, extraction=extractions.get(source))
    generated = {
        path for folder in (root / "lib", *sorted(beside)) for path in files_below(folder)
        if path.name.endswith(("_laws.ml", "_laws.mli"))
    }
    if bless:
        # Missing files are allowed. Check every destination before writing
        # any suite, so a directory cannot turn into a nested output.
        for output in sorted(outputs - generated):
            if output.exists() or not output.parent.is_dir():
                raise ValueError(f"invalid extraction destination: {output}")
    if generated - outputs or (not bless and outputs - generated):
        raise ValueError(f"unregistered or missing extraction: {sorted(outputs ^ generated)}")


def glob_lines(path, module):
    lines = path.read_text(encoding="utf-8").splitlines()
    if len(lines) < 2 or lines[1] != "F" + module:
        raise ValueError(f"{path}: expected compiler index for {module}")
    if any(line.startswith("ax ") for line in lines[2:]):
        raise ValueError(f"{module}: unproved declaration in compiler index")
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
            # Examples and extracted functions are definitions in the compiler
            # index. Their bodies need the same closure check as named proofs.
            if line.partition(" ")[0] in DECLARATIONS:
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
        r"|Set\s+Printing\s+All|Print\s+Assumptions\s+[\w.']+)\s*\."
    )
    commands = re.split(r"(?<=\.)\s+", source.strip())
    if any(not re.fullmatch(allowed, command) for command in commands):
        raise ValueError(f"{unit}.v: expected imports and Print Assumptions queries")
    if sum(command.startswith("Print") for command in commands) != expected:
        raise ValueError(f"{unit}.v: expected {expected} queries")
    checked = []
    kinds = {"thm"} if unit == "Assumptions" else {"thm", "def", "ex", "inst", "instance"}
    for line in glob_lines(stage / f"{unit}.glob", f"{logical}.{unit}"):
        if line.startswith("prf "):
            raise ValueError(f"{unit}.v contains a proof outside the decision or composition unit")
        if not line.startswith("R") or line.rpartition(" ")[2] not in kinds:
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
        if line.partition(" ")[0] in DECLARATIONS:
            raise ValueError(f"{logical}: move proofs out of the extraction directive")

    expected = {stage / f"{base}.{ext}" for ext in ("ml", "mli")}
    if any(not path.is_file() or path.is_symlink() for path in expected):
        raise ValueError(f"{logical}: expected the regular extracted pair for {base}")
    emitted = {path for path in files_below(stage) if path.suffix in (".ml", ".mli")}
    if emitted != expected:
        raise ValueError(f"{logical}: expected only the extracted pair for {base}")


def install_pair(stage, destination, base):
    # Stage both files before replacing either. A direct overwrite would
    # truncate any other file sharing its inode, including a proof source.
    with TemporaryDirectory(dir=destination) as tmp:
        pending = []
        for ext in ("mli", "ml"):
            output = destination / f"{base}.{ext}"
            if output.is_symlink() or (output.exists() and not output.is_file()):
                raise ValueError(f"invalid extraction destination: {output}")
            new = Path(tmp) / output.name
            new.write_bytes((stage / output.name).read_bytes())
            if output.exists():
                new.chmod(output.stat().st_mode & 0o777)
            pending.append((new, output))
        for new, output in pending:
            new.replace(output)


def install(root, work, rows):
    check_registry(root, rows, bless=True)
    for row in rows:
        _, _, _, base, target, _ = row.split("|")
        install_pair(work / base, root / target, base)
        print(f"Blessed {target}/{base}.mli and {target}/{base}.ml")


def main():
    parser = ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    registry = modes.add_parser("registry")
    registry.add_argument("--bless", action="store_true")
    registry.add_argument("rows", nargs="+")
    publish = modes.add_parser("install")
    publish.add_argument("work", type=Path)
    publish.add_argument("rows", nargs="+")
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
    elif args.mode == "install":
        install(Path(__file__).resolve().parents[1], args.work, args.rows)
    elif args.mode == "generate":
        print(generate(Path.cwd(), args.logical, args.main, args.expected))
    else:
        complete(Path.cwd(), args.logical, args.main, args.expected, args.base)


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"proof inventory: {error}")
