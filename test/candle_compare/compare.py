"""Sends the same random calls to the Python worker and to masc-addon-worker candle-appraiser.
Usage: compare.py <old addons folder> <masc-addon-worker>"""
import copy, hashlib, json, os, random, shutil, subprocess, sys, tempfile, time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

OLD, NEW = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
LIMIT = 4194304
OPERATOR = {"kind": "operator"}
OTHERS = [{"kind": "anonymous"}, {"kind": "keeper", "name": "k"}, {"kind": "agent", "name": "a"}, {"kind": "host_actor", "name": "h"}]


class Worker:
    def __init__(self, argv, state):
        self.argv, self.state, self.count = argv, state, 0
        self.start()

    def start(self):
        self.process = subprocess.Popen(self.argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "c", "version": "1"}})

    def rpc(self, method, params):
        self.count += 1
        line = json.dumps({"jsonrpc": "2.0", "id": self.count, "method": method, "params": params}, ensure_ascii=False)
        self.process.stdin.write(line.encode() + b"\n"); self.process.stdin.flush()
        raw = self.process.stdout.readline()
        if not raw:
            raise SystemExit(f"{self.argv[0]} ended: {self.process.stderr.read()[-2000:]!r} after {line[:300]}")
        assert len(raw) - 1 <= LIMIT, (self.argv[0], len(raw))
        reply = json.loads(raw)
        assert reply["id"] == self.count
        return reply

    def call(self, name, arguments):
        reply = self.rpc("tools/call", {"name": name, "arguments": arguments})
        if "error" in reply:
            return ("refused", reply["error"]["message"])
        result = reply["result"]
        if result.get("isError"):
            return ("refused", result["content"][0]["text"] if result["content"] else "")
        return ("said", result["structuredContent"])

    def stop(self, kill):
        if kill:
            self.process.kill()
        else:
            self.process.stdin.close()
        self.process.wait(timeout=20)
        self.process.stdout.close(); self.process.stderr.close()


def request_of(rng, request_id, big):
    stage = rng.choice(["grade", "weights", "relation"])
    value = rng.choice([1, 1.0, -0.0, 1e22, 2.5e-7, 10**30, True, None, "값 \u2028 \U0001f600 \x01\t", [], {}, [[1, {"b": 1, "a": 2}]]])
    request = {"request_id": request_id, "stage": stage,
               "identity": {"goal_id": f"goal-{rng.randrange(9)}", "request_id": "r", "verification_run_id": "v"},
               "input": {"z": value, "a": rng.randrange(4), "é": "é"}, "schema": {"type": "object", "properties": {"x": {"type": "string"}}},
               "prompt": rng.choice(["grade this", "평가해 주세요 😀", "q\"\\\n"]) * rng.randrange(1, 4)}
    if stage == "relation":
        request["task_id"] = f"task-{rng.randrange(5)}"
    if big:
        request["prompt"] = rng.choice(["x", "한", "\n"]) * rng.choice([400_000, 700_000, 900_000, 1_300_000, 2_300_000, 4_300_000])
    return request


def broken(rng, request):
    request = copy.deepcopy(request)
    way = rng.randrange(14)
    if way == 0: del request[rng.choice(sorted(request))]
    elif way == 1: request["more"] = 1
    elif way == 2: request["prompt"] = rng.choice(["", " \n\t", "\u3000", 3, None, ["x"]])
    elif way == 3: request["request_id"] = rng.choice(["", "  ", "\u00a0", 7, None])
    elif way == 4: request["stage"] = rng.choice(["Grade", "", None, 1, "judge"])
    elif way == 5: request["identity"] = rng.choice([None, {}, [], "x", {"goal_id": "g", "request_id": "r"}])
    elif way == 6: request["identity"][rng.choice(["goal_id", "request_id", "verification_run_id", "extra"])] = rng.choice(["", 1, " ", None])
    elif way == 7: request["input"] = rng.choice([None, [], "x", 1])
    elif way == 8: request["schema"] = rng.choice([None, [], "x", 1])
    elif way == 9: request["task_id"] = rng.choice(["", " ", 5, []]) if request["stage"] == "relation" else "task-1"
    elif way == 10: request["stage"] = "relation" if request["stage"] != "relation" else "grade"
    elif way == 11: request = rng.choice([None, [], "x", 1])
    elif way == 12: request["identity"]["goal_id"] = "\ufeff"
    else: request["task_id"] = "\u200b" if request["stage"] == "relation" else "x"
    return request


def result_of(rng, big):
    text = "답" * (rng.choice([500_000, 1_390_000, 1_400_000]) if big else rng.randrange(1, 5))
    answered = {"status": "answered", "output": {"why": text, "n": rng.choice([1, 0.25, None, True])}, "slot": "s"}
    return rng.choice([answered, answered, {**answered, "usage": {"input_tokens": 3, "output_tokens": 0}},
                       {"status": "invalid_output", "detail": text}, {"status": "output_limit_reached", "detail": "d"},
                       {"status": "input_refused", "kind": "context_overflow"}, {"status": "not_allowed", "reason": "r"},
                       {"status": "not_allowed", "cause": "declaration_replaced"}, {"status": "outcome_unknown"}, {"status": "request_id_reused"}])


def listing(worker, after):
    listed, pages = [], 0
    while True:
        kind, page = worker.call("lane_host_requests", {} if after is None else {"after": after})
        assert kind == "said", page
        pages += 1
        if not page["requests"]:
            return listed, pages
        listed += page["requests"]; after = page["requests"][-1]["request_id"]


def digests(state, old):
    found = {}
    for path in state.rglob("*.json"):
        record = json.loads(path.read_text())
        if old:
            waiting = record["result"] is None
            if waiting: found[record["request"]["request_id"]] = ("waiting", record["request"])
            else: found[record["request_id"]] = ("judged", record["result"])
        elif "request" in record:
            found[record["request"]["request_id"]] = ("waiting", record["request"])
        else:
            found[record["request_id"]] = ("judged", record["result"])
    return found


def world(seed):
    rng, seen, big_world = random.Random(seed), Counter(), seed % 8 == 0
    home = Path(tempfile.mkdtemp())
    states = [home / "old", home / "new"]
    for state in states: state.mkdir()
    old = Worker([sys.executable, str(OLD / "candle-appraiser" / "server.py"), "--state", str(states[0])], states[0])
    new = Worker([str(NEW), "candle-appraiser", "--state-dir", str(states[1])], states[1])
    ids = [f"req-{rng.randrange(10**6)}" for _ in range(7)] + ["요청 하나", "\U0001f600", "\uffee", "Z", "a/b\n"]
    sent, results = {}, {}

    def both(what, name, arguments):
        one, two = old.call(name, arguments), new.call(name, arguments)
        same = one[0] == two[0] and (one[0] == "refused" or json.dumps(one[1], sort_keys=True) == json.dumps(two[1], sort_keys=True))
        if not same:
            raise SystemExit(f"seed {seed} {what}: {json.dumps(arguments, ensure_ascii=False)[:600]}\n old {str(one)[:600]}\n new {str(two)[:600]}")
        seen[what + ("" if one[0] == "said" else " refused")] += 1
        return one

    def lane(what, caller, arguments, tool="candle_appraise"):
        return both(what, "lane_call", {"tool": tool, "arguments": arguments, "caller": caller})

    for _ in range(60 if big_world else 200):
        request_id, dice = rng.choice(ids), rng.random()
        big = big_world and rng.random() < 0.6
        if big_world and 0.62 <= dice < 0.80 and rng.random() < 0.7: dice = 0.9
        if dice < 0.24:
            request = request_of(rng, request_id, big)
            kind, told = lane("submit", OPERATOR, {"kind": "submit", "request": request})
            if kind == "said":
                sent.setdefault(request_id, request)
                seen["submit too large to list"] += told.get("result", {}).get("kind") == "request_body_refused"
        elif dice < 0.32 and sent:
            lane("submit again", OPERATOR, {"kind": "submit", "request": rng.choice(list(sent.values()))})
        elif dice < 0.36:
            lane("submit by another", rng.choice(OTHERS), {"kind": "submit", "request": request_of(rng, request_id, False)})
        elif dice < 0.48:
            lane("broken submit", OPERATOR, {"kind": "submit", "request": broken(rng, request_of(rng, request_id, False))})
        elif dice < 0.58:
            lane("read", rng.choice([OPERATOR, *OTHERS]), {"kind": "read", "request_id": rng.choice([request_id, request_id, "never", "", " ", 4])})
        elif dice < 0.62:
            lane("broken call", rng.choice([OPERATOR, {"kind": "other"}, {"kind": "keeper"}, {"kind": "keeper", "name": " "}, None]),
                 rng.choice([{}, {"kind": "read"}, {"kind": "read", "request_id": "x", "more": 1}, {"kind": "submit"}, [], None, "x"]),
                 rng.choice(["candle_appraise", "candle_appraise", "other", ""]))
        elif dice < 0.80:
            result = rng.choice([results[request_id], result_of(rng, big)]) if request_id in results else result_of(rng, big)
            if both("result", "lane_host_result", {"request_id": request_id, "result": result})[0] == "said": results.setdefault(request_id, result)
        elif dice < 0.84:
            both("broken result", "lane_host_result", rng.choice([
                {"request_id": request_id}, {"request_id": "", "result": {"status": "outcome_unknown"}}, {"request_id": request_id, "result": {}},
                {"request_id": request_id, "result": {"status": ""}}, {"request_id": request_id, "result": []}, {"request_id": request_id, "result": {"status": 3}},
                {"request_id": request_id, "result": {"status": "outcome_unknown"}, "more": 1}, {}]))
        elif dice < 0.88:
            both("broken listing", "lane_host_requests", rng.choice([{"after": ""}, {"after": 1}, {"after": None}, {"more": 1}]))
        elif dice < 0.93:
            after = rng.choice([None, request_id, "m", "\uffff"])
            (one, first), (two, second) = listing(old, after), listing(new, after)
            if json.dumps(one, sort_keys=True) != json.dumps(two, sort_keys=True):
                raise SystemExit(f"seed {seed} listing after {after!r}: {[r['request_id'] for r in one]} {[r['request_id'] for r in two]}")
            seen["listing"] += 1; seen["listed requests"] += len(one); seen["listings of many pages"] += first > 2 or second > 2
        elif dice < 0.97:
            rows = [worker.call("lane_observe", {"binding": {"sources": []}, "sources": []}) for worker in (old, new)]
            one, two = (row[1]["rows"][0] for row in rows)
            del one["fields"]["requests"]
            for row in (one, two): assert abs(row.pop("observed_at") - time.time()) < 60
            assert one == two, (one, two)
            seen["observation"] += 1
        else:
            kill = rng.random() < 0.5
            for worker in (old, new): worker.stop(kill); worker.start()
            seen["restart"] += 1
    for worker in (old, new): worker.stop(False)
    one, two = digests(states[0], True), digests(states[1], False)
    if json.dumps(one, sort_keys=True) != json.dumps(two, sort_keys=True):
        raise SystemExit(f"seed {seed}: the records differ {[(k, str(one.get(k))[:300], str(two.get(k))[:300]) for k in sorted(set(one) | set(two)) if json.dumps(one.get(k), sort_keys=True) != json.dumps(two.get(k), sort_keys=True)][:2]}")
    seen["records"] += len(one); seen["worlds"] += 1
    shutil.rmtree(home)
    return seen


first, count = int(os.environ.get("FIRST", "0")), int(os.environ.get("WORLDS", "80"))
total = Counter()
with ThreadPoolExecutor(4) as pool:
    for seen in pool.map(world, range(first, first + count)): total += seen
for what, n in sorted(total.items()): print(f"{n:7} {what}")
