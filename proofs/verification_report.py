"""A content-bound record of a successful read-only verification run."""

from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import time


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


def snapshot(root, work, suites):
    fingerprint(root, suites, work / "source")


def report(work, suites, *, coqc, ocaml, now):
    source = work / "source"
    entries = []
    for spec in suites:
        directory, logical, main, base, target, listed = spec.split("|")
        stage = work / base
        verified = int((stage / "checked-count").read_text())
        if verified < int(listed):
            raise ValueError(f"{directory}: incomplete verification")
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
        "inputs_sha256": fingerprint(source, suites),
        "coqc": coqc,
        "ocaml": ocaml,
        "suites": entries,
    }


if __name__ == "__main__":
    operation, directory, *suites = sys.argv[1:]
    work = Path(directory)
    if operation == "snapshot":
        snapshot(Path(__file__).resolve().parents[1], work, suites)
    elif operation == "report":
        coqc = subprocess.check_output(["coqc", "--version"], text=True).splitlines()[0]
        ocaml = subprocess.check_output(["ocamlopt", "-version"], text=True).strip()
        print(json.dumps(report(work, suites, coqc=coqc, ocaml=ocaml, now=int(time.time())),
                         separators=(",", ":")))
    else:
        sys.exit("verification_report: expected snapshot or report")
