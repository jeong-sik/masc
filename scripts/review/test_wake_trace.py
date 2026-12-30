"""Exercise the read-only review wake command against two independent stores."""
import contextlib
from hashlib import sha256
import hmac
import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import tomllib
import unittest
from unittest.mock import call, patch

SPEC = importlib.util.spec_from_file_location("wake_trace", Path(__file__).with_name("wake-trace.py"))
trace = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(trace)
import review_wake as sender

REPO = "team/project"
HEAD = "b" * 40
OLD = "a" * 40
PRIVATE = "private input 보고서"
HTTP = "[http]\ntimeout_seconds = 7\nretry_delays_seconds = [2, 4]\n"


def named_event(delivery, installation="sample"):
    name = f'["lane-webhook-named-v1","{installation}","incoming","{delivery}"]'
    return "webhook:" + sha256(name.encode()).hexdigest()


FIRST = named_event("r21:pr8")
SECOND = named_event("r22:pr8")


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
        self.config = self.root.parent / "custom.toml"
        self.options = ["--config", str(self.config)]
        self.workflow = ".github/workflows/request.yml"
        self.config.write_text(HTTP + f'[github]\nrequest_workflow = "{self.workflow}"\n'
                               'delivery_id = "r{run_id}:pr{pr_number}"\n')

    def retain(self, run, event, **overrides):
        # These independent retained deliveries correspond to FIRST and SECOND.
        delivery = {21: "r21:pr8", 22: "r22:pr8"}[run]
        pr = {"number": 8, "head_sha": HEAD, "title": PRIVATE, **overrides}
        body = json.dumps({"delivery_id": delivery,
                           "payload": {"repository": REPO, "pull_request": pr}}).encode()
        self.store_receipt(event, body)

    def store_receipt(self, event, body):
        delivery = json.loads(body)["delivery_id"]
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
                "repository": {"full_name": REPO, "id": 42}, "head_repository": {"full_name": REPO},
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
                                 *self.options, "--run", *map(str, runs)])
        self.assertEqual(before, self.db.execute("PRAGMA data_version").fetchone())
        self.assertNotIn(PRIVATE, out.getvalue() + err.getvalue())
        if not success:
            self.assertNotEqual(status, 0)
            self.assertEqual(out.getvalue(), "")
            return
        self.assertEqual(status, 0, err.getvalue())
        return json.loads(out.getvalue())

    def dispatch(self, run, success=True, key="test signing key", repo=REPO, errors=()):
        path = self.root.parent / "event.json"
        path.write_text(json.dumps({"workflow_run": run}))
        env = {"WAKE_URL": "https://receiver.invalid/hook", "WAKE_KEY": key,
               "GITHUB_EVENT_PATH": str(path), "GITHUB_REPOSITORY": repo,
               "GITHUB_SERVER_URL": "https://git.example"}
        output = io.StringIO()
        with patch.dict(os.environ, env, clear=True), \
                patch.object(sender.urllib.request, "urlopen") as post, \
                patch.object(sender.time, "sleep") as pause, \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            response = post.return_value.__enter__.return_value
            response.status = 202
            response.read.return_value = b""
            if errors:
                post.side_effect = [*errors, post.return_value]
            status = sender.main(self.options)
        self.pauses = pause.call_args_list
        self.timeouts = [attempt.kwargs["timeout"] for attempt in post.call_args_list]
        self.assertEqual(status, 0 if success else 1, output.getvalue())
        self.assertNotIn(PRIVATE, output.getvalue())
        if not success:
            post.assert_not_called()
        bodies = []
        for attempt in post.call_args_list:
            request = attempt.args[0]
            self.assertEqual(request.full_url, env["WAKE_URL"])
            self.assertEqual(request.get_method(), "POST")
            signature = hmac.digest(key.encode(), request.data, "sha256").hex()
            self.assertEqual(request.get_header("X-masc-signature"), "sha256=" + signature)
            bodies.append(request.data)
        return bodies

    def test_sender_retries_keep_the_signed_delivery_and_separate_pr_numbers(self):
        run = self.github(["api", f"repos/{REPO}/actions/runs/21"])
        run.update(display_title=PRIVATE, actor={"login": "someone"},
                   pull_requests=[{"number": 8}, {"number": 8}])
        body, = self.dispatch(run)
        self.assertEqual(self.dispatch(dict(run, run_attempt=2)), [body])
        retained, = self.read(21)["requests"]
        self.assertEqual(json.loads(body), {
            "delivery_id": retained["delivery_id"],
            "payload": {"repository": REPO, "sender": "someone",
                        "pull_request": {"number": 8, "title": PRIVATE, "head_sha": HEAD,
                                         "url": f"https://git.example/{REPO}/pull/8"}}})
        self.assertEqual(retained["receipt"]["event_id"], FIRST)
        bodies = self.dispatch(dict(run, pull_requests=[{"number": 8}, {"number": 9}]))
        envelopes = [json.loads(b) for b in bodies]
        self.assertEqual(len({e["delivery_id"] for e in envelopes}), 2)
        self.assertEqual([e["payload"]["pull_request"]["number"] for e in envelopes], [8, 9])
        for envelope in envelopes:
            self.assertNotIn("title", envelope["payload"]["pull_request"])
        self.assertEqual(self.dispatch(dict(run, pull_requests=[])), [])
        self.assertEqual(self.dispatch(run, key=""), [])

    def test_configured_http_retries_reuse_the_signed_body_and_stop_on_refusal(self):
        run = self.github(["api", f"repos/{REPO}/actions/runs/21"])
        run.update(pull_requests=[{"number": 8}])
        throttled = sender.urllib.error.HTTPError("", 429, "", {}, None)
        bodies = self.dispatch(run, errors=[ConnectionResetError(), throttled])
        self.assertEqual(self.timeouts, [7, 7, 7])
        self.assertEqual(self.pauses, [call(2), call(4)])
        self.assertEqual(len(set(bodies)), 1)
        refused = sender.urllib.error.HTTPError("", 403, "", {}, None)
        self.assertEqual(self.dispatch(run, errors=[refused]), [bodies[0]])
        self.assertEqual(self.pauses, [])
        self.config.write_text(self.config.read_text().replace("[2, 4]", "[]"))
        self.assertEqual(self.dispatch(run, errors=[ConnectionResetError()]), [bodies[0]])

    def test_bundled_sender_and_trace_reach_the_existing_webhook_event(self):
        self.options = []
        with sender.DEFAULT_CONFIG.open("rb") as source:
            self.workflow = tomllib.load(source)["github"]["request_workflow"]
        run = self.github(["api", f"repos/{REPO}/actions/runs/21"])
        run.update(pull_requests=[{"number": 8}])
        body, = self.dispatch(run)
        # Webhook_protocol's independent sample/incoming vector for run 21, PR 8.
        # A shared mistake in the sender and trace must not move the receipt.
        event = "webhook:e20f5b4b23f95c3f00def145820f1ad1c9bd45b8430f596940c9184cdb0969c9"
        self.store_receipt(event, body)
        self.route(event)
        self.opened("session#2", event)
        report = self.read(21)
        self.assertEqual(report["requests"][0]["receipt"]["event_id"], event)
        self.assertEqual(report["receiving_turns"][0]["turn_ref"], "session#2")

    def test_other_workflow_and_repository_scoped_id_reach_the_recorded_turn(self):
        self.workflow = ".github/workflows/triage.yaml"
        self.config.write_text(HTTP + f'[github]\nrequest_workflow = "{self.workflow}"\n'
                               'delivery_id = "repo{repository_id}/pr{pr_number}:run{run_id}"\n')
        run = self.github(["api", f"repos/{REPO}/actions/runs/21"])
        run.update(pull_requests=[{"number": 8}])
        body, = self.dispatch(run)
        delivery = "repo42/pr8:run21"
        self.assertEqual(json.loads(body)["delivery_id"], delivery)
        repo = "another/project"
        other, = self.dispatch(dict(run, repository={"id": 43, "full_name": repo},
                                    head_repository={"full_name": repo}), repo=repo)
        self.assertEqual(json.loads(other)["delivery_id"], "repo43/pr8:run21")
        self.assertEqual(json.loads(other)["payload"]["repository"], repo)
        event = named_event(delivery)
        self.store_receipt(event, body)
        self.route(event)
        self.opened("session#3", event)
        report = self.read(21)
        self.assertEqual(report["requests"][0]["receipt"]["event_id"], event)
        self.assertEqual(report["receiving_turns"][0]["turn_ref"], "session#3")
        self.workflow = run["path"] = ".github/workflows/wrong.yaml"
        self.dispatch(run, success=False)
        self.read(21, success=False)

    def test_invalid_settings_neither_send_nor_fall_back_to_default_records(self):
        self.config.unlink()
        with sender.DEFAULT_CONFIG.open("rb") as source:
            self.workflow = tomllib.load(source)["github"]["request_workflow"]
        run = self.github(["api", f"repos/{REPO}/actions/runs/21"])
        run.update(pull_requests=[{"number": 8}])
        header = HTTP + f'[github]\nrequest_workflow = "{self.workflow}"\n'
        valid = header + 'delivery_id = "{run_id}-{pr_number}"'
        invalid = [None, "[github", header, header + "delivery_id = 1",
                   valid + "\nunknown = true", valid.replace("[2, 4]", "[-1]"),
                   valid.replace("= 7", "= false")]
        invalid.extend(header + f'delivery_id = "{value}"' for value in (
            "{run_id}", "{pr_number}", "{pr_number}{run_id}", "{run_id}0{pr_number}",
            "{run_id}-{pr_number}-{run_attempt}", "{run_id}-{pr_number}-{run_id}",
            "{run_id}-{pr_number!r}", "{run_id:>10}-{pr_number}",
            "{run_id.__class__}-{pr_number}", "{run_id}-{pr_number",
            "{run_id} {pr_number}", PRIVATE))
        for content in invalid:
            with self.subTest(content=content):
                if content is not None:
                    self.config.write_text(content)
                self.dispatch(run, success=False)
                self.read(21, success=False)

    def test_wrong_source_cannot_send_even_when_it_lists_a_pr(self):
        run = self.github(["api", f"repos/{REPO}/actions/runs/21"])
        run.update(pull_requests=[{"number": 8}])
        for change in ({"path": ".github/workflows/unrelated.yml"}, {"event": "push"},
                       {"repository": {"full_name": "another/repo", "id": 42}},
                       {"head_repository": {"full_name": "fork/project"}},
                       {"id": True}, {"pull_requests": [{"number": 8}, {"number": 0}]}):
            with self.subTest(change=change):
                self.dispatch(dict(run, **change), success=False)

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
        event = named_event("r21:pr8", "sample.east")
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
        self.workflow = ".github/workflows/unrelated.yml"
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
