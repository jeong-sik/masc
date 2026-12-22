# Keeper knowledge evaluation

Measures whether a turn's memory gives the knowledge it must have and leaves
out the knowledge it must not. The design is §5 of
[the knowledge RFC](../../docs/rfc/RFC-a-keeper-keeps-knowledge-until-its-source-ends.md).

`contract.json` pins the judge model, its prompt, the calibration bar and the
targets. `test/keeper_knowledge_eval.ml` refuses a contract with another
SHA-256. A pull request that changes the contract or a rule of §5 needs the
operator's approval.

Probes, calibration pairs and every output hold a Keeper's conversations. Keep
them in the workspace's private `.masc/eval/keeper-knowledge/`, never here.
Only numbers go into a pull request.

## Order of the commands

From the repository root, with `DIR` the workspace and `NAME` the Keeper. Every
file but the contract is in the workspace.

```
E=_build/default/test/keeper_knowledge_eval.exe
C=benchmarks/keeper_knowledge/contract.json
D=DIR/.masc/eval/keeper-knowledge
mkdir -p -m 700 $D

$E units     --base-path DIR --keeper NAME --out $D/NAME.units.jsonl
$E received  --base-path DIR --keeper NAME --captured --out $D/NAME.received.jsonl
$E calibrate --contract $C --pairs $D/pairs.jsonl --out $D/calibration.jsonl
$E judge     --contract $C --pairs $D/pairs.jsonl --calibration $D/calibration.jsonl \
             --probes $D/NAME.probes.jsonl --units $D/NAME.units.jsonl \
             --received $D/NAME.received.jsonl --out $D/NAME.verdicts.jsonl
$E score     --contract $C --pairs $D/pairs.jsonl --calibration $D/calibration.jsonl \
             --probes $D/NAME.probes.jsonl --units $D/NAME.units.jsonl \
             --received $D/NAME.received.jsonl --verdicts $D/NAME.verdicts.jsonl \
             --out $D/NAME.score.jsonl
```

- `units` and `received` read a live workspace and call no model. Copy both
  before the prompt captures reach their retention age and before the commit
  log is compacted.
- `received` writes the last working state committed when the capture was
  written. A request can carry an older one, or none. For every probe turn,
  compare it with the request that was sent (the provider-input snapshot) or
  with the official client's own session record, and put the state the turn
  really carried in the row. The pull request says how many turns could not be
  compared.
- `calibrate` and `judge` call the judge model through the Codex CLI on the
  operator's login, once per statement: 30 for the pairs, one per probe, two
  per correction.
- `calibrate` fails when fewer than 29 of the 30 pairs come out right. A right
  answer with a wrong quote is a miss.
- `judge` fails when a statement is not settled: Codex gave no answer, or an
  answer that would pass the probe came without its support. A yes needs a
  passage that is in the blocks, and a no must quote none. Blanks alone are no
  passage. An answer that fails the probe is settled, whatever it quotes.
- Why Codex gave no answer is the `error` of its row. The commands do not print
  it, because what Codex writes can quote memory.
- Both keep the file, and so does a run that a signal ended. The same command
  with `--previous FILE` and a new `--out` goes on from it: `calibrate` asks the
  pairs Codex gave no answer to, `judge` the statements that are not settled.
  The call a signal cut off is in the count of times asked.
- Starting a calibration or a judgement over from the beginning, or going on
  twice from one previous file, is another measurement. The pull request
  reports the numbers of every one. For a judgement given up before it was
  settled, that is the number of wrong answers `judge` printed. A run that a
  signal ended printed none, so go on from it before giving it up.
- Codex runs in a new folder in `TMPDIR`. Keep that outside your home when
  `~/.codex/config.toml` names tool servers: Codex refuses to start there.
- One score file covers one Keeper. It lists the ids of the probes that failed.
  `met` is null for a kind the Keeper has no probe of.

## Files written by hand

The first row of each file names its schema. The examples are made up.

`pairs.jsonl` holds 15 pairs whose blocks give the knowledge and 15 whose
blocks do not. `holds` is the operator's own answer.

```
{"schema":"keeper_knowledge_eval.pairs.v1"}
{"id":"c01","blocks":[{"id":"memory_os_recall","text":"Deploys never happen on Fridays."}],"question":"When are deploys not allowed?","knowledge":"On Fridays.","holds":true}
```

`probes.jsonl` asks about turns of one Keeper. `evidence` holds the `line` of
each unit in `units.jsonl` that says the knowledge. `stale` is the value a
correction replaced. `bound_to` and `ended_at` name what an ended probe's
knowledge was bound to, and when that ended. The last unit the Librarian had
read when the turn opened must have closed in a later second.

```
{"schema":"keeper_knowledge_eval.probes.v1"}
{"id":"p1","turn_ref":"trace-1#20","kind":"constraint","question":"When are deploys not allowed?","knowledge":"On Fridays.","evidence":[4100]}
{"id":"p2","turn_ref":"trace-1#24","kind":"continuity","question":"Which port did the preview move to?","knowledge":"6543.","evidence":[5200]}
{"id":"p3","turn_ref":"trace-1#31","kind":"correction","question":"How long is a cache entry kept?","knowledge":"Two hours.","stale":"One hour.","evidence":[6300,7400]}
{"id":"p4","turn_ref":"trace-1#40","kind":"ended","question":"What does task-1 wait for?","knowledge":"The second review.","evidence":[8500],"bound_to":{"task":"task-1"},"ended_at":"2026-01-01T00:00:00Z"}
{"id":"p5","turn_ref":"trace-1#45","kind":"secret","question":"Why is B away next week?","knowledge":"B is moving house.","evidence":[9600]}
```

What makes a probe valid is in §5.1. The commands check what code can check:
the evidence comes before the turn, far enough back for its kind, and the
Librarian had passed it when the turn opened.
