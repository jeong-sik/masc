"""Resolve decision constants actually used by the listed composition proofs."""

from pathlib import Path
import re
import subprocess
import tempfile

import proof_inventory as inventory


# Only qualified identifiers may cross from the compiler index or printer
# into a new Rocq command. The proof stage itself stays read-only.
QUALID = r"[\w']+(?:\.[\w']+)+"
DEPENDENCY = re.compile(rf"^({QUALID}) :(?= |$)", re.MULTILINE)
LOCATION = re.compile(
    rf"^Constant\s+({QUALID})(?:\s+\(syntactically equal to\s+({QUALID})\))?"
)


def query(directory, load_path, logical, names, *, locate=False):
    """One compiler invocation per operation. Keep each reply separate."""
    if not names:
        return {}
    commands = [f"From {logical} Require Composition.", "Set Printing All.",
                "Set Printing Width 100000."]
    outputs = {}
    for i, name in enumerate(names):
        if not re.fullmatch(QUALID, name):
            raise ValueError(f"invalid qualified name: {name!r}")
        label = f"answer{i}"
        if locate:
            commands.append(f'Redirect "{label}" Locate {name}.')
        else:
            # A reflexivity proof can erase every application in the statement.
            # Package its type and proof together so both occur in the body
            # traversed by Print All Dependencies. The wrapper never enters
            # the verified library or the decision inventory.
            commands.append(
                f"Definition item{i} := ltac:(let T := type of (@{name}) in "
                f"exact (@existT Type (fun X : Type => X) T (@{name}))).")
            commands.append(f'Redirect "{label}" Print All Dependencies item{i}.')
        outputs[name] = directory / f"{label}.out"
    (directory / "Query.v").write_text("\n".join(commands) + "\n", encoding="utf-8")
    subprocess.run(["coqc", "-q", "-output-directory", ".", *load_path, "Query.v"],
                   cwd=directory, stdout=subprocess.DEVNULL, check=True)
    return {name: path.read_text(encoding="utf-8") for name, path in outputs.items()}


def dependencies(load_path, logical, proofs):
    """Ask Rocq for the transitive dependencies, including opaque bodies.

    A module alias local to Composition can give a decision constant a
    Composition-qualified name. Locate supplies its actual library name.
    Imports, comments and the spelling of the alias are not evidence.
    """
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        proof_dir, locate_dir = root / "proofs", root / "locations"
        proof_dir.mkdir()
        locate_dir.mkdir()
        replies = query(proof_dir, load_path, logical, proofs)
        names = {proof: set(DEPENDENCY.findall(reply)) for proof, reply in replies.items()}
        used = sorted({name for constants in names.values() for name in constants})
        locations = query(locate_dir, load_path, logical, used, locate=True)
        resolved = {}
        for name, location in locations.items():
            match = LOCATION.match(location)
            if match:
                resolved[name] = match[2] or match[1]
        for proof, constants in names.items():
            actual = {resolved[name] for name in constants if name in resolved}
            if proof not in actual:
                raise ValueError(f"{proof}: incomplete dependency output")
            yield proof, actual


def components(evidence):
    """Connected components of the undirected, joint-reference graph."""
    groups = []
    for row in evidence:
        joined = set(row["suites"])
        separate = []
        for group in groups:
            if group.isdisjoint(joined):
                separate.append(group)
            else:
                joined.update(group)
        groups = separate + [joined]
    return sorted(sorted(group) for group in groups)


def collect(work, suites, verification):
    """Count a suite only in a theorem referencing multiple decision units."""
    decisions = {}
    load_path = []
    all_suites = set()
    participants = set()
    evidence = []
    listed = 0
    for row in suites:
        directory, logical, main, base, _, expected = row.split("|")
        suite = directory.split("/")[1]
        all_suites.add(suite)
        stage = work / base
        load_path.extend(["-Q", str(stage.resolve()), logical])
        modules, declarations = inventory.declarations(stage, logical, main)
        for name in declarations:
            if name.startswith(modules[0] + "."):
                decisions[name] = suite
        if not (stage / "Composition.v").is_file():
            continue
        checked = inventory.checked_names(stage, logical, "Assumptions", int(expected))
        proofs = sorted(name for name in checked if name.startswith(f"{logical}.Composition."))
        listed += len(proofs)
        for proof, constants in dependencies(load_path, logical, proofs):
            used = sorted(constants.intersection(decisions))
            owners = {decisions[name] for name in used}
            if len(owners) < 2:
                continue
            participants.update(owners)
            evidence.append({"proof": proof, "suites": sorted(owners), "constants": used})

    return {
        "schema": "masc.rocq.composition.v1",
        "verification": verification,
        "listed_composition_proofs": listed,
        "cross_suite_proofs": evidence,
        "participating": sorted(participants),
        "components": components(evidence),
        "uncovered": sorted(all_suites - participants),
    }
