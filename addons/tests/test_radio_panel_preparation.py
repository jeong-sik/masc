"""A guest prepares an answer before the question airs: inbox, private history, forks."""

from __future__ import annotations

import asyncio
import json
from unittest.mock import patch

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from air import AirEngine, LocalPlayback, THREAD_HISTORY_TURNS
from models import (
    ControlCommand,
    LiveConfig,
    ReplyDecision,
    SegmentStatus,
    SignalKind,
)
import radio_mcp
from protocol import webhook_event_id
from search import TrackSearcher
from store import RadioStore
from voice import VoiceSynthesizer
from panel_inbox import inbox_payload
from worker import RadioWorker


class PanelPreparation(BroadcastCase):
    async def test_discussion_read_rechecks_the_private_guest_route_without_losing_the_invitation(self):
        async def read(actor):
            reply = await self._call_keeper(actor, "radio_status", {"channel": "main", "discussion": True})
            return reply["structuredContent"]["channel"]

        self.now = _kst_ts(15, 15)
        self.air.prepare_panel = True
        self.air.wired_outputs.remove("panel-host-b")
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        ch = await read("host-a")
        self.assertEqual({p["handle"] for p in ch["available_panelists"]}, {"host-b", "guest-c"})
        self.assertEqual([p["handle"] for p in ch["preparable_panelists"]], ["guest-c"])
        self.assertFalse((await read("host-b"))["preparable_panelists"])
        turn = await self.air.speak(actor="host-a", text="어디서 들으셨어요?", consent=True, ask_guest="guest-c")
        invitation, = (await read("host-a"))["preparing_panel_asks"]
        self.assertTrue(invitation["can_prepare"])
        self.air.wired_outputs.remove("panel-guest-c")
        ch = await read("host-a")
        self.assertFalse(ch["preparable_panelists"])
        self.assertEqual(ch["preparing_panel_asks"], [{**invitation, "can_prepare": False}])
        self.assertFalse(inbox_payload(self.worker.air, "guest-c", "main", True)["questions"])
        reply = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": invitation["ask_id"], "consent": True, "decision": "accept", "text": "학교에서요."})
        self.assertTrue(reply["isError"])
        await self.finish_current()
        self.assertEqual((await self._panel_inbox_entry(turn))["ask_id"], invitation["ask_id"])

    async def test_discussion_lists_each_queued_invitation_on_its_page_after_restart(self):
        self.now = _kst_ts(15, 12)
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        ask_ids = []
        for index in range(21):
            self.now += 0.1
            response = await self._call_keeper("host-a", "radio_speak", {
                "channel": "main", "text": f"Question {index + 1}", "consent": True,
                "ask_guest": "host-b" if index == 20 else "guest-c",
            })
            self.assertFalse(response["isError"], response)
            ask_ids.append(response["structuredContent"]["panel_ask"]["ask_id"])
        wires = self.air.wired_outputs - {"panel-host-b"}
        await self.air.shutdown()
        self.store.close()
        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now,
                             local_playback=LocalPlayback(enabled=False), prepare_panel=True, wired_outputs=wires)
        self.search = TrackSearcher(self.store, allow_youtube=False)
        self.worker = RadioWorker(self.store, self.config, self.search, self.air)
        self.air.reconcile_on_boot(self.now)
        ids, revisions = [], set()
        for offset in (0, 10, 20):
            page = await self._call_keeper("host-a", "radio_status", {
                "channel": "main", "discussion": True, "queue_offset": offset,
            })
            self.assertFalse(page["isError"], page)
            revisions.add(page["structuredContent"]["queue_revision"])
            channel = page["structuredContent"]["channel"]
            asks = channel["preparing_panel_asks"]
            ids.extend(ask["ask_id"] for ask in asks)
        self.assertEqual(len(revisions), 1)
        self.assertEqual(ids, ask_ids)
        self.assertEqual((asks[0]["guest"], asks[0]["can_prepare"]), ("host-b", False))

    async def test_discussion_read_keeps_preparation_private_and_plays_followups_in_order(self):
        async def status(actor="host-a"):
            response = await self._call_keeper(actor, "radio_status", {"channel": "main", "discussion": True})
            self.assertFalse(response["isError"], response)
            return response["structuredContent"]

        turn = await self._question_during_music()
        thread = turn["panel_ask"]["thread_id"]
        expected = []
        cases = [
            ("베이스가 먼저 들렸어요.", "첫 음부터요? 전 피아노부터 들었는데요."),
            ("첫 음은 피아노죠. 몸이 먼저 움직인 건 베이스예요.", "그럼 베이스를 빼면 박자를 놓칠까요?"),
            ("손뼉을 쳐도 박자는 남죠. 무릎이 먼저 멈추겠네요.", "손이랑 무릎이 따로 놀면 어느 쪽을 믿으세요?"),
            ("옆자리 사람이 쳐다보면 둘 다 멈추려고요.", None),
        ]
        for words, followup in cases:
            expected.append(turn["voice_segment"]["id"])
            before = await status()
            ask, = before["channel"]["preparing_panel_asks"]
            self.assertEqual((ask["thread_id"], ask["ask_id"]), (thread, turn["panel_ask"]["ask_id"]))
            self.assertFalse(before["channel"]["open_panel_asks"])
            self.assertFalse((await status("host-b"))["channel"]["preparing_panel_asks"])
            reply = await self._call_keeper(ask["guest"], "radio_panel_reply", {
                "ask_id": ask["ask_id"], "decision": "accept", "consent": True, "text": words,
            })
            self.assertFalse(reply["isError"], reply)
            expected.append(reply["structuredContent"]["segment"]["id"])
            data = await status()
            self.assertEqual(data["queue_revision"], (await self._call_keeper(
                "host-a", "radio_status", {"channel": "main"}))["structuredContent"]["queue_revision"])
            ch = data["channel"]
            self.assertFalse(ch["preparing_panel_asks"])
            self.assertEqual(ch["queued"][-1]["text"], words)
            self.assertIsNone(ch["panel_opening"])
            self.assertFalse(ch["panel_thread"])
            self.assertNotIn(words, json.dumps(await status("host-b"), ensure_ascii=False))
            if followup:
                turn = await self._prepared_followup(turn, question=followup)
        close = await self.air.speak(actor="host-a", text="제 무릎은 벌써 멈췄습니다.", consent=True,
                                     thread_id=thread)
        expected.append(close["voice_segment"]["id"])
        self.assertEqual(self.store.current_segment("main")["kind"], "track")
        for segment_id in expected:
            self.assertEqual((await self.finish_current())["id"], segment_id)
        aired = (await status())["channel"]
        self.assertEqual(aired["panel_opening"]["answer"], cases[0][0])
        self.assertEqual(aired["panel_recap"]["last_exchange"]["answer"], cases[-1][0])
        self.assertFalse(aired["prepared_panel_decisions"])

    async def test_prepared_guest_has_one_private_cue_and_the_question_still_airs_first(self):
        turn = await self._question_during_music()
        aid = turn["panel_ask"]["ask_id"]
        ask = self.store.get_panel_ask(aid)
        self.now += 170
        self.assertFalse(self.air.question_live(ask, self.now))
        self.assertTrue(self.air.question_preparing(ask, self.now))
        self.assertFalse(inbox_payload(self.worker.air, None, "main", True)["questions"])
        self.assertFalse(inbox_payload(self.worker.air, "host-b", "main", True)["questions"])
        guest, = inbox_payload(self.worker.air, "guest-c", "main", True)["questions"]
        self.assertEqual((guest["phase"], guest["ask_id"]), ("preparing", aid))
        self.assertFalse(inbox_payload(self.worker.air, "host-a", "main", True)["questions"])
        sig, = [s for s in self.store.due_signals(self.now, prepare_panel=True) if s["kind"] == SignalKind.PANEL_ASK]
        payload = json.loads(sig["payload_json"])
        self.assertTrue(self.air.signal_current(sig, payload, self.now))
        self.assertNotIn(ask["prompt"], sig["payload_json"])
        self.assertEqual(sig["binding"], "panel-guest-c")
        self.air.wired_outputs.add("return-guest-c")
        self.assertTrue(self.air.return_ready({**sig, "return_binding": "return-guest-c"}, payload, self.now))
        self.assertFalse(any(s["id"] == sig["id"] for s in self.store.due_signals(self.now)))
        rejected = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": aid, "decision": "accept", "text": "아직이요."})
        self.assertTrue(rejected["isError"])
        self.assertEqual(len(self.voice.calls), 1)
        reply = await self.answer_panel(turn)
        self.assertEqual(self.store.current_segment("main")["kind"], "track")
        self.assertNotIn(reply["id"], [item["id"] for item in self.air.public_on_air("main")["up_next"]])
        for actor in ("host-b", "guest-c", "host-a"):
            status = await self._call_keeper(actor, "radio_status", {"channel": "main"})
            queue = status["structuredContent"]["channel"]["queued"]
            self.assertEqual([s["id"] for s in queue], [turn["voice_segment"]["id"], reply["id"]])
            for segment in queue:
                for field in ("text", "title", "speaker", "credit", "thread_id"):
                    self.assertEqual(segment[field] is not None, actor == "host-a", (actor, field))
        self.assertIsNone(self.store.get_segment(reply["id"])["started_at"])
        self.assertFalse(self.store.thread_participants(ask["thread_id"], invitation="unrelated"))
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual(self.air.public_on_air("main")["up_next"][0]["id"], reply["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        self.assertEqual(self.store.thread_participants(ask["thread_id"], invitation="unrelated"),
                         ["host-a", "guest-c"])
        self.assertEqual(self.store.get_panel_ask(aid)["reply_segment_id"], reply["id"])

    async def test_bad_operator_arguments_do_not_interrupt_next_mcp_frame(self):
        reader = asyncio.StreamReader()
        reader.feed_data(radio_mcp.frame_bytes({
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": "lane_operator", "arguments": []},
        }))
        reader.feed_data(radio_mcp.frame_bytes({"jsonrpc": "2.0", "id": 2, "method": "ping"}))
        reader.feed_eof()
        frames = []

        async def send(frame):
            frames.append(json.loads(frame))

        await radio_mcp.serve_frames(reader, send, self.worker, 524288, "radio", "test")
        refused, pong = frames
        self.assertEqual(refused["id"], 1)
        self.assertEqual(refused["result"]["structuredContent"]["status"], "failed_before_effect")
        self.assertEqual(pong, {"jsonrpc": "2.0", "id": 2, "result": {}})

    async def test_inbox_mcp_pages_preserve_entire_questions_for_panel_and_operator(self):
        self.disable_auto_dj()
        for i in range(5):
            await self.air.speak(actor="host-a", channel="main", consent=True, ask_guest="guest-c",
                                 text=f'오늘 {i}번 곡의 "첫 음"을 기억하세요?' + "가" * 360)
            await self.finish_current()

        async def read(name, offset, limit):
            arguments = {"tool": "radio_inbox", "arguments": {"channel": "main", "question_offset": offset}}
            if name == "lane_call":
                arguments["caller"] = {"kind": "keeper", "name": "guest-c"}
            request = {"jsonrpc": "2.0", "id": "방송", "method": "tools/call",
                       "params": {"name": name, "arguments": arguments}}
            reader = asyncio.StreamReader()
            reader.feed_data(radio_mcp.frame_bytes(request))
            reader.feed_eof()
            output = []
            async def send(frame):
                output.append(frame)

            await radio_mcp.serve_frames(reader, send, self.worker, limit, "radio", "test")
            frame, = output
            self.assertLessEqual(len(frame), limit)
            reply = json.loads(frame)
            self.assertEqual(reply["id"], request["id"])
            self.assertNotIn("error", reply)
            result = reply["result"]
            content = result["structuredContent"]
            self.assertEqual(json.loads(result["content"][0]["text"]), content)
            if name == "lane_operator":
                self.assertEqual(content["status"], "confirmed")
                self.assertEqual(content["io.github.jeong-sik/masc.observation-effect"], "reads_only")
                content = content["result"]
            return content, len(frame)

        for name in ("lane_call", "lane_operator"):
            with self.subTest(name=name):
                original, size = await read(name, 0, 524288)
                self.assertEqual(len(original["questions"]), 5)
                seen = []
                offset = 0
                while offset is not None:
                    part, _ = await read(name, offset, size // 2)
                    self.assertTrue(part["questions"])
                    seen.extend(part["questions"])
                    offset = part["next_question_offset"]
                    if offset is not None:
                        self.assertEqual(offset, len(seen))
                        self.assertLess(offset, len(original["questions"]))
                self.assertEqual(seen, original["questions"])

    async def test_mcp_inbox_frame_only_carries_today_for_the_returned_invitations(self):
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.air.speak(actor="host-a", text="Next?", consent=True, ask_guest="guest-c")
        await self.air.speak(actor="host-b", channel="cinema", text="First?", consent=True, ask_guest="guest-c")
        args = {"tool": "radio_inbox", "arguments": {}, "caller": {"kind": "keeper", "name": "guest-c"}}
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                   "params": {"name": "lane_call", "arguments": args}}
        raw = radio_mcp.frame_bytes(request)
        inbox = (await self.worker.call("lane_call", args))["structuredContent"]
        self.assertEqual(set(inbox["today_by_channel"]), {"main", "cinema"})
        one = {**inbox, "questions": inbox["questions"][:1], "next_question_offset": 1,
               "today_by_channel": {"cinema": inbox["today_by_channel"]["cinema"]}}
        limit = len(radio_mcp.frame_bytes({"jsonrpc": "2.0", "id": 1, "result": radio_mcp.tool_result(one)}))
        frame = await radio_mcp.response(self.worker, raw, "radio", "test", limit=limit)
        self.assertLessEqual(len(radio_mcp.frame_bytes(frame)), limit)
        self.assertEqual(frame["result"]["structuredContent"], one)

    async def test_fork_accepts_normal_question_finish_before_the_answer(self):
        reply = await self._live_fork()
        await self.finish_current()
        result = await self.worker.call("lane_call", reply)
        self.assertFalse(result["isError"], result)
        self.assertEqual(result["structuredContent"]["state"], "answered")
        delivery = result["structuredContent"]["panel_delivery"]
        for field in ("webhook_event_id", "question_revision", "ask_id"):
            self.assertEqual(delivery[field], reply["arguments"][field])
        self.assertEqual(delivery["guest"], "guest-c")
        self.assertEqual(delivery["thread_id"], result["structuredContent"]["segment"]["thread_id"])

    async def test_fork_answer_survives_the_question_going_live(self):
        turn = await self._question_during_music()
        reply = await self._live_fork(turn)
        playing = await self.finish_current()
        self.assertEqual(playing["id"], turn["voice_segment"]["id"])
        current = await self.worker.dispatch("guest-c", "radio_inbox",
                                             {"webhook_event_id": reply["webhook_event_id"]},
                                             lambda: None, grant=reply["webhook_event_id"])
        self.assertEqual(current["question"]["phase"], "live")
        self.assertEqual(current["question_revision"], reply["arguments"]["question_revision"])
        result = await self.worker.call("lane_call", reply)
        self.assertFalse(result["isError"], result)

    async def test_fork_answer_survives_the_question_going_live_during_synthesis(self):
        turn = await self._question_during_music()
        reply = await self._live_fork(turn)

        def play_question():
            song = self.store.current_segment("main")
            self.now = song["ends_at"]
            self.store.finish_segment(song["id"], now=self.now)
            self.assertTrue(self.store.start_segment(turn["voice_segment"]["id"], self.now))

        self.voice.on_before_finish = play_question
        result = await self.worker.call("lane_call", reply)
        self.assertFalse(result["isError"], result)
        self.assertEqual(result["structuredContent"]["state"], "answered")

    async def test_fork_does_not_keep_an_interrupted_question(self):
        turn = await self._question_during_music()
        reply = await self._live_fork(turn)
        line = await self.finish_current()
        self.store.finish_segment(line["id"], SegmentStatus.SKIPPED, now=self.now)
        self.assertTrue((await self.worker.call("lane_call", reply))["isError"])
        self.assertIsNone(self.store.get_panel_ask(reply["arguments"]["ask_id"])["reply_segment_id"])

    async def test_fork_keeps_all_recent_voices_when_music_starts(self):
        self.disable_auto_dj()
        first = await self.ask_without_track()
        turn = first
        for i in range(THREAD_HISTORY_TURNS // 2 + 1):
            await self.answer_panel(turn)
            await self.finish_current()
            await self.finish_current()
            if i < THREAD_HISTORY_TURNS // 2:
                turn = await self._prepared_followup(first, question=f"Another subject {i}?")
        live = await self.ask_before_music(thread_id=first["panel_ask"]["thread_id"])
        reply = await self._live_fork(live)
        await self.finish_current()
        result = await self.worker.call("lane_call", reply)
        self.assertFalse(result["isError"], result)

    async def test_fork_keeps_a_prepared_question_when_a_recent_pair_becomes_recallable(self):
        self.air.prepare_panel = True
        first = await self.ask_before_music()
        await self.answer_panel(first)
        turn = await self._prepared_followup(first, question=first["voice_segment"]["text"])
        await self.finish_current()
        reply = await self._live_fork(turn)
        await self.finish_current()
        result = await self.worker.call("lane_call", reply)
        self.assertFalse(result["isError"], result)

    async def test_fork_accepts_normal_question_finish_during_synthesis(self):
        reply = await self._live_fork()
        segment = self.store.current_segment("main")
        self.voice.on_before_finish = lambda: self.store.finish_segment(segment["id"], now=segment["ends_at"])
        result = await self.worker.call("lane_call", reply)
        self.assertFalse(result["isError"], result)

    async def test_fork_rejects_an_interrupted_question_during_synthesis(self):
        reply = await self._live_fork()
        segment = self.store.current_segment("main")
        self.voice.on_before_finish = lambda: self.store.finish_segment(
            segment["id"], SegmentStatus.SKIPPED, now=self.now)
        result = await self.worker.call("lane_call", reply)
        self.assertTrue(result["isError"], result)
        self.assertIsNone(self.store.get_panel_ask(reply["arguments"]["ask_id"])["reply_segment_id"])

    async def test_fork_mcp_keeps_an_older_private_question_separate_from_a_live_one(self):
        prepared = await self._question_during_music()
        other = await self.air.speak(actor="host-b", channel="cinema", text="On air", consent=True,
                                     ask_guest="guest-c", question="Other booth")
        events = {}
        for signal in self.store.due_signals(self.now, limit=50, prepare_panel=True):
            if signal["kind"] == SignalKind.PANEL_ASK:
                self.assertTrue(self.store.begin_signal_delivery(signal))
                events[json.loads(signal["payload_json"])["ask_id"]] = webhook_event_id(
                    "radio", signal["binding"], signal["id"])
        first, second = (t["panel_ask"]["ask_id"] for t in (prepared, other))

        async def addressed(ask_id):
            args = {"tool": "radio_inbox", "arguments": {"webhook_event_id": events[ask_id]},
                    "webhook_event_id": events[ask_id], "caller": {"kind": "keeper", "name": "guest-c"}}
            request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                       "params": {"name": "lane_call", "arguments": args}}
            frame = await radio_mcp.response(self.worker, radio_mcp.frame_bytes(request), "radio", "test",
                                             limit=self.worker.max_reply_bytes)
            self.assertFalse(frame["result"]["isError"], frame)
            return frame["result"]["structuredContent"]

        private, live = await asyncio.gather(addressed(first), addressed(second))
        self.assertEqual((private["ask_id"], private["question"]["phase"]), (first, "preparing"))
        self.assertEqual((live["ask_id"], live["question"]["host_text"]), (second, "On air"))
        self.assertNotIn("Other booth", json.dumps(private))
        self.assertNotIn(private["question"]["host_text"], json.dumps(live, ensure_ascii=False))
        reply = {"tool": "radio_panel_reply", "caller": {"kind": "keeper", "name": "guest-c"},
                 "webhook_event_id": events[second],
                 "arguments": {"webhook_event_id": events[second], "question_revision": live["question_revision"],
                               "ask_id": first, "decision": "accept", "consent": True, "text": "I hear the bass."}}
        self.assertTrue((await self.worker.call("lane_call", reply))["isError"])
        reply["arguments"]["ask_id"] = second
        sent = await self.worker.call("lane_call", reply)
        self.assertFalse(sent["isError"], sent)
        self.assertEqual((await addressed(second))["reply_segment_id"], sent["structuredContent"]["segment"]["id"])
        self.assertEqual((await addressed(first))["state"], "open")
        self.assertTrue((await self.worker.call("lane_call", reply))["isError"])

    async def test_inbox_keeps_live_questions_ahead_of_other_channels_preparations(self):
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        pending = []
        for i in range(26):
            self.now += 0.1
            turn = await self.air.speak(actor="host-a", text=f"Line {i}", consent=True,
                                        ask_guest="guest-c", question=f"Note {i}")
            pending.append(turn["panel_ask"]["ask_id"])
        live = await self.air.speak(actor="host-b", channel="cinema", text="On air", consent=True,
                                    ask_guest="guest-c", question="Note")

        async def inbox(**opts):
            result = await self._call_keeper("guest-c", "radio_inbox", {"include_history": False, **opts})
            self.assertFalse(result["isError"], result)
            return result["structuredContent"]

        self.air.wired_outputs.remove("panel-guest-c")
        page = await inbox()
        self.assertEqual([q["ask_id"] for q in page["questions"]], [live["panel_ask"]["ask_id"]])
        self.assertIsNone(page["next_question_offset"])

        self.air.wired_outputs.add("panel-guest-c")
        page = await inbox()
        self.assertEqual(page["questions"][0]["phase"], "live")
        self.assertEqual(page["next_question_offset"], 25)
        tail = await inbox(question_offset=page["next_question_offset"])
        self.assertIsNone(tail["next_question_offset"])
        self.assertEqual([q["ask_id"] for q in page["questions"][1:] + tail["questions"]], pending)
        last, = (await inbox(channel="main", question_offset=25))["questions"]
        self.assertEqual((last["ask_id"], last["question"]), (pending[-1], "Note 25"))
        self.assertEqual((await inbox(channel="cinema", question_offset=1))["questions"], [])
        self.assertIsNone((await inbox(channel="main", question_offset=1))["next_question_offset"])

    async def test_guest_can_answer_what_the_host_said_even_without_history(self):
        spoken = "익숙한 노래를 다르게 부르면 어디까지 반가울까요?"
        private = "발음하고 반주 중 어느 쪽이 먼저 들려요?"
        turn = await self.air.speak(actor="host-a", text=spoken, question=private,
                                    ask_guest="guest-c", consent=True)
        entry = await self._panel_inbox_entry(turn, history=False)
        self.assertEqual(entry["phase"], "live")
        self.assertEqual(entry["host_text"], spoken)
        self.assertEqual(entry["question"], private)
        self.assertNotIn("thread_history", entry)
        self.assertNotIn(private, json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        self.assertFalse(inbox_payload(self.worker.air, "host-b", "main", False)["questions"])
        for discussion in (False, True):
            for actor in (None, "host-a", "guest-c", "host-b"):
                with self.subTest(actor=actor, discussion=discussion):
                    status = await self.worker.dispatch(
                        actor, "radio_status", {"channel": "main", "discussion": discussion}, lambda: None,
                    )
                    item, = status["channel"]["open_panel_asks"]
                    self.assertEqual(item["ask_id"], entry["ask_id"])
                    if actor == "host-b":
                        self.assertNotIn("prompt", item)
                        self.assertNotIn(private, json.dumps(status, ensure_ascii=False))
                    else:
                        self.assertEqual(item["prompt"], private)
        await self.answer_panel(turn)
        self.assertFalse(inbox_payload(self.worker.air, "guest-c", "main", False)["questions"])

    async def test_prepared_history_keeps_the_guests_own_words_and_the_actual_followup(self):
        first = await self._question_during_music()
        answer = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": first["panel_ask"]["ask_id"], "consent": True, "decision": "accept",
            "text": "베이스가 한 박 먼저 왔지예.",
        })
        self.assertFalse(answer["isError"], answer)
        segment = answer["structuredContent"]["segment"]
        second = await self._prepared_followup(first)
        expected = [first["voice_segment"]["id"], segment["id"], second["voice_segment"]["id"]]
        for started in range(4):
            with self.subTest(started=started):
                brief = await self._panel_inbox_entry(second, history=False)
                self.assertNotIn("thread_history", brief)
                self.assertEqual(brief["host_text"], second["voice_segment"]["text"])
                self.assertEqual(brief["question"], "답을 이어주세요.")
                entry = await self._panel_inbox_entry(second)
                self.assertEqual(entry["host_text"], brief["host_text"])
                history = entry["thread_history"]
                self.assertEqual([s["id"] for s in history], expected)
                self.assertEqual([s["started_at"] is not None for s in history], [n < started for n in range(3)])
                self.assertEqual(history[1]["text"], segment["text"])
                self.assertEqual(history[-1]["text"], second["voice_segment"]["text"])
                self.assertNotEqual(history[-1]["text"], entry["question"])
            if started < 3:
                await self.finish_current()

    async def test_prepared_history_does_not_disclose_another_guests_draft_or_a_future_turn(self):
        self.now = _kst_ts(12)
        first = await self._question_during_music()
        await self.answer_panel(first)
        other = await self._prepared_followup(first, "host-b", "다른 악기는요?")
        own = await self._prepared_followup(first)
        later = await self._prepared_followup(first, question="나중 질문입니다.")
        await self.answer_panel(later)
        visitor = await self._panel_inbox_entry(other, "host-b")
        self.assertEqual([s["id"] for s in visitor["thread_history"]], [other["voice_segment"]["id"]])
        self.assertNotIn("guest-c", [p["handle"] for p in visitor["thread_participants"]])
        history = (await self._panel_inbox_entry(own))["thread_history"]
        self.assertEqual([s["text"] for s in history],
                         [first["voice_segment"]["text"], "I hear the bass.", own["voice_segment"]["text"]])

    async def test_prepared_history_forgets_a_retracted_reply_immediately(self):
        first = await self._question_during_music()
        reply = await self.answer_panel(first)
        second = await self._prepared_followup(first)
        before = await self._panel_inbox_entry(second)
        self.assertEqual([s["id"] for s in before["thread_history"]],
                         [first["voice_segment"]["id"], reply["id"], second["voice_segment"]["id"]])
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        after = await self._call_keeper("guest-c", "radio_inbox", {"channel": "main", "include_history": True})
        self.assertFalse(after["isError"], after)
        self.assertEqual(after["structuredContent"]["questions"], [])
        self.assertNotIn(reply["id"], json.dumps(after))

    async def test_withdrawing_a_late_answer_keeps_the_earlier_followup_in_the_inbox(self):
        self.air.prepare_panel = True
        first = await self.ask_before_music()
        song = await self.finish_current()
        second = await self._prepared_followup(first)
        self.now += 1
        late = await self.answer_panel(first)
        self.assertEqual([s["id"] for s in self.store.queued_segments("main")],
                         [second["voice_segment"]["id"], late["id"]])
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        entry = await self._panel_inbox_entry(second)
        self.assertEqual([s["id"] for s in entry["thread_history"]],
                         [first["voice_segment"]["id"], song["id"], second["voice_segment"]["id"]])

    async def test_prepared_history_omits_an_unplayable_exchange_before_the_next_tick(self):
        first = await self._question_during_music()
        answer = await self.answer_panel(first)
        second = await self._prepared_followup(first)
        for segment_id in (first["voice_segment"]["id"], answer["id"]):
            with self.subTest(segment=segment_id):
                audio = self.store.audio_dir / self.store.get_segment(segment_id)["audio_file"]
                saved = audio.rename(audio.with_suffix(".missing"))
                try:
                    history = (await self._panel_inbox_entry(second))["thread_history"]
                    self.assertEqual([s["id"] for s in history], [second["voice_segment"]["id"]])
                finally:
                    saved.rename(audio)

    async def test_prepared_history_follows_question_order_when_answers_arrive_out_of_order(self):
        first = await self._question_during_music()
        second = await self._prepared_followup(first)
        two = await self.answer_panel(second)
        one = await self.answer_panel(first)
        third = await self._prepared_followup(second, question="그다음은요?")
        history = (await self._panel_inbox_entry(third))["thread_history"]
        self.assertEqual([s["id"] for s in history], [
            first["voice_segment"]["id"], one["id"], second["voice_segment"]["id"], two["id"],
            third["voice_segment"]["id"],
        ])

    async def test_prepared_history_uses_the_real_position_of_a_late_answer(self):
        self.air.prepare_panel = True
        first = await self.ask_before_music()
        self.assertEqual((await self.finish_current())["kind"], "track")
        second = await self._prepared_followup(first)
        self.now += 1
        late = await self.answer_panel(first)
        q1 = first["voice_segment"]["id"]
        q2 = second["voice_segment"]["id"]
        song = first["track_segment"]["id"]
        self.assertEqual([s["id"] for s in self.store.queued_segments("main")], [q2, late["id"]])
        history = (await self._panel_inbox_entry(second))["thread_history"]
        self.assertEqual([s["id"] for s in history], [q1, song, q2])

        ready = await self.answer_panel(second)
        third = await self._prepared_followup(second, question="다른 악기도 있었어요?")
        q3 = third["voice_segment"]["id"]
        expected = [q2, ready["id"], late["id"], q3]
        self.assertEqual([s["id"] for s in self.store.queued_segments("main")], expected)
        history = (await self._panel_inbox_entry(third))["thread_history"]
        self.assertEqual([s["id"] for s in history], [q1, song, *expected])

    async def _withdraw_first_prepared_reply(self, first):
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])
        result = await self._call_keeper("guest-c", "radio_panel_withdraw", {
            "ask_id": first["panel_ask"]["ask_id"]})
        self.assertFalse(result["isError"], result)

    async def test_prepared_history_retraction_stops_the_quoted_answer_but_keeps_its_question(self):
        first = await self._question_during_music()
        second = await self._prepared_followup(first)
        one = await self.answer_panel(first)
        history = (await self._panel_inbox_entry(second))["thread_history"]
        self.assertEqual(history[-2]["id"], one["id"])
        result = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": second["panel_ask"]["ask_id"], "decision": "accept", "consent": True,
            "text": "As I said, " + history[-2]["text"]})
        self.assertFalse(result["isError"], result)
        two = result["structuredContent"]["segment"]
        self.assertEqual([s["id"] for s in self.store.queued_segments("main")],
                         [first["voice_segment"]["id"], one["id"], second["voice_segment"]["id"], two["id"]])
        await self._withdraw_first_prepared_reply(first)
        self.assertEqual(await self._prepared_decisions("host-a"), [])
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])
        await self.finish_current()
        self.assertEqual(self.store.get_segment(two["id"])["status"], "cancelled")
        self.assertIsNone(self.store.get_segment(two["id"])["started_at"])

    async def test_prepared_history_does_not_link_a_different_guests_reply(self):
        self.now = _kst_ts(12)
        first = await self._question_during_music()
        second = await self._prepared_followup(first, guest="host-b")
        await self.answer_panel(first)
        history = (await self._panel_inbox_entry(second, "host-b"))["thread_history"]
        self.assertEqual([s["id"] for s in history], [second["voice_segment"]["id"]])
        result = await self._call_keeper("host-b", "radio_panel_reply", {
            "ask_id": second["panel_ask"]["ask_id"], "decision": "accept", "consent": True,
            "text": "피아노에 집중해 보세요."})
        self.assertFalse(result["isError"], result)
        await self._withdraw_first_prepared_reply(first)
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], result["structuredContent"]["segment"]["id"])

    async def test_prepared_history_does_not_link_an_earlier_submission_scheduled_after_the_question(self):
        self.air.prepare_panel = True
        first = await self.ask_before_music()
        await self.finish_current()
        second = await self._prepared_followup(first)
        self.now += 1
        late = await self.answer_panel(first)
        ready = await self.answer_panel(second)
        self.assertEqual([s["id"] for s in self.store.queued_segments("main")],
                         [second["voice_segment"]["id"], ready["id"], late["id"]])
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], ready["id"])

    async def test_prepared_history_retraction_during_render_allows_a_fresh_reply(self):
        first = await self._question_during_music()
        second = await self._prepared_followup(first)
        await self.answer_panel(first)
        render = self.voice.synthesize

        async def retract(*args, **kwargs):
            await self._withdraw_first_prepared_reply(first)
            return await render(*args, **kwargs)

        with patch.object(self.voice, "synthesize", side_effect=retract):
            result = await self._call_keeper("guest-c", "radio_panel_reply", {
                "ask_id": second["panel_ask"]["ask_id"], "decision": "accept", "consent": True,
                "text": "아까 그 베이스 말이에요."})
        self.assertTrue(result["isError"])
        self.assertEqual(self.store.get_panel_ask(second["panel_ask"]["ask_id"])["state"], "open")
        fresh = await self.answer_panel(second)
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], fresh["id"])

    async def test_prepared_history_retraction_blocks_the_next_voice_provider(self):
        from voice import DialogueVoices

        first = await self._question_during_music()
        second = await self._prepared_followup(first)
        await self.answer_panel(first)
        self.cfg_path.write_text(MULTI_CHANNEL_TOML + """
[participants.speech.guest-c]
models = ["runtime", "eleven_flash_v2_5"]
""")
        self.config.reload_strict()
        self.air.dialogue_voice = DialogueVoices(self.config, None, audio_dir=self.store.audio_dir)

        async def unavailable(*args, **kwargs):
            await self._withdraw_first_prepared_reply(first)
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=unavailable) as render:
            result = await self._call_keeper("guest-c", "radio_panel_reply", {
                "ask_id": second["panel_ask"]["ask_id"], "decision": "accept", "consent": True,
                "text": "그 베이스가 참 좋았죠."})
            self.assertTrue(result["isError"])
            render.assert_awaited_once()
        self.assertEqual(self.store.get_panel_ask(second["panel_ask"]["ask_id"])["state"], "open")

    async def test_prepared_history_retraction_cancels_indirect_unplayed_replies(self):
        first = await self._question_during_music()
        second = await self._prepared_followup(first)
        third = await self._prepared_followup(second)
        one = await self.answer_panel(first)
        two = await self.answer_panel(second)
        await self.finish_current()
        self.assertEqual((await self.finish_current())["id"], one["id"])
        # The first answer is on air. Only the second is still a private source.
        three = await self.answer_panel(third)
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        for reply in (two, three):
            self.assertEqual(self.store.get_segment(reply["id"])["status"], "cancelled")
        self.assertEqual([s["id"] for s in self.store.queued_segments("main")],
                         [second["voice_segment"]["id"], third["voice_segment"]["id"]])
        self.assertIsNone(self.store.db.execute("SELECT 1 FROM prepared_reply_sources").fetchone())

    async def test_prepared_history_releases_references_after_full_playout(self):
        first = await self._question_during_music()
        second = await self._prepared_followup(first)
        one = await self.answer_panel(first)
        two = await self.answer_panel(second)
        for expected in (first["voice_segment"], one, second["voice_segment"]):
            self.assertEqual((await self.finish_current())["id"], expected["id"])
        self.assertIsNone(self.store.db.execute("SELECT 1 FROM prepared_reply_sources").fetchone())
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        self.assertEqual((await self.finish_current())["id"], two["id"])

    async def test_preparation_never_routes_an_unpublished_question_to_the_shared_cue(self):
        self.air.wired_outputs.discard("panel-guest-c")
        await self._question_during_music()
        self.assertFalse(inbox_payload(self.worker.air, "guest-c", "main", True)["questions"])
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_ASK
                             for s in self.store.due_signals(self.now, prepare_panel=True)))
        await self.finish_current()
        sig, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
        self.assertEqual(sig["binding"], "cue")

    async def test_preparation_never_starts_a_reply_to_a_missing_question(self):
        turn = await self._question_during_music()
        reply = await self.answer_panel(turn)
        question = self.store.get_segment(turn["voice_segment"]["id"])
        (self.store.audio_dir / question["audio_file"]).unlink()
        await self.finish_current()
        self.assertEqual(self.store.get_segment(question["id"])["status"], "failed")
        self.assertEqual(self.store.get_segment(reply["id"])["status"], "cancelled")
        self.assertIsNone(self.store.get_segment(reply["id"])["started_at"])

    async def test_unwiring_during_preparation_does_not_leave_speech_or_an_invitation(self):
        turn = await self._question_during_music()
        before = set(self.store.audio_dir.iterdir())
        self.voice.on_before_finish = lambda: self.air.wired_outputs.discard("panel-guest-c")
        result = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "accept", "consent": True, "text": "아, 저음!"})
        self.assertTrue(result["isError"])
        self.assertEqual(set(self.store.audio_dir.iterdir()), before)
        self.assertFalse(inbox_payload(self.worker.air, "guest-c", "main", True)["questions"])

    async def test_preparation_can_be_retracted_before_the_question(self):
        turn = await self._question_during_music()
        reply = await self.answer_panel(turn)
        recorded = self.store.get_segment(reply["id"])
        self.assertEqual((await self._prepared_decisions("host-a"))[0]["decision"], "accept")
        await self.air.panel_withdraw(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"])
        self.assertEqual(await self._prepared_decisions("host-a"), [])
        self.assertFalse((self.store.audio_dir / recorded["audio_file"]).exists())
        await self.finish_current()
        for sid in [turn["voice_segment"]["id"], reply["id"]]:
            self.assertIsNone(self.store.get_segment(sid)["started_at"])

    async def _prepared_decisions(self, actor):
        result = await self._call_keeper(actor, "radio_status", {"channel": "main"})
        return result["structuredContent"]["channel"]["prepared_panel_decisions"]

    async def test_preparation_decline_returns_the_floor_to_the_presenter_before_the_next_tick(self):
        from signal_delivery import deliver_signal

        turn = await self._question_during_music()
        await self.air.panel_reply(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.DECLINE, reason="news_review")
        notice, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_REPLY]
        payload = json.loads(notice["payload_json"])
        self.assertTrue(self.air.signal_current(notice, payload, self.now))
        decline, = await self._prepared_decisions("host-a")
        self.assertEqual((decline["decision"], decline["ask_id"]), ("decline", turn["panel_ask"]["ask_id"]))
        self.assertNotIn("reason", decline)
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", notice)
            self.assertEqual(send.await_args.kwargs["context"], payload)
            self.assertEqual(send.await_args.args[4:6], (notice["id"], SignalKind.PANEL_REPLY))
        await self.air.tick()
        self.assertTrue(self.air.signal_current(notice, payload, self.now))
        self.assertEqual(await self._prepared_decisions("host-a"), [decline])
        self.assertFalse(await self._prepared_decisions("host-b"))
        self.assertFalse(await self._prepared_decisions("guest-c"))
        self.assertEqual(self.store.get_segment(turn["voice_segment"]["id"])["status"], "cancelled")
        self.now += 86400
        self.assertFalse(await self._prepared_decisions("host-a"))

    async def test_preparation_does_not_survive_skipping_the_question(self):
        turn = await self._question_during_music()
        reply = await self.answer_panel(turn)
        await self.finish_current()
        await self._call_op("radio_control", {"command": "skip", "channel": "main"})
        await self.air.tick()
        self.assertEqual(self.store.get_segment(turn["voice_segment"]["id"])["status"], "skipped")
        self.assertEqual(self.store.get_segment(reply["id"])["status"], "cancelled")

    async def test_question_deadline_and_guest_wake_start_at_airtime(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        queued = await self.air.speak(actor="host-a", text="What did you hear?", consent=True, ask_guest="guest-c")
        aid = queued["panel_ask"]["ask_id"]
        self.now += 170
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_panel_ask(aid)["state"], "open")
        self.assertIsNotNone(self.air.next_break(self.config.station.channel("main"), self.now)["next_cue_at"])
        self.assertFalse((await self._call_keeper("guest-c", "radio_inbox", {}))["structuredContent"]["questions"])
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_ASK for s in self.store.due_signals(self.now)))
        self.now += 15
        await self.air.tick(self.now)
        asks = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
        self.assertEqual(len(asks), 1)
        self.assertEqual(asks[0]["created_at"], self.now)
        ask = self.store.get_panel_ask(aid)
        self.assertTrue(self.air.question_live(ask, self.now + self.config.station.panel_ask_timeout_seconds - 1))
        self.assertFalse(self.air.question_live(ask, self.now + self.config.station.panel_ask_timeout_seconds))

    async def test_retracting_a_prepared_exchange_retires_only_its_unplayed_followups(self):
        self.now = _kst_ts(12)
        first = await self._question_during_music()
        await self.answer_panel(first)
        thread = first["panel_ask"]["thread_id"]
        second = await self.air.speak(actor="host-a", consent=True, text="그 소리가 어디서 들려요?",
                                      thread_id=thread, ask_guest="host-b")
        second_answer = (await self.air.panel_reply(
            actor="host-b", ask_id=second["panel_ask"]["ask_id"], decision=ReplyDecision.ACCEPT,
            consent=True, text="두 번째 소절이에요."))["segment"]
        closing = await self.air.speak(actor="host-a", consent=True, text="그럼 {song} 듣죠.",
                                       thread_id=thread, track_id=self.track["id"])
        other = await self.air.speak(actor="host-a", consent=True, text="다른 이야기입니다.", ask_guest="guest-c")
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        self.assertEqual(await self._prepared_decisions("host-a"), [])
        self.assertEqual([s["id"] for s in self.air.public_on_air("main")["up_next"]],
                         [other["voice_segment"]["id"]])
        self.assertEqual((await self.finish_current())["id"], other["voice_segment"]["id"])
        await self.finish_current()
        for line in (second["voice_segment"], second_answer, closing["voice_segment"], closing["track_segment"]):
            item = self.store.get_segment(line["id"])
            self.assertEqual(item["status"], "cancelled")
            self.assertIsNone(item["started_at"])

    async def test_skipping_prepared_question_cancels_host_pickup_and_releases_the_next_guest(self):
        self.now = _kst_ts(12)
        first = await self._question_during_music()
        await self.answer_panel(first)
        second = await self.air.speak(actor="host-a", consent=True, text="이 해석은 어떻게 들으셨어요?",
                                      thread_id=first["panel_ask"]["thread_id"], ask_guest="host-b")
        await self.finish_current()
        await self.air.control(actor="host-a", command=ControlCommand.SKIP, channel="main")
        self.assertIsNone(self.store.get_segment(second["voice_segment"]["id"])["started_at"])
        self.assertEqual(self.store.get_panel_ask(second["panel_ask"]["ask_id"])["state"], "withdrawn")
        self.assertFalse(inbox_payload(self.worker.air, "host-b", "main", True)["questions"])

    async def test_handoff_follows_actual_playout_when_both_questions_were_queued_first(self):
        first = await self._question_during_music()
        second = await self.air.speak(actor="host-a", consent=True, text="다른 악기는요?",
                                      thread_id=first["panel_ask"]["thread_id"], ask_guest="guest-c")
        answer = await self.answer_panel(first)
        reply = await self.answer_panel(second)
        played = []
        for segment in (first["voice_segment"], answer, second["voice_segment"], reply):
            self.assertEqual((await self.finish_current())["id"], segment["id"])
            self.assertEqual(self.air.public_on_air("main")["finished_voice_ids"], played[-2:][::-1])
            played.append(segment["id"])
        reopened = RadioStore(self.store.state_dir)
        self.addCleanup(reopened.close)
        self.assertEqual(reopened.finished_voice_ids("main"), [second["voice_segment"]["id"], answer["id"]])
        await self.air.control(actor="host-a", command=ControlCommand.STOP, channel="main")
        self.assertFalse(reopened.finished_voice_ids("main"))

    async def test_retracting_a_later_guest_does_not_cancel_the_earlier_exchange(self):
        first = await self._question_during_music()
        answer = await self.answer_panel(first)
        thread = first["panel_ask"]["thread_id"]
        second = await self.air.speak(actor="host-a", consent=True, text="다음 질문입니다.",
                                      thread_id=thread, ask_guest="guest-c")
        await self.answer_panel(second)
        closing = await self.air.speak(actor="host-a", consent=True, text="답변 감사합니다.", thread_id=thread)
        await self.air.panel_withdraw(actor="guest-c", ask_id=second["panel_ask"]["ask_id"])
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], answer["id"])
        await self.finish_current()
        self.assertEqual(self.store.get_segment(closing["voice_segment"]["id"])["status"], "cancelled")

    async def test_withdrawn_reply_after_question_started_keeps_its_song_but_not_the_pickup(self):
        self.air.prepare_panel = True
        first = await self.ask_before_music()
        await self.answer_panel(first)
        pickup = await self.air.speak(actor="host-a", consent=True, text="그 소리 저도 좋아합니다.",
                                      thread_id=first["panel_ask"]["thread_id"])
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        self.assertEqual((await self.finish_current())["id"], first["track_segment"]["id"])
        self.assertEqual(self.store.get_segment(pickup["voice_segment"]["id"])["status"], "cancelled")

    async def test_withdrawing_late_reply_keeps_turn_queued_before_it(self):
        self.air.prepare_panel = True
        first = await self.ask_before_music()
        await self.finish_current()
        second = await self.air.speak(actor="host-a", consent=True, text="다른 악기는요?",
                                      thread_id=first["panel_ask"]["thread_id"], ask_guest="guest-c")
        answer = await self.answer_panel(second)
        await self.answer_panel(first)
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], answer["id"])

    async def _decline_before_air(self):
        turn = await self._question_during_music()
        aid = turn["panel_ask"]["ask_id"]
        await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.DECLINE)
        notice = next(s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_REPLY
                      and json.loads(s["payload_json"])["ask_id"] == aid)
        return notice, json.loads(notice["payload_json"])

    async def test_prepared_decline_expires_with_the_queue_even_before_a_tick(self):
        notice, payload = await self._decline_before_air()
        with patch.object(RadioStore, "AUDIO_RETENTION_SECONDS", 30):
            self.assertTrue(self.air.signal_current(notice, payload, self.now + 30))
            self.assertFalse(self.air.signal_current(notice, payload, self.now + 31))

    async def test_channel_stop_retires_prepared_decline_across_new_playout(self):
        notice, payload = await self._decline_before_air()
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="cinema")
        self.assertTrue(self.air.signal_current(notice, payload, self.now))
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
        self.assertFalse(self.air.signal_current(notice, payload, self.now))
        latest, current = await self._decline_before_air()
        self.assertFalse(self.air.signal_current(notice, payload, self.now))
        self.assertTrue(self.air.signal_current(latest, current, self.now))
        self.assertEqual([d["ask_id"] for d in await self._prepared_decisions("host-a")], [current["ask_id"]])

    async def test_removed_panelist_loses_the_unanswered_invitation_even_before_tick(self):
        self._add_substitute()
        line = await self.air.speak(actor="host-a", text="A question", consent=True, ask_guest="guest-c")
        sig, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            'panelists = ["host-b", "guest-c"]', 'panelists = ["host-b"]',
        ).replace('panelists = ["guest-c"]', 'panelists = []'))
        self.config.reload_strict()
        self.assertFalse(self.air.signal_current(sig, json.loads(sig["payload_json"]), self.now))
        answer = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": line["panel_ask"]["ask_id"], "decision": "accept", "text": "Revoked", "consent": True,
        })
        self.assertTrue(answer["isError"])
        self.assertEqual(len(self.voice.calls), 1)
