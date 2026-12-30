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
# Independent Webhook_protocol vectors. Delivery IDs are opaque header values.
A = "0b989ba4-242f-11e5-81e1-c7b6966d2516"
B = "later-delivery"
FIRST = "webhook:bad617fac6423207e491859cd41533f54b1c336cc1910fc2a8d5f25ee45ffdae"
SECOND = "webhook:5885e385e69cc9788a10d10f3df2eefd00865b99fb3554e4fab0cf7a20e73fd8"
PRIVATE = "private input 보고서"
RECEIVER = "https://receiver.example/api/v1/lane-webhooks/sample/incoming"
ATTEMPT = 9007199254740993  # GitHub delivery numbers can exceed 2**53.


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
            CREATE TABLE observations (event TEXT UNIQUE, installation, binding, delivery, protocol, github_event,
                body BLOB, body_digest, test_signal, accepted, at, run, output, revision,
                UNIQUE (installation, binding, delivery));
            CREATE TABLE redeliveries (event, attempt);
            CREATE TABLE keeper_receivers (event, keeper);
        """)
        self.retain(A, FIRST)
        self.route(FIRST)
        append(self.log, {"line": "log_started", "id": "e" * 32})
        self.pages = [[review(1, 2, "DISMISSED"), review(2, 4, head=OLD)],
                      [review(3, 5), review(4, 6), review(5, 3, "COMMENTED")]]
        self.head = HEAD
        self.sender = {}
        self.unavailable = set()

    def retain(self, delivery, event, *, repo=REPO, repo_id=12, number=8, action="review_requested", **overrides):
        pr = {"number": 8, "id": 99, "title": PRIVATE, "body": PRIVATE, "state": "open", "draft": False,
              "head": {"sha": HEAD, "repo": {"full_name": REPO}},
              "base": {"repo": {"full_name": REPO, "id": 12}}, **overrides}
        body = json.dumps({"action": action, "number": number, "repository": {"full_name": repo, "id": repo_id},
                           "pull_request": pr, "sender": {"login": PRIVATE}}).encode()
        self.db.execute("""INSERT INTO observations VALUES
            (?, 'sample', 'incoming', ?, 'github_v1', 'pull_request', ?, ?, 0, 1, 5.25, 'app', 'pr', ?)""",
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

    def attempt(self, number, *, guid=A, status=503, redelivery=False):
        received = json.loads(self.db.execute("SELECT body FROM observations WHERE event=?", (FIRST,)).fetchone()[0])
        row = {
            "guid": guid, "id": number, "event": "pull_request", "repository_id": 12,
            "action": received["action"], "url": RECEIVER, "status_code": status, "redelivery": redelivery,
            "request": {"headers": {"signature": PRIVATE}, "payload": dict(reversed(received.items()))},
            "response": {"payload": PRIVATE},
        }
        self.sender[f"repos/{REPO}/hooks/23/deliveries/{number}"] = row
        return row

    def github(self, args):
        # No writable verbs or operator fields may leave the process.
        self.assertEqual(args[0], "api")
        self.assertNotIn(PRIVATE, str(args))
        self.assertNotIn(RECEIVER, str(args))
        if len(args) == 2 and args[1] in self.unavailable:
            raise ValueError(PRIVATE)
        if len(args) == 2 and args[1] in self.sender:
            return self.sender[args[1]]
        if args[1] == f"repos/{REPO}/pulls/8":
            return {"number": 8, "id": 99, "user": {"id": 9}, "head": {"sha": self.head},
                    "base": {"repo": {"full_name": REPO, "id": 12}, "sha": OLD},
                    "state": "closed", "updated_at": "1970-01-01T00:00:47Z"}
        if args[1] == "--paginate":
            self.assertEqual(args[2:], ["--slurp", f"repos/{REPO}/pulls/8/reviews"])
            return self.pages
        self.fail("Only PR, review and explicit attempt reads are allowed")

    def read(self, *deliveries, success=True, binding="incoming", installation="sample",
             sender=None, partial=False):
        self.db.commit()
        before = self.db.execute("PRAGMA data_version").fetchone()
        out, err = io.StringIO(), io.StringIO()
        with patch.object(trace, "gh", side_effect=self.github), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = trace.main([REPO, "8", "--base-path", str(self.root.parent),
                                 "--installation", installation, "--binding", binding,
                                 *(["--delivery", *deliveries] if sender is None else sender)])
        self.assertEqual(before, self.db.execute("PRAGMA data_version").fetchone())
        self.assertNotIn(PRIVATE, out.getvalue() + err.getvalue())
        if not success:
            self.assertNotEqual(status, 0)
            self.assertEqual(out.getvalue(), "")
            return
        self.assertEqual(status, 3 if partial else 0, err.getvalue())
        return json.loads(out.getvalue())

    def sender_trace(self, *numbers, **expected):
        return self.read(sender=["--hook", "23", "--receiver-url", RECEIVER, "--attempt",
                                 *map(str, numbers)], **expected)

    def test_failed_attempt_joins_the_retry_but_does_not_count_as_a_second_receipt(self):
        self.attempt(ATTEMPT)
        self.attempt(ATTEMPT + 1, status=202, redelivery=True)
        self.opened("session#3", FIRST)
        result = self.sender_trace(ATTEMPT, ATTEMPT + 1)
        self.assertEqual(result["attempt_lookup"], {
            "complete": True, "by_id": {str(ATTEMPT): "read", str(ATTEMPT + 1): "read"}})
        request, = result["requests"]
        self.assertEqual(request["delivery_id"], A)
        self.assertEqual(request["sender"]["attempts"], [
            {"id": str(ATTEMPT), "redelivery": False, "http_status": 503},
            {"id": str(ATTEMPT + 1), "redelivery": True, "http_status": 202},
        ])
        self.assertEqual(request["receipt"]["redeliveries"], 0)
        self.assertEqual(result["receiving_turns"][0]["delivery_ids"], [A])
        self.assertEqual(result["by_commit"][0]["delivery_ids"], [A])

    def test_unavailable_attempt_cannot_hide_or_join_other_attempts(self):
        self.attempt(11)
        self.unavailable.add(f"repos/{REPO}/hooks/23/deliveries/{ATTEMPT}")
        self.attempt(13, status=202, redelivery=True)
        self.opened("session#3", FIRST)
        result = self.sender_trace(11, ATTEMPT, 13, partial=True)
        self.assertEqual(result["attempt_lookup"], {
            "complete": False, "by_id": {"11": "read", str(ATTEMPT): "unavailable", "13": "read"}})
        request, = result["requests"]
        self.assertEqual([a["id"] for a in request["sender"]["attempts"]], ["11", "13"])
        self.assertEqual(request["receipt"]["event_id"], FIRST)
        turn, = result["receiving_turns"]
        self.assertEqual(turn["delivery_ids"], [A])
        group, = result["by_commit"]
        self.assertEqual(group["delivery_ids"], [A])
        # A read failure cannot downgrade an integrity failure to a warning.
        self.attempt(13)["request"]["payload"]["sender"]["login"] = "changed"
        self.sender_trace(11, ATTEMPT, 13, success=False)
        self.attempt(13)["repository_id"] = 42
        self.sender_trace(11, ATTEMPT, 13, success=False)

    def test_no_readable_attempt_never_opens_local_records(self):
        self.unavailable.add(f"repos/{REPO}/hooks/23/deliveries/12")
        with patch.object(trace, "read_local", side_effect=AssertionError("no known GUID")):
            result = self.sender_trace(12, partial=True)
        self.assertEqual(result["attempt_lookup"], {"complete": False, "by_id": {"12": "unavailable"}})
        self.assertEqual(result["requests"], [])
        self.assertEqual(result["receiving_turns"], [])
        self.assertEqual(result["by_commit"], [])

    def test_missing_receipt_is_unknown_even_if_the_sender_saw_success(self):
        self.attempt(11, guid=B, status=202)
        self.attempt(12, guid="failed", status=503)
        result = self.sender_trace(11, 12)
        self.assertEqual([r["receipt"] for r in result["requests"]], [None, None])
        self.assertEqual([r["sender"]["attempts"][0]["http_status"] for r in result["requests"]], [202, 503])
        self.assertEqual(result["receiving_turns"], [])
        self.assertEqual(result["by_commit"], [])

    def test_attempt_scope_and_payload_disagreements_never_join(self):
        for key, value in (("id", 24), ("repository_id", 22), ("action", "edited"),
                           ("event", "push"), ("url", RECEIVER + "-elsewhere"),
                           ("status_code", True), ("redelivery", "false")):
            with self.subTest(key=key):
                self.attempt(23)[key] = value
                self.sender_trace(23, success=False)
        self.attempt(23)["request"]["payload"]["pull_request"]["id"] = 27
        self.sender_trace(23, success=False)
        self.attempt(23)["request"]["payload"]["pull_request"]["draft"] = 0
        self.sender_trace(23, success=False)
        self.attempt(23)["request"]["payload"]["sender"]["login"] = "different"
        self.sender_trace(23, success=False)
        self.attempt(23, guid=B)
        self.attempt(24, guid=B)["request"]["payload"]["pull_request"]["head"]["sha"] = OLD
        self.sender_trace(23, 24, success=False)
        self.sender_trace(23, 23, success=False)
        self.read(sender=["--attempt", "23"], success=False)
        self.read(sender=["--delivery", A, "--hook", "23"], success=False)

    def test_two_requests_one_shared_turn_and_a_delivery_retry(self):
        self.retain(B, SECOND)
        self.route(SECOND)
        self.route(FIRST, "already_held")
        self.db.execute("INSERT INTO redeliveries VALUES (?, 2)", (FIRST,))
        other = self.opened("session#6")  # same bytes in an approval are not a cable event
        append(self.log, {"line": "closed", "turn": other, "at": 8, "outcome": "errored"})
        here = self.opened("session#7", FIRST, SECOND)
        append(self.log, {"line": "reset", "at": 8})
        append(self.log, {"line": "closed", "turn": here, "at": 9, "outcome": "completed"})
        report = self.read(A, B, "missing")
        self.assertNotIn("attempt_lookup", report)
        first, second, missing = report["requests"]
        self.assertEqual(first["receipt"]["redeliveries"], 1)
        self.assertEqual(second["receipt"]["redeliveries"], 0)
        self.assertEqual(first["receipt"]["action"], "review_requested")
        self.assertEqual(first["receipt"]["head"], HEAD)
        self.assertFalse(first["receipt"]["draft"])
        self.assertEqual(first["receipt"]["passages"][0]["receipt_to_passage_ms"], 25)
        self.assertIsNone(missing["receipt"])
        self.assertNotIn("reviews_before_receipt", missing)
        turn, = report["receiving_turns"]
        self.assertEqual(turn["delivery_ids"], [A, B])
        self.assertEqual((turn["turn_ref"], turn["outcome"]), ("session#7", "completed"))
        self.assertEqual(turn["receipt_to_open_s"], {A: 2.25, B: 2.25})
        head, = report["by_commit"]
        self.assertEqual(head["delivery_ids"], [A, B])
        self.assertEqual([r["id"] for r in head["reviews"]], [1, 3, 4])
        self.assertEqual(first["reviews_before_receipt"], [1])
        self.assertEqual(first["reviews_in_receipt_second"], [3])

    def test_tagged_output_receives_a_turn_but_a_literal_escape_is_distinct(self):
        event = "webhook:7e716409e28c3fd20524b9de7c21c581a8b82296f8ef3d83c107aeaa5e47e2e8"
        self.db.execute("""UPDATE observations SET installation='sample.east', run='app/a:b',
                           output='act:pr', event=?, revision=?""", (event, event[8:]))
        self.db.execute("UPDATE keeper_receivers SET event=?", (event,))
        self.route(event, pointer=".app%2Fa%3Ab/.sample%2Eeast:.act%3Apr", output="act:pr")
        self.opened("session#1", event)
        turn, = self.read(A, installation="sample.east")["receiving_turns"]
        self.assertEqual(turn["delivery_ids"], [A])
        self.db.execute("UPDATE observations SET run='app%2Fa%3Ab'")
        self.read(A, installation="sample.east", success=False)

    def test_retry_turn_and_a_turn_without_a_close_are_distinct(self):
        opened = self.opened("session#1", FIRST)
        append(self.log, {"line": "closed", "turn": opened, "at": 8, "outcome": "errored"})
        self.opened("session#2", FIRST)
        result = self.read(A)
        self.assertEqual([t["outcome"] for t in result["receiving_turns"]], ["errored", None])

    def test_wrong_binding_or_refusal_cannot_prove_delivery(self):
        self.opened("session#1", FIRST)
        self.assertIsNone(self.read(A, binding="other")["requests"][0]["receipt"])
        self.passage.unlink()
        self.route(FIRST, "refused")
        self.assertEqual(self.read(A)["receiving_turns"], [])

    def test_ambiguous_public_history_and_wrong_origin_fail_closed(self):
        self.read(A, A, success=False)
        self.pages[-1].append(review(3, 5))
        self.read(A, success=False)
        self.pages[-1].pop()
        for column, wrong in (("github_event", "pull_request_review"), ("protocol", "masc_v1"),
                              ("test_signal", 1), ("event", SECOND)):
            with self.subTest(field=column):
                self.db.execute(f"UPDATE observations SET {column}=?", (wrong,))
                self.read(A, success=False)
                self.db.execute("DELETE FROM observations")
                self.retain(A, FIRST)

    def test_old_head_groups_only_the_review_for_the_signed_commit(self):
        self.retain(B, SECOND, head={"sha": OLD}, draft=True, action="edited")
        report = self.read(B, "missing")
        self.assertEqual(report["current_head"], HEAD)
        older, missing = report["requests"]
        self.assertTrue(older["receipt"]["draft"])
        self.assertTrue(older["receipt"]["settled"])
        self.assertEqual(older["receipt"]["passages"], [])
        self.assertIsNone(missing["receipt"])
        head, = report["by_commit"]
        self.assertEqual(head["head"], OLD)
        self.assertEqual(head["delivery_ids"], [B])
        self.assertEqual([review["id"] for review in head["reviews"]], [2])
        self.assertEqual(report["receiving_turns"], [])

    def test_signed_body_must_identify_the_repository_and_pr(self):
        for mismatch in ({"repo": "someone/else"}, {"repo_id": 13}, {"id": 100}, {"number": 9},
                         {"base": {"repo": {"full_name": "someone/else"}}},
                         {"head": {"sha": "invalid"}}, {"draft": "false"}):
            with self.subTest(mismatch=mismatch):
                self.db.execute("DELETE FROM observations")
                self.retain(A, FIRST, **mismatch)
                self.read(A, success=False)

    def test_mismatched_request_and_bad_queue_row_do_not_join(self):
        self.retain(B, SECOND, number=9)
        self.read(A, B, success=False)
        self.route(FIRST, row="patchbay-event:" + SECOND)
        self.read(A, success=False)

    def test_corruption_and_partial_reads_do_not_look_like_absence(self):
        self.db.execute("UPDATE observations SET body=?", (PRIVATE.encode(),))
        self.read(A, success=False)
        self.db.execute("DELETE FROM observations")
        self.retain(A, FIRST)
        with self.log.open("ab") as file:
            file.write(b'{"line":"opened"')
        self.read(A, success=False)

    def test_recipient_grant_and_passage_must_belong_to_the_same_keeper(self):
        self.opened("session#1", FIRST)
        self.db.execute("UPDATE keeper_receivers SET keeper='someone-else'")
        self.read(A, success=False)

    def test_two_keepers_can_receive_the_same_event_in_independent_logs(self):
        self.opened("session#1", FIRST)
        self.route(FIRST, keeper="second")
        self.db.execute("INSERT INTO keeper_receivers VALUES (?, 'second')", (FIRST,))
        other = self.log.parent.parent / "second/turns.jsonl"
        other.parent.mkdir()
        append(other, {"line": "log_started", "id": "f" * 32})
        append(other, {"line": "opened", "turn_ref": "session#1", "at": 10,
                       "stimuli": [{"kind": "patchbay_event", "event": FIRST}]})
        turns = self.read(A)["receiving_turns"]
        self.assertEqual({t["keeper"] for t in turns}, {"reviewer", "second"})

    def test_a_passage_cannot_choose_a_log_outside_its_keeper(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "turns.jsonl").write_bytes(self.log.read_bytes())
        self.db.execute("INSERT INTO keeper_receivers VALUES (?, '../outside')", (FIRST,))
        self.route(FIRST, keeper="../outside")
        self.read(A, success=False)


if __name__ == "__main__":
    unittest.main()
