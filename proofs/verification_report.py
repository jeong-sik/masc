"""A content-bound record of a successful read-only verification run."""

from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

import proof_inventory as inventory


CONTROL = ("proofs/suites.tsv", "proofs/verify.sh", "proofs/proof_inventory.py",
           "proofs/verification_report.py")


def inputs(root, suites):
    """The exact files verified. Bind composition and compiler directives too."""
    if (root / CONTROL[0]).read_text().splitlines() != [s.replace("|", "\t") for s in suites]:
        raise ValueError("the verifier and suite registry disagree")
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


def report(source, work, suites, original, *, coqc, ocaml, now):
    check(source, suites, original)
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
        "schema": "masc.rocq.verification.v1",
        "verified_at": now,
        "inputs_sha256": original,
        "coqc": coqc,
        "ocaml": ocaml,
        "suites": entries,
    }


def version(path, *command):
    initial = path.read_text()
    if initial != subprocess.check_output(command, text=True):
        raise ValueError(f"tool version changed during verification: {command[0]}")
    return initial.splitlines()[0]


def run(root, suites):
    with TemporaryDirectory() as tmp:
        source = Path(tmp) / "source"
        original = fingerprint(root, suites, source)
        check(source, suites, original)
        child = subprocess.run(
            ["bash", source / "proofs/verify.sh", "--json"],
            env=dict(os.environ, MASC_ROCQ_SNAPSHOT_SHA256=original),
            stdout=subprocess.PIPE, check=True,
        )
        # A different revision of the verifier may have been copied
        # during a checkout. Require exactly one matching receipt.
        result = json.loads(child.stdout)
        if (not isinstance(result, dict)
                or result.get("schema") != "masc.rocq.verification.v1"
                or result.get("inputs_sha256") != original
                or len(result.get("suites", [])) != len(suites)):
            raise ValueError("expected a verification receipt for this snapshot")
        check(source, suites, original)
        return result


def main():
    root = Path(__file__).resolve().parents[1]
    operation, *arguments = sys.argv[1:]
    if operation == "run":
        print(json.dumps(run(root, arguments), separators=(",", ":")))
        return
    directory, *args = arguments
    work = Path(directory)
    if operation == "check":
        check(work, args[1:], args[0])
    elif operation == "report":
        coqc = version(work / "coqc.version", "coqc", "--version")
        ocaml = version(work / "ocaml.version", "ocamlopt", "-version")
        print(json.dumps(report(root, work, args[1:], args[0], coqc=coqc,
                                ocaml=ocaml, now=int(time.time())), separators=(",", ":")))
    else:
        sys.exit("verification_report: expected run, check or report")


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"verification report: {error}")
