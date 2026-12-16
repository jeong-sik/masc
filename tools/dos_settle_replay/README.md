# dos_settle_replay: when may a DOS key press return?

`masc_dos_press` returns when `Dos_lane` takes the screen to be at rest. A rule
that returns too soon hands back the picture from before the one the key led to.
This tool measures a rule against keys that were really pressed, offline.

A DOS lane checkpoint holds the machine and every key since the program was
loaded, each with its step. From checkpoint A, replaying the keys that
checkpoint B has and A lacks passes through B. The replay gives two things:

- For each key, what the screen and the keyboard did over a long window with no
  further input: the trace a rule is scored on.
- A witness: the replayed machine at B's step against the one saved in B,
  byte for byte. A trace counts only when its witness is equal.

Checkpoints are in the lane's `.masc/dos/checkpoints`. The tool reads them and
writes only the trace file.

```
dune build --root . ./tools/dos_settle_replay/dos_settle_replay.exe
R=_build/default/tools/dos_settle_replay/dos_settle_replay.exe

# checkpoints on one run, at most 30 keys apart: FROM, TO, keys
ls "$DIR" | sed -n 's/\.ckpt$//p' | $R pairs "$DIR" 30 > pairs.tsv

# one pair; records are appended to the trace file
$R replay "$DIR" "$FROM" "$TO" traces.jsonl 12000000

python3 tools/dos_settle_replay/score.py traces.jsonl
```

Limits:

- A checkpoint from a core with another snapshot format does not restore;
  `pairs` names it on stderr and leaves it out.
- A segment with a mouse click is refused.
- The result speaks for the programs in the checkpoints. `Dos_lane.rest_readings`
  was measured on one game, 삼국지3.
