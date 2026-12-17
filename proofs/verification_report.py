"""A content-bound record of a successful read-only verification run."""

from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import sys
from runpy import run_path
from tempfile import TemporaryDirectory
from types import ModuleType
import time

# The parent needs the inventory before it can make a snapshot. Load the
# exact source we will compare, even if the checkout has a stale .pyc.
inventory_path = Path(__file__).with_name("proof_inventory.py")
inventory_bytes = inventory_path.read_bytes()
inventory = ModuleType("proof_inventory")
inventory.__file__ = str(inventory_path)
exec(compile(inventory_bytes, str(inventory_path), "exec"), inventory.__dict__)
CONTROL = inventory.CONTROL


def inputs(root, suites):
    """The exact files verified. Bind composition and compiler directives too."""
    files = list(CONTROL)
    for spec in suites:
        directory, _, main, base, target, _ = spec.split("|")
        files.extend(f"{directory}/{name}" for name in (main, "Assumptions.v", "Extract.v"))
        composition = f"{directory}/Composition.v"
        if (root / composition).is_file():
            files.append(composition)
        files.extend(f"{target}/{base}.{ext}" for ext in ("ml", "mli"))
    return sorted(files)


def fingerprint(root, suites, destination=None):
    """Sort relative names, hash file bytes, then hash the resulting manifest."""
    inventory.check_registry(root, suites)
    digest = sha256()
    for name in inputs(root, suites):
        data = (root / name).read_bytes()
        digest.update(f"{name}\t{sha256(data).hexdigest()}\n".encode("ascii"))
        if destination is not None:
            path = destination / name
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as output:
                output.write(data)
    return digest.hexdigest()


def check(root, suites, original):
    if fingerprint(root, suites) != original:
        raise ValueError("verification inputs changed during the run")


def report(source, work, suites, original, *, prover, ocaml, now):
    check(source, suites, original)
    expected = {work / spec.split("|")[3] / (spec.split("|")[3] + ext)
                for spec in suites for ext in (".ml", ".mli")}
    emitted = {path for path in inventory.files_below(work) if path.suffix in (".ml", ".mli")}
    if emitted != expected:
        raise ValueError("unexpected extraction set in staged work")
    entries = []
    for spec in suites:
        directory, logical, main, base, target, listed = spec.split("|")
        stage = work / base
        verified = int((stage / "checked-count").read_text())
        output = (stage / "assumptions.txt").read_text().splitlines()
        if (verified < int(listed)
                or verified != len(inventory.declarations(stage, logical, main)[1])
                or verified != output.count("Closed under the global context")
                or any(line.startswith("Axioms:") for line in output)):
            raise ValueError(f"{directory}: incomplete verification")
        inventory.complete(stage, logical, main, verified, base)
        for name in (main, "Assumptions.v", "Extract.v", "Composition.v"):
            path = source / directory / name
            actual = stage / name
            if actual.exists() != path.exists() or (path.exists() and actual.read_bytes() != path.read_bytes()):
                raise ValueError(f"{directory}: input changed during verification: {name}")
        for ext in ("ml", "mli"):
            name = f"{base}.{ext}"
            if (stage / name).read_bytes() != (source / target / name).read_bytes():
                raise ValueError(f"{directory}: changed extraction: {name}")
        entries.append({
            "suite": directory.split("/")[1],
            "namespace": logical,
            "proof": f"{directory}/{main}",
            "extraction": f"{target}/{base}",
            "listed": int(listed),
            "closed": verified,
        })
    return {
        "schema": "masc.rocq.verification.v2",
        "verified_at": now,
        "inputs_sha256": original,
        "prover": prover,
        "ocaml": ocaml,
        "suites": entries,
    }


def version(path, *command):
    initial = path.read_text()
    if not initial.strip() or initial != subprocess.check_output(command, text=True):
        raise ValueError(f"tool version changed during verification: {command[0]}")
    return initial.splitlines()[0]


def run(root, suites, *, composition=False):
    with TemporaryDirectory() as tmp:
        source = Path(tmp).resolve() / "source"
        original = fingerprint(root, suites, source)
        if (source / "proofs/proof_inventory.py").read_bytes() != inventory_bytes:
            raise ValueError("proof inventory changed before verification")
        check(source, suites, original)
        child = subprocess.run(
            ["bash", source / "proofs/verify.sh", "--capture-stage"],
            env=dict(os.environ, MASC_ROCQ_DIRECT="1", MASC_ROCQ_CAPTURE_ROOT=str(source)),
            stdout=subprocess.PIPE, check=True,
        )
        # Use the original verifier to read the actual proof artifacts.
        # An old script copied during a checkout cannot publish its own verdict.
        work = source / ".rocq-stage"
        if child.stdout or not work.is_dir():
            raise ValueError("expected staged proof artifacts")
        prover = version(work / "rocq.version", "rocq", "--version")
        ocaml = version(work / "ocaml.version", "ocamlopt", "-version")
        receipt = report(source, work, suites, original, prover=prover, ocaml=ocaml, now=int(time.time()))
        if not composition:
            return receipt
        collector = run_path(str(source / "proofs/composition_report.py"))
        evidence = collector["collect"](work, suites, receipt, inventory=inventory)
        check(source, suites, original)
        check(root, suites, original)
        return evidence


def main():
    root = Path(__file__).resolve().parents[1]
    operation, *suites = sys.argv[1:]
    if operation not in ("run", "composition"):
        sys.exit("verification_report: expected run or composition")
    result = run(root, suites, composition=operation == "composition")
    print(json.dumps(result, separators=(",", ":")))
    if operation == "composition" and result["uncovered"]:
        sys.exit("no cross-suite witness for " + ", ".join(result["uncovered"]))


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"verification report: {error}")
