"""Use the real Lane frames, roles, offline state, timed prompts and confirmations."""

import asyncio
from contextlib import closing
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import tomllib
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
LIVE = ROOT / "addons/radio-live"
sys.path[:0] = [str(LIVE), str(ROOT / "addons"), str(ROOT / "addons/radio-dj")]
from booking import Office, connect
from exchange import packet, publish, response_path
from microphone import as_heard
from radio_plan import identity, SLOT
from worker import Worker, serve

START = 1797087600
ACTOR = "radio-dj"


class LiveTests(unittest.TestCase):
    def setUp(self):
        self.now = START + 12
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.folder = self.base / "rendezvous"
        self.db = self.enterContext(closing(connect(self.base / "office.db")))
        self.office = Office(self.db, self.folder, {ACTOR: "디제이"})
        self.worker = Worker(self.office, lambda: self.now)
        self.ticket = self.office.invite(None, ACTOR, [0], START, "request", START)["ticket"]
        self.story = {"story": "영화관의 불이 켜져도 자리에서 못 일어나는 밤이 있죠. {song} 함께 들어요.",
                      "track": "A1", "listen_for": "처음에 왼쪽에서만 들리는 피아노를 따라가 봐요.",
                      "kind": "play", "consent": True}
        self.request = {"host": ACTOR, "start": START, "format": self.office.plan.revision,
                        "invitation": self.ticket, "mode": "rehearsal", "issued": START + 10,
                        "deadline": START + 100, "context": {"allow": ["play", "talk"],
                                                              "songs": [{"id": "A1", "title": "엔딩", "artist": "봄"}]}}
        self.request["ticket"] = identity("live-mic-v1", self.request)

    def invoke(self, actor, name, **params):
        call = {"tool": "live_radio_" + name, "arguments": params}
        if actor is not None:
            call["caller"] = {"kind": "keeper", "name": actor}
        return self.worker.call("lane_operator" if actor is None else "lane_call", call)

    def open(self):
        self.now = START + 1
        result = self.invoke(ACTOR, "rsvp", ticket=self.ticket, decision="accept", reason="참여하겠습니다")
        self.assertFalse(result["isError"])
        self.now = START + 12
        publish(self.folder / "microphone.json", self.request)

    def test_accepted_invitation_with_unpublished_roster_is_not_a_refusal(self):
        self.folder.chmod(0o755)
        try:
            result = self.invoke(ACTOR, "rsvp", ticket=self.ticket, decision="accept", reason="yes")
        finally:
            self.folder.chmod(0o700)
        self.assertEqual(self.office.receipt(self.ticket)["status"], "accept")
        self.assertEqual(result["_meta"]["io.github.jeong-sik/masc.lane.failure"],
                         {"class": "runtime_failure", "effect": "effect_outcome_unknown"})
        self.office.export()
        self.assertEqual(self.office.bookings()[0]["invitation"], self.ticket)

    def test_pending_withdrawal_is_not_a_pre_effect_failure(self):
        self.open()
        self.folder.chmod(0o755)
        try:
            result = self.invoke(None, "revoke", ticket=self.ticket)
        finally:
            self.folder.chmod(0o700)
        self.assertEqual(self.office.receipt(self.ticket)["status"], "revoking")
        self.assertEqual(result["structuredContent"]["status"], "outcome_unknown")
        self.office.export()
        self.assertEqual(self.office.receipt(self.ticket)["status"], "revoked")
        self.assertFalse(self.office.bookings())

    def test_recorded_words_with_a_failed_publication_can_be_retried(self):
        self.open()
        ticket = self.request["ticket"]
        with patch("microphone.publish", side_effect=ValueError("invalid exchange directory")):
            result = self.invoke(ACTOR, "speak", ticket=ticket, **self.story)
        self.assertIsNotNone(self.worker.mic.answered(ticket))
        self.assertEqual(result["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"],
                         "effect_outcome_unknown")
        self.assertEqual(self.invoke(ACTOR, "speak", ticket=ticket, **self.story)["structuredContent"]["state"],
                         "submitted")

    def test_only_rsvp_appears_on_an_invite(self):
        pages = list(self.worker.mic.pages(self.now))
        self.assertEqual([(r["host"], r["kind"]) for r in pages], [(ACTOR, "invitation")])
        intro = self.invoke(ACTOR, "desk")["structuredContent"]
        self.assertEqual(intro["invitations"][0]["ticket"], self.ticket)
        self.assertIsNone(intro["microphone"])
        self.assertEqual(self.invoke(None, "rsvp", ticket=self.ticket, decision="accept",
                                     reason="yes")["structuredContent"]["status"], "failed_before_effect")
        self.assertTrue(self.invoke("fm-chief", "desk")["isError"])
        self.assertTrue(self.worker.call("live_radio_grid", {})["isError"])
        self.open()
        self.assertEqual([row["kind"] for row in self.worker.mic.pages(self.now)], ["microphone"])

    def test_exactly_one_new_voice_in_the_current_shift(self):
        self.open()
        key = self.request["ticket"]
        self.assertTrue(self.invoke("fm-chief", "speak", ticket=key, **self.story)["isError"])
        self.assertEqual(self.invoke(None, "speak", ticket=key, **self.story)["structuredContent"]["status"],
                         "failed_before_effect")
        for mode in ("live", "rehearsal"):
            self.now = START + 9
            publish(self.folder / "microphone.json", dict(self.request, mode=mode))
            self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        self.now = START + 15
        publish(self.folder / "microphone.json", dict(self.request, mode="live"))
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        publish(self.folder / "microphone.json", self.request)
        for bad in ({"track": "B2"}, {"consent": 1}, {"story": "곡입니다."},
                    {"story": "https://internal.invalid {song}"}, {"listen_for": "듣죠."}):
            self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **{**self.story, **bad})["isError"])
        self.assertIsNone(packet(response_path(self.folder, key)))
        self.assertEqual(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"]["ticket"], key)
        result = self.invoke(ACTOR, "speak", ticket=key, **self.story)
        self.assertFalse(result["isError"])
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.assertIsNone(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"])
        path = response_path(self.folder, key)
        saved = packet(path)
        self.assertEqual(saved["host"], ACTOR)
        line, song = as_heard(self.request, saved["content"])
        self.assertIn("봄의 엔딩", line)
        self.assertIn(self.story["listen_for"], line)
        self.assertEqual(song["id"], "A1")
        path.unlink()
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.assertEqual(packet(path), saved)
        self.now += 1
        self.assertEqual(self.invoke(ACTOR, "speak", ticket=key, **self.story), result)
        other = {"story": "바꿉시다.", "consent": True, "kind": "talk"}
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **other)["isError"])
        self.now = START + SLOT
        path.unlink()
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.assertFalse(path.exists())

    def test_no_old_shift_or_rehearsal_replay(self):
        self.open()
        key = self.request["ticket"]
        self.now = self.request["deadline"]
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.office.revoke(None, self.ticket, self.now)
        self.assertIsNone(self.worker.mic.active(self.now))

    def replace_call(self, **changes):
        current = {**self.request, **changes}
        current.pop("ticket")
        current["ticket"] = identity("live-mic-v1", current)
        publish(self.folder / "microphone.json", current)
        return current

    def restart(self):
        self.db.close()
        self.db = self.enterContext(closing(connect(self.base / "office.db")))
        self.office = Office(self.db, self.folder, self.office.guests)
        self.worker = Worker(self.office, lambda: self.now)

    def test_first_observed_at_deadline_cannot_reopen_after_rollback_or_restart(self):
        self.open()
        key = self.request["ticket"]
        self.now = self.request["deadline"]
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        self.restart()
        self.now -= 20
        self.assertIsNone(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"])
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        self.assertIsNone(self.worker.mic.answered(key))
        self.assertIsNone(packet(response_path(self.folder, key)))

    def test_focus_is_frozen_only_for_the_presenter_and_a_new_request_gets_the_edit(self):
        self.office = Office(self.db, self.folder, {ACTOR: "디제이", "other": "다른 진행자"})
        self.worker = Worker(self.office, lambda: self.now)
        self.open()
        self.office.note(None, START, "처음", self.now)
        other = self.invoke("other", "desk")["structuredContent"]
        self.assertFalse(other["bookings"])
        self.assertIsNone(other["microphone"])
        self.assertTrue(self.invoke("other", "booking", ticket=self.ticket)["isError"])
        self.office.note(None, START, "첫 질문", self.now)
        first = self.invoke(ACTOR, "desk")["structuredContent"]
        self.assertEqual([r["ticket"] for r in first["bookings"]], [self.ticket])
        self.assertEqual(first["microphone"]["focus"], "첫 질문")
        self.office.note(None, START, "다음 질문", self.now)
        self.restart()
        self.assertEqual(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"], first["microphone"])
        new = self.replace_call(issued=self.now)
        assigned = self.invoke(ACTOR, "desk")["structuredContent"]["microphone"]
        self.assertEqual((assigned["ticket"], assigned["focus"]), (new["ticket"], "다음 질문"))
        publish(self.folder / "microphone.json", self.request)
        self.assertIsNone(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"])

    def test_a_missing_question_is_also_frozen(self):
        self.open()
        self.assertIsNone(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"]["focus"])
        self.office.note(None, START, "추가한 주제", self.now)
        self.assertIsNone(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"]["focus"])

    def test_broken_microphone_leaves_invitations_readable_and_deliverable(self):
        publish(self.folder / "microphone.json", {})
        desk = self.invoke(ACTOR, "desk")["structuredContent"]
        self.assertEqual(desk["microphone_status"], "unavailable")
        self.assertEqual(desk["invitations"][0]["ticket"], self.ticket)
        notice, = self.worker.mic.pages(self.now)
        self.assertEqual((notice["kind"], notice["ticket"]), ("invitation", self.ticket))

    def test_retries_use_normalized_speech_and_repair_only_the_current_answer(self):
        self.open()
        key = self.request["ticket"]
        path = response_path(self.folder, key)
        story = dict(self.story, story="  " + self.story["story"] + "  ",
                     listen_for=" " + self.story["listen_for"] + " ")
        receipt = self.invoke(ACTOR, "speak", ticket=key, **story)
        self.assertFalse(receipt["isError"])
        saved = packet(path)
        self.assertEqual(saved["content"], self.story)
        self.assertEqual(self.invoke(ACTOR, "speak", ticket=key, **story), receipt)
        for wrong in ({}, dict(saved, content=dict(self.story, story="다른 내용")), None):
            if wrong is None:
                path.write_text("{")
            else:
                publish(path, wrong)
            self.assertFalse(list(self.worker.mic.pages(self.now)))
            self.assertEqual(packet(path), saved)
        self.now = self.request["deadline"]
        path.unlink()
        for now in (self.now, self.now - 5):
            self.now = now
            replay = self.invoke(ACTOR, "speak", ticket=key, **story)["structuredContent"]
            self.assertEqual((replay["state"], replay["submitted"]), ("recorded", saved["submitted"]))
            self.assertFalse(path.exists())

    def test_expiry_after_validation_or_recording_cannot_publish_late(self):
        self.open()
        key = self.request["ticket"]

        def expire(call, value):
            self.now = call["deadline"]

        with patch("microphone.presentation", expire):
            self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        self.assertIsNone(self.worker.mic.answered(key))
        fresh = self.replace_call(issued=self.now, deadline=self.now + 90)
        key = fresh["ticket"]
        path = response_path(self.folder, key)

        def during_read(file):
            if file == path:
                self.now = fresh["deadline"]
            return packet(file)

        with patch("microphone.packet", during_read):
            result = self.invoke(ACTOR, "speak", ticket=key, **self.story)["structuredContent"]
        self.assertEqual(result["state"], "recorded")
        self.assertFalse(path.exists())

    def test_revoke_after_recording_prevents_forwarding(self):
        self.open()
        key = self.request["ticket"]
        forward = self.worker.mic.forward

        def withdraw(row, now):
            self.office.revoke(ACTOR, self.ticket, now)
            return forward(row, now)

        with patch.object(self.worker.mic, "forward", withdraw):
            result = self.invoke(ACTOR, "speak", ticket=key, **self.story)["structuredContent"]
        self.assertEqual(result["state"], "recorded")
        self.assertFalse(response_path(self.folder, key).exists())
        self.assertFalse(self.invoke(ACTOR, "desk")["structuredContent"]["bookings"])

    def test_song_credits_complete_the_djs_words_without_repeating_the_artist(self):
        for artist in ("Bon Iver", "브로콜리너마저", "Kassia", "A.B"):
            with self.subTest(artist=artist):
                self.request["context"]["songs"][0]["artist"] = artist
                line = f"피아노로 시작하는 곡입니다. {artist}의  {{song}} 함께 들어요."
                form = dict(self.story, story=line)
                words, song = as_heard(self.request, form)
                self.assertEqual(words, f"피아노로 시작하는 곡입니다. {artist}의 엔딩 함께 들어요. "
                                        + form["listen_for"])
                self.assertEqual(song["artist"], artist)
                self.assertEqual(form["story"], line)

    def test_quoted_and_parenthesized_song_credits_are_still_one_credit(self):
        for opening, closing in (("“", "”"), ("(", ")"), ("「", "」"), ("'", "'"), ('"', '"')):
            with self.subTest(opener=opening):
                text = f"말씀드린 {opening}봄의 {{song}}{closing} 함께 들어보세요."
                words, _ = as_heard(self.request, dict(self.story, story=text))
                self.assertEqual(words, text.replace("{song}", "엔딩") + " " + self.story["listen_for"])

    def test_an_apostrophe_in_another_artist_name_is_not_an_opening_quote(self):
        self.request["context"]["songs"][0]["artist"] = "Angelo"
        line = "먼저 D'Angelo의 {song} 해석과 비교해 볼까요?"
        words, _ = as_heard(self.request, dict(self.story, story=line))
        self.assertEqual(words, line.replace("{song}", "Angelo의 엔딩") + " " + self.story["listen_for"])

    def test_only_an_adjacent_full_artist_credit_changes_the_placeholder(self):
        for before in ("새봄의 ", "봄의 목소리가 좋죠. ", "봄과 ", ""):
            with self.subTest(before=before):
                line = before + "{song} 첫 소절을 함께 들어볼까요?"
                words, _ = as_heard(self.request, dict(self.story, story=line))
                self.assertEqual(words, line.replace("{song}", "봄의 엔딩") + " " + self.story["listen_for"])

    def test_validate_spoken_words_after_song_substitution(self):
        self.open()
        story = dict(self.story, story="가" * 360 + " {song}", listen_for="나" * 175)
        self.assertGreater(len(as_heard(self.request, story)[0]), 520)
        bad = dict(self.request["context"]["songs"][0], title="https://example.invalid")
        call = self.replace_call(context={"allow": ["play"], "songs": [bad]})
        with self.assertRaises(ValueError):
            as_heard(call, story)
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=call["ticket"], **story)["isError"])
        self.assertIsNone(self.worker.mic.answered(call["ticket"]))

    def test_request_id_remains_recoverable_across_the_hour(self):
        offer = {"host": ACTOR, "indexes": [1], "request": "late-retry"}
        receipt = self.invoke(None, "invite", **offer)["structuredContent"]["result"]
        self.now += SLOT
        retry = self.invoke(None, "invite", **offer)["structuredContent"]["result"]
        self.assertEqual(retry, receipt)
        self.assertEqual(self.invoke("fm-calendar", "booking", request="late-retry")["structuredContent"], receipt)
        self.assertTrue(self.invoke(ACTOR, "booking", request="late-retry")["isError"])

    def test_inviting_a_panelist_does_not_overwrite_the_operator_setup(self):
        config = self.base / ".masc/config"
        config.mkdir(parents=True)
        args = [sys.executable, "-B", str(ROOT / "scripts/install-live-radio.py"), "--base-path", str(self.base),
                "--masc-port", "8935", "--exchange", str(self.folder)]
        subprocess.run(args + ["--write"], check=True, capture_output=True)
        files = [config / kind / "radio-live.toml" for kind in ("lane-addons", "patches")]
        before = [p.read_bytes() for p in files]
        hook_root = self.base / ".masc/secrets/lane-webhooks/radio-live"
        primary = (hook_root / "live-desk-radio-dj/signing").stat()
        panel = self.base / "panel.toml"
        panel.write_text('outlet="https://radio.example.org"\n[peers.guest]\ncredit="패널"\nindexes=[0]\n')
        revision = args + ["--peers", str(panel)]
        self.assertNotEqual(subprocess.run(revision + ["--write"], capture_output=True).returncode, 0)
        for _ in range(2):
            result = subprocess.run(revision + ["--provision-only"], check=True, capture_output=True)
            self.assertFalse(result.stdout)
        self.assertEqual([p.read_bytes() for p in files], before)
        self.assertEqual((hook_root / "live-desk-radio-dj/signing").stat().st_ino, primary.st_ino)
        self.assertTrue((hook_root / "peer-guest/signing").is_file())
        self.assertTrue((hook_root / "agreements-radio-dj/signing").is_file())

    def test_storage_volume_redirect_is_shared_by_installer_and_desk_only_at_root(self):
        storage = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        storage.chmod(0o755)
        config = storage / "config"
        config.mkdir()
        (self.base / ".masc").symlink_to(storage, target_is_directory=True)

        def install(*flags, check=True):
            args = [sys.executable, "-B", str(ROOT / "scripts/install-live-radio.py"), "--base-path", str(self.base),
                    "--masc-port", "8935", "--exchange", str(self.folder), *flags]
            return subprocess.run(args, env={"PATH": os.defpath, "HOME": str(self.base)}, umask=0o022,
                                  capture_output=True, text=True, check=check)

        preview = install()
        install("--write")
        files = [config / kind / "radio-live.toml" for kind in ("lane-addons", "patches")]
        before = [path.read_text() for path in files]
        manifest = Path(tomllib.loads(before[0])["manifest_path"])
        self.assertTrue(manifest.is_relative_to(storage / "packages"))
        self.assertIn(str(manifest), preview.stdout)
        hooks = storage / "secrets/lane-webhooks/radio-live"
        primary = hooks / "live-desk-radio-dj/signing"
        original = primary.stat()
        panel = self.base / "panel.toml"
        panel.write_text('outlet="radio.example.org"\n[peers.guest]\ncredit="패널"\nindexes=[0]\n')
        install("--peers", str(panel), "--provision-only")
        self.assertTrue((hooks / "peer-guest/signing").is_file())
        self.assertEqual(primary.stat().st_ino, original.st_ino)
        self.assertEqual([path.read_text() for path in files], before)

        async def desk():
            state = self.base / "fresh"
            state.mkdir()
            args = SimpleNamespace(base_path=self.base, masc_port=8935, state_dir=state,
                                   exchange=self.base / "fresh-exchange", max_reply_bytes=524288)
            with (patch.object(asyncio.get_running_loop(), "add_signal_handler"),
                  patch("worker.page") as page, patch("worker.requests")):
                await serve(args)
                self.assertEqual(page.call_args.args[1], storage)

        asyncio.run(desk())
        # A matching owner does not authorize a second redirect under .masc.
        external = self.base / "other"
        external.mkdir()
        (storage / "secrets").rename(storage / "saved")
        (storage / "secrets").symlink_to(external, target_is_directory=True)
        for flag in ("--write", "--provision-only"):
            self.assertNotEqual(install(flag, check=False).returncode, 0)
        self.assertFalse(list(external.iterdir()))
        self.assertEqual([path.read_text() for path in files], before)
        storage.chmod(0o775)
        self.assertNotEqual(install(check=False).returncode, 0)

    def test_install_without_importing_the_parent_repo(self):
        (self.base / ".masc/config").mkdir(parents=True)
        install = runpy.run_path(str(ROOT / "scripts/install-live-radio.py"))
        result = install["prepare"](self.base, 8935, self.folder)
        self.assertEqual(result, install["prepare"](self.base, 8935, self.folder))
        guests, declaration, patch = result
        self.assertEqual(list(guests), [ACTOR])
        self.assertEqual([c["to"] for c in tomllib.loads(patch)["cables"]], ["keeper:radio-dj.in.inbox"])
        manifest = Path(tomllib.loads(declaration)["manifest_path"])
        config = tomllib.loads(manifest.read_text())
        exposed = set(config["world"]["tools"]["export"])
        self.assertEqual(exposed, {t["name"] for t in Worker.tools if not t["name"].startswith("lane_")})
        state = self.base / "fresh"
        state.mkdir()
        argv = [a.replace("{state_dir}", str(state)).replace("{max_reply_bytes}", "524288")
                for a in config["command"]]
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
            "name": "lane_operator", "arguments": {"tool": "live_radio_grid", "arguments": {}}}}
        result = subprocess.run(argv, cwd=manifest.parent, input=json.dumps(request)+"\n",
                                capture_output=True, text=True, timeout=8, check=True)
        body = json.loads(result.stdout)["result"]["structuredContent"]
        self.assertEqual(body["status"], "confirmed")
        self.assertEqual(len(body["result"]["rows"]), 12)


if __name__ == "__main__":
    unittest.main()
