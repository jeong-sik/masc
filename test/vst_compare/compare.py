"""Sends the same random phrase snapshots to the Python worker and to masc-addon-worker vst-phrase.
Usage: compare.py <old addons folder> <new command...>"""
import copy, json, os, random, subprocess, sys
from collections import Counter
from pathlib import Path

OLD, NEW = Path(sys.argv[1]).resolve(), sys.argv[2:]
STATES = ["rendering", "rendered", "failed", "player_started", "player_finished", "player_ended", "stop_requested",
          "pause_requested", "resume_requested", "exported", "export_failed"]


class Worker:
    def __init__(self, argv):
        self.count = 0
        self.process = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "c", "version": "1"}})

    def rpc(self, method, params):
        self.count += 1
        line = json.dumps({"jsonrpc": "2.0", "id": self.count, "method": method, "params": params}, ensure_ascii=False)
        self.process.stdin.write(line.encode() + b"\n"); self.process.stdin.flush()
        raw = self.process.stdout.readline()
        if not raw: raise SystemExit(f"a worker ended after {line[:600]}")
        reply = json.loads(raw); assert reply["id"] == self.count
        return reply

    def observe(self, sources):
        reply = self.rpc("tools/call", {"name": "lane_observe", "arguments": {"binding": {}, "sources": sources}})
        if "error" in reply: return ("refused", reply["error"]["message"])
        result = reply["result"]
        if result.get("isError"): return ("refused", result["content"][0]["text"] if result["content"] else "")
        return ("said", result["structuredContent"])


def blob(rng): return {"uri": rng.choice(["file:///a.wav", "masc-lane-blob://c", "x"]), "sha256": rng.choice("abc") * 64}
def odd(rng): return rng.choice([None, "", 3, 1.5, True, [], {}, "A" * 64, "a" * 63, "g" * 64, "값", {"a": 1}, ["x"]])


def phrase(rng):
    state = rng.choice(STATES)
    render = {"midi_sha256": rng.choice("ab") * 64, "wav_sha256": rng.choice("ab") * 64, "output_path": rng.choice(["/a.wav", "/b.wav"])}
    fields = {"state": state, "selection": rng.choice([None, {"name": "Retrologue", "plugin_path": "/s.vst3"}]),
              "render": render if state in ("rendered", "exported") or rng.random() < 0.3 else None}
    if state in ("failed", "export_failed") or rng.random() < 0.2: fields["error"] = "e"
    if state in ("exported", "export_failed") or rng.random() < 0.2: fields["export_path"] = render["output_path"]
    if state == "export_failed": fields["render"] = None if rng.random() < 0.9 else render
    if rng.random() < 0.3: fields["more"] = odd(rng)
    evidence = [blob(rng) for _ in range(rng.choice([0, 1, 1, 2]))]
    one = {"id": rng.choice(["s:1", "s:2", "한"]), "kind": "vst_phrase", "observed_at": rng.choice([1234, 1234.5, 0]),
           "actor": rng.choice([None, "you"]), "evidence": evidence, "fields": fields}
    if rng.random() < 0.45:
        for _ in range(rng.choice([1, 1, 2])):
            at = rng.choice([one, fields] + [v for v in (fields.get("render"), fields.get("selection")) if isinstance(v, dict)])
            if at:
                key = rng.choice(sorted(at))
                if rng.random() < 0.4: del at[key]
                # A kind that is no text is named in another way on purpose: "untyped".
                else: at[key] = "zoo" if at is one and key == "kind" else odd(rng)
    return one


def source(rng, at):
    seen = [phrase(rng) for _ in range(rng.choice([0, 1, 1, 1, 2]))]
    if rng.random() < 0.15: seen.append(rng.choice([{"kind": "other"}, {"kind": "zoo"}, {}]))
    one = {"source_id": f"src-{at}", "incarnation": "i", "cursor": rng.choice([None, "7"]), "complete": rng.random() < 0.8,
           "detail": rng.choice(["", "Latest"]), "observations": seen}
    if rng.random() < 0.6:
        one["snapshot_evidence"] = rng.choice(seen)["evidence"][0] if seen and rng.random() < 0.5 and isinstance(seen[0].get("evidence"), list) and all(isinstance(s.get("evidence"), list) and s["evidence"] for s in seen) else blob(rng)
    return one


old, new = Worker([sys.executable, str(OLD / "vst-phrase" / "server.py")]), Worker(NEW)
seen = Counter()
for seed in range(int(os.environ.get("LOOKS", "20000"))):
    rng = random.Random(seed)
    sources = [source(rng, at) for at in range(rng.choice([0, 1, 1, 1, 1, 2]))]
    one, two = old.observe(copy.deepcopy(sources)), new.observe(sources)
    if one[0] != two[0] or (one[0] == "said" and json.dumps(one[1], sort_keys=True) != json.dumps(two[1], sort_keys=True)):
        raise SystemExit(f"look {seed}: {json.dumps(sources, ensure_ascii=False)}\n old {str(one)[:1500]}\n new {str(two)[:1500]}")
    seen[one[0]] += 1; seen["rows"] += len(one[1]["rows"]) if one[0] == "said" else 0
print(dict(seen))
