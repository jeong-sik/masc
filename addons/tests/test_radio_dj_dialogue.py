"""Exercise staged and listener-driven conversations through the Radio DJ worker."""

from contextlib import closing
import json
import sqlite3
import sys

if __package__:
    from .test_radio_dj import KEEPER, MAC_PLAYER_WRAPPER, RadioWorkerCase
else:
    from test_radio_dj import KEEPER, MAC_PLAYER_WRAPPER, RadioWorkerCase


class RadioDialogueTest(RadioWorkerCase):
    def studio(self, *, patchbay=False, critic=True, keeper=KEEPER):
        self.close()
        key = self.root / "test-key"
        key.write_text("fixture")
        key.chmod(0o600)
        panel = self.root / "panel.toml"
        panel.write_text('[voices]\npianist="keys-voice"\n' + ('critic="critic-voice"\n' if critic else ''))
        options = ("--elevenlabs-key-file", str(key), "--elevenlabs-voice-id", "host",
                   "--panel-voices", str(panel))
        self.launch(options + (("--patchbay",) if patchbay else ()), keeper=keeper)

    def draft(self, request="show"):
        plan = self.plan(request, with_closing=False)
        plan["tracks"] = plan["tracks"][:1]
        self.call("radio_panel_plan", {"request_id": request, "plan": {
            "title": plan["title"], "guests": ["critic", "pianist"], "tracks": plan["tracks"]}})
        return plan

    @staticmethod
    def ask(operation, speaker, question, after=None, request="show", message=None):
        ask = {"operation_id": operation, "speaker": speaker, "question": question}
        if after is not None:
            ask["after_operation_id"] = after
        place = {"track_index": 0} if message is None else {"message_id": message}
        return {"request_id": request, **place, "ask": ask}

    @staticmethod
    def reply(operation, words):
        return {"operation_id": operation, "reply": {"text": words, "message_id": operation + "-reply"}}

    def test_three_turns_survive_restart_and_replay_exactly_once(self):
        self.studio(patchbay=True)
        plan = self.draft()
        first = self.ask("first", "critic", "Which instrument?")
        waiting = self.call("radio_dialogue", first)
        self.assertEqual(waiting["state"], "awaiting_reply")
        self.assertEqual(self.call("radio_dialogue", first), waiting)
        second = self.ask("second", "critic", "Bass before what?", "first")
        self.call("radio_dialogue", second, error="panel_replies_pending")
        self.call("radio_dialogue", self.reply("first", "Bass."))
        self.studio(patchbay=True)
        resumed = self.call("radio_dialogue", {"request_id": "show", "track_index": 0})
        self.assertEqual(resumed["reply"], self.reply("first", "Bass.")["reply"])
        self.call("radio_dialogue", second)
        self.assertEqual(self.call("radio_dialogue", {"operation_id": "first"})["next_operation_id"], "second")
        self.call("radio_dialogue", self.reply("second", "Piano."))
        self.call("radio_dialogue", self.ask("third", "pianist", "Do you agree?", "second"))
        track = plan["tracks"][0]
        track["dialogue"] = {"last_operation_id": "third", "host_reply": "Let's listen."}
        self.call("radio_start", plan, error="panel_replies_pending")
        self.call("radio_dialogue", self.reply("third", "Only on Tuesdays."))
        prepared = self.call("radio_start", plan)
        self.assertEqual((prepared["phase"], prepared["segments_total"]), ("prepared", 9))
        self.call("radio_dialogue", self.ask("extra", "critic", "More?", "third"), error="panel_not_preparing")
        self.assertEqual(self.events(), [])
        self.studio(patchbay=True)
        self.patchbay_act(prepared["program_id"])
        finished = self.wait_for(lambda s: s["phase"] == "completed")
        self.assertEqual((finished["played"], finished["skipped"]), (9, 0))
        expected = ["hello", "Which instrument?", "critic-voice: Bass.", "Bass before what?",
                    "critic-voice: Piano.", "Do you agree?", "keys-voice: Only on Tuesdays.", "Let's listen.", "one"]
        self.assertEqual(self.events(), [f"{boundary} {line}" for line in expected for boundary in ("begin", "end")])
        result = self.patchbay_act(prepared["program_id"], attempt="again")["result"]
        self.assertEqual(result["phase"], "completed")
        track["dialogue"]["host_reply"] = "changed"
        self.call("radio_start", plan, error="request_conflict")

    def test_rejects_swapped_stale_or_conflicting_turns_and_mixed_invites(self):
        self.studio()
        plan = self.draft()
        self.draft("other")
        first = self.ask("op", "critic", "First?")
        self.call("radio_dialogue", first, keeper="other", error="forbidden")
        self.call("radio_dialogue", {**first, "track_index": 1}, error="invalid_request")
        self.call("radio_dialogue", self.ask("na", "other", "No voice?"), error="panel_voice_missing")
        self.call("radio_dialogue", first)
        self.call("radio_dialogue", {**first, "request_id": "other"}, error="panel_invite_conflict")
        self.call("radio_panel_plan", {"request_id": "other", "invite": {"speaker": "critic", "operation_id": "op"}},
                  error="panel_invite_conflict")
        self.call("radio_panel_plan", {"request_id": "other", "invite": {"speaker": "critic", "operation_id": "old"}})
        self.call("radio_dialogue", self.ask("old", "critic", "Already used?", request="other"),
                  error="panel_invite_conflict")
        reply = self.reply("op", "This.")
        saved = self.call("radio_dialogue", reply)
        self.assertEqual(self.call("radio_dialogue", reply), saved)
        self.call("radio_dialogue", self.reply("op", "Edited"), error="answer_conflict")
        self.call("radio_dialogue", self.ask("op2", "critic", "Again?"), error="dialogue_changed")
        self.call("radio_dialogue", self.ask("op2", "critic", "Why?", "op"))
        self.call("radio_dialogue", {**reply, "operation_id": "op2"}, error="answer_conflict")
        self.call("radio_dialogue", self.reply("op2", "That."))
        self.call("radio_dialogue", self.ask("op3", "pianist", "And you?", "op"), error="dialogue_changed")
        self.call("radio_dialogue", self.ask("op3", "pianist", "And you?", "op2"))
        self.call("radio_dialogue", {"operation_id": "op3", "unavailable": True})
        self.call("radio_dialogue", self.reply("op3", "Late"), error="answer_conflict")
        plan["unavailable_guests"] = ["pianist"]
        self.call("radio_start", plan, error="panel_replies_pending")
        plan["tracks"][0]["dialogue"] = {"last_operation_id": "op", "host_reply": "Thanks."}
        self.call("radio_start", plan, error="dialogue_changed")
        plan["tracks"][0]["dialogue"]["last_operation_id"] = "op3"
        self.call("radio_start", {**plan, "request_id": "other"}, error="dialogue_changed")
        self.call("radio_start", plan)
        self.wait_for(lambda s: s["phase"] == "completed")
        self.assertNotIn("begin And you?", self.events())
        self.assertIn("begin Thanks.", self.events())

    def test_new_dj_cannot_drop_a_saved_reply_when_preparing_the_show(self):
        self.studio(patchbay=True)
        plan = self.draft()
        self.call("radio_dialogue", self.ask("first", "critic", "What?"))
        saved = self.call("radio_dialogue", self.reply("first", "Bass."))
        self.studio(patchbay=True, keeper="other")
        self.assertEqual(self.call("radio_dialogue", {"operation_id": "first"}, keeper="other"),
                         {"state": "not_found"})
        omitted = {**plan, "unavailable_guests": ["critic", "pianist"]}
        self.call("radio_start", omitted, keeper="other", error="dialogue_changed")
        self.operator("radio_start", omitted, failure="dialogue_changed")
        self.assertEqual(self.events(), [])
        self.studio(patchbay=True)
        self.assertEqual(self.call("radio_dialogue", {"operation_id": "first"}), saved)
        plan["tracks"][0]["dialogue"] = {"last_operation_id": "first", "host_reply": "Thanks."}
        plan["unavailable_guests"] = ["pianist"]
        prepared = self.call("radio_start", plan)
        self.patchbay_act(prepared["program_id"])
        self.wait_for(lambda s: s["phase"] == "completed")
        self.assertEqual(self.events().count("begin critic-voice: Bass."), 1)

    def test_completed_dialogue_returns_its_receipt_after_a_dj_change(self):
        self.studio(patchbay=True)
        plan = self.draft()
        self.call("radio_dialogue", self.ask("first", "critic", "What?"))
        self.call("radio_dialogue", self.reply("first", "Bass."))
        plan["tracks"][0]["dialogue"] = {"last_operation_id": "first", "host_reply": "Thanks."}
        plan["unavailable_guests"] = ["pianist"]
        program = self.call("radio_start", plan)["program_id"]
        self.studio(patchbay=True, keeper="other")
        refused = self.patchbay_act(program)
        self.assertEqual((refused["status"], refused["result"]["code"]),
                         ("failed_before_effect", "dialogue_changed"))
        self.assertFalse(self.events())
        self.studio(patchbay=True)
        self.patchbay_act(program, attempt="original")
        self.wait_for(lambda s: s["phase"] == "completed")
        events = self.events()
        self.studio(patchbay=True, keeper="other")
        retry = self.patchbay_act(program, attempt="retry")
        self.assertEqual(retry["status"], "confirmed")
        self.assertEqual(retry["result"]["phase"], "completed")
        self.assertEqual(self.events(), events)

    def test_new_dj_cannot_replace_a_pending_dialogue_but_can_use_an_untouched_draft(self):
        self.studio(patchbay=True)
        self.draft()
        untouched = self.draft("untouched")
        self.call("radio_dialogue", self.ask("first", "critic", "What?"))
        self.studio(patchbay=True, keeper="other")
        self.call("radio_dialogue", self.ask("replace", "critic", "Why?"), keeper="other",
                  error="dialogue_changed")
        self.call("radio_panel_plan", {"request_id": "show", "invite": {
            "speaker": "critic", "operation_id": "other-comment"}}, keeper="other", error="dialogue_changed")
        untouched["unavailable_guests"] = ["critic", "pianist"]
        self.assertEqual(self.call("radio_start", untouched, keeper="other")["phase"], "prepared")
        self.studio(patchbay=True)
        self.assertEqual(self.call("radio_dialogue", self.reply("first", "Bass."))["state"], "answered")
        self.assertEqual(self.call("radio_panel_plan", {"request_id": "show"})["invites"], [])

    def test_play_program_refuses_before_effect_when_receipts_unavailable(self):
        self.studio(patchbay=True)
        plan = self.draft()
        plan["unavailable_guests"] = ["critic", "pianist"]
        program = self.call("radio_start", plan)["program_id"]
        with closing(sqlite3.connect(self.root / "radio.sqlite3")) as db:
            db.execute("ALTER TABLE shows RENAME TO inaccessible")
        self.call("radio_status", error="receipt_unavailable")
        refused = self.patchbay_act(program)
        self.assertEqual((refused["status"], refused["result"]["code"]),
                         ("failed_before_effect", "receipt_unavailable"))
        self.assertFalse(self.events())

    def test_saved_turns_and_receipts_outlive_voice_changes(self):
        self.studio(patchbay=True)
        plan = self.draft()
        solo = self.draft("solo")
        self.call("radio_dialogue", self.ask("played", "critic", "What?"))
        self.call("radio_dialogue", self.ask("unanswered", "critic", "Why?", request="solo"))
        self.studio(patchbay=True, critic=False)
        self.call("radio_dialogue", {"operation_id": "unanswered", "unavailable": True})
        solo["unavailable_guests"] = ["critic", "pianist"]
        self.assertEqual(self.call("radio_start", solo)["phase"], "prepared")
        self.call("radio_dialogue", self.reply("played", "Bass."))
        self.call("radio_dialogue", self.ask("new", "critic", "Why?", "played"), error="panel_voice_missing")
        plan["unavailable_guests"] = ["pianist"]
        plan["tracks"][0]["dialogue"] = {"last_operation_id": "played", "host_reply": "I hear it."}
        self.call("radio_start", plan, error="panel_voice_missing")
        self.studio(patchbay=True)
        saved = self.call("radio_start", plan)
        self.studio(patchbay=True, critic=False)
        self.assertEqual(self.call("radio_start", plan)["program_id"], saved["program_id"])
        self.assertFalse(self.events())
        self.studio(patchbay=True)
        self.patchbay_act(saved["program_id"])
        self.wait_for(lambda s: s["phase"] == "completed")
        self.studio(patchbay=True, critic=False)
        self.assertEqual(self.call("radio_start", plan)["phase"], "completed")
        plan["tracks"][0]["intro"] = "Changed"
        self.call("radio_start", plan, error="request_conflict")

    def test_same_guest_message_cannot_play_twice_through_panel_and_dialogue(self):
        self.studio()
        plan = self.draft()
        self.call("radio_dialogue", self.ask("turn", "critic", "What?"))
        reply = self.reply("turn", "Bass.")
        self.call("radio_dialogue", reply)
        invite = {"operation_id": "legacy", "speaker": "critic"}
        self.call("radio_panel_plan", {"request_id": "show", "invite": invite})
        plan["unavailable_guests"] = ["pianist"]
        plan["tracks"][0]["dialogue"] = {"last_operation_id": "turn", "host_reply": "Thanks."}
        panel = [{**invite, **reply["reply"]}]
        self.call("radio_start", {**plan, "closing_panel": panel}, error="answer_conflict")
        plan["tracks"][0]["panel"] = panel
        self.call("radio_start", plan, error="answer_conflict")
        panel[0].update(message_id="other", text="Intro.")
        self.call("radio_start", {**plan, "closing_panel": panel}, error="answer_conflict")
        self.assertFalse(self.events())
        self.call("radio_start", plan)
        self.assertEqual(self.wait_for(lambda s: s["phase"] == "completed")["played"], 6)

    def test_broadcast_only_the_reviewed_guest_paragraph_and_resume_with_it(self):
        self.studio()
        plan = self.draft()
        # A one-off comment came back with production notes. Ask a fresh
        # question on this track without replacing the original invitation.
        invite = {"speaker": "critic", "operation_id": "comment"}
        self.call("radio_panel_plan", {"request_id": "show", "invite": invite})
        self.call("radio_panel_plan", {"request_id": "show", "invite": {**invite, "operation_id": "one"}},
                  error="panel_invite_conflict")
        self.call("radio_dialogue", self.ask("one", "critic", "Before the chorus?"))
        speech = "Listen to the bass."
        raw = "For the producer only.\r\n \r\n" + speech + "\r\n\r\nPrivate note."
        reply = self.reply("one", raw)
        self.call("radio_dialogue", reply, error="speech_review_required")
        self.assertEqual(self.call("radio_dialogue", {"operation_id": "one"})["state"], "awaiting_reply")
        for changed in ("the bass", "Listen to the drum."):
            self.operator("radio_dialogue", self.reply_with_speech(reply, changed), failure="invalid_request")
        selected = self.reply_with_speech(reply, speech)
        saved = self.call("radio_dialogue", selected)
        self.assertEqual(saved["reply"], self.reply("one", speech)["reply"])
        self.studio()
        self.assertEqual(self.call("radio_dialogue", selected), saved)
        self.assertEqual(self.call("radio_dialogue", {"operation_id": "one"}), saved)
        self.call("radio_dialogue", self.reply_with_speech(reply, raw), error="answer_conflict")
        plan["tracks"][0]["dialogue"] = {"last_operation_id": "one", "host_reply": "Let's try it."}
        plan["unavailable_guests"] = ["pianist"]
        self.call("radio_start", plan)
        self.wait_for(lambda s: s["phase"] == "completed")
        self.assertEqual([line for line in self.events() if "critic-voice" in line],
                         ["begin critic-voice: " + speech, "end critic-voice: " + speech])

    @staticmethod
    def reply_with_speech(response, speech):
        return {**response, "reply": {**response["reply"], "spoken": speech}}

    def test_multiple_intentional_paragraphs_need_explicit_confirmation(self):
        self.studio()
        self.draft()
        self.call("radio_dialogue", self.ask("one", "critic", "Two ideas?"))
        words = "First line.\r\nNext line.\r\n\r\nSecond paragraph."
        reply = self.reply("one", words)
        saved = self.call("radio_dialogue", self.reply_with_speech(reply, words))
        self.assertEqual(saved["reply"], reply["reply"])
        self.assertEqual(self.call("radio_dialogue", reply), saved)
        self.call("radio_dialogue", self.ask("two", "pianist", "Which one?", "one"))
        chosen = words.split("\r\n\r\n")[0]
        second = self.reply_with_speech(self.reply("two", words), chosen)
        self.assertEqual(self.call("radio_dialogue", second)["reply"]["text"], chosen)

    def test_unrepresentable_index_and_oversize_answer_do_not_lose_a_turn(self):
        self.studio()
        self.draft()
        question = self.ask("one", "critic", "Q" * 17000)
        for index in (True, -1, 1 << 63):
            self.call("radio_dialogue", {**question, "track_index": index}, error="invalid_request")
            self.operator("radio_dialogue", {"request_id": "show", "track_index": index}, failure="invalid_request")
        self.call("radio_dialogue", self.ask("big", "critic", "듣기" * 6000), error="invalid_request")
        pending = self.call("radio_dialogue", question)
        self.operator("radio_dialogue", self.reply("one", "a" * 17000), failure="invalid_request")
        self.call("radio_dialogue", self.reply("one", '"' * 7000), error="invalid_request")
        self.studio()
        self.assertEqual(self.operator("radio_dialogue", {"operation_id": "one"}), pending)
        self.call("radio_dialogue", {"operation_id": "one", "unavailable": True})

    def test_follow_up_must_leave_previous_turn_readable_through_both_ports(self):
        self.studio()
        self.draft()
        self.call("radio_dialogue", self.ask("first", "critic", "What?"))
        self.call("radio_dialogue", self.reply("first", "A"))
        # Measure the operator projection, including its escaped copy of the text.
        result = self.rpc("tools/call", name="lane_operator", arguments={
            "tool": "radio_dialogue", "arguments": {"operation_id": "first"}})
        frame = {"jsonrpc": "2.0", "id": -sys.maxsize - 1, "result": result}
        room = 65536 - len((json.dumps(frame) + "\n").encode())
        self.call("radio_dialogue", self.ask("other", "critic", "What?", "first"))
        # The reference to first takes space too. Leave room for a short
        # successor but not a full-length one.
        saved = self.call("radio_dialogue", self.reply("other", "A" * (room // 2 - 100)))
        long_id = "z" * 128
        self.call("radio_dialogue", self.ask(long_id, "critic", "More?", "other"), error="invalid_request")
        self.assertEqual(self.call("radio_dialogue", {"operation_id": long_id})["state"], "not_found")
        self.assertEqual(self.operator("radio_dialogue", {"operation_id": "other"}), saved)
        self.call("radio_dialogue", self.ask("ok", "critic", "More?", "other"))
        self.assertEqual(self.operator("radio_dialogue", {"operation_id": "other"})["next_operation_id"], "ok")

    def host_with_prefetch(self):
        self.close()
        voices = self.root / "keepers.toml"
        voices.write_text('keepers = ["critic"]')
        renderer = self.root / "renderer"
        renderer.write_text(f"#!{sys.executable}\n" + """
import sys
agent = sys.argv[sys.argv.index("--agent") + 1]
sys.stdout.write(agent + "/" + sys.stdin.read())
""")
        renderer.chmod(0o700)
        player = self.root / "afplay"
        player.write_text(f"#!{sys.executable}\n" + """
import sys, time
from pathlib import Path
root = Path(__file__).parent
path = Path(sys.argv[1])
line = path.name if path.suffix == ".wav" else path.read_text()
with (root / "audio-events").open("a") as log:
    print(line, file=log)
if line in ["one.wav", "test-dj/summary"]:
    while not (root / ("done-song" if line == "one.wav" else "done-summary")).exists():
        time.sleep(.01)
""")
        player.chmod(0o700)
        self.launch(("--prefetch-speech", "--runtime-tts", str(renderer), "--runtime-base-path", str(self.root),
                     "--panel-voices", str(voices)), wrapper=MAC_PLAYER_WRAPPER)

    def test_listener_cannot_repeat_a_guest_message_reserved_for_the_closing(self):
        self.host_with_prefetch()
        plan = self.plan()
        invite = {"speaker": "critic", "operation_id": "closing"}
        self.call("radio_panel_plan", {"request_id": "show", "plan": {
            **{k: plan[k] for k in ("title", "tracks", "closing")}, "guests": ["critic"]}})
        self.call("radio_panel_plan", {"request_id": "show", "invite": invite})
        closing = {"text": "Until next time.", "message_id": "closing-reply"}
        self.call("radio_start", {**plan, "closing_panel": [{**invite, **closing}]})
        self.wait_for(lambda _: "one.wav" in self.events())
        self.operator("media_message", {"request_id": "show", "message": {
            "kind": "question", "text": "Bass?", "message_id": "q"}})
        self.call("radio_dialogue", self.ask("turn", "critic", "What about bass?", message="q"))
        self.call("radio_dialogue", {"operation_id": "turn", "reply": closing}, error="answer_conflict")
        self.assertEqual(self.call("radio_dialogue", {"operation_id": "turn"})["state"], "awaiting_reply")
        self.call("radio_dialogue", self.reply("turn", "A great sound."))
        self.call("radio_reply", {"request_id": "show", "message_id": "q", "answer": "Thanks.",
                                  "delivery": "on_air", "last_operation_id": "turn"})
        (self.root / "done-song").touch()
        self.wait_for(lambda s: s["phase"] == "completed")
        self.assertEqual([event for event in self.events() if event.startswith("critic/")],
                         ["critic/A great sound.", "critic/Until next time."])

    def test_listener_conversation_after_song_finishes_only_after_host_wrap(self):
        self.host_with_prefetch()
        self.call("radio_start", self.plan(with_closing=False))
        self.wait_for(lambda _: "one.wav" in self.events())
        for mid in ("q1", "q2"):
            self.operator("media_message", {"request_id": "show", "message": {
                "kind": "question", "text": "private original", "message_id": mid}})
        self.call("radio_dialogue", self.ask("turn", "critic", "Public topic?", message="q1"))
        self.call("radio_dialogue", self.reply("turn", "Answer"))
        key = {"request_id": "show", "message_id": "q1"}
        reply = {**key, "answer": "summary", "delivery": "on_air", "last_operation_id": "turn"}
        self.call("radio_reply", {**reply, "message_id": "q2"}, error="dialogue_changed")
        self.call("radio_reply", {**reply, "delivery": "screen"}, error="invalid_request")
        self.assertEqual(self.call("radio_reply", reply)["state"], "queued")
        self.assertEqual(self.call("radio_reply", reply)["state"], "queued")
        self.call("radio_reply", {**key, "answer": "summary", "delivery": "on_air"}, error="answer_conflict")
        self.call("radio_reply", {"request_id": "show", "message_id": "q2", "answer": "more", "delivery": "on_air"})
        self.assertEqual(self.events(), ["test-dj/hello", "one.wav"])
        (self.root / "done-song").touch()
        self.wait_for(lambda _: "test-dj/summary" in self.events())
        self.assertEqual(self.call("radio_inbox", key)["item"]["state"], "queued")
        self.assertEqual(self.operator("media_playbar", {})["current"]["kind"], "answer")
        (self.root / "done-summary").touch()
        done = self.wait_for(lambda s: s["phase"] == "completed")
        self.assertEqual((done["played"], done["segments_total"]), (8, 8))
        self.assertEqual(self.call("radio_inbox", key)["item"]["state"], "spoken")
        self.assertEqual(self.events(), ["test-dj/hello", "one.wav", "test-dj/Public topic?", "critic/Answer",
                                         "test-dj/summary", "test-dj/more", "test-dj/next", "two.wav"])
        observation = self.rpc("tools/call", name="lane_observe", arguments={"binding": {"sources": []}, "sources": []})
        for words in ("Public topic?", "private original", "summary", "critic", "turn"):
            self.assertNotIn(words, json.dumps(observation, ensure_ascii=False))
