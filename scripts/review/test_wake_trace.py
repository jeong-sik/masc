"""Exercise the read-only review wake command against two independent stores."""
import contextlib
from hashlib import sha256
import importlib.util
import io
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("wake_trace", Path(__file__).with_name("wake-trace.py"))
trace = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trace)

REPO = "team/project"
HEAD = "b" * 40
OLD = "a" * 40
# Named events from Webhook_protocol for sample/incoming and PR 8.
FIRST = "webhook:e20f5b4b23f95c3f00def145820f1ad1c9bd45b8430f596940c9184cdb0969c9"
SECOND = "webhook:317a6d3938848b4ebca64f3687f7ec43488c95eee185fc9f1cea4d9df3ea200b"
PRIVATE = "private input 보고서"


def review(rid, second, state="APPROVED", head=HEAD):
    return {"id": rid, "user": {"id": 77}, "body": PRIVATE, "commit_id": head,
            "state": state, "submitted_at": f"1970-01-01T00:00:{second:02}Z"}


def append(path, row):
    with path.open("ab") as file:
        offset = file.tell()
        file.write(json.dumps(row, ensure_ascii=False).encode() + b"\n")
        return offset


class WakeTrace(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.root = Path(sandbox.name) / ".masc"
        self.passage = self.root / "patchbay-passages/2026-01/01.jsonl"
        self.passage.parent.mkdir(parents=True)
        self.log = self.root / "keepers/reviewer/turns.jsonl"
        self.log.parent.mkdir(parents=True)
        self.db = sqlite3.connect(self.root / "lane-webhook-inbound.sqlite3")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE observations (event TEXT UNIQUE, installation, binding, delivery, protocol,
                body BLOB, body_digest, test_signal, accepted, at, run, output, revision,
                UNIQUE (installation, binding, delivery));
            CREATE TABLE redeliveries (event, attempt);
            CREATE TABLE keeper_receivers (event, keeper);
        """)
        self.retain(21, FIRST)
        self.route(FIRST)
        append(self.log, {"line": "log_started", "id": "e" * 32})
        self.pages = [[review(1, 2, "DISMISSED"), review(2, 4, head=OLD)],
                      [review(3, 5), review(4, 6), review(5, 3, "COMMENTED")]]
        self.head = HEAD
        self.workflow = ".github/workflows/keeper-review-wake-request.yml"

    def retain(self, run, event, **overrides):
        delivery = f"github-actions-{run}-8"
        pr = {"number": 8, "head_sha": HEAD, "title": PRIVATE, **overrides}
        body = json.dumps({"delivery_id": delivery,
                           "payload": {"repository": REPO, "pull_request": pr}}).encode()
        self.db.execute("""INSERT INTO observations VALUES
            (?, 'sample', 'incoming', ?, 'masc_v1', ?, ?, 0, 1, 5.25, 'app', 'pr', ?)""",
                        (event, delivery, body, sha256(body).hexdigest(), event[8:]))
        self.db.execute("INSERT INTO keeper_receivers VALUES (?, 'reviewer')", (event,))

    def route(self, event, kind="delivered", keeper="reviewer", row=None,
              pointer="app/sample:pr", output="pr"):
        reference = {"kind": "addon_output", "id": pointer, "revision_digest": event[8:]}
        append(self.passage, {
            "at": 5.275, "patch_id": "review", "cable_id": "route",
            "event": {"event_id": event, "refs": [reference],
                      "fact": {"kind": "addon_output_committed", "output_id": output}},
            "receiver": {"kind": "keeper", "name": keeper, "wake": "now"},
            "outcome": {"kind": kind, "row_id": row or "patchbay-event:" + event, "detail": PRIVATE},
        })

    def opened(self, ref, *events):
        stimuli = [{"kind": "hitl", "approval": FIRST}, {"kind": "ask", "ask": PRIVATE}]
        stimuli += [{"kind": "patchbay_event", "event": key} for key in events]
        return append(self.log, {"line": "opened", "at": 7.5, "turn_ref": ref, "stimuli": stimuli})

    def github(self, args):
        # No writable verbs or operator fields may leave the process.
        self.assertEqual(args[0], "api")
        self.assertNotIn(PRIVATE, str(args))
        if args[1] == f"repos/{REPO}/pulls/8":
            return {"number": 8, "user": {"id": 9}, "head": {"sha": self.head},
                    "base": {"repo": {"full_name": REPO}, "sha": OLD},
                    "state": "closed", "updated_at": "1970-01-01T00:00:47Z"}
        if args[1] == "--paginate":
            self.assertEqual(args[2:], ["--slurp", f"repos/{REPO}/pulls/8/reviews"])
            return self.pages
        run = int(args[1].split("/")[-1])
        self.assertEqual(args[1:], [f"repos/{REPO}/actions/runs/{run}"])
        return {"id": run, "path": self.workflow, "head_sha": HEAD, "event": "pull_request",
                "repository": {"full_name": REPO}, "head_repository": {"full_name": REPO},
                "created_at": "1970-01-01T00:00:01Z", "run_attempt": 1,
                "conclusion": "success", "pull_requests": []}

    def read(self, *runs, success=True, binding="incoming", installation="sample"):
        self.db.commit()
        before = self.db.execute("PRAGMA data_version").fetchone()
        out, err = io.StringIO(), io.StringIO()
        with patch.object(trace, "gh", side_effect=self.github), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = trace.main([REPO, "8", "--base-path", str(self.root.parent),
                                 "--installation", installation, "--binding", binding,
                                 "--run", *map(str, runs)])
        self.assertEqual(before, self.db.execute("PRAGMA data_version").fetchone())
        self.assertNotIn(PRIVATE, out.getvalue() + err.getvalue())
        if not success:
            self.assertNotEqual(status, 0)
            self.assertEqual(out.getvalue(), "")
            return
        self.assertEqual(status, 0, err.getvalue())
        return json.loads(out.getvalue())

    def test_two_requests_one_shared_turn_and_a_delivery_retry(self):
        self.retain(22, SECOND)
        self.route(SECOND)
        self.route(FIRST, "already_held")
        self.db.execute("INSERT INTO redeliveries VALUES (?, 2)", (FIRST,))
        other = self.opened("session#6")  # same bytes in an approval are not a cable event
        append(self.log, {"line": "closed", "turn": other, "at": 8, "outcome": "errored"})
        here = self.opened("session#7", FIRST, SECOND)
        append(self.log, {"line": "reset", "at": 8})
        append(self.log, {"line": "closed", "turn": here, "at": 9, "outcome": "completed"})
        report = self.read(21, 22, 23)
        first, second, missing = report["requests"]
        self.assertEqual(first["receipt"]["redeliveries"], 1)
        self.assertEqual(second["receipt"]["redeliveries"], 0)
        self.assertEqual(first["request_to_receipt_s"], 4.25)
        self.assertEqual(first["receipt"]["passages"][0]["receipt_to_passage_ms"], 25)
        self.assertIsNone(missing["receipt"])
        self.assertNotIn("reviews_before_receipt", missing)
        turn, = report["receiving_turns"]
        self.assertEqual(turn["run_ids"], [21, 22])
        self.assertEqual((turn["turn_ref"], turn["outcome"]), ("session#7", "completed"))
        self.assertEqual(turn["receipt_to_open_s"], {"21": 2.25, "22": 2.25})
        head, = report["by_commit"]
        self.assertEqual(head["run_ids"], [21, 22])
        self.assertEqual([r["id"] for r in head["reviews"]], [1, 3, 4])
        self.assertEqual(first["reviews_before_receipt"], [1])
        self.assertEqual(first["reviews_in_receipt_second"], [3])

    def test_tagged_output_receives_a_turn_but_a_literal_escape_is_distinct(self):
        event = "webhook:916da475fa0e95b26044f21c65d321d2925be23aeace92b374338a8cd4d87707"
        self.db.execute("""UPDATE observations SET installation='sample.east', run='app/a:b',
                           output='act:pr', event=?, revision=?""", (event, event[8:]))
        self.db.execute("UPDATE keeper_receivers SET event=?", (event,))
        self.route(event, pointer=".app%2Fa%3Ab/.sample%2Eeast:.act%3Apr", output="act:pr")
        self.opened("session#1", event)
        turn, = self.read(21, installation="sample.east")["receiving_turns"]
        self.assertEqual(turn["run_ids"], [21])
        self.db.execute("UPDATE observations SET run='app%2Fa%3Ab'")
        self.read(21, installation="sample.east", success=False)

    def test_retry_turn_and_a_turn_without_a_close_are_distinct(self):
        opened = self.opened("session#1", FIRST)
        append(self.log, {"line": "closed", "turn": opened, "at": 8, "outcome": "errored"})
        self.opened("session#2", FIRST)
        result = self.read(21)
        self.assertEqual([t["outcome"] for t in result["receiving_turns"]], ["errored", None])

    def test_wrong_binding_or_refusal_cannot_prove_delivery(self):
        self.opened("session#1", FIRST)
        self.assertIsNone(self.read(21, binding="other")["requests"][0]["receipt"])
        self.passage.unlink()
        self.route(FIRST, "refused")
        self.assertEqual(self.read(21)["receiving_turns"], [])

    def test_ambiguous_public_history_and_wrong_workflow_fail_closed(self):
        self.read(21, 21, success=False)
        self.pages[-1].append(review(3, 5))
        self.read(21, success=False)
        self.pages[-1].pop()
        self.workflow = ".github/workflows/keeper-review-wake.yml"
        self.read(21, success=False)

    def test_mismatched_request_and_bad_queue_row_do_not_join(self):
        self.retain(22, SECOND, head_sha=OLD)
        self.read(21, 22, success=False)
        self.route(FIRST, row="patchbay-event:" + SECOND)
        self.read(21, success=False)

    def test_corruption_and_partial_reads_do_not_look_like_absence(self):
        self.db.execute("UPDATE observations SET body=?", (PRIVATE.encode(),))
        self.read(21, success=False)
        self.db.execute("DELETE FROM observations")
        self.retain(21, FIRST)
        with self.log.open("ab") as file:
            file.write(b'{"line":"opened"')
        self.read(21, success=False)

    def test_recipient_grant_and_passage_must_belong_to_the_same_keeper(self):
        self.opened("session#1", FIRST)
        self.db.execute("UPDATE keeper_receivers SET keeper='someone-else'")
        self.read(21, success=False)

    def test_two_keepers_can_receive_the_same_event_in_independent_logs(self):
        self.opened("session#1", FIRST)
        self.route(FIRST, keeper="second")
        self.db.execute("INSERT INTO keeper_receivers VALUES (?, 'second')", (FIRST,))
        other = self.log.parent.parent / "second/turns.jsonl"
        other.parent.mkdir()
        append(other, {"line": "log_started", "id": "f" * 32})
        append(other, {"line": "opened", "turn_ref": "session#1", "at": 10,
                       "stimuli": [{"kind": "patchbay_event", "event": FIRST}]})
        turns = self.read(21)["receiving_turns"]
        self.assertEqual({t["keeper"] for t in turns}, {"reviewer", "second"})

    def test_a_passage_cannot_choose_a_log_outside_its_keeper(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "turns.jsonl").write_bytes(self.log.read_bytes())
        self.db.execute("INSERT INTO keeper_receivers VALUES (?, '../outside')", (FIRST,))
        self.route(FIRST, keeper="../outside")
        self.read(21, success=False)


if __name__ == "__main__":
    unittest.main()
