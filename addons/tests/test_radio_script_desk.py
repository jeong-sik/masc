"""Exercise script review via the installed radio tools and their signed outbox."""

import asyncio
import hashlib
from http.client import IncompleteRead
import json
import math
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from test_radio_web import _load_script
from air import AirEngine
from clock_decider import Decider
from clock_model import Action, Deadline
from clock_shadow import ClockShadow
from models import (PRIVATE_NOTE_MAX, AskState, ControlCommand, FillSource, LiveConfig, PlaybackMode,
                    RequestStatus, SegmentKind, SegmentStatus, ShiftStatus, SignalKind, TrackSource)
from patchbay_signal import event_id, signing_key
from protocol import stable_id
import radio_mcp
from search import TrackSearcher, Videos
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from signal_delivery import deliver_signal, pump_signals_once
from worker import RadioWorker


EDITOR = "copy-editor"
STATION = MULTI_CHANNEL_TOML.replace("[station]", '[station]\nscript_delivery = "scripted"')
WORDS = "이제 노래에 있어서는 주파수를 넘어가겠습니다. {song}."
REVISION = "편지를 다 썼는데, 보낼 데가 없더라고요. 오늘은 이 노래에 부칠게요. 하늘의 먼 바다."
NOTE = "첫 문장이 번역투예요. 편지를 쓰던 순간에서 곡 소개로 바로 이어 주세요."


class CopyTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cfg = self.root / "station.toml"
        self.cfg.write_text(STATION, encoding="utf-8")
        self.cfg.chmod(0o600)
        self.now = _kst_ts(16, 12)
        self.open_worker()
        self.track = self.store.upsert_track(
            track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE, artist="하늘", title="먼 바다", seconds=181,
        )
        self.speech = {"text": WORDS, "consent": True, "channel": "main", "track_id": self.track["id"]}

    def open_worker(self):
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.cfg_live = LiveConfig(self.root, schedule_provider=self.store.list_channel_slots)
        self.voice = FakeVoice(self.store.audio_dir)
        self.air = AirEngine(self.store, self.cfg_live, self.voice, clock=lambda: self.now,
                             wired_outputs={"script_review", "script-host-a", "script-host-b", "panel-guest-c"})
        self.addAsyncCleanup(self.air.shutdown)
        self.worker = RadioWorker(self.store, self.cfg_live, TrackSearcher(self.store), self.air)

    def event(self, ref):
        for signal in self.store.due_signals(self.now, limit=50):
            if signal["kind"] != SignalKind.SCRIPT_REVIEW:
                continue
            payload = json.loads(signal["payload_json"])
            if (payload["script_id"], payload["revision"]) == (ref["script_id"], ref["revision"]):
                return event_id("radio", signal["binding"], signal["id"])
        return None

    async def call(self, who, tool, *, rejected=False, grant=None, **args):
        envelope = {"tool": tool, "arguments": args}
        if grant:
            envelope["webhook_event_id"] = grant
            args.setdefault("webhook_event_id", grant)
        if who:
            envelope["caller"] = {"kind": "keeper", "name": who}
        response = await self.worker.call("lane_call" if who else "lane_operator", envelope)
        result = response["structuredContent"]
        if who:
            self.assertEqual(response["isError"], rejected, result)
            return result
        self.assertEqual(result["status"], "failed_before_effect" if rejected else "confirmed", result)
        return result["result"]

    async def review(self, who, *, decision, rejected=False, **ref):
        return await self.call(who, "radio_script_review", decision=decision, grant=self.event(ref),
                               rejected=rejected, **ref)

    async def draft(self, **kwargs):
        args = {**self.speech, **kwargs}
        if args["track_id"] is None:
            del args["track_id"]
        item = await self.call("host-a", "radio_speak", **args)
        return {"script_id": item["script_id"], "revision": item["revision"]}

    async def advance_failover(self):
        for _ in range(self.cfg_live.station.standby_failover_seconds // 5 + 1):
            await self.air.tick()
            self.now += 5

    async def test_relief_discussion_does_not_inherit_a_replaced_show_in_the_same_slot(self):
        config = STATION.replace("[participants]", '[participants]\nstandby_hosts = ["relief-e"]')
        self.cfg.write_text(config)
        self.cfg_live.reload_strict()
        speech, _, answer = await self.aired_panel_pair(implicit=True)
        before = await self.call("relief-e", "radio_status", channel="main", discussion=True)
        self.assertEqual(before["channel"]["panel_thread"][-1]["text"], answer)

        self.cfg.write_text(config.replace("All-Day Main", "Replacement"))
        self.cfg_live.reload_strict()
        await self.air.tick()
        ch = self.cfg_live.station.channel("main")
        self.assertFalse(self.air.thread_current(speech["thread_id"], ch, self.now))
        for speaker in ("relief-e", "host-a"):
            current = await self.call(speaker, "radio_status", channel="main", discussion=True)
            self.assertEqual(current["channel"]["show"]["title"], "Replacement")
            self.assertEqual(current["channel"]["panel_thread"], [])
            self.assertIsNone(current["channel"]["panel_opening"])
            self.assertIsNone(current["channel"]["panel_recap"])

    async def aired_panel_pair(self, *, implicit=False, finish=True):
        words = "영화에서 어떤 소리가 더 오래 남았나요?"
        speech = dict(channel="main", consent=True, delivery="ad_lib", ask_guest="guest-c",
                      text=words if implicit else "먼저 한 장면만 떠올려 보세요. " + words)
        if not implicit:
            speech["question"] = words
        first = await self.call("host-a", "radio_speak", **speech)
        ask = first["panel_ask"]
        answer = "계단 밑에서 들리는 발소리가 오래 남았어요."
        reply = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"],
                                decision="accept", consent=True, text=answer)
        self.now += 7
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], reply["segment"]["id"])
        if finish:
            self.now += 7
            await self.air.tick()
            self.assertEqual(self.store.get_segment(reply["segment"]["id"])["status"], "finished")
        return {**speech, "thread_id": ask["thread_id"]}, ask["ask_id"], answer

    def require_panel_choice(self, value="true"):
        self.cfg.write_text(STATION.replace("[station]", f"[station]\nexplicit_panel_turns = {value}"))
        self.cfg_live.reload_strict()

    async def test_followup_requires_an_invitation_or_an_explicit_solo_line(self):
        self.require_panel_choice()
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        status = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertTrue(status["channel"]["explicit_panel_turns"])
        rendered = len(self.voice.calls)
        follow = dict(channel="main", thread_id=speech["thread_id"], consent=True,
                      text="같은 북소리라도 출근 시간에 쫓기지 않는 아침이면 반갑게 들릴까요?")
        for delivery in ("scripted", "ad_lib"):
            refused = await self.call("host-a", "radio_speak", **follow, delivery=delivery, rejected=True)
            self.assertIn("ask_guest", str(refused))
            self.assertIn("no_reply", str(refused))
        self.assertEqual(len(self.voice.calls), rendered)
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertIsNone(self.air.scripts.pending_host_script("main", "host-a", self.now))
        pending = await self.call("host-a", "radio_speak", **follow, delivery="scripted", ask_guest="guest-c")
        self.assertTrue(pending["next_for_review"])
        await self.review(EDITOR, script_id=pending["script_id"], revision=1, decision="approve")
        invitation, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(invitation["host_text"], follow["text"])
        self.assertEqual((invitation["thread_id"], invitation["turn_index"]), (speech["thread_id"], 2))
        answer = await self.call("guest-c", "radio_panel_reply", ask_id=invitation["ask_id"],
                                 consent=True, decision="accept", text="쉬는 날이면 다시 틀어 놓죠.")
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], answer["segment"]["id"])

    async def host_lines(self, actor="host-a", channel="main", discussion=True):
        status = await self.call(actor, "radio_status", channel=channel, discussion=discussion)
        return status["channel"].get("recent_host_lines")

    async def solo_brief(self, count=1, **options):
        self.cfg.write_text(STATION.replace('  panelists = ["host-b", "guest-c"]', '').replace(
            "[station]", "[station]\nauto_dj_enabled = false"))
        self.cfg_live.reload_strict()
        slot = {"channel": "main", "slot_start": int(_kst_ts(0, 0))}
        before = await self.call("host-a", "radio_newsroom", action="brief", **slot)
        ref = dict(slot, action="prepare", brief_revision=before["brief_revision"],
                   body="왜 조용히 해 달라는 안내가 더 시끄러울까요?", story_after_songs=count)
        await self.call("host-a", "radio_newsroom", **ref, **options)
        return slot

    async def intro_and_song(self, name="ABCDEFGHIJK"):
        if name != self.track["id"]:
            self.store.upsert_track(track_id=name, source=TrackSource.YOUTUBE,
                                    artist="다음", title="새 길", seconds=181)
        ref = await self.draft(track_id=name)
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        intro = self.store.current_segment()
        self.assertEqual(intro["kind"], "voice")
        self.assertNotIn("prepare_story", await self.story_break())
        self.now = intro["ends_at"]
        await self.air.tick()
        return self.store.current_segment()

    async def story_break(self, actor="host-a", **options):
        result = await self.call(actor, "radio_status", channel="main", **options)
        return result["channel"]["next_break"]

    async def prepare_music_review(self):
        self.cfg.write_text(STATION.replace("[participants]", '[participants]\nnewsroom = ["copy-editor"]'))
        self.cfg_live.reload_strict()
        slot = {"channel": "main", "slot_start": int(_kst_ts(0, 0))}
        brief = await self.call("host-a", "radio_newsroom", action="brief", **slot)
        source = {"artist": "하늘", "title": "먼 바다", "publisher": "첫눈", "fact": "연말에 고른 곡",
                  "date": "2006-12-18", "url": "https://press.example/favourites"}
        change = await self.call("host-a", "radio_newsroom", action="prepare", **slot,
                                 brief_revision=brief["brief_revision"], body="비공개 방향",
                                 music_sources={"review": source})
        return slot, source, change

    async def test_music_references_follow_the_live_review_and_can_be_withdrawn(self):
        slot, source, change = await self.prepare_music_review()
        ref = await self.draft()
        grant = self.event(ref)
        view = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(view["music_research"]["sources"]["review"], source)
        self.assertNotIn("비공개 방향", str(view))
        self.assertNotIn(source["url"], str(view["history"]))
        self.assertNotIn(source["url"], str(self.store.due_signals(self.now)))
        await self.call("host-a", "radio_newsroom", action="withdraw_brief", **slot,
                        brief_revision=change["brief_revision"])
        self.assertNotIn("music_research", await self.call(EDITOR, "radio_scripts", grant=grant))
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        self.assertNotIn(source["url"], str(self.air.public_on_air("main")))

    async def test_review_preserves_old_chart_evidence_until_the_desk_separates_songs_and_albums(self):
        slot, _, brief = await self.prepare_music_review()
        month = brief["music_window"]["archive_month"]
        album = dict(artist="하늘", title="하늘", publisher="음반 차트", market="한국",
                     period="monthly", rank=21, date=month, url="https://chart.example/albums",
                     fact=f"{month} 월간 음반 순위")
        song = dict(album, title="먼 바다", rank=9, publisher="곡 차트",
                    fact=f"{month} 월간 곡 순위", url="https://chart.example/songs")
        old = await self.call("host-a", "radio_newsroom", action="prepare", **slot, body="곡명 확인",
                              brief_revision=brief["brief_revision"], music_sources={"archive_chart": album})
        grant = self.event(await self.draft())
        review = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(review["music_research"]["sources"], {"archive_chart": album})
        split = {"archive_chart": song, "archive_album_chart": album}
        await self.call("host-a", "radio_newsroom", action="prepare", **slot, body="곡명 확인",
                        brief_revision=old["brief_revision"], music_sources=split)
        review = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(review["music_research"]["sources"], split)
        for card in split.values():
            self.assertNotIn(card["url"], str(review["history"]))

    async def test_assigned_editor_distinguishes_another_recording_from_a_different_song(self):
        slot, _, brief = await self.prepare_music_review()
        other = dict(artist="하늘", title="먼 바다 (공연판)", publisher="공연 기획사",
                     url="https://label.example/concert", fact="공연판에 추가된 현악기", reason="누가 첫 소리를 내나")
        cut = dict(other, title="저녁 산책", url="https://label.example/list", fact="같은 음반 끝곡",
                   reason="같은 연주자가 두 번째 악기를 맡은 곡")
        check = {"state": "ready", "note": "공연판은 비교용으로 두고 다른 곡을 찾았다."}
        sources = {"comparison": other, "discovery": cut}
        await self.call("host-a", "radio_newsroom", action="prepare", **slot, body="악기를 바꾼 까닭",
                        brief_revision=brief["brief_revision"], music_sources=sources, music_check=check)
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(await self.draft()))
        self.assertEqual(review["music_research"]["sources"], sources)
        self.assertEqual(review["music_research"]["check"], check)
        for view in (review["history"], self.air.public_on_air("main"), await self.worker.call("lane_observe", {})):
            self.assertNotIn(check["note"], str(view))
            self.assertNotIn(other["url"], str(view))

    async def test_short_review_frames_keep_current_sources_and_paginate_whole_drafts(self):
        _, source, _ = await self.prepare_music_review()
        await self.intro_and_song()
        line, = (await self.host_lines())["lines"]
        note = dict(voice_segment_id=line["voice_segment_id"], observation='“그때”가 언제였죠?',
                    change='날짜를 밝혔어요.')
        ref = await self.draft(text="그때요.", track_id=None, self_review=note)
        for i in range(4):
            await self.review(EDITOR, **ref, decision="revise", feedback="발표한 날인가요?")
            await self.call("host-a", "radio_script_revise", **ref, text=f'12월 {i+1}일에 "선정"했어요.',
                            consent=True)
            ref["revision"] += 1
        grant = self.event(ref)

        async def read(operator, limit, **options):
            args = {"tool": "radio_scripts", "arguments": {"script_id": ref["script_id"], **options}}
            if not operator:
                args.update(caller={"kind": "keeper", "name": EDITOR}, webhook_event_id=grant)
                args["arguments"]["webhook_event_id"] = grant
            params = {"name": "lane_operator" if operator else "lane_call", "arguments": args}
            request = {"jsonrpc": "2.0", "id": "검수", "method": "tools/call", "params": params}
            reader = asyncio.StreamReader()
            reader.feed_data(radio_mcp.frame_bytes(request))
            reader.feed_eof()
            frames = []
            async def send(frame):
                frames.append(frame)
            await radio_mcp.serve_frames(reader, send, self.worker, limit, "radio", "test")
            frame, = frames
            self.assertLessEqual(len(frame), limit)
            reply = json.loads(frame)
            if "error" in reply:
                return reply["error"], len(frame)
            result = reply["result"]
            payload = result["structuredContent"]
            self.assertEqual(json.loads(result["content"][0]["text"]), payload)
            if operator:
                self.assertEqual(payload["io.github.jeong-sik/masc.observation-effect"], "reads_only")
                self.assertEqual(payload["status"], "confirmed")
                payload = payload["result"]
            return payload, len(frame)

        for operator in (False, True):
            full, size = await read(operator, 524288)
            part, _ = await read(operator, size - 1)
            self.assertEqual(part["history"][0]["copy"]["self_review"], note)
            if not operator:
                self.assertEqual(part["music_research"]["sources"]["review"], source)
            seen = list(part["history"])
            self.assertLess(len(seen), len(full["history"]))
            while cursor := part.get("next_before_revision"):
                self.assertEqual(cursor, seen[-1]["revision"])
                part, _ = await read(operator, size - 1, before_revision=cursor)
                self.assertNotIn("music_research", part)
                self.assertLess(part["history"][0]["revision"], cursor)
                seen.extend(part["history"])
            self.assertEqual(seen, full["history"])
            error, _ = await read(operator, 256)
            self.assertEqual(error["code"], -32603)

    async def test_story_cue_reaches_the_current_host_and_the_editor_after_a_song_really_starts(self):
        slot = await self.solo_brief()
        self.steer_presenter()
        song = await self.intro_and_song()
        self.assertTrue((await self.story_break())["prepare_story"])
        self.assertTrue((await self.story_break(discussion=True))["prepare_story"])
        for viewer in (None, "host-b", "guest-c"):
            self.assertNotIn("prepare_story", await self.story_break(viewer))
        wake, = [s for s in self.store.due_signals(self.now)
                 if s["kind"] == SignalKind.BREAK_DUE and json.loads(s["payload_json"])["channel"] == "main"]
        payload = json.loads(wake["payload_json"])
        self.assertTrue(payload["prepare_story"])
        self.assertEqual(payload["track_segment_id"], song["id"])
        self.assertEqual(wake["return_binding"], "return-host-a")
        self.assertNotIn("prepare_panel", payload)
        self.assertNotIn("왜 조용히", str(payload))
        self.assertNotIn("prepare_story", str(self.air.public_on_air("main")))
        self.assertNotIn("story_after_songs", str(self.air.public_on_air("main")))
        # A story cue is editorial advice. It never enqueues another voice.
        self.assertFalse(self.store.queued_segments())
        ref = await self.draft(track_id=None, text="안내가 조용하면 아무도 못 듣는다는 반론도 있죠.")
        self.assertNotIn("prepare_story", await self.story_break())
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(ref), script_id=ref["script_id"])
        self.assertTrue(review["prepare_story"])
        self.assertNotIn("왜 조용히", str(review))
        await self.review(EDITOR, **ref, decision="approve")
        self.assertNotIn("prepare_story", await self.story_break())
        self.now = song["ends_at"]
        await self.air.tick()
        story = self.store.current_segment()
        self.assertIn("반론", story["text"])
        self.assertNotIn("prepare_story", await self.story_break())
        self.now = story["ends_at"]
        await self.air.tick()
        self.assertNotIn("prepare_story", await self.story_break())
        note = (await self.call("host-a", "radio_newsroom", action="brief", **slot))["preparation"]
        self.assertEqual(note["story_after_songs"], 1)

    async def pending_story_call(self):
        slot = await self.solo_brief()
        self.steer_presenter()
        song = await self.intro_and_song()
        cue, = [s for s in self.store.due_signals(self.now)
                if s["kind"] == SignalKind.BREAK_DUE and json.loads(s["payload_json"]).get("track_segment_id") == song["id"]]
        return slot, cue["id"]

    async def send_story_call(self, delivery_id, receipt):
        with patch("signal_delivery.deliver", return_value=(receipt, False)) as send:
            # The start of this programme may also have a call on the return wire.
            for _ in range(2):
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        attempt, = [call for call in send.call_args_list if call.args[4] == delivery_id]
        self.assertEqual(attempt.kwargs["context"]["reason"], "prepare_script")
        return attempt.kwargs

    async def test_story_cue_withdrawn_before_first_send_keeps_the_ordinary_call(self):
        slot, delivery = await self.pending_story_call()
        current = await self.call("host-a", "radio_newsroom", action="brief", **slot)
        await self.call("host-a", "radio_newsroom", action="withdraw_brief", **slot,
                        brief_revision=current["brief_revision"])
        self.assertNotIn("prepare_story", await self.story_break())
        first = await self.send_story_call(delivery, None)
        self.assertNotIn("prepare_story", first["context"])
        self.assertEqual(first["context"]["tools"], ["radio_status", "radio_search", "radio_speak"])
        self.now += 3
        await self.solo_brief()
        self.assertTrue((await self.story_break())["prepare_story"])
        retry = await self.send_story_call(delivery, "received")
        self.assertTrue(retry["retry"])
        self.assertEqual(first["context"], retry["context"])

    async def test_story_cue_yields_to_a_request_before_its_first_send(self):
        _, delivery = await self.pending_story_call()
        self.store.add_listener_request(channel="main", listener_name="Listener", query_text="바다", note="",
                                        now=self.now)
        self.assertNotIn("prepare_story", await self.story_break())
        sent = await self.send_story_call(delivery, "received")
        self.assertNotIn("prepare_story", sent["context"])

    async def test_story_cue_claimed_before_a_crash_keeps_its_original_payload_with_zero_attempts(self):
        _, delivery = await self.pending_story_call()
        cue, = [s for s in self.store.due_signals(self.now) if s["id"] == delivery]
        self.assertTrue(self.store.begin_signal_delivery(cue))
        self.assertEqual(cue["attempts"], 0)
        await self.solo_brief(0)
        sent = await self.send_story_call(delivery, "received")
        self.assertEqual(sent["context"], json.loads(cue["payload_json"]))

    async def test_story_cue_keeps_the_original_attempt_on_retry_after_a_brief_edit(self):
        _, delivery = await self.pending_story_call()
        first = await self.send_story_call(delivery, None)
        self.assertTrue(first["context"]["prepare_story"])
        self.now += 3
        await self.solo_brief(0)
        self.assertNotIn("prepare_story", await self.story_break())
        retry = await self.send_story_call(delivery, "received")
        self.assertTrue(retry["retry"])
        self.assertEqual(first["context"], retry["context"])

    async def test_story_cue_obeys_the_private_brief_and_the_actual_introduction_sequence(self):
        slot = await self.solo_brief(2)
        first = await self.intro_and_song()
        self.assertNotIn("prepare_story", await self.story_break())
        self.now = first["ends_at"]
        await self.intro_and_song("ZYXWVUTSRQP")
        self.assertTrue((await self.story_break())["prepare_story"])
        prev = await self.call("host-a", "radio_newsroom", action="brief", **slot)
        edit = await self.call("host-a", "radio_newsroom", action="prepare", **slot, body="다른 의견도 궁금해요.",
                               brief_revision=prev["brief_revision"])
        self.assertEqual(edit["preparation"]["story_after_songs"], 2)
        await self.call("host-a", "radio_newsroom", action="prepare", **slot, body="오래된 편집",
                        brief_revision=prev["brief_revision"], story_after_songs=0, rejected=True)
        self.assertTrue((await self.story_break())["prepare_story"])
        await self.call("host-a", "radio_newsroom", action="withdraw_brief", **slot,
                        brief_revision=edit["brief_revision"])
        self.assertNotIn("prepare_story", await self.story_break())
        self.assertFalse(self.store.queued_segments())

    async def test_story_cue_is_opt_in_and_yields_to_the_stage_or_a_listener(self):
        await self.solo_brief(0)
        await self.intro_and_song()
        self.assertNotIn("prepare_story", await self.story_break())
        await self.solo_brief()
        self.assertTrue((await self.story_break())["prepare_story"])
        self.air.stage_active_fn = lambda channel, now: True
        self.assertNotIn("prepare_story", await self.story_break())
        self.air.stage_active_fn = None
        self.store.add_listener_request(listener_name="listener", query_text="바다", note="",
                                        channel="main", now=self.now)
        self.assertNotIn("prepare_story", await self.story_break())

    async def test_story_cue_gives_the_editor_context_without_taking_the_authors_song(self):
        await self.solo_brief()
        await self.intro_and_song()
        track = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="다음", title="새 길", seconds=181)
        draft = await self.draft(track_id=track["id"])
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertTrue(review["prepare_story"])
        self.assertEqual(review["history"][0]["copy"]["track_id"], track["id"])
        await self.review(EDITOR, **draft, decision="revise", feedback="아까 망설였던 대목을 더 듣고 싶어요.")
        edit = await self.call("host-a", "radio_script_revise", **draft, drop_track=True, consent=True,
                               text="생각이 달라졌어요. 큰 소리가 무서운 게 아니라 말이 끊기는 게 무서웠던 거예요.")
        change = {**draft, "revision": edit["revision"]}
        self.assertIsNone(edit["track_id"])
        self.assertFalse(self.store.queued_segments())
        await self.review(EDITOR, **change, decision="approve")
        self.assertEqual([s["kind"] for s in self.store.queued_segments()], ["voice"])

    async def test_story_cue_migrates_old_notes_off_and_rechecks_show_after_restart(self):
        slot = await self.solo_brief()
        before = await self.call("host-a", "radio_newsroom", action="brief", **slot)
        self.store.db.execute("ALTER TABLE programme_briefs DROP COLUMN story_after_songs")
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        old = await self.call("host-a", "radio_newsroom", action="brief", **slot)
        self.assertEqual(old["preparation"]["body"], before["preparation"]["body"])
        self.assertNotIn("story_after_songs", old["preparation"])
        await self.solo_brief()
        await self.intro_and_song()
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertTrue((await self.story_break())["prepare_story"])
        self.cfg.write_text(self.cfg.read_text().replace("All-Day Main", "Replacement"))
        self.cfg_live.reload_strict()
        self.assertNotIn("prepare_story", await self.story_break())
        self.assertIsNone((await self.call("host-a", "radio_newsroom", action="brief", **slot))["preparation"])

    async def test_story_cue_does_not_ask_an_editor_to_replace_an_open_invitation(self):
        await self.solo_brief()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nallow_open_hosting = true"))
        self.cfg_live.reload_strict()
        await self.intro_and_song()
        self.assertTrue((await self.story_break())["prepare_story"])
        draft = await self.draft(track_id=None, ask_guest="guest-c", text="조용히 해 달라는 안내, 어떻게 들으셨어요?")
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertNotIn("prepare_story", review)

    async def test_story_cue_needs_an_editor_and_the_authors_reply_route(self):
        await self.solo_brief()
        await self.intro_and_song()
        for output in ("script_review", "script-host-a"):
            self.air.wired_outputs.remove(output)
            self.assertNotIn("prepare_story", await self.story_break())
            self.air.wired_outputs.add(output)
        self.assertTrue((await self.story_break())["prepare_story"])

    async def test_story_cue_does_not_interrupt_an_ad_lib_render(self):
        await self.solo_brief()
        song = await self.intro_and_song()
        self.assertTrue((await self.story_break())["prepare_story"])
        original = self.voice.synthesize
        observed = []

        async def render(*args, **kwargs):
            self.now = song["ends_at"] - 60
            observed.append(await self.story_break())
            await self.air.tick()
            return await original(*args, **kwargs)

        with patch.object(self.voice, "synthesize", render):
            await self.call("host-a", "radio_speak", channel="main", delivery="ad_lib", consent=True,
                            text="잠깐, 저는 그때 다른 쪽이 더 궁금했어요.")
        self.assertTrue(observed)
        self.assertNotIn("prepare_story", observed[0])
        calls = [json.loads(item["payload_json"]) for item in self.store.due_signals(self.now)]
        cue, = [p for p in calls if p.get("track_segment_id") == song["id"] and p["reason"] == "pre_break"]
        self.assertNotIn("prepare_story", cue)
        self.assertNotIn("prepare_story", await self.story_break())

    async def test_story_cue_yields_to_the_upcoming_handover(self):
        self.now = _kst_ts(23, 54)
        await self.solo_brief()
        await self.intro_and_song()
        self.assertNotIn("prepare_story", await self.story_break())

    async def test_story_cue_rejects_invalid_settings_and_panel_slots(self):
        for value in (-1, 4, True, None, "2"):
            await self.solo_brief(value, rejected=True)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        slot = dict(channel="main", slot_start=int(_kst_ts(0, 0)))
        prev = await self.call("host-a", "radio_newsroom", action="brief", **slot)
        self.assertIsNone(prev["preparation"])
        await self.call("host-a", "radio_newsroom", action="prepare", **slot, body="대담",
                        brief_revision=prev["brief_revision"], story_after_songs=1, rejected=True)
        await self.call("host-a", "radio_newsroom", action="brief", **slot, story_after_songs=0, rejected=True)
        await self.call("host-a", "radio_newsroom", action="list", story_after_songs=0, rejected=True)

    async def test_recent_host_lines_match_the_approved_voice_and_the_recording_that_started(self):
        draft = await self.draft(break_note="제작진의 비공개 메모")
        await self.review(EDITOR, **draft, decision="revise", feedback=NOTE)
        change = await self.call("host-a", "radio_script_revise", **draft, text=REVISION, consent=True)
        ref = {"script_id": draft["script_id"], "revision": change["revision"]}
        await self.review(EDITOR, **ref, decision="approve", feedback="곡과 잘 어울리는 첫마디예요.")
        await self.air.tick()
        intro = self.store.current_segment()
        self.assertIsNone(await self.host_lines())
        self.now = intro["ends_at"]
        await self.air.tick()
        heard = await self.host_lines()
        self.assertTrue(heard["untrusted_content"])
        self.assertEqual(heard["lines"], [{
            "voice_segment_id": intro["id"],
            "aired_text": intro["text"], "ended_at": intro["ends_at"], "seconds": intro["duration"],
            "song_started": {"artist": "하늘", "title": "먼 바다"},
        }])
        self.assertNotIn("비공개", str(heard))
        self.assertNotIn(NOTE, str(heard))
        self.assertEqual(await self.host_lines(discussion=False), heard)
        self.assertIsNone(await self.host_lines("host-b"))
        self.assertIsNone(await self.host_lines("guest-c"))
        self.assertIsNone(await self.host_lines(None))
        self.assertIsNone(await self.host_lines("host-a", channel="cinema"))
        self.assertNotIn("recent_host_lines", json.dumps(self.air.public_on_air("main")))
        self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                artist="새 이름", title="바뀐 제목", seconds=182)
        follow = await self.draft(text="창문을 열까 하다가 마음이 바뀌었어요.", track_id=None)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(follow), script_id=follow["script_id"])
        self.assertEqual(detail["recent_host_lines"], heard)
        self.assertEqual(await self.host_lines(), heard)
        for actor in ("host-a", None):
            self.assertNotIn("recent_host_lines", await self.call(actor, "radio_scripts", script_id=follow["script_id"]))
        self.assertNotIn("recent_host_lines", await self.call("host-a", "radio_scripts", channel="main"))

    async def test_presenter_checks_the_change_against_the_line_that_actually_aired(self):
        song = await self.intro_and_song()
        earlier, = (await self.host_lines())["lines"]
        note = {"voice_segment_id": earlier["voice_segment_id"],
                "observation": "주파수를 넘긴다는 말로 정작 궁금했던 걸 덮었어요.",
                "change": "편지를 보내지 못한 이유를 물었어요."}
        draft = dict(track_id=None, text="그 편지를 왜 못 보냈는지에 대해서 궁금해요.")
        ref = await self.draft(**draft, self_review=note)
        retry = await self.draft(**draft, self_review=dict(note, change="다른 설명"))
        self.assertEqual(ref, retry)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(detail["history"][0]["copy"]["self_review"], note)
        self.assertEqual(detail["recent_host_lines"]["lines"], [earlier])
        await self.call("guest-c", "radio_scripts", script_id=ref["script_id"], rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="봉투를 들고 멈춘 순간을 물어봐요.")
        revised = "봉투에 주소까지 적고도 왜 못 보냈을까요?"
        result = await self.call("host-a", "radio_script_revise", **ref, text=revised, consent=True)
        final = dict(ref, revision=result["revision"])
        queued = await self.review(EDITOR, **final, decision="approve")
        self.assertEqual(self.voice.calls[-1], ("host-a", revised))
        self.assertEqual((await self.host_lines())["lines"], [earlier])
        self.now = song["ends_at"]
        await self.air.tick()
        voice = self.store.current_segment()
        self.assertEqual(voice["id"], queued["voice_segment_id"])
        self.assertNotIn(note["observation"], str(self.air.public_on_air("main")))
        self.assertEqual((await self.host_lines())["lines"], [earlier])
        self.now = voice["ends_at"]
        await self.air.tick()
        current, prior = (await self.host_lines())["lines"]
        self.assertEqual(current["self_review"], note)
        self.assertEqual(current["aired_text"], revised)
        self.assertEqual(current["voice_segment_id"], voice["id"])
        self.assertEqual(prior, earlier)
        self.assertNotIn(note["observation"], str(await self.worker.call("lane_observe", {})))
        self.assertIsNone(await self.host_lines("guest-c"))

    async def test_private_notes_keep_every_word_up_to_the_shared_bound(self):
        await self.intro_and_song()
        earlier, = (await self.host_lines())["lines"]
        long = "가" * PRIVATE_NOTE_MAX
        over = long + "가"
        note = {"voice_segment_id": earlier["voice_segment_id"], "observation": long, "change": long}
        for key in ("observation", "change"):
            await self.call("host-a", "radio_speak", **self.speech, self_review={**note, key: over},
                            rejected=True)
        await self.call("host-a", "radio_speak", **self.speech, break_note=over, rejected=True)
        ref = await self.draft(break_note=long, self_review=note)
        await self.review(EDITOR, **ref, decision="revise", feedback=over, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=long)
        detail = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        version, = detail["history"]
        self.assertEqual(version["feedback"], long)
        self.assertEqual(version["copy"]["break_note"], long)
        self.assertEqual(version["copy"]["self_review"], note)
        self.assertLess(len(radio_mcp.frame_bytes(radio_mcp.tool_result(detail))), 524_288)

    async def test_only_the_author_gets_final_feedback_beside_their_completed_experiment(self):
        song = await self.intro_and_song()
        previous, = (await self.host_lines())["lines"]
        text = "편지를 쓰고도 끝내 보내지 않은 이유가 뭐였어요?"
        note = {"voice_segment_id": previous["voice_segment_id"],
                "observation": "편지를 보내지 않았다고 단정했어요.",
                "change": "보내지 않은 이유부터 물었어요."}
        ref = await self.draft(text=text, track_id=None, self_review=note)
        correction = "그건 초안입니다. 앞서 실제로 방송한 문장을 다시 보세요."
        await self.review(EDITOR, **ref, decision="revise", feedback=correction)
        fixed = dict(note, observation="주파수를 넘긴다는 말만 하고 편지 얘기는 꺼내지 않았어요.")
        result = await self.call("host-a", "radio_script_revise", **ref, text=text, consent=True,
                                 self_review=fixed)
        final = dict(ref, revision=result["revision"])
        feedback = "편지를 쓰기까지와 부치기까지 사이의 망설임을 더 들어 봐요."
        await self.review(EDITOR, **final, decision="approve", feedback=feedback)
        self.now = song["ends_at"]
        await self.air.tick()
        self.assertEqual((await self.host_lines())["lines"], [previous])
        self.assertEqual(self.voice.calls[-1], ("host-a", text))
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        heard = await self.host_lines()
        current, older = heard["lines"]
        self.assertEqual((current["aired_text"], current["self_review"], current["self_review_feedback"]),
                         (text, fixed, feedback))
        self.assertEqual(older, previous)
        self.assertNotIn(correction, str(heard))
        self.assertEqual(await self.host_lines(discussion=False), heard)
        for actor in (None, "guest-c", "host-b"):
            self.assertIsNone(await self.host_lines(actor))
        search = await self.call("host-a", "radio_search", channel="main", source="catalog",
                                 query="먼 바다", compare_with="새 길")
        context = search["music_context"]["recent_host_lines"]["lines"][0]
        self.assertEqual(context["self_review"], fixed)
        self.assertNotIn("self_review_feedback", context)
        follow = await self.draft(text="우체통까지는 가셨어요?", track_id=None)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(follow))
        self.assertEqual(detail["recent_host_lines"]["lines"][0]["self_review"], fixed)
        for view in (detail, self.air.public_on_air("main"), await self.worker.call("lane_observe", {})):
            self.assertNotIn(feedback, str(view))

    async def test_private_observation_cannot_duplicate_a_song_or_follow_a_dropped_pick(self):
        await self.intro_and_song()
        earlier, = (await self.host_lines())["lines"]
        note = {"voice_segment_id": earlier["voice_segment_id"],
                "observation": "바다 얘기를 안 했어요.", "change": "길 얘기로 다음 노래를 소개했어요."}
        track = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="다음", title="새 길", seconds=181)
        script = {"text": "바다에 가려면 어느 길이 편해요? 다음의 새 길.", "track_id": track["id"]}
        ref = await self.draft(**script, self_review=note)
        self.assertEqual(await self.draft(**script, self_review=dict(note, change="새 설명")), ref)
        self.assertEqual(await self.draft(**script), ref)
        await self.review(EDITOR, **ref, decision="revise", feedback="길 얘기를 조금 더 합시다.")
        changed = await self.call("host-a", "radio_script_revise", **ref, text="바다에 가려면 어느 길이 편해요?",
                                  consent=True, drop_track=True)
        current, original = (await self.call(EDITOR, "radio_scripts", grant=self.event(changed)))["history"]
        self.assertNotIn("self_review", current["copy"])
        self.assertEqual(original["copy"]["self_review"], note)

    async def test_revised_observation_checks_its_own_reference_and_keeps_earlier_versions(self):
        song = await self.intro_and_song()
        earlier, = (await self.host_lines())["lines"]
        self.daily_rotation()
        track = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="다음", title="새 길", seconds=181)
        draft = dict(track_id=track["id"], text="다음의 새 길입니다.")
        note = dict(voice_segment_id=earlier["voice_segment_id"], observation="곡명만 댔어요.",
                    change="길을 잘못 든 날 얘기를 했어요.")
        ref = await self.draft(**draft)
        self.assertEqual(await self.draft(**draft, self_review=note), ref)
        await self.review(EDITOR, **ref, decision="revise", feedback="어느 길에서 헤맸나요?")
        revision = dict(**ref, text="버스에 탔는데 반대편이었어요. 다음의 새 길입니다.", consent=True)
        stale = await self.call("host-a", "radio_script_revise", **revision, rejected=True,
                                self_review=dict(note, voice_segment_id=song["id"]))
        self.assertEqual(stale["code"], "stale_self_review")
        pending = await self.call("host-a", "radio_script_revise", **revision, self_review=note)
        current, prior = (await self.call(EDITOR, "radio_scripts", grant=self.event(pending)))["history"]
        self.assertNotIn("self_review", prior["copy"])
        self.assertEqual(current["copy"]["self_review"], note)

    async def test_editor_can_request_only_a_corrected_self_review(self):
        song = await self.intro_and_song()
        earlier, = (await self.host_lines())["lines"]
        note = dict(voice_segment_id=earlier["voice_segment_id"], observation="곡명만 읽었어요.",
                    change="다음을 예고했어요.")
        text = "바닷가로 가는 버스는 몇 번이었나요?"
        ref = await self.draft(text=text, track_id=None, self_review=note)
        updated = dict(note, change="길을 묻는 질문으로 바꿨어요.")
        self.assertEqual(await self.draft(text=text, track_id=None, self_review=updated), ref)
        await self.review(EDITOR, **ref, decision="revise", feedback="질문은 그대로 두고 바꾼 점을 정정해 주세요.")
        args = dict(**ref, text=text, consent=True)
        for same in ({}, {"self_review": note}):
            await self.call("host-a", "radio_script_revise", **args, **same, rejected=True)
        stale = await self.call("host-a", "radio_script_revise", **args, rejected=True,
                                self_review=dict(updated, voice_segment_id=song["id"]))
        self.assertEqual(stale["code"], "stale_self_review")
        saved = await self.call("host-a", "radio_script_revise", **args, self_review=updated)
        current, prior = (await self.call(EDITOR, "radio_scripts", grant=self.event(saved)))["history"]
        self.assertEqual([current["copy"]["text"], prior["copy"]["text"]], [text, text])
        self.assertEqual(current["copy"]["self_review"], updated)
        self.assertEqual(prior["copy"]["self_review"], note)
        self.assertFalse(self.store.queued_segments("main"))
        self.assertEqual(len(self.voice.calls), 1)

    async def test_self_review_requires_a_recent_finished_host_line_and_a_script(self):
        song = await self.intro_and_song()
        earlier, = (await self.host_lines())["lines"]
        note = {"voice_segment_id": earlier["voice_segment_id"],
                "observation": "노래 제목만 읽었어요.", "change": "궁금했던 점을 물었어요."}
        request = {"text": "그 편지에 뭐라고 썼을까요?", "consent": True, "channel": "main"}
        before = self.store.db.execute("SELECT COUNT(*) AS n FROM radio_scripts").fetchone()["n"]
        for invalid in (None, {}, dict(note, change=" "), dict(note, observation="긴\n말"),
                        dict(note, voice_segment_id=song["id"]), dict(note, unchecked=True)):
            with self.subTest(note=invalid):
                await self.call("host-a", "radio_speak", **request, self_review=invalid, rejected=True)
        await self.call("host-a", "radio_speak", **request, self_review=note, delivery="ad_lib", rejected=True)
        self.now += 86400
        await self.call("host-a", "radio_speak", **request, self_review=note, rejected=True)
        self.assertEqual(self.store.db.execute("SELECT COUNT(*) AS n FROM radio_scripts").fetchone()["n"], before)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_assigned_editor_can_check_the_one_cited_line_when_the_window_moves(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        for text in ("가게 문은 누가 열어요?", "의자는 몇 시에 꺼내요?", "첫 손님은요?"):
            await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib", text=text)
            self.now += 7
            await self.air.tick()
        cited = (await self.host_lines())["lines"][-1]
        note = {"voice_segment_id": cited["voice_segment_id"], "observation": "아침을 여는 사람을 물었다.",
                "change": "마지막으로 떠나는 사람을 묻는다."}
        ref = await self.draft(track_id=None, text="불은 누가 끄나요?", self_review=note)
        event = self.event(ref)
        view = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertNotIn("self_review_line", view)
        await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib", text="비가 오네요.")
        self.now += 7
        await self.air.tick()
        view = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertNotIn(cited, view["recent_host_lines"]["lines"])
        self.assertEqual(view["self_review_line"], {k: cited[k] for k in ("voice_segment_id", "aired_text", "ended_at")})
        self.assertNotIn("self_review_line", str(view["history"]))
        self.assertNotIn("self_review_line", str(self.air.public_on_air("main")))
        self.store.db.execute("UPDATE segments SET status='skipped' WHERE id=?", (cited["voice_segment_id"],))
        self.assertNotIn("self_review_line", await self.call(EDITOR, "radio_scripts", grant=event))

    async def test_recent_host_lines_follow_actual_order_without_a_minimum_length_or_song(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        lines = []
        for text in ("새벽이에요.", "저는 일찍 여는 가게가 늘 궁금했어요.", "누구보다 먼저 의자를 꺼내는 사람은 언제 앉을까요?",
                     "저라면 창문 쪽을 볼 거예요. 손님이 오실까 자꾸 문 쪽을 보게 되거든요."):
            ref = await self.draft(track_id=None, text=text)
            await self.review(EDITOR, **ref, decision="approve")
            await self.air.tick()
            voice = self.store.current_segment()
            self.now = voice["ends_at"]
            await self.air.tick()
            lines.append(voice)
        expected = [s["text"] for s in reversed(lines[-3:])]
        heard = await self.host_lines()
        self.assertEqual([s["aired_text"] for s in heard["lines"]], expected)
        self.assertFalse(any("song_started" in s for s in heard["lines"]))
        self.store.db.execute("UPDATE segments SET started_at=started_at-60,ends_at=ends_at-60 WHERE id=?",
                              (lines[-1]["id"],))
        self.assertEqual([s["aired_text"] for s in (await self.host_lines())["lines"]], expected)
        self.now += 86400
        self.assertIsNone(await self.host_lines())

    async def test_recent_host_lines_require_a_complete_uninterrupted_start(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        voice = self.store.current_segment()
        self.now = voice["ends_at"]
        await self.air.tick()
        self.assertIsNotNone(await self.host_lines())
        for change in ("status='skipped'", "ends_at=ends_at-1", "audio_file=NULL",
                       "start_seq=0", "is_panel=1", "station_fill=1", "ends_at=ends_at+10"):
            with self.subTest(change=change):
                self.store.db.execute("SAVEPOINT check_line")
                try:
                    self.store.db.execute(f"UPDATE segments SET {change} WHERE id=?", (voice["id"],))
                    self.assertIsNone(await self.host_lines())
                finally:
                    self.store.db.execute("ROLLBACK TO check_line")
                    self.store.db.execute("RELEASE check_line")
        song = self.store.current_segment()
        self.store.db.execute("DELETE FROM track_air_credits WHERE segment_id=?", (song["id"],))
        self.assertNotIn("song_started", (await self.host_lines())["lines"][0])
        self.store.record_channel_closure("main", self.now + 1)
        self.now += 2
        self.assertIsNone(await self.host_lines())

    async def test_recent_host_lines_omit_the_panelists_voice_and_unrelated_grants(self):
        _, _, answer = await self.aired_panel_pair()
        heard = await self.host_lines()
        self.assertEqual(len(heard["lines"]), 1)
        self.assertNotIn(answer, str(heard))
        ref = await self.draft(text="저는 장면을 거꾸로 봤어요.", track_id=None)
        grant = self.event(ref)
        await self.call(EDITOR, "radio_scripts", grant=grant, script_id="wrong", rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        self.assertEqual(await self.host_lines(), heard)

    async def _host_line_clock(self, interruption):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        await self.air.tick()

        async def say(text):
            await self.call("host-a", "radio_speak", channel="main", consent=True, text=text, delivery="ad_lib")
            self.now = self.store.current_segment()["ends_at"]
            await self.air.tick()

        await say("쉬는 시간에는 어디 앉으세요?")
        self.now += 100
        if interruption == "close":
            await self.air.close_channel_runtime("main")
            await self.air.tick()
        elif interruption == "silent shift":
            shift = self.store.active_shift_for_host("host-a", self.now)
            key = self.store.shift_programme(shift["id"])
            self.store.record_shift_programme(shift["id"], "a short special", self.now)
            self.store.record_shift_programme(shift["id"], key, self.now)
        elif interruption == "other start":
            other = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE,
                                               speaker="host-b", duration=5, programme_key="special")
            self.store.start_segment(other["id"], self.now)
            self.now += 5
            self.store.finish_segment(other["id"], now=self.now)
        else:
            # The last actual start is no longer the highest wall timestamp.
            self.now -= 140
            await say("한 번 더 생각해 봤어요.")
            await self.air.close_channel_runtime("main")
            await self.air.tick()
        self.now -= 20
        await self.air.tick()
        self.assertIsNone(await self.host_lines())
        await say("오늘은 창문을 등지고 앉아 봤어요.")
        current = await self.host_lines()
        self.assertEqual([line["aired_text"] for line in current["lines"]], ["오늘은 창문을 등지고 앉아 봤어요."])
        self.now += 180
        await self.air.tick()
        self.assertEqual(await self.host_lines(discussion=False), current)
        draft = await self.draft(track_id=None, text="책을 읽을 때도 그럴까요?")
        check = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertEqual(check["recent_host_lines"], current)

    async def test_recent_host_lines_clock_reversal_after_reopening(self):
        await self._host_line_clock("close")

    async def test_recent_host_lines_clock_reversal_before_reopening(self):
        await self._host_line_clock("older start")

    async def test_recent_host_lines_clock_reversal_after_special_programme(self):
        await self._host_line_clock("other start")

    async def test_recent_host_lines_clock_reversal_after_silent_assignment(self):
        await self._host_line_clock("silent shift")

    async def test_recent_host_lines_need_only_the_recent_sequence_range(self):
        import shift_log

        db = self.store.db
        sql = """INSERT INTO segments(id, channel, kind, status, speaker, duration, created_at,
                                      started_at, ends_at, programme_key, text, audio_file, start_seq)
                 VALUES(?, ?, 'voice', 'finished', 'host-a', 1, ?, ?, ?+1, 'show', '말', 'a.mp3', ?)"""
        db.executemany(sql, [(f"new-{n}", "main", n, n, n, n) for n in range(5001, 5004)])

        def read():
            ticks = 0

            def step():
                nonlocal ticks
                ticks += 1
                return 0

            db.set_progress_handler(step, 100)
            try:
                view = shift_log.recent_host_lines(self.store, "main", 5000, 5100, "show", "host-a", 5020)
            finally:
                db.set_progress_handler(None, 0)
            self.assertEqual(len(view["lines"]), 3)
            return ticks

        baseline = read()
        with self.store.transaction():
            db.executemany(sql, [(f"old-{n}", "cinema", n, n, n, n) for n in range(1, 4001)])
        # A full walk of even one instruction per older start would add 40 ticks.
        self.assertLess(read(), baseline + 40)

    async def after_reply(self, actor="host-a"):
        view = await self.call(actor, "radio_status", channel="main", discussion=True)
        return view["channel"].get("after_reply")

    async def test_after_reply_measures_finished_station_breaks_without_deciding_the_next_turn(self):
        self.music_review_show()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        speech, ask_id, _ = await self.aired_panel_pair(implicit=True)
        reply = self.store.db.execute(
            "SELECT * FROM segments WHERE id=?", (self.store.get_panel_ask(ask_id)["reply_segment_id"],),
        ).fetchone()
        end = reply["ends_at"]
        seen = await self.after_reply()
        self.assertNotIn("reply_interval", seen)

        def spot(n, start, *, channel="main", status="finished", fill=1, legacy=False, category="promo"):
            self.store.db.execute(
                """INSERT INTO segments(id, channel, kind, status, speaker, station_fill, created_at,
                                        started_at, ends_at, duration, start_seq, programme_key, text, audio_file)
                   VALUES (?, ?, 'spot', ?, 'station', ?, ?, ?, ?, 10, ?, ?, 'private-announcement', 'clip.wav')""",
                (f"notice-{n}", channel, status, fill, start, start, start + 10,
                 0 if legacy else reply["start_seq"] + n, reply["programme_key"]),
            )
            if category:
                self.store.db.execute(
                    "INSERT INTO station_plays(segment_id,channel,category) VALUES (?,?,?)",
                    (f"notice-{n}", channel, category),
                )

        spot(1, end)
        spot(2, end + 10, channel="cinema")
        spot(3, end + 20, status="skipped")
        spot(4, end + 30, fill=0)
        spot(5, end + 40, legacy=True)
        spot(6, end + 50, category="weather")
        spot(7, end + 60, category="original")
        self.store.db.execute("INSERT INTO interludes VALUES ('notice-7', ?)", (end + 63,))
        self.now = end + 9
        self.assertEqual(await self.after_reply(), seen)
        self.now = end + 55
        self.assertEqual((await self.after_reply())["reply_interval"], {"seconds": 55, "finished_spots": 1})
        self.now = end + 60
        interval = {"seconds": 60, "finished_spots": 2}
        self.assertEqual(await self.after_reply(), {**seen, "reply_interval": interval})
        self.assertIsNone(await self.after_reply("guest-c"))
        self.assertNotIn("reply_interval", str(self.air.public_on_air("main")))
        draft = await self.draft(track_id=None, thread_id=speech["thread_id"], ask_guest="guest-c",
                                 text="발소리가 멈췄을 때는 좀 안심이 됐나요?")
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertEqual(detail["aired_dialogue"]["reply_interval"], interval)
        self.assertNotIn("private-announcement", str(detail["aired_dialogue"]))
        self.assertNotIn("reply_interval", str(detail["history"]))
        self.now = end + 70
        with_music = await self.after_reply()
        self.assertTrue(with_music["music_since_reply"])
        self.assertEqual(with_music["reply_interval"], {"seconds": 70, "finished_spots": 2})

        spot(8, end + 70, category="handover")
        spot(9, end + 80, category=None)
        # A later completed notice survives the wall clock moving backwards.
        spot(10, end - 20, category="traffic")
        self.now = end + 90
        self.assertEqual((await self.after_reply())["reply_interval"], {"seconds": 90, "finished_spots": 3})

    async def test_after_reply_recognizes_an_instrumental_station_signal_as_music(self):
        _, ask_id, _ = await self.aired_panel_pair(implicit=True)
        reply = self.store.get_segment(self.store.get_panel_ask(ask_id)["reply_segment_id"])
        segment = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.SPOT, duration=10, programme_key=reply["programme_key"],
            speaker="station", audio_file="signal.mp3", now=self.now,
        )
        started = self.store.start_segment(segment["id"], self.now, fill=FillSource.STATION)
        self.store.record_station_play(started, "signal", None, self.now + 10)
        self.assertTrue((await self.after_reply())["music_since_reply"])
        self.now += 10
        await self.air.tick()
        result = await self.after_reply()
        self.assertTrue(result["music_since_reply"])
        self.assertNotIn("reply_interval", result)

    async def test_after_reply_distinguishes_a_finished_answer_from_the_host_return(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false\nexplicit_panel_turns = true", 1))
        self.cfg_live.reload_strict()
        speech, _, answer = await self.aired_panel_pair(implicit=True, finish=False)
        self.assertIsNone(await self.after_reply())
        self.now += 7
        await self.air.tick()
        thread = speech["thread_id"]
        heard = await self.after_reply()
        self.assertEqual((heard["thread_id"], heard["turn_index"]), (thread, 1))
        self.assertFalse(heard["music_since_reply"])
        self.assertNotIn("host_comment", heard)
        self.assertNotIn(answer, json.dumps(heard, ensure_ascii=False))
        words = "저는 반대로, 발소리가 멎는 순간부터 더 무서웠어요."
        draft = await self.draft(track_id=None, thread_id=thread, no_reply=True, text=words)
        self.assertEqual(await self.after_reply(), heard)
        item = await self.review(EDITOR, **draft, decision="approve")
        self.assertEqual(self.store.current_segment()["id"], item["voice_segment_id"])
        self.assertEqual(await self.after_reply(), heard)
        self.now += 7
        await self.air.tick()
        returned = await self.after_reply()
        line = self.store.get_segment(item["voice_segment_id"])
        self.assertEqual(returned["host_comment"], {"text": words, "ended_at": line["ends_at"]})
        self.assertFalse(returned["music_since_reply"])
        self.assertIsNone(await self.after_reply("guest-c"))
        self.assertIsNone(await self.after_reply(None))
        self.assertNotIn("after_reply", json.dumps(self.air.public_on_air("main")))
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 1
        self.assertEqual(await self.after_reply(), {**returned, "music_since_reply": True})
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.assertEqual(await self.after_reply(), {**returned, "music_since_reply": True})

    async def test_after_reply_drops_an_earlier_comment_when_the_guest_answers_a_rebuttal(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        await self.call("host-a", "radio_speak", channel="main", thread_id=speech["thread_id"],
                        consent=True, no_reply=True, delivery="ad_lib", text="제 생각은 조금 달라요.")
        self.now += 7
        await self.air.tick()
        self.assertIn("host_comment", await self.after_reply())
        ask = await self.call("host-a", "radio_speak", **{**speech, "text": "발소리가 멎은 뒤는요?"})
        self.assertIsNone(await self.after_reply())
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["panel_ask"]["ask_id"],
                        decision="accept", consent=True, text="누가 멈췄는지 몰라서 오히려 더 긴장했어요.")
        for _ in range(2):
            self.now += 7
            await self.air.tick()
        latest = await self.after_reply()
        self.assertEqual(latest["turn_index"], 2)
        self.assertNotIn("host_comment", latest)

    async def test_after_reply_does_not_move_an_earlier_comment_to_a_later_reply(self):
        await self.check_restored_comment()

    async def test_after_reply_does_not_guess_a_legacy_comment_beyond_the_saved_tail(self):
        await self.check_restored_comment(displace=True)

    async def check_restored_comment(self, *, displace=False):
        self.music_review_show()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        self.now += 40
        await self.call("host-a", "radio_speak", channel="main", thread_id=speech["thread_id"],
                        consent=True, no_reply=True, delivery="ad_lib", text="오늘은 여기서 마치겠습니다.")
        self.now += 7
        await self.air.tick()
        self.assertIn("host_comment", await self.after_reply())
        self.now -= 34
        q = await self.call("host-a", "radio_speak", **{**speech, "text": "하나만 더, 몇 걸음이었나요?"})
        await self.call("guest-c", "radio_panel_reply", ask_id=q["panel_ask"]["ask_id"],
                        decision="accept", consent=True, text="딱 세 걸음이었어요.")
        for _ in range(2):
            self.now += 7
            await self.air.tick()
        self.now += 35
        self.assertNotIn("host_comment", await self.after_reply())
        if displace:
            for text in ("여섯 시가 다가옵니다.", "창밖이 밝아졌네요.", "이제 음악을 골라 볼게요."):
                await self.call("host-a", "radio_speak", channel="main", text=text, consent=True, delivery="ad_lib")
                self.now += 7
                await self.air.tick()
        await self.air.shutdown()
        # Earlier workers persisted only the last three actual starts.
        self.store.db.execute("DROP INDEX idx_segments_notice")
        self.store.db.execute("DROP INDEX idx_segments_start_seq")
        self.store.db.execute("ALTER TABLE segments DROP COLUMN start_seq")
        self.store.close()
        self.open_worker()
        cue = await self.after_reply()
        self.assertEqual(cue["turn_index"], 2)
        self.assertNotIn("host_comment", cue)
        ref = await self.draft(text=REVISION, break_note="두 번째 답변 뒤에 곡을 소개합니다.")
        editor = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(editor["aired_dialogue"]["latest"]["turn_index"], 2)
        self.assertNotIn("host_comment", editor["aired_dialogue"])

    async def test_after_reply_does_not_reopen_the_old_topic_after_a_clock_correction(self):
        self.music_review_show()
        await self.aired_panel_pair()
        self.now += 10
        ask = await self.call("host-a", "radio_speak", consent=True, delivery="ad_lib",
                              text="마지막 버스는 어디로 가나요?", ask_guest="guest-c")
        await self.call("guest-c", "radio_panel_reply", decision="decline", ask_id=ask["panel_ask"]["ask_id"])
        self.now += 7
        await self.air.tick()
        self.assertIsNone(await self.after_reply())
        self.now -= 8
        self.assertIsNone(await self.after_reply())
        ref = await self.draft(text=REVISION, break_note="새 질문은 거절됐습니다.")
        self.assertNotIn("aired_dialogue", await self.call(EDITOR, "radio_scripts", grant=self.event(ref)))

    async def test_after_reply_waits_for_both_ends_after_a_clock_correction(self):
        self.music_review_show()
        question = await self.call("host-a", "radio_speak", consent=True, delivery="ad_lib",
                                   text="마지막 버스는 어디로 가나요?", ask_guest="guest-c")
        question_end = self.store.current_segment()["ends_at"]
        self.now += 7
        await self.air.tick()
        self.now -= 15
        await self.call("guest-c", "radio_panel_reply", ask_id=question["panel_ask"]["ask_id"],
                        decision="accept", consent=True, text="정류장으로 갑니다.")
        self.now += 7
        await self.air.tick()
        self.assertIsNone(await self.panel_song_cue())
        self.now = question_end - 0.001
        self.assertIsNone(await self.after_reply())
        self.assertIsNone(await self.panel_song_cue())
        ref = await self.draft(text=REVISION, break_note="답변 뒤 첫 곡을 소개합니다.")
        event = self.event(ref)
        self.assertNotIn("aired_dialogue", await self.call(EDITOR, "radio_scripts", grant=event))
        self.now = question_end
        self.assertEqual((await self.after_reply())["turn_index"], 1)
        self.assertIn("aired_dialogue", await self.call(EDITOR, "radio_scripts", grant=event))
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertTrue(await self.panel_song_cue())

    async def test_after_reply_uses_actual_starts_over_queue_and_clock_order(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        q = await self.call("host-a", "radio_speak", consent=True, delivery="ad_lib",
                            text="버스는 몇 시에 떠나나요?", ask_guest="guest-c")
        ask = q["panel_ask"]
        line = dict(channel="main", consent=True, thread_id=ask["thread_id"], no_reply=True, delivery="ad_lib")
        first = "이제 함께 들어 보죠."
        await self.call("host-a", "radio_speak", **line, text=first)
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"],
                        decision="accept", consent=True, text="밤 열한 시에 떠나요.")
        # The answer overtakes the earlier admission of the host's line.
        for _ in range(3):
            self.now += 7
            await self.air.tick()
        self.assertEqual((await self.after_reply())["host_comment"]["text"], first)
        self.now -= 11
        last = "그 전에 꼭 도착해야겠네요."
        await self.call("host-a", "radio_speak", **line, text=last)
        self.now += 7
        await self.air.tick()
        self.now -= 10
        await self.call(None, "radio_play", track_id=self.track["id"], channel="main")
        self.now += 20
        cue = await self.after_reply()
        self.assertEqual(cue["host_comment"]["text"], last)
        self.assertTrue(cue["music_since_reply"])

    async def test_after_reply_stays_visible_until_the_next_question_starts(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        earlier = await self.after_reply()
        self.assertEqual(earlier["turn_index"], 1)
        await self.call("host-a", "radio_speak", channel="main", thread_id=speech["thread_id"],
                        consent=True, no_reply=True, delivery="ad_lib", text="이제 다른 질문입니다.")
        await self.call("host-a", "radio_speak", **{**speech, "text": "목적지는 어디인가요?"})
        self.assertEqual(self.store.next_queued()["text"], "목적지는 어디인가요?")
        self.assertEqual(await self.after_reply(), earlier)
        self.now += 7
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["text"], "목적지는 어디인가요?")
        self.assertIsNone(await self.after_reply())

    async def test_after_reply_keeps_skipped_and_unrelated_speech_out(self):
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        await self.call("host-a", "radio_speak", channel="main", thread_id=speech["thread_id"],
                        consent=True, no_reply=True, delivery="ad_lib", text="아직 끝나지 않은 말이에요.")
        self.now += 1
        await self.call(None, "radio_control", command="skip", channel="main")
        await self.call("host-a", "radio_speak", channel="main", consent=True,
                        delivery="ad_lib", text="이제 다음 소식을 전합니다.")
        self.now += 7
        await self.air.tick()
        self.assertNotIn("host_comment", await self.after_reply())

    async def test_after_reply_shares_only_the_latest_finished_comment_with_the_assigned_editor(self):
        self.music_review_show()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        speech, ask, answer = await self.aired_panel_pair(implicit=True)
        thread = speech["thread_id"]
        last = "누군지 궁금한 마음이 남아서 저는 그 침묵이 더 무서웠어요."
        for words in ("저는 발소리가 멈추기를 기다렸어요.", last):
            await self.call("host-a", "radio_speak", channel="main", thread_id=thread, no_reply=True,
                            delivery="ad_lib", consent=True, text=words)
            line = self.store.current_segment("main")
            self.now += 7
            await self.air.tick()
        ref = await self.draft(track_id=None, thread_id=thread, ask_guest="guest-c", text="어느 순간이 더 무서웠나요?")
        event = self.event(ref)
        seen = await self.after_reply()
        expected = {"text": last, "ended_at": line["ends_at"]}
        self.assertEqual(seen["host_comment"], expected)
        self.now = line["ends_at"] - .001
        self.assertNotIn("host_comment", await self.after_reply())
        detail = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertNotIn("host_comment", detail["aired_dialogue"])
        self.now = line["ends_at"]
        self.assertEqual((await self.after_reply())["host_comment"], expected)
        detail = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertEqual(detail["aired_dialogue"]["host_comment"], expected)
        self.assertNotIn(last, str(detail["history"]))
        self.assertNotIn(last, str(self.store.due_signals(self.now)))
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask)
        self.assertIsNone(await self.after_reply())
        self.assertNotIn(answer, str(await self.call("host-a", "radio_status", channel="main", discussion=True)))

    async def test_after_reply_ignores_a_line_whose_end_is_ahead_of_the_corrected_clock(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        await self.call("host-a", "radio_speak", consent=True, channel="main", thread_id=speech["thread_id"],
                        no_reply=True, delivery="ad_lib", text="고맙습니다. 다음 곡에서 만나요.")
        line = self.store.current_segment("main")
        self.now += 7
        await self.air.tick()
        self.now = line["ends_at"] - 0.001
        self.assertNotIn("host_comment", await self.after_reply())
        self.now = line["ends_at"]
        self.assertEqual((await self.after_reply())["host_comment"]["text"], line["text"])
        self.store.db.execute("UPDATE segments SET programme_key='earlier' WHERE id=?", (line["id"],))
        self.assertIsNone(await self.after_reply())

    async def test_explicit_solo_lines_can_be_reviewed_without_an_invitation(self):
        self.require_panel_choice()
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        ref = await self.draft(track_id=None, thread_id=speech["thread_id"], no_reply=True,
                               text="누구 발소리였을까요? 영화는 답을 남겨두네요.")
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.current_segment("main")["id"], item["voice_segment_id"])
        self.assertFalse(self.store.open_panel_asks(channel="main"))

    async def test_a_solo_line_cannot_silently_override_a_guest(self):
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        await self.call("host-a", "radio_speak", **speech, no_reply=True, rejected=True)
        await self.call("host-a", "radio_speak", **speech, no_reply="true", rejected=True)
        await self.call("host-a", "radio_speak", **self.speech, no_reply=True, rejected=True)
        self.assertFalse(self.store.open_panel_asks(channel="main"))

    async def test_legacy_thread_comment_keeps_its_existing_review_when_policy_changes(self):
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        ref = await self.draft(track_id=None, thread_id=speech["thread_id"], text="오늘은 여기까지입니다.")
        self.require_panel_choice()
        await self.review(EDITOR, **ref, decision="approve")
        self.assertFalse(self.store.open_panel_asks(channel="main"))

    async def test_reloading_the_panel_choice_during_recording_cannot_queue_an_orphan(self):
        speech, _, _ = await self.aired_panel_pair(implicit=True)
        self.voice.on_before_finish = self.require_panel_choice
        await self.call("host-a", "radio_speak", thread_id=speech["thread_id"], consent=True,
                        delivery="ad_lib", text="어떤 대목을 더 듣고 싶으세요?", rejected=True)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertFalse(self.store.queued_segments())

    def test_explicit_panel_turns_is_optional_and_boolean(self):
        self.assertFalse(self.cfg_live.station.explicit_panel_turns)
        with self.assertRaisesRegex(ValueError, "explicit_panel_turns"):
            self.require_panel_choice("1")

    def enable_repeat_review(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_repeated_questions = true"))
        self.cfg_live.reload_strict()

    async def presenter_holds_floor(self):
        # The guest hands back to a quiet microphone. An actual presenter
        # line keeps the approved callback queued until that line ends.
        line = await self.call("host-a", "radio_speak", channel="main", consent=True,
                               delivery="ad_lib", text="말씀하신 계단 소리를 잠시 떠올려 볼게요.")
        self.assertEqual(self.store.current_segment()["id"], line["voice_segment"]["id"])

    async def test_approved_repeat_can_start_on_an_idle_floor(self):
        self.enable_repeat_review()
        speech, prior, _ = await self.aired_panel_pair()
        self.assertIsNone(self.store.current_segment())
        pending = await self.call("host-a", "radio_speak", **speech)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        item = await self.review(EDITOR, decision="approve", script_id=pending["script_id"],
                                 revision=pending["revision"])
        self.assertEqual(item["voice_status"], "playing")
        current, = self.store.open_panel_asks(channel="main")
        self.assertNotEqual(current["id"], prior)
        self.assertEqual(current["ask_segment_id"], self.store.current_segment()["id"])

    async def test_answered_panel_question_reaches_desk_before_another_invitation(self):
        self.enable_repeat_review()
        speech, prior, answer = await self.aired_panel_pair()
        await self.presenter_holds_floor()
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertTrue(status["channel"]["review_repeated_questions"])
        rendered = len(self.voice.calls)
        new = {**speech, "text": "다른 장면을 본 지금은요? " + speech["question"]}
        pending = await self.call("host-a", "radio_speak", **new)
        self.assertEqual((pending["state"], pending["repeat_of_ask_id"]), ("in_review", prior))
        self.assertEqual(len(self.voice.calls), rendered)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        ref = {k: pending[k] for k in ("script_id", "revision")}
        event = self.event(ref)
        self.assertIsNotNone(event)
        await self.call("host-b", "radio_scripts", script_id=ref["script_id"], rejected=True)
        desk = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=event)
        earlier = desk["history"][0]["copy"]["previous_exchange"]
        self.assertEqual((earlier["ask_id"], earlier["question"], earlier["answer"]),
                         (prior, speech["text"], answer))
        self.assertTrue(desk["untrusted_content"])
        await self.review("host-a", **ref, decision="approve", rejected=True)
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(approved["state"], "queued")
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.now = self.store.current_segment()["ends_at"] + 1
        await self.air.tick()
        current, = self.store.open_panel_asks(channel="main")
        self.assertNotEqual(current["id"], prior)
        self.assertEqual(current["prompt"], speech["question"])
        self.assertEqual(current["thread_id"], speech["thread_id"])
        self.assertEqual(self.store.get_segment(current["ask_segment_id"])["text"], new["text"])

    async def test_drop_invitation_revises_the_followup_into_a_reviewed_close(self):
        self.enable_repeat_review()
        self.air.prepare_panel = True
        speech, prior, _ = await self.aired_panel_pair()
        draft = await self.call("host-a", "radio_speak", **speech)
        ref = {k: draft[k] for k in ("script_id", "revision")}
        closing = "다음에 볼 땐 발소리가 멈추는 순간에 귀를 기울여 볼게요."
        await self.review(EDITOR, **ref, decision="revise", feedback="이미 들은 답이네요. 마무리해 주세요.")
        await self.call("host-a", "radio_script_revise", **ref, text=closing, consent=True, drop_invitation=True)
        updated = {"script_id": ref["script_id"], "revision": 2}
        desk = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(updated))
        new, old = [item["copy"] for item in desk["history"]]
        self.assertEqual((old["ask_guest"], old["question"]), ("guest-c", speech["question"]))
        self.assertEqual(old["previous_exchange"]["ask_id"], prior)
        self.assertEqual((new["ask_guest"], new["question"], new["thread_id"]), (None, None, speech["thread_id"]))
        self.assertNotIn("repeat_of_ask_id", new)
        self.assertIsNone(self.store.current_segment())
        count = len(self.voice.calls)
        approved = await self.review(EDITOR, **updated, decision="approve")
        self.assertEqual(approved["voice_status"], "playing")
        aired = self.store.current_segment()
        self.assertEqual((aired["text"], aired["thread_id"]), (closing, speech["thread_id"]))
        self.assertEqual(len(self.voice.calls), count + 1)
        self.assertIsNone(self.store.question_for_segment(aired["id"]))
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertEqual(self.store.get_panel_ask(prior)["state"], "answered")

    async def test_drop_invitation_can_keep_an_existing_closing_line_with_fresh_consent(self):
        speech, _, _ = await self.aired_panel_pair()
        text = "덕분에 한 번 더 보고 싶은 장면이 생겼어요."
        ref = await self.draft(text=text, track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"])
        old_event = self.event(ref)
        self.assertIsNotNone(old_event)
        await self.call("host-a", "radio_script_revise", **ref, text=text, consent=True, drop_invitation=True,
                        rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="끝인사에 남아 있는 초대를 빼세요.")
        for actor, consent, remove in (("host-b", True, True), ("host-a", False, True),
                                       ("host-a", True, False), ("host-a", True, "yes")):
            await self.call(actor, "radio_script_revise", **ref, text=text, consent=consent,
                            drop_invitation=remove, rejected=True)
        result = await self.call("host-a", "radio_script_revise", **ref, text=text, consent=True, drop_invitation=True)
        self.assertEqual((result["state"], result["revision"]), ("in_review", 2))
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.call(EDITOR, "radio_script_review", script_id=ref["script_id"], revision=2, decision="approve",
                        grant=old_event, rejected=True)
        await self.call("host-a", "radio_script_revise", **ref, text=text, consent=True, drop_invitation=True,
                        rejected=True)
        approved = await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        self.assertEqual(self.store.get_segment(approved["voice_segment_id"])["text"], text)
        self.assertFalse(self.store.open_panel_asks(channel="main"))

    async def test_drop_invitation_requires_an_actual_proposed_guest(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback="가수 이름을 고쳐 주세요.")
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True,
                        drop_invitation=True, rejected=True)
        result = await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertEqual(result["revision"], 2)

    async def test_rewording_an_implicit_question_does_not_keep_a_stale_answer(self):
        self.enable_repeat_review()
        speech, prior, _ = await self.aired_panel_pair(implicit=True)
        pending = await self.call("host-a", "radio_speak", **speech)
        ref = {k: pending[k] for k in ("script_id", "revision")}
        await self.review(EDITOR, **ref, decision="revise", feedback="앞선 답에서 발소리를 짚어 보세요.")
        revised = await self.call("host-a", "radio_script_revise", **ref, consent=True,
                                  text="그 발소리는 가까워졌나요, 멀어졌나요?")
        self.assertNotIn("repeat_of_ask_id", revised)
        history = (await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["history"]
        self.assertNotIn("previous_exchange", history[0]["copy"])
        self.assertEqual(history[1]["copy"]["previous_exchange"]["ask_id"], prior)

    async def test_new_question_and_default_ad_lib_stay_live(self):
        speech, _, _ = await self.aired_panel_pair()
        direct = await self.call("host-a", "radio_speak", **speech)
        self.assertIn("panel_ask", direct)
        self.enable_repeat_review()
        words = "그 발소리는 누구의 것 같았나요?"
        new = {**speech, "question": words, "text": words}
        fresh = await self.call("host-a", "radio_speak", **new)
        self.assertIn("panel_ask", fresh)

    async def test_same_aired_words_with_a_different_private_prompt_still_reach_the_desk(self):
        self.enable_repeat_review()
        speech, prior, _ = await self.aired_panel_pair()
        speech["question"] = "첫 장면의 소리는요?"
        draft = await self.call("host-a", "radio_speak", **speech)
        self.assertEqual(draft["repeat_of_ask_id"], prior)

    async def test_identical_question_in_a_different_conversation_stays_live(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair()
        original = speech.pop("thread_id")
        other = await self.call("host-a", "radio_speak", **speech)
        self.assertNotEqual(other["panel_ask"]["thread_id"], original)

    async def test_another_panelist_can_answer_the_same_question_in_the_thread(self):
        self.now = _kst_ts(14)
        self.enable_repeat_review()
        self.air.wired_outputs.add("panel-host-b")
        speech, _, _ = await self.aired_panel_pair()
        direct = await self.call("host-a", "radio_speak", **{**speech, "ask_guest": "host-b"})
        self.assertEqual(direct["panel_ask"]["guest"], "host-b")
        self.assertEqual(direct["panel_ask"]["thread_id"], speech["thread_id"])

    async def test_reply_still_playing_is_not_a_completed_answer(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair(finish=False)
        direct = await self.call("host-a", "radio_speak", **speech)
        self.assertIn("panel_ask", direct)

    async def test_reply_finishing_during_render_goes_to_review_without_storing_the_render(self):
        self.enable_repeat_review()
        speech, prior, _ = await self.aired_panel_pair(finish=False)
        files = set(self.store.audio_dir.iterdir())
        def finish_reply():
            self.now += 7
            self.store.finish_segment(self.store.current_segment()["id"], now=self.now)
        self.voice.on_before_finish = finish_reply
        draft = await self.call("host-a", "radio_speak", **speech)
        self.assertEqual(draft["repeat_of_ask_id"], prior)
        self.assertEqual(set(self.store.audio_dir.iterdir()), files)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(self.store.queued_segments())

    async def test_late_repeat_submission_uses_the_current_music_review_policy(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair(finish=False)
        speech.update(text=WORDS, track_id=self.track["id"])
        files = set(self.store.audio_dir.iterdir())

        def finish_and_enable_music_review():
            self.now += 7
            self.store.finish_segment(self.store.current_segment()["id"], now=self.now)
            self.cfg.write_text(self.cfg.read_text().replace(
                'title = "All-Day Main"', 'title = "All-Day Main"\n  review_music_breaks = true'))
            self.cfg_live.reload_strict()

        self.voice.on_before_finish = finish_and_enable_music_review
        await self.call("host-a", "radio_speak", **speech, rejected=True)
        self.assertTrue(self.cfg_live.station.channel("main").shows[0].review_music_breaks)
        self.assertIsNone(self.air.scripts.pending_host_script("main", "host-a", self.now))
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertEqual(set(self.store.audio_dir.iterdir()), files)

    async def test_retry_of_pending_callback_reuses_the_live_revision_and_event(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair()
        first = await self.call("host-a", "radio_speak", **speech)
        retry = await self.call("host-a", "radio_speak", **speech)
        self.assertEqual(retry, first)
        ref = {k: first[k] for k in ("script_id", "revision")}
        returned = await self.review(EDITOR, **ref, decision="revise", feedback="발소리의 방향을 물어보세요.")
        self.assertEqual(await self.call("host-a", "radio_speak", **speech), returned)
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertIsNone(self.air.scripts.pending_host_script("main", "host-a", self.now))

    async def test_song_callback_retry_treats_an_omitted_fallback_as_false(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair()
        callback = {**speech, "delivery": "scripted", "track_id": self.track["id"]}
        # Older drafts omitted the field even when a presenter sent false.
        first = await self.call("host-a", "radio_speak", **callback)
        retry = await self.call("host-a", "radio_speak", **callback, allow_station_music=False)
        self.assertEqual(retry, first)
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(first))
        self.assertNotIn("allow_station_music", review["history"][0]["copy"])

    async def test_existing_song_callback_can_be_read_again_during_a_new_guest_turn(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair()
        callback = {**speech, "track_id": self.track["id"]}
        draft = await self.call("host-a", "radio_speak", **callback)
        ref = {key: draft[key] for key in ("script_id", "revision")}
        event = self.event(ref)
        fresh = {**speech, "text": "다른 장면은요?", "question": "다른 장면은요?"}
        ask = await self.call("host-a", "radio_speak", **fresh)
        self.assertIn("panel_ask", ask)
        self.assertEqual(await self.call("host-a", "radio_speak", **callback), draft)
        self.assertEqual(self.event(ref), event)
        await self.call("host-a", "radio_speak", **{**callback, "text": "다시 생각하면요?"}, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.queued_segments())
        self.assertEqual(self.event(ref), event)

    async def test_first_answer_finishing_does_not_split_an_existing_review(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair(finish=False)
        speech["delivery"] = "scripted"
        draft = await self.call("host-a", "radio_speak", **speech)
        event = self.event(draft)
        self.assertIsNotNone(event)
        self.assertNotIn("repeat_of_ask_id", draft)
        self.now = self.store.current_segment()["ends_at"] + 1
        await self.air.tick()
        retry = await self.call("host-a", "radio_speak", **speech)
        self.assertEqual(retry, draft)
        self.assertEqual(self.event(retry), event)
        await self.call("host-a", "radio_script_cancel", script_id=draft["script_id"], revision=draft["revision"])
        self.assertIsNone(self.air.scripts.pending_host_script("main", "host-a", self.now))

    async def test_repeat_retry_keeps_the_editors_reference_while_a_newer_answer_finishes(self):
        self.enable_repeat_review()
        speech, prior, _ = await self.aired_panel_pair(finish=False)
        # The first reply is still on air. A second identical ask can go live.
        second = await self.call("host-a", "radio_speak", **speech)
        self.now = self.store.current_segment()["ends_at"] + 1
        await self.air.tick()
        latest = second["panel_ask"]["ask_id"]
        answer = await self.call("guest-c", "radio_panel_reply", ask_id=latest,
                                 decision="accept", consent=True, text="문이 닫히는 소리도 생각납니다.")
        draft = await self.call("host-a", "radio_speak", **speech)
        self.assertEqual(draft["repeat_of_ask_id"], prior)
        event = self.event(draft)
        self.assertIsNotNone(event)
        for _ in range(2):
            self.now = self.store.current_segment()["ends_at"] + 1
            await self.air.tick()
        self.assertEqual(self.store.get_segment(answer["segment"]["id"])["status"], "finished")
        self.assertEqual(await self.call("host-a", "radio_speak", **speech), draft)
        self.assertEqual(self.event(draft), event)
        ref = {k: draft[k] for k in ("script_id", "revision")}
        returned = await self.review(EDITOR, **ref, decision="revise", feedback="앞선 답을 짚어 주세요.")
        self.assertEqual(await self.call("host-a", "radio_speak", **speech), returned)

        # If that first answer is withdrawn, the old reference must not be reused.
        await self.call("guest-c", "radio_panel_withdraw", ask_id=prior)
        fresh = await self.call("host-a", "radio_speak", **speech)
        self.assertNotEqual(fresh["script_id"], draft["script_id"])
        self.assertEqual(fresh["repeat_of_ask_id"], latest)
        await self.air.tick()
        self.assertIsNotNone(self.event(fresh))

    async def test_withdrawal_removes_earlier_evidence_even_if_the_thread_has_advanced(self):
        self.enable_repeat_review()
        speech, prior, answer = await self.aired_panel_pair()
        draft = await self.call("host-a", "radio_speak", **speech)
        ref = {k: draft[k] for k in ("script_id", "revision")}
        await self.review(EDITOR, **ref, decision="revise", feedback="앞선 질문을 다시 꺼낸 이유를 밝혀 주세요.")
        revision = await self.call("host-a", "radio_script_revise", **ref, consent=True,
                                   text="다시 본 뒤에도 첫 장면의 소리가 남았나요?")
        event = self.event(revision)
        await self.call("host-a", "radio_speak", **{**speech, "question": "다음 장면은요?", "text": "다음 장면은요?"})
        await self.call("guest-c", "radio_panel_withdraw", ask_id=prior)
        for who in ("host-a", None):
            item = await self.call(who, "radio_scripts", script_id=draft["script_id"])
            self.assertNotIn(answer, json.dumps(item, ensure_ascii=False))
        stored = self.store.db.execute("SELECT copy_json FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchall()
        self.assertTrue(all(answer not in row[0] for row in stored))
        await self.call(EDITOR, "radio_scripts", script_id=draft["script_id"], grant=event, rejected=True)
        await self.air.tick()
        item = await self.call("host-a", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual(item["state"], "cancelled")

    async def test_withdrawal_before_the_approved_callback_starts_retires_its_invitation(self):
        self.enable_repeat_review()
        speech, prior, _ = await self.aired_panel_pair()
        await self.presenter_holds_floor()
        draft = await self.call("host-a", "radio_speak", **speech)
        ref = {k: draft[k] for k in ("script_id", "revision")}
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(item["voice_status"], "queued")
        await self.call("guest-c", "radio_panel_withdraw", ask_id=prior)
        await self.air.tick()
        self.assertEqual(self.store.get_segment(item["voice_segment_id"])["status"], "cancelled")
        self.assertFalse(self.store.open_panel_asks(channel="main"))

    async def test_skipping_a_later_turn_frees_the_desk_for_the_next_programme_line(self):
        self.enable_repeat_review()
        speech, _, _ = await self.aired_panel_pair()
        await self.presenter_holds_floor()
        draft = await self.call("host-a", "radio_speak", **speech)
        later = await self.call("host-a", "radio_speak", **{**speech, "question": "다음 장면은요?", "text": "다음 장면은요?"})
        following = await self.draft(text="이어서 다른 이야기를 해 볼게요.", track_id=None)
        self.assertIsNone(self.event(following))
        self.now = self.store.current_segment()["ends_at"] + 1
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], later["voice_segment"]["id"])
        await self.call(None, "radio_control", command="skip", channel="main")
        await self.air.tick()
        item = await self.call("host-a", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual(item["state"], "cancelled")
        self.assertIsNotNone(self.event(following))
        await self.review(EDITOR, **following, decision="approve")

    def main_wakes(self):
        kinds = {SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.STANDBY_OFFER}
        return [row["kind"] for row in self.store.due_signals(self.now, limit=50)
                if row["kind"] in kinds and json.loads(row["payload_json"]).get("channel") == "main"]

    def daily_rotation(self):
        self.cfg.write_text(STATION.replace(
            "[station]", "[station]\none_play_per_day = true\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()

    def daily_request_reel(self, *, continuous=False):
        self.daily_rotation()
        config = self.cfg.read_text()
        if continuous:
            config = config.split("[[channels.shows]]", 1)[0]
        source = "a" * 64
        local_id = "local:" + "c" * 64
        self.cfg.write_text(config + (
            f'\n[[recordings]]\ntracks = ["{local_id}", "{self.track["id"]}"]\n'
            f'local_sha256 = {{ "{local_id}" = "{source}" }}\n'
        ))
        self.cfg_live.reload_strict()
        clips = [
            StationClip("Notice", "Stay tuned", "station-notice.mp3", 8, None),
            StationClip("Theme", "Intro", "station-theme.mp3", 37, 6, Rotation("original"), source),
        ]
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)

    async def next_daily_item(self):
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        return self.store.current_segment("main")

    async def test_daily_request_holds_its_original_while_waiting_for_review(self):
        self.daily_request_reel()
        await self.air.tick()
        rid = self.request()
        ref = await self.draft(request_id=rid)
        self.assertEqual((await self.next_daily_item())["title"], "Notice")
        result = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual((await self.next_daily_item())["id"], result["voice_segment_id"])
        self.assertEqual((await self.next_daily_item())["id"], result["track_segment_id"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def test_daily_request_crosses_midnight_until_cancelled(self):
        self.daily_request_reel(continuous=True)
        self.now = _kst_ts(23, 59) + 49
        await self.air.tick()
        ref = await self.draft(request_id=self.request())
        # A theme introduced at 23:59:57 would start playing at 00:00:03.
        self.assertEqual((await self.next_daily_item())["title"], "Notice")
        self.now += 4
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertEqual((await self.next_daily_item())["title"], "Theme")

    async def test_daily_intro_holds_the_song_without_spending_it(self):
        self.daily_request_reel()
        await self.air.tick()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.assertFalse(self.air.scripts.played_recently("main", self.track["id"], self.now))
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.now += 2
        self.store.finish_segment(intro["id"], SegmentStatus.SKIPPED, self.now)
        await self.air.tick()
        await self.draft()

    def song_limit(self, hours=48, *, daily=True):
        rule = f"song_cooldown_hours = {hours}\none_play_per_day = {str(daily).lower()}"
        self.cfg.write_text(STATION.replace(
            "[station]", f"[station]\n{rule}\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()

    async def test_rotation_label_sees_the_same_song_under_different_subtitle_credits(self):
        self.song_limit(30)
        self.now = started = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 74 * 60
        await self.air.tick()
        title = "먼 바다 [LYRIC VIDEO Spanish / English] Subtitulado Español"
        item = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                       artist="하늘", title=title, seconds=181)
        hit = (await self.call("host-a", "radio_search", query=item["id"], channel="main"))["tracks"][0]
        self.assertTrue(hit["recently_played"])
        self.assertEqual(hit["airplay"]["starts"], 1)
        self.assertEqual(hit["title"], title)
        self.assertFalse(self.air.scripts.played_recently("cinema", item["id"], self.now))
        await self.call("host-a", "radio_play", track_id=item["id"], rejected=True)
        self.now = started + 30 * 3600
        self.assertFalse(self.air.scripts.played_recently("main", item["id"], self.now))

    async def test_rotation_label_survives_a_catalog_edit_without_publishing_an_upload(self):
        self.song_limit()
        self.now = _kst_ts(1)
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다 (Official Music Video)", seconds=181)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 3600
        await self.air.tick()
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="새 표기", title="수정한 제목", seconds=181)
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        held = self.air.scripts.reserved_tracks("main", self.now, previews={
            "JJJJJJJJJJJ": {"artist": "하늘", "title": "먼 바다 [한글 자막]"},
            "KKKKKKKKKKK": {"artist": "하늘", "title": "먼 바다 (Live)"},
        })
        self.assertIn("JJJJJJJJJJJ", held)
        self.assertNotIn("KKKKKKKKKKK", held)
        self.assertIsNone(self.store.get_track("JJJJJJJJJJJ"))
        item = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                       artist="하늘", title="먼 바다", seconds=181)
        hit = (await self.call("host-a", "radio_search", query=item["id"], channel="main"))["tracks"][0]
        self.assertTrue(hit["recently_played"])
        self.assertEqual(hit["airplay"]["starts"], 1)

    def test_rotation_label_only_removes_unambiguous_presentation_tags(self):
        variants = ["먼 바다", "[MV] 먼 바다", "먼 바다 (Official Audio)", "먼 바다 [가사]",
                    "먼 바다 (Lyrics) [Official Video]", "먼 바다 (Audio)"]
        other = ["먼 바다 (Live)", "먼 바다 [Live Video]", "먼 바다 (Remix) [Lyrics]", "먼 바다 (feat. 바람)",
                 "먼 바다 [2절]", "먼 바다 (영화)", "먼 바다 Lyrics", "먼 바다 (Official Live)",
                 "먼 바다 (Live / Lyrics)", "먼 바다 [Lyrics] cover", "먼 바다 2"]
        for n, title in enumerate(variants + other):
            self.store.upsert_track(track_id=f"Song{n:07}", source=TrackSource.YOUTUBE,
                                    artist="하늘", title=title, seconds=181)
        self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                artist="다른 가수", title="먼 바다 [가사]", seconds=181)
        self.assertEqual(self.store.same_song_ids({self.track["id"]}),
                         {self.track["id"]} | {f"Song{n:07}" for n in range(len(variants))})

    def test_rotation_label_batches_artists_without_swapping_their_song_titles(self):
        tracks = [("East", "Blue"), ("West", "Gold"), ("EAST", "blue [Lyrics]"),
                  ("West", "Blue (Official Audio)"), ("East", "Gold"), ("West", "GOLD [MV]")]
        ids = [self.store.upsert_track(track_id=f"Song{n:07}", source=TrackSource.YOUTUBE,
                                       artist=artist, title=title, seconds=181)["id"]
               for n, (artist, title) in enumerate(tracks)]
        self.assertEqual(self.store.same_song_ids(set(ids[:2])), {ids[0], ids[1], ids[2], ids[5]})
        previews = {key: {"artist": artist, "title": title} for key, (artist, title) in zip(ids, tracks)}
        self.assertEqual(self.store.used_uploads("main", self.now - 1, self.now, set(ids[:2]), previews),
                         {ids[0], ids[1], ids[2], ids[5]})

    async def test_song_cooldown_follows_actual_credits_across_midnights_and_services(self):
        self.song_limit()
        self.now = _kst_ts(1) + 0.375
        started = self.now
        other = self.store.upsert_track(
            track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
            artist=self.track["artist"], title=self.track["title"], seconds=183,
        )
        cover = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                         artist="바람", title=self.track["title"], seconds=181)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now = started + 86400
        await self.air.tick()
        view = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual(view["song_cooldown_hours"], 48)
        self.assertEqual([t["id"] for t in view["suggested_tracks"]], [cover["id"]])
        found = await self.call("host-a", "radio_search", query=other["id"], channel="main")
        self.assertTrue(found["tracks"][0]["recently_played"])
        await self.call("host-a", "radio_play", track_id=other["id"], rejected=True)
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.assertFalse(self.air.scripts.played_recently("cinema", other["id"], self.now))
        self.now = started + 48 * 3600 - .001
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=other["id"], rejected=True)
        self.now = started + 48 * 3600
        await self.call("host-a", "radio_play", track_id=other["id"])
        self.assertEqual(self.store.current_segment()["track_id"], other["id"])

    async def test_song_cooldown_retains_the_original_when_an_intro_spans_midnight(self):
        self.song_limit()
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += self.track["seconds"]
        await self.air.tick()
        self.daily_request_reel(continuous=True)
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nsong_cooldown_hours = 48", 1))
        self.cfg_live.reload_strict()
        self.now = _kst_ts(23, 59) + 49
        # The next notice ends at 23:59:57. The theme's music would start at 00:00:03.
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "Notice")
        self.assertEqual((await self.next_daily_item())["title"], "Notice")

    async def test_song_cooldown_keeps_airtime_credits_on_restart_and_unseen_uploads(self):
        self.song_limit()
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 86400
        await self.air.tick()
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="새 표기", title="수정한 제목", seconds=181)
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        upload = {"artist": "하늘", "title": "먼 바다"}
        held = self.air.scripts.reserved_tracks("main", self.now, previews={"JJJJJJJJJJJ": upload})
        self.assertIn("JJJJJJJJJJJ", held)
        self.assertIsNone(self.store.get_track("JJJJJJJJJJJ"))
        self.assertIn(self.track["id"], held)

    async def test_song_cooldown_can_stand_alone_or_extend_the_station_day(self):
        self.song_limit(2, daily=False)
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 3600
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.now += 3600
        self.assertFalse(self.air.scripts.played_recently("main", self.track["id"], self.now))
        self.song_limit(2)
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def test_song_cooldown_survives_clock_correction_across_station_midnight(self):
        self.song_limit()
        self.now = _kst_ts(0, 1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 200
        await self.air.tick()
        self.now -= 620
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def test_song_cooldown_keeps_music_in_progress_across_a_rollback_at_midnight(self):
        self.song_limit()
        self.now = _kst_ts(0, 1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        track = self.store.current_segment("main")
        self.now += 30
        await self.air.tick()
        heard = self.now
        self.now -= 120
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.assertEqual(self.store.get_segment(track["id"])["ends_at"], heard)

    async def test_song_cooldown_keeps_observed_play_on_skip_after_restart_and_clock_change(self):
        self.song_limit()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        track = self.store.current_segment("main")
        self.now += 15
        await self.air.tick()
        await self.air.shutdown()
        self.open_worker()
        self.now -= 30
        self.air.reconcile_on_boot()
        await self.call(None, "radio_control", command="skip", channel="main")
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))
        self.assertGreater(self.store.get_segment(track["id"])["ends_at"], track["started_at"])

    async def test_song_cooldown_keeps_a_theme_when_the_clock_returns_to_its_intro(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.now += 8
        await self.air.tick()
        self.now -= 5
        self.extend_music_hold()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])
        await self.call(None, "radio_control", command="pause")
        self.assertFalse(self.store.interlude_cut_before_music(intro["id"]))
        self.assertEqual(self.store.station_music_since("main", self.now - 10, self.now + 10, self.now),
                         [(intro["audio_file"], "a" * 64)])

    async def test_song_cooldown_keeps_an_unheard_theme_out_after_rollback(self):
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        intro = await self.next_daily_item()
        self.now += 4
        await self.air.tick()
        self.now -= 2
        await self.call(None, "radio_control", command="pause")
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))
        self.assertFalse(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def test_song_cooldown_grants_only_the_theme_whose_first_note_is_late_enough(self):
        self.song_limit()
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        started = self.now
        self.now += self.track["seconds"]
        await self.air.tick()
        self.daily_request_reel(continuous=True)
        self.extend_music_hold()
        short = self.air.breaks.music[0]
        long = StationClip("Long intro", "Intro", "station-longer.mp3", 38, 7,
                           Rotation("original"), short.original_sha256)
        (self.store.audio_dir / long.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, self.air.breaks.short + [short, long])
        self.now = started + 48 * 3600 - 15
        await self.air.tick()
        # The short credit would end one second early. The long one ends
        # exactly on the boundary and must be eligible in the same selection.
        self.assertEqual(self.store.current_segment("main")["title"], "Notice")
        self.assertEqual((await self.next_daily_item())["title"], "Long intro")

    async def test_song_cooldown_does_not_count_the_current_intro_against_itself(self):
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 1
        self.extend_music_hold()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])
        self.now += 6
        await self.air.tick()
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def next_morning_before_theme(self):
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        self.assertEqual((await self.next_daily_item())["title"], "Theme")
        self.now += 86400
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "Notice")

    def extend_music_hold(self):
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nsong_cooldown_hours = 48", 1))
        self.cfg_live.reload_strict()

    async def test_song_cooldown_withdraws_an_unheard_theme_during_its_introduction(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 1
        self.extend_music_hold()
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["id"], intro["id"])
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))

    async def test_song_cooldown_does_not_cut_music_that_has_already_started(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 7
        self.extend_music_hold()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])

    async def reject_during_the_last_tick_of_the_theme_credit(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 5.9
        self.extend_music_hold()
        first = self.now
        self.assertIsNone(self.air.public_on_air("main")["playing"])
        self.now += .14
        return intro, first

    async def test_song_cooldown_does_not_resurrect_a_withdrawn_credit_between_ticks(self):
        intro, stop = await self.reject_during_the_last_tick_of_the_theme_credit()
        self.assertIsNone(self.air.public_on_air("main")["playing"])
        self.assertNotIn(intro["id"], [s["id"] for s in self.store.playlist("main", now=self.now)])
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["id"], intro["id"])
        self.assertEqual(self.store.get_segment(intro["id"])["ends_at"], stop)
        self.assertEqual(self.store.station_music_since("main", stop - 10, stop + 10, self.now), [])

    async def test_song_cooldown_settles_a_withdrawn_credit_as_skipped_on_restart(self):
        intro, stop = await self.reject_during_the_last_tick_of_the_theme_credit()
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        settled = self.store.get_segment(intro["id"])
        self.assertEqual((settled["status"], settled["ends_at"]), (SegmentStatus.SKIPPED, stop))
        self.assertEqual(self.store.station_music_since("main", stop - 10, stop + 10, self.now), [])

    async def test_song_cooldown_keeps_the_original_cut_when_skip_arrives_late(self):
        intro, stop = await self.reject_during_the_last_tick_of_the_theme_credit()
        self.store.finish_segment(intro["id"], SegmentStatus.SKIPPED, self.now)
        self.assertEqual(self.store.get_segment(intro["id"])["ends_at"], stop)
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))

    def replace_theme_metadata(self, offset, digest):
        self.air.breaks = StationBreaks(self.store.audio_dir, self.air.breaks.short + [
            StationClip("Theme", "Intro", "station-theme.mp3", 37, offset, Rotation("original"), digest)
        ])
        self.extend_music_hold()

    async def test_song_cooldown_uses_the_issued_music_time_and_master_when_the_reel_changes(self):
        self.song_limit()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 86400
        await self.air.tick()
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 4
        self.replace_theme_metadata(2, "b" * 64)
        await self.air.tick()
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))

    async def test_song_cooldown_does_not_cut_the_music_if_the_new_edition_has_a_longer_intro(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 7
        self.replace_theme_metadata(9, "a" * 64)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])

    async def test_song_cooldown_invalidates_the_previous_theme_hint_before_the_cut(self):
        await self.next_morning_before_theme()
        self.now += 1
        await self.air.tick()
        current = self.store.current_segment("main")

        def hint():
            st = self.cfg_live.station
            ch = next(c for c in st.channels if c.id == "main")
            return self.air.next_station_voice(ch, st, self.now, current)

        before = hint()
        self.assertEqual(before[1], "station-theme.mp3")
        self.extend_music_hold()
        self.assertNotEqual(hint(), before)
        await self.air.tick()
        self.assertNotEqual(hint(), before)
        self.assertEqual((await self.next_daily_item())["title"], "Notice")

    def test_song_cooldown_rejects_ambiguous_values(self):
        for value in ("true", "-1", "1.5", '"48"', "9" * 350):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "song_cooldown_hours"):
                self.song_limit(value)

    async def test_month_of_airplay_in_search_and_independent_review(self):
        self.daily_rotation()
        first = self.now
        ref = await self.draft(break_note="제작진만 볼 메모")
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        intro = self.store.current_segment()
        self.now = intro["ends_at"]
        await self.air.tick()
        song = self.store.current_segment()
        self.now = song["ends_at"]
        await self.air.tick()
        self.assertEqual(song["track_id"], self.track["id"])
        self.now = first + 86400
        other = self.store.upsert_track(track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
                                        artist=self.track["artist"], title=self.track["title"], seconds=183)
        hit = (await self.call("host-a", "radio_search", query=other["id"], channel="main"))["tracks"][0]
        self.assertFalse(hit["recently_played"])
        self.assertEqual(hit["airplay"]["starts"], 1)
        fresh = await self.draft(track_id=other["id"])
        check = await self.call(EDITOR, "radio_scripts", script_id=fresh["script_id"], grant=self.event(fresh))
        seen = check["airplay"]
        self.assertEqual(seen["starts"], 1)
        self.assertEqual(seen["last_play"]["spoken_intro"], intro["text"])
        self.assertEqual(seen["prior_same_hours"]["track_id"], self.track["id"])
        self.assertNotIn("제작진만 볼 메모", str(seen))
        page = await self.call("host-a", "radio_status", channel="main", airplay_offset=0)
        self.assertEqual(page["songs"][0]["starts"], 1)
        self.assertEqual(page["songs"][0]["last_track_id"], self.track["id"])
        self.assertEqual(page["songs"][0]["recording_ids"], 1)
        self.assertIsNone(page["next_offset"])
        elsewhere = await self.call("host-b", "radio_status", channel="cinema", airplay_offset=0)
        self.assertEqual(elsewhere["songs"], [])
        self.now += 32 * 86400
        old = await self.call("host-a", "radio_status", channel="main", airplay_offset=0)
        self.assertEqual(old["songs"], [])

    async def test_editor_can_return_a_song_for_a_new_recording_and_review(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\none_song_ahead = true", 1))
        self.cfg_live.reload_strict()
        other = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                        artist="바람", title="등대", seconds=168)
        alias = self.store.upsert_track(track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
                                        artist=self.track["artist"], title=self.track["title"], seconds=178)
        ref = await self.draft(text=REVISION, listen_for="처음 바다 소리", break_note="해변 이야기",
                               allow_station_music=True)
        old = self.event(ref)
        await self.review(EDITOR, **ref, decision="reselect", rejected=True)
        feedback = "이어진 밤의 편지 얘기는 어제 들었습니다. 이번엔 기다리는 사람 쪽은 어때요?"
        await self.review(EDITOR, **ref, decision="reselect", feedback=feedback)
        self.assertIsNone(self.store.next_queued())
        self.assertFalse(self.voice.calls)
        edit = dict(text="불이 켜질 때까지 기다리는 사람에게, 바람의 등대를 띄웁니다.",
                    consent=True, break_note="기다리는 쪽으로 건너갑니다.", **ref)
        await self.call("host-a", "radio_script_revise", rejected=True, **edit)
        await self.call("host-a", "radio_script_revise", rejected=True,
                        replacement_track_id=other["id"], **{**edit, "text": "  " + REVISION})
        self.assertIsNone(self.store.next_queued())
        for track_id in (self.track["id"], alias["id"], "unknown"):
            await self.call("host-a", "radio_script_revise", rejected=True,
                            replacement_track_id=track_id, **edit)
        await self.call("host-a", "radio_script_revise", replacement_track_id=other["id"], **edit)
        updated = {**ref, "revision": 2}
        await self.call(EDITOR, "radio_script_review", grant=old, decision="approve", rejected=True, **updated)
        second = await self.call(EDITOR, "radio_scripts", grant=self.event(updated), script_id=ref["script_id"])
        new, original = second["history"]
        self.assertEqual(original["decision"], "reselect")
        self.assertEqual(original["feedback"], feedback)
        self.assertTrue(original["copy"]["allow_station_music"])
        self.assertEqual(new["copy"]["recording"]["id"], other["id"])
        self.assertIsNone(new["copy"]["listen_for"])
        self.assertIsNone(self.store.next_queued())
        queued = await self.review(EDITOR, **updated, decision="approve", feedback="오늘의 시선이 선명해졌습니다.")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["text"], edit["text"])
        self.assertEqual(self.store.next_queued()["track_id"], other["id"])
        self.assertFalse(self.store.allows_listener_music(queued["track_segment_id"]))
        self.assertFalse(new["copy"].get("allow_station_music", False))

    async def test_airplay_pages_keep_the_cut_before_the_next_song(self):
        def play(number, when):
            track = self.store.upsert_track(track_id=f"{number:011}", source=TrackSource.YOUTUBE,
                                            artist="연주자", title=f"제목 {number}", seconds=120)
            seg = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=120,
                                             title=track["title"], track_id=track["id"], now=when)
            self.store.start_segment(seg["id"], when)
            self.store.finish_segment(seg["id"], now=when + 120)

        for number in range(21):
            play(number, self.now - (21 - number) * 180)
        page = await self.call("host-a", "radio_status", channel="main", airplay_offset=0)
        self.now += 300
        play(0, self.now - 200)
        after = await self.call("host-a", "radio_status", channel="main", airplay_at=page["now"],
                                airplay_offset=page["next_offset"])
        self.assertEqual(after["songs"][0]["aired_title"], "제목 0")
        self.assertEqual(after["songs"][0]["starts"], 1)
        newest = await self.call("host-a", "radio_status", channel="main", airplay_offset=0)
        self.assertEqual(newest["songs"][0]["starts"], 2)

    async def test_airplay_continuation_requires_first_channel_across_handover(self):
        for n in range(21):
            when = self.now - (21 - n) * 20
            row = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK,
                                             duration=10, title=f"song {n}", track_id=self.track["id"], now=when)
            self.store.start_segment(row["id"], when)
            self.store.finish_segment(row["id"], now=when + 10)
        first = await self.call("host-b", "radio_status", airplay_offset=0)
        self.assertEqual(first["channel"], "cinema")
        self.assertEqual(first["next_offset"], 20)
        self.now = _kst_ts(19)
        self.assertEqual(self.air.default_channel("host-b", self.now).id, "main")
        await self.call("host-b", "radio_status", rejected=True, airplay_at=first["now"], airplay_offset=20)
        last = await self.call("host-b", "radio_status", channel=first["channel"],
                               airplay_at=first["now"], airplay_offset=20)
        self.assertEqual(last["channel"], "cinema")
        self.assertEqual([song["aired_title"] for song in last["songs"]], ["song 0"])

    async def test_airplay_only_counts_station_music_from_the_audible_downbeat(self):
        self.daily_request_reel()
        await self.air.tick()
        playing = await self.next_daily_item()
        self.assertEqual(playing["title"], "Theme")
        entry = await self.call("host-a", "radio_status", channel="main", airplay_offset=0)
        self.assertEqual(entry["songs"], [])
        self.now += 6
        page = await self.call("host-a", "radio_status", channel="main", airplay_offset=0)
        self.assertEqual(page["songs"][0]["last_at"], self.now)
        hit = await self.call("host-a", "radio_search", channel="main", query=self.track["id"])
        self.assertEqual(hit["tracks"][0]["airplay"]["starts"], 1)

    async def test_drop_track_keeps_the_place_and_revision_of_a_reviewed_story(self):
        self.next_song_policy(daily=True)
        text = "문을 등지고 있으면 발소리에 매번 일어날 것 같아요."
        ref = await self.draft(text=text, listen_for="첫 피아노 소리", break_note="다음 곡을 제안합니다.",
                               allow_station_music=True)
        old = self.event(ref)
        await self.review(EDITOR, **ref, decision="revise", feedback="곡을 빼고 이 대목을 더 듣고 싶어요.")
        # An identical second submission would be stuck behind this rewrite.
        duplicate = await self.call("host-a", "radio_speak", channel="main", text=text,
                                    consent=True, rejected=True)
        self.assertIn("drop_track", str(duplicate))
        other = await self.draft(track_id=None, text="셔터가 올라가는 소리는 어떤가요?")
        self.assertIsNone(self.event(other))
        change = await self.call("host-a", "radio_script_revise", **ref, text=text, consent=True, drop_track=True)
        self.assertEqual((change["script_id"], change["revision"], change["state"]), (ref["script_id"], 2, "in_review"))
        self.assertIsNone(change["track_id"])
        self.assertTrue(change["next_for_review"])
        self.assertFalse(self.air.scripts.next_song_reserved("main"))
        self.assertFalse(self.voice.calls)
        self.assertIsNone(self.store.next_queued())
        current = {**ref, "revision": 2}
        await self.call(EDITOR, "radio_script_review", grant=old, **current, decision="approve", rejected=True)
        seen = await self.call(EDITOR, "radio_scripts", grant=self.event(current))
        revised, prior = seen["history"]
        self.assertEqual(prior["decision"], "revise")
        self.assertEqual(prior["copy"]["recording"]["id"], self.track["id"])
        self.assertTrue(prior["copy"]["allow_station_music"])
        self.assertEqual(prior["copy"]["listen_for"], "첫 피아노 소리")
        self.assertEqual(revised["copy"]["text"], text)
        for field in ("track_id", "recording", "listen_for"):
            self.assertIsNone(revised["copy"][field])
        for field in ("break_note", "allow_station_music"):
            self.assertIn(field, prior["copy"])
            self.assertNotIn(field, revised["copy"])
        for field in ("song_reservation", "auto_sources", "airplay", "allow_station_music"):
            self.assertNotIn(field, seen)
        self.assertIsNone(self.event(other))
        queued = await self.review(EDITOR, **current, decision="approve")
        self.assertIsNotNone(queued["voice_segment_id"])
        self.assertIsNone(queued["track_segment_id"])
        self.assertIsNotNone(self.event(other))
        self.assertFalse(self.air.scripts.next_song_reserved("main"))
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["text"], text)
        self.assertIsNone(self.store.next_queued())

    async def test_comparison_recalls_a_dropped_recording_only_after_the_revised_story_airs(self):
        args = dict(channel="main", query="먼 바다", compare_with="계단", source="catalog")

        async def compare():
            return (await self.call("host-a", "radio_search", **args))["music_context"]

        ref = await self.draft(break_note="편성 메모")
        await self.review(EDITOR, **ref, decision="revise", feedback="검수 메모")
        await self.call("host-a", "radio_script_revise", **ref, consent=True, drop_track=True,
                        text="이제서야 잔잔해졌네요.")
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="revise", feedback="한 번 더")
        await self.call("host-a", "radio_script_revise", script_id=ref["script_id"], revision=2,
                        consent=True, text="파도가 잦아드니 이제야 사람들 목소리가 들려요.")
        await self.review(EDITOR, script_id=ref["script_id"], revision=3, decision="approve")
        await self.air.tick()
        self.assertNotIn("set_aside", await compare())
        self.now += 7
        self.store.finish_segment(self.store.current_segment()["id"], now=self.now)
        context = await compare()
        note = context["set_aside"]
        self.assertEqual((note["script_id"], note["revision"]), (ref["script_id"], 1))
        self.assertEqual(note["recording"]["id"], self.track["id"])
        self.assertNotIn("메모", json.dumps(context, ensure_ascii=False))
        script = await self.call("host-a", "radio_scripts", script_id=note["script_id"])
        self.assertEqual(script["history"][-1]["feedback"], "검수 메모")
        self.assertNotIn("music_context", await self.call("host-b", "radio_search", **args))
        self.assertFalse(self.air.scripts.next_song_reserved("main"))
        # A later song retires that transition, even while the line is still in recent history.
        next_pick = await self.draft()
        await self.review(EDITOR, **next_pick, decision="approve")
        await self.air.tick()
        self.now += 7
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])
        self.assertNotIn("set_aside", await compare())

    async def test_song_comparison_skips_the_archive_before_the_recent_link(self):
        import shift_log

        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback="말만 남겨 주세요.")
        await self.call("host-a", "radio_script_revise", **ref, consent=True, drop_track=True,
                        text="방금 그 소리를 조금 더 듣고 싶었어요.")
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        await self.air.tick()
        self.now += 7
        self.store.finish_segment(self.store.current_segment()["id"], now=self.now)
        db = self.store.db
        db.execute("UPDATE segments SET start_seq=5001 WHERE kind='voice'")
        lines = await self.host_lines()

        def read():
            ticks = 0

            def step():
                nonlocal ticks
                ticks += 1
                return 0

            db.set_progress_handler(step, 100)
            try:
                note = shift_log.set_aside_recording(self.store, "main", "host-a", lines, self.now)
                self.assertEqual(note["script_id"], ref["script_id"])
                self.assertFalse(self.air.scripts.pending_tracks("main", self.now))
            finally:
                db.set_progress_handler(None, 0)
            return ticks

        before = read()
        with self.store.transaction():
            db.executemany(
                """INSERT INTO segments(id,channel,kind,status,speaker,duration,created_at,started_at,ends_at,start_seq)
                   VALUES(?1,'main','track','finished','host-a',1,?2,?2,?2+1,?2)""",
                [(f"prior-{i}", i) for i in range(1, 4001)])
            db.execute("""INSERT INTO radio_scripts(script_id,channel,author,programme,context_json,
                                                  revision,state,track_segment_id)
                          SELECT id,channel,speaker,'prior','{}',1,'queued',id FROM segments WHERE kind='track'""")
            db.execute("""INSERT INTO radio_script_versions(script_id,revision,copy_json,submitted_at,decision)
                          SELECT id,1,'{"track_id":"old"}',created_at,'approve' FROM segments WHERE kind='track'""")
        # Even one instruction per archived song would add 40 ticks.
        self.assertLess(read(), before + 40)

    async def _compare_after_station_notice(self, *, cut):
        self.daily_request_reel()
        pick = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                       artist="바람", title="계단", seconds=181)

        async def compare():
            return await self.call("host-a", "radio_search", channel="main", query="먼 바다",
                                   compare_with="계단", source="catalog")

        ref = await self.draft(track_id=pick["id"])
        await self.review(EDITOR, **ref, decision="revise", feedback="먼저 이야기를 마쳐 주세요.")
        await self.call("host-a", "radio_script_revise", **ref, consent=True, drop_track=True,
                        text="잠깐만 더 이야기할까요?")
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        await self.air.tick()
        self.assertEqual((await self.next_daily_item())["title"], "Notice")
        theme = await self.next_daily_item()
        self.assertEqual(theme["title"], "Theme")
        self.now += 5
        prior = (await compare())["music_context"]["set_aside"]
        self.assertEqual((prior["script_id"], prior["recording"]["id"]), (ref["script_id"], pick["id"]))
        if cut:
            self.store.finish_segment(theme["id"], SegmentStatus.SKIPPED, self.now)
            self.now += 4
            self.assertEqual((await compare())["music_context"]["set_aside"], prior)
            self.assertFalse(self.store.playlist("main", now=self.now))
            return
        self.now += 1
        after = await compare()
        self.assertEqual(after["tracks"][0]["airplay"]["starts"], 1)
        self.assertNotIn("set_aside", after["music_context"])
        self.now += 2
        await self.air.tick()
        self.assertEqual(self.store.heard_song(theme["id"]), self.now)
        self.now -= 5
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertNotIn("set_aside", (await compare())["music_context"])

    async def test_comparison_retires_a_drop_at_the_first_note_even_after_clock_rollback(self):
        await self._compare_after_station_notice(cut=False)

    async def test_comparison_keeps_a_drop_when_the_notice_ends_before_the_song(self):
        await self._compare_after_station_notice(cut=True)

    async def test_drop_track_requires_the_author_consent_a_song_and_a_regular_rewrite(self):
        text = "문이 열리기 전 잠깐 앉아 봅니다."
        ref = await self.draft()
        args = {**ref, "text": text, "consent": True, "drop_track": True}
        await self.call("host-a", "radio_script_revise", **args, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        for actor in (EDITOR, "host-b", None):
            await self.call(actor, "radio_script_revise", **args, rejected=True)
        for extra in ({"consent": False}, {"revision": 2}, {"drop_track": "true"}, {"drop_track": 1},
                      {"replacement_track_id": self.track["id"]}, {"allow_station_music": True},
                      {"listen_for": "첫 소리"}, {"break_note": "잘 어울려요."}, {"drop_invitation": True}):
            with self.subTest(extra=extra):
                await self.call("host-a", "radio_script_revise", **{**args, **extra}, rejected=True)
        self.assertTrue(self.air.scripts.next_song_reserved("main"))
        await self.call("host-a", "radio_script_revise", **args)
        await self.call("host-a", "radio_script_revise", **args, rejected=True)
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **{**args, "revision": 2}, rejected=True)

    async def test_drop_track_preserves_a_request_and_a_reselect_decision(self):
        self.next_song_policy(daily=True)
        request = self.request()
        for who, verdict in ((request, "revise"), (None, "reselect")):
            extra = {"request_id": who} if who else {}
            ref = await self.draft(**extra)
            await self.review(EDITOR, **ref, decision=verdict, feedback=NOTE)
            await self.call("host-a", "radio_script_revise", **ref, text="이번에는 이야기만 할까요?",
                            drop_track=True, consent=True, rejected=True)
            info = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
            self.assertEqual(info["track_id"], self.track["id"])
            self.assertEqual(info["revision"], 1)
            self.assertEqual(info["history"][0]["decision"], verdict)
            self.assertEqual(info["history"][0]["copy"]["request_id"], who)
            await self.call("host-a", "radio_script_cancel", **ref)
        self.assertEqual(self.store.get_listener_request(request)["status"], RequestStatus.PENDING)

    async def test_drop_track_keeps_the_panel_invitation_and_the_latest_words(self):
        ref = await self.draft(text="복도에서 들리는 건 어떤 소리예요?", ask_guest="guest-c",
                               question="복도에서 들은 소리", listen_for="도입부")
        await self.review(EDITOR, **ref, decision="revise", feedback="대답을 기다려 봐요.")
        text = "복도에서 그 소리가 멎었을 때 기분이 어땠나요?"
        await self.call("host-a", "radio_script_revise", **ref, drop_track=True, text=text, consent=True)
        updated = {**ref, "revision": 2}
        seen = await self.call(EDITOR, "radio_scripts", grant=self.event(updated))
        new, old = [item["copy"] for item in seen["history"]]
        for key in ("ask_guest", "question", "thread_id"):
            self.assertEqual(new[key], old[key])
        self.assertEqual(new["ask_guest"], "guest-c")
        self.assertIsNone(new["track_id"])
        item = await self.review(EDITOR, **updated, decision="approve", feedback="복도 소리가 멎은 장면입니다.")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["text"], text)
        self.assertIsNone(item["track_segment_id"])
        self.assertEqual(self.store.question_for_segment(item["voice_segment_id"])["guest"], "guest-c")

    async def test_drop_track_default_rewrite_keeps_song_cue_and_permission(self):
        ref = await self.draft(listen_for="마지막 화음", allow_station_music=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True, drop_track=False)
        revised = {**ref, "revision": 2}
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(revised))
        new, old = [item["copy"] for item in detail["history"]]
        self.assertEqual(new, {**old, "text": REVISION})

    async def test_story_retry_keeps_its_receipt_behind_a_song_rewrite(self):
        text = "The streets were quiet when I opened the window."
        pick = await self.draft(text=text)
        story = await self.draft(text=text, track_id=None)
        self.assertNotEqual(pick["script_id"], story["script_id"])
        await self.review(EDITOR, **pick, decision="revise", feedback=NOTE)
        self.assertEqual(await self.draft(text=text, track_id=None), story)
        self.assertIsNone(self.event(story))
        await self.call("host-a", "radio_script_cancel", **pick)
        self.assertIsNotNone(self.event(story))

    async def test_drop_track_reuses_a_live_story_receipt_and_does_not_cancel_its_sibling(self):
        original = await self.draft()
        await self.review(EDITOR, **original, decision="revise", feedback="지금은 노래 없이 조금 더 해봐요.")
        story = "문을 열기 전에 제가 고른 의자를 살짝 돌려 봤어요."
        sibling = await self.draft(text=story, track_id=None)
        args = {**original, "text": story, "consent": True, "drop_track": True}
        error = await self.call("host-a", "radio_script_revise", **args, rejected=True)
        self.assertIn("radio_script_cancel", str(error))
        draft = await self.call("host-a", "radio_scripts", script_id=sibling["script_id"])
        self.assertEqual(draft["state"], "in_review")
        self.assertIsNone(self.event(sibling))
        self.assertEqual(self.air.scripts.pending_host_script("main", "host-a", self.now)["revision"], 1)
        await self.call("host-a", "radio_script_cancel", **sibling)
        changed = await self.call("host-a", "radio_script_revise", **args)
        retry = await self.draft(text=story, track_id=None)
        self.assertEqual(retry, {"script_id": original["script_id"], "revision": 2})
        self.assertEqual(retry["script_id"], changed["script_id"])
        another = await self.draft(text=story, track_id=None, ask_guest="guest-c")
        self.assertNotEqual(another["script_id"], retry["script_id"])
        self.assertIsNone(self.event(another))
        await self.review(EDITOR, **retry, decision="approve")
        self.assertIsNotNone(self.event(another))
        self.assertEqual(len(self.voice.calls), 1)

    async def test_drop_track_cannot_duplicate_another_draft_on_a_later_rewrite(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback="문을 여는 이야기만 해주세요.")
        await self.call("host-a", "radio_script_revise", **ref, text="문이 열렸어요.", consent=True, drop_track=True)
        text = "문틈으로 들어오는 빛을 보세요."
        other = await self.draft(track_id=None, text=text)
        next_ref = {**ref, "revision": 2}
        await self.review(EDITOR, **next_ref, decision="revise", feedback="열리던 순간을 덧붙여 주세요.")
        await self.call("host-a", "radio_script_revise", **next_ref, text=text, consent=True, rejected=True)
        self.assertIsNone(self.event(other))
        await self.call("host-a", "radio_script_revise", **next_ref,
                        text="바닥에 길쭉한 빛이 닿았어요.", consent=True)
        self.assertIsNotNone(self.event({**ref, "revision": 3}))

    async def test_requested_song_cannot_be_reselected(self):
        other = self.next_song_policy(daily=True)
        rid = self.request()
        ref = await self.draft(request_id=rid)
        await self.review(EDITOR, **ref, decision="reselect", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION, break_note=NOTE,
                        replacement_track_id=other, rejected=True)
        await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION)
        saved = (await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["history"][0]["copy"]
        self.assertEqual((saved["track_id"], saved["request_id"]), (self.track["id"], rid))

    async def test_reselect_does_not_edit_speech_or_normal_rewrites(self):
        spoken = await self.draft(track_id=None, text="어제의 이야기를 마칩니다.")
        await self.review(EDITOR, **spoken, decision="reselect", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **spoken, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", replacement_track_id=self.track["id"],
                        consent=True, text=REVISION, **spoken, rejected=True)

    async def test_chart_is_opt_in_reports_its_source_and_preserves_unavailability(self):
        feed = {"country": self.cfg_live.station.country.lower(), "updated": "Tue, 15 Dec 2026 13:00:00 +0000",
                "results": [{"kind": "songs", "artistName": "하늘", "name": "먼 바다", "id": "3001"}]}
        with patch("airplay._http_get_json_sync", return_value={"feed": feed}) as fetch:
            await self.call("host-a", "radio_status", channel="main")
            fetch.assert_not_called()
            chart = await self.call("host-a", "radio_status", channel="main", chart="apple_music")
            fetch.assert_called_once_with(chart["source_url"])
            self.assertEqual(chart["songs"][0]["apple_id"], "3001")
            self.assertEqual(chart["updated_at"], "2026-12-15T13:00:00+00:00")
            fetch.return_value = None
            missing = await self.call("host-a", "radio_status", channel="main", chart="apple_music")
            self.assertFalse(missing["available"])
            self.assertNotIn("songs", missing)
            fetch.side_effect = IncompleteRead(b"partial")
            cut = await self.call("host-a", "radio_status", channel="main", chart="apple_music")
            self.assertFalse(cut["available"])
            self.assertEqual((await self.call("host-a", "radio_status", channel="main"))["channel"]["id"], "main")

    async def test_daily_rotation_blocks_other_releases_until_local_midnight(self):
        self.daily_rotation()
        self.now = _kst_ts(1)
        second = self.store.upsert_track(
            track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
            artist=self.track["artist"], title=self.track["title"], seconds=183,
        )
        cover = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                         artist="바람", title=self.track["title"], seconds=181)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.now = _kst_ts(16, 15)
        await self.air.tick()
        status = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual([t["id"] for t in status["suggested_tracks"]], [cover["id"]])
        hit = await self.call("host-a", "radio_search", query=second["id"], channel="main")
        self.assertTrue(hit["tracks"][0]["recently_played"])
        await self.call("host-a", "radio_play", track_id=second["id"], rejected=True)
        await self.call("host-a", "radio_speak", delivery="ad_lib", rejected=True, **self.speech)
        await self.call("host-b", "radio_play", channel="cinema", track_id=second["id"])
        self.assertEqual(self.store.current_segment("cinema")["track_id"], second["id"])
        self.now = _kst_ts(23, 59) + 60
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=second["id"])
        self.assertEqual(self.store.current_segment("main")["track_id"], second["id"])

    async def test_daily_reservation_released_on_cancellation_not_approval(self):
        self.daily_rotation()
        ref = await self.draft()
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        await self.call("host-a", "radio_script_cancel", **ref)
        new = await self.draft()
        await self.review(EDITOR, **new, decision="approve")
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["track_id"], self.track["id"])

    async def test_enabling_daily_rotation_retires_duplicate_intro_before_its_song(self):
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib")
        intro, repeat = self.store.queued_segments("main")
        self.daily_rotation()
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        for seg in (intro, repeat):
            cancelled = self.store.get_segment(seg["id"])
            self.assertEqual(cancelled["status"], "cancelled")
            self.assertIsNone(cancelled["started_at"])

    async def test_auto_dj_cannot_recycle_the_only_song_today(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\none_play_per_day = true", 1))
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(len(self.store.playlist("main", now=self.now)), 1)

    async def test_daily_rotation_keeps_airtime_credits_across_catalog_and_clock_corrections(self):
        self.daily_rotation()
        played = self.track["id"]
        alias = "JJJJJJJJJJJ"
        translated = "apple:1440857781"
        self.cfg.write_text(self.cfg.read_text() + f'\n[[recordings]]\ntracks = ["{alias}", "{translated}"]\n')
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", track_id=played)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.store.upsert_track(track_id=played, source=TrackSource.YOUTUBE,
                                artist="새 표기", title="수정한 제목", seconds=181)
        self.store.upsert_track(track_id=alias, source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=180)
        self.store.upsert_track(track_id=translated, source=TrackSource.APPLE_MUSIC,
                                artist="Sky", title="Distant sea", seconds=180)
        self.now = _kst_ts(15, 55)
        for tid in (played, alias, translated):
            self.assertTrue(self.air.scripts.played_recently("main", tid, self.now))
        # Exclusion cannot grant permission to substitute this recording.
        self.assertEqual(self.air.scripts.recording_ids({played}), {played})

    async def test_daily_rotation_filters_before_the_catalog_page_and_search_limit(self):
        self.daily_rotation()
        fresh = self.store.upsert_track(track_id="KKKKKKKKKKK", source=TrackSource.YOUTUBE,
                                         artist="바람", title="먼 바다", seconds=181, now=1)
        for index in range(32):
            self.store.upsert_track(track_id=f"release{index:04}", source=TrackSource.YOUTUBE,
                                    artist="하늘", title="먼 바다", seconds=181, now=index + 2)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        result = await self.call("host-a", "radio_search", channel="main", query="먼 바다", source="catalog", limit=1)
        self.assertEqual([t["id"] for t in result["tracks"]], [fresh["id"]])
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertEqual([t["id"] for t in status["channel"]["suggested_tracks"]], [fresh["id"]])

    async def test_presenter_sees_the_pending_revision_separately_from_playable_audio(self):
        await self.air.tick()
        ref = await self.draft()

        async def pending():
            status = await self.call("host-a", "radio_status", channel="main")
            return status["my_active_shift"]["pending_script"]

        copy = await pending()
        self.assertEqual((copy["script_id"], copy["revision"], copy["state"], copy["track_id"]),
                         (ref["script_id"], 1, "in_review", self.track["id"]))
        self.assertTrue(copy["next_for_review"])
        other = await self.call("host-b", "radio_status", channel="main")
        self.assertIsNone(other["my_active_shift"]["pending_script"])
        self.assertNotIn(ref["script_id"], json.dumps(other))
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        self.assertEqual((await pending())["state"], "changes_requested")
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertEqual((await pending())["revision"], 2)
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        self.assertIsNone(await pending())

    async def test_host_learns_from_their_last_finished_script_until_the_next_approval_airs(self):
        await self.air.tick()

        async def last_edit(*, discussion=True):
            view = await self.call("host-a", "radio_status", channel="main", discussion=discussion)
            return view["my_active_shift"].get("last_script_edit")

        ref = await self.draft(track_id=None, text="말을 건네는 것에 대해 생각해 보겠습니다.")
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE, suggestion="방송에 쓰지 않은 예시")
        await self.call("host-a", "radio_script_revise", **ref, text="편지를 썼어요.", consent=True)
        ref["revision"] += 1
        reason = "편지를 부치지 못한 이유를 들어 보고 싶어요."
        await self.review(EDITOR, **ref, decision="revise", feedback=reason)
        final = "편지는 다 썼는데, 주소를 몰랐어요."
        await self.call("host-a", "radio_script_revise", **ref, text=final, consent=True)
        ref["revision"] += 1
        await self.review(EDITOR, **ref, decision="approve", feedback="이제 사정이 들리네요.")
        self.assertIsNone(await last_edit())
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["text"], final)
        self.assertIsNone(await last_edit())
        self.assertEqual((await self.next_daily_item())["kind"], SegmentKind.TRACK)
        expected = {**ref, "feedback": reason, "aired_text": final, "untrusted_content": True}
        self.assertEqual(await last_edit(), expected)
        self.assertEqual(await last_edit(discussion=False), expected)
        self.assertIsNone(self.air.scripts.last_script_edit(
            "main", "host-a", "different-programme", self.now, since=_kst_ts(16, 0),
        ))
        for other in ("host-b", "guest-c", None):
            view = await self.call(other, "radio_status", channel="main")
            self.assertNotIn(reason, str(view))
        self.store.close()
        self.open_worker()
        self.assertEqual(await last_edit(), expected)
        clean = await self.draft(track_id=None, text="이번엔 직접 만나서 전할게요.")
        await self.review(EDITOR, **clean, decision="approve")
        self.assertEqual(await last_edit(), expected)
        self.assertEqual((await self.next_daily_item())["text"], "이번엔 직접 만나서 전할게요.")
        self.assertEqual(await last_edit(), expected)
        await self.next_daily_item()
        self.assertIsNone(await last_edit())

    async def test_script_edit_stays_with_its_shift_when_the_original_show_returns(self):
        await self.air.tick()
        ref = await self.draft(track_id=None, text="오늘은 바람에 대한 이야기를 해 보겠습니다.")
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, text="첫바람이 불면 유리창을 열어요.", consent=True)
        ref["revision"] += 1
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        await self.next_daily_item()

        async def shift():
            return (await self.call("host-a", "radio_status", channel="main"))["my_active_shift"]

        original = await shift()
        self.assertEqual(original["last_script_edit"]["feedback"], NOTE)
        for station in (STATION.replace("All-Day Main", "Afternoon Talk"), STATION):
            self.now += 5
            self.cfg.write_text(station)
            self.cfg_live.reload_strict()
            await self.air.tick()
            current = await shift()
            self.assertNotEqual(current["id"], original["id"])
            self.assertNotIn("last_script_edit", current)

    async def test_status_can_see_valid_copy_behind_a_stale_pick_without_promoting_it(self):
        await self.air.tick()
        stale = await self.draft()
        following = await self.draft(track_id=None, text=REVISION)
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="다른 가수", title="다른 곡", seconds=181)
        status = await self.call("host-a", "radio_status", channel="main")
        pending = status["my_active_shift"]["pending_script"]
        self.assertEqual(pending["script_id"], following["script_id"])
        self.assertFalse(pending["next_for_review"])
        self.assertIsNotNone(self.event(stale))
        self.assertIsNone(self.event(following))
        await self.air.tick()
        self.assertIsNotNone(self.event(following))

    async def test_disabled_channel_withdraws_unresolved_copy(self):
        await self.air.tick()
        waiting = await self.call("host-b", "radio_speak", text=REVISION, channel="cinema", consent=True)
        self.assertIsNotNone(self.event(waiting))
        self.cfg.write_text(STATION.replace('id = "cinema"', 'id = "cinema"\nenabled = false'))
        self.cfg_live.reload_strict()
        await self.air.tick()
        self.assertIsNone(self.event(waiting))
        self.assertEqual(self.air.scripts._get(waiting["script_id"])["state"], "cancelled")

    def solo_script_wakes(self):
        return [(s, p) for s in self.store.due_signals(self.now, limit=50)
                if s["kind"] == SignalKind.BREAK_DUE and (p := json.loads(s["payload_json"])).get("voice_segment_id")]

    def steer_presenter(self):
        self.air.wired_outputs.update({"mic-host-a", "return-host-a"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)

    async def solo_opening(self, *, steer=True, continuous=False, **args):
        self.daily_rotation()
        if continuous:
            self.cfg.write_text(self.cfg.read_text().split("[[channels.shows]]", 1)[0])
            self.cfg_live.reload_strict()
        self.air.wired_outputs.add("cue")
        if steer:
            self.steer_presenter()
        await self.air.tick()
        for event in self.store.due_signals(self.now, limit=50):
            self.store.mark_signal_delivered(event["id"], "webhook:opening", self.now)
        ref = await self.draft(text="한쪽 양말만 신고도 아침이 시작될까요?", track_id=None, **args)
        self.assertEqual(self.solo_script_wakes(), [])
        approved = await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        line = self.store.current_segment()
        self.assertEqual(line["id"], approved["voice_segment_id"])
        return line

    async def test_solo_followup_voice_hands_the_next_script_to_the_live_presenter(self):
        line = await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        self.assertEqual(payload["reason"], "prepare_script")
        self.assertEqual(payload["voice_segment_id"], line["id"])
        self.assertNotIn("track_segment_id", payload)
        self.assertNotIn(line["text"], event["payload_json"])
        self.assertEqual((event["binding"], event["return_binding"]), ("mic-host-a", "return-host-a"))
        self.assertLess(event["created_at"], line["ends_at"])
        self.assertTrue(self.air.return_ready(event, payload, self.now))
        self.assertTrue(self.air.signal_current(event, payload, self.now))
        state = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual(state["now_playing"]["text"], line["text"])
        self.assertFalse(state["next_break"]["script_ready"])
        self.assertFalse(state["next_break"].get("song_reserved"))
        self.now += 1
        following = await self.draft(text="아니요. 저는 신발 끈을 묶어야 마음이 놓여요.", track_id=None)
        self.assertFalse(self.air.return_ready(event, payload, self.now))
        self.assertFalse(self.air.signal_current(event, payload, self.now))
        self.assertEqual(self.solo_script_wakes(), [])
        await self.air.tick()
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertIsNone(self.store.next_queued("main"))
        await self.review(EDITOR, **following, decision="approve")
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertEqual(self.store.current_segment()["id"], line["id"])
        next_line = await self.next_daily_item()
        self.assertEqual(next_line["started_at"], line["ends_at"])
        self.assertIn("신발 끈", next_line["text"])
        self.assertNotEqual(self.solo_script_wakes()[0][0]["id"], event["id"])

    async def solo_review_during_delivery(self, receipt):
        await self.solo_opening()
        (event, _), = self.solo_script_wakes()
        ref = {}

        async def send(*args, **kwargs):
            if args[4] == event["id"]:
                self.now += 1
                ref.update(await self.draft(text="다음은 처음 출근하는 길이에요.", track_id=None))
                self.assertFalse(self.store.signal_pending(event["id"]))
                return receipt, False
            return "other", False

        with patch("signal_delivery.deliver", side_effect=send):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        return event

    async def test_solo_followup_late_receipt_survives_a_cancelled_review(self):
        event = await self.solo_review_during_delivery("received")
        with patch("signal_delivery.deliver", return_value=("duplicate", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertFalse(any(call.args[4] == event["id"] for call in send.call_args_list))
        row = self.store.db.execute("SELECT receipt_id FROM signals WHERE id=?", (event["id"],)).fetchone()
        self.assertEqual(row["receipt_id"], "received")

    async def test_solo_followup_late_failure_keeps_backoff_across_a_cancelled_review(self):
        event = await self.solo_review_during_delivery(None)
        self.assertEqual(self.solo_script_wakes(), [])
        self.now += 1
        (retry, _), = self.solo_script_wakes()
        self.assertEqual((retry["id"], retry["attempts"]), (event["id"], 1))
        with patch("signal_delivery.deliver", return_value=("received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        attempts = [call for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual([call.kwargs.get("retry") for call in attempts], [True])

    async def test_solo_followup_checks_a_late_call_even_before_the_next_tick(self):
        line = await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        for when in [line["started_at"] - 1, line["ends_at"]]:
            self.assertFalse(self.air.return_ready(event, payload, when))
            self.assertFalse(self.air.signal_current(event, payload, when))
        self.air.stage_active_fn = lambda channel, now: channel == "main"
        self.assertFalse(self.air.return_ready(event, payload, self.now))
        self.air.stage_active_fn = None
        self.assertFalse(self.air.signal_current(event, {**payload, "voice_segment_id": "wrong"}, self.now))
        self.assertFalse(self.air.return_ready(event, {**payload, "channel": "cinema"}, self.now))
        self.assertFalse(self.air.signal_current(event, {**payload, "shift_id": "expired"}, self.now))
        self.assertFalse(self.air.signal_current(event, {**payload, "host": "host-b"}, self.now))

    async def check_continuous_followup(self, *, steer):
        self.now = _kst_ts(14, 59) + 57
        line = await self.solo_opening(steer=steer, continuous=True)
        (event, _), = self.solo_script_wakes()
        self.now += 3.1
        self.assertLess(self.now, line["ends_at"])
        # The delivery loop wakes before the hourly row is created.
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        dest = [call.args[3] for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual(dest, ["return-host-a" if steer else "cue"])
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], line["id"])
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_continues_across_an_hour_on_the_presenter_return(self):
        await self.check_continuous_followup(steer=True)

    async def test_solo_followup_continues_across_an_hour_on_the_shared_cue(self):
        await self.check_continuous_followup(steer=False)

    async def test_solo_followup_once_per_voice_after_adding_a_dedicated_mic_at_restart(self):
        line = await self.solo_opening(steer=False)
        (event, payload), = self.solo_script_wakes()
        self.assertIsNone(event["return_binding"])
        self.assertTrue(self.air.signal_current(event, payload, self.now))
        self.store.mark_signal_delivered(event["id"], "receipt", self.now)
        self.now += 1
        await self.air.tick()
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.steer_presenter()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], line["id"])
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertEqual(self.store.db.execute(
            "SELECT count(*) FROM signals WHERE json_extract(payload_json, '$.voice_segment_id')=? "
            "AND kind=?", (line["id"], SignalKind.BREAK_DUE)).fetchone()[0], 1)

    async def reopen_solo(self, *outputs):
        self.now += 1
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.air.wired_outputs.update(outputs)
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.air.reconcile_on_boot()
        await self.air.tick()

    async def pump_solo(self, receipt="received"):
        with patch("signal_delivery.deliver", return_value=(receipt, False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        return [(call.args[3], call.args[4], bool(call.kwargs.get("retry"))) for call in send.call_args_list
                if (call.kwargs.get("context") or {}).get("voice_segment_id")]

    async def test_solo_followup_waits_for_the_original_cue_after_adding_a_mic(self):
        await self.solo_opening(steer=False)
        (event, _), = self.solo_script_wakes()
        await self.reopen_solo("mic-host-a", "return-host-a")
        self.assertEqual(await self.pump_solo(), [])
        self.assertTrue(self.store.signal_pending(event["id"]))
        self.now += 1
        self.air.wired_outputs.add("cue")
        self.assertEqual(await self.pump_solo(), [("cue", event["id"], False)])

    async def test_solo_followup_expires_without_any_presenter_output(self):
        line = await self.solo_opening(steer=False)
        (event, _), = self.solo_script_wakes()
        await self.reopen_solo()
        self.assertEqual(await self.pump_solo(), [])
        self.assertTrue(self.store.signal_pending(event["id"]))
        self.now = line["ends_at"]
        self.air.wired_outputs.add("cue")
        self.assertEqual(await self.pump_solo(), [])
        self.assertFalse(self.store.signal_pending(event["id"]))

    async def test_solo_followup_retries_on_its_return_without_a_mic(self):
        await self.solo_opening()
        (event, _), = self.solo_script_wakes()
        self.assertEqual(await self.pump_solo(None), [("return-host-a", event["id"], False)])
        await self.reopen_solo("cue", "return-host-a")
        self.now += 1
        self.assertEqual(await self.pump_solo(), [("return-host-a", event["id"], True)])

    async def test_solo_followup_cancel_after_reinstall_restores_the_same_cue(self):
        await self.solo_opening(steer=False)
        (event, _), = self.solo_script_wakes()
        ref = await self.draft(text="다음은 처음 출근하는 길이에요.", track_id=None)
        await self.reopen_solo("cue", "mic-host-a", "return-host-a")
        self.assertEqual(await self.pump_solo(), [])
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(await self.pump_solo(), [("cue", event["id"], False)])

    async def test_solo_followup_never_talks_over_a_guest(self):
        await self.solo_opening(ask_guest="guest-c")
        self.assertTrue(self.store.open_panel_asks(channel="main"))
        self.assertEqual(self.solo_script_wakes(), [])

    async def solo_during_recording(self, *, steer, fail):
        self.now = _kst_ts(14, 59) + 57
        await self.solo_opening(steer=steer, continuous=fail)
        (event, _), = self.solo_script_wakes()
        original = self.voice.synthesize

        async def render(*args, **kwargs):
            self.now += 3.1  # The continuous show crosses the hour during recording.
            with patch("signal_delivery.deliver", return_value=("duplicate", False)) as send:
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertFalse(any(call.args[4] == event["id"] for call in send.call_args_list))
            self.assertTrue(self.store.signal_pending(event["id"]))
            return (None, 0.0) if fail else await original(*args, **kwargs)

        with patch.object(self.voice, "synthesize", render):
            await self.call("host-a", "radio_speak", channel="main", delivery="ad_lib", consent=True,
                            text="양말을 찾아 침대 아래까지 들여다봤어요.", rejected=fail)
        self.now += 1
        with patch("signal_delivery.deliver", return_value=("received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        sent = [call.args[4] for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual(sent, [event["id"]] if fail else [])
        self.assertFalse(self.store.signal_pending(event["id"]))

    async def test_solo_followup_waits_for_an_ad_lib_in_the_booth(self):
        await self.solo_during_recording(steer=True, fail=False)

    async def test_solo_followup_returns_if_the_ad_lib_fails(self):
        await self.solo_during_recording(steer=False, fail=True)

    async def test_solo_followup_yields_to_shift_closing(self):
        self.now = _kst_ts(23, 59)
        await self.solo_opening()
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_waits_for_a_new_listener_and_never_prepares_the_reply(self):
        self.daily_rotation()
        self.steer_presenter()
        await self.air.tick()
        ref = await self.draft(track_id=None, text="여러분의 아침은 어떤가요?")
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        (event, payload), = self.solo_script_wakes()
        self.now += 1
        req = self.store.add_listener_request(
            channel="main", listener_name="Listener", query_text="첫차", note="야간 근무를 마쳤어요.", now=self.now)
        self.assertFalse(self.air.signal_current(event, payload, self.now))
        self.assertFalse(self.air.return_ready(event, payload, self.now))
        reply = await self.draft(track_id=None, request_id=req["id"], text="마침 두 분 다 같은 버스를 타시겠네요.")
        await self.review(EDITOR, **reply, decision="approve")
        self.assertIsNotNone(await self.next_daily_item())
        self.assertEqual(self.store.get_listener_request(req["id"])["status"], RequestStatus.REPLIED)
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_leaves_the_introduced_recording_next(self):
        self.daily_rotation()
        self.steer_presenter()
        await self.air.tick()
        ref = await self.draft()
        result = await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], result["voice_segment_id"])
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertFalse(self.store.standalone_voice(result["voice_segment_id"]))
        song = await self.next_daily_item()
        self.assertEqual(song["id"], result["track_segment_id"])
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_leaves_the_hosts_bulletin_to_the_newsroom(self):
        key = self.wire_story()
        self.steer_presenter()
        ref = await self.call("host-a", "radio_newsroom", action="resolve", item_id=key,
                              consent=True, air_now=True, verified_source=True, spoken_text="공연장 소식입니다.")
        await self.review(EDITOR, script_id=ref["script_id"], revision=1, decision="approve")
        await self.air.tick()
        self.assertTrue(self.air.public_on_air("main")["playing"]["is_newsroom"])
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_rechecks_current_voice_before_delivery(self):
        line = await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        self.now = line["ends_at"]
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertFalse(any(call.args[4] == event["id"] for call in send.call_args_list))
        self.assertFalse(self.store.signal_pending(event["id"]))
        self.assertFalse(self.air.receipt_current(event))

    async def test_solo_followup_sends_only_on_the_presenters_original_return(self):
        await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        self.air.wired_outputs.remove("return-host-a")
        self.assertIsNone(self.air.return_ready(event, payload, self.now))
        self.air.wired_outputs.add("return-host-a")
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        dest = [call.args[3] for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual(dest, ["return-host-a"])
        self.assertFalse(self.store.signal_pending(event["id"]))

    async def test_review_retires_an_unsent_request_to_prepare_the_next_script(self):
        other = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="DJ", title="Autumn", seconds=181)
        await self.call("host-a", "radio_play", track_id=other["id"])
        await self.air.tick()
        calls = [json.loads(sig["payload_json"])["reason"] for sig in self.store.due_signals(self.now, limit=50)
                 if sig["kind"] == SignalKind.BREAK_DUE and json.loads(sig["payload_json"])["channel"] == "main"]
        self.assertIn("prepare_script", calls)
        await self.draft()
        self.assertEqual(self.main_wakes(), [])
        self.now += 65
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])

    async def test_cancelled_review_can_call_the_host_again_during_the_same_song(self):
        self.now = _kst_ts(11, 12)
        for _ in range(16):
            await self.air.tick()
            self.now += 5
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        ref = await self.draft(text="Queued for review.", track_id=None)
        self.assertEqual(self.main_wakes(), [])
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])

    async def test_abandoned_intro_cancels_queued_receipt_but_keeps_playout_credit(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        spoken = await self.draft(track_id=None, text="We will take a short break.")
        aired = await self.review(EDITOR, **spoken, decision="approve")
        self.assertEqual(aired["voice_status"], "playing")
        ref = await self.draft()
        accepted = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(accepted["voice_status"], "queued")
        await self.call(None, "radio_control", command="pause")
        self.now += 8 * 86400
        await self.air.tick()
        late = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((late["voice_status"], late["track_status"]), ("cancelled", "cancelled"))
        self.assertEqual((late["state"], late["delivery"]["status"]), ("cancelled", "withdrawn"))
        self.assertNotEqual(self.air.scripts._get(spoken["script_id"])["state"], "cancelled")

    async def test_resume_between_file_sweeps_cannot_air_stale_copy_or_call_its_panel(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        spoken = await self.draft(track_id=None, text="잠시 쉬고 돌아올게요.")
        await self.review(EDITOR, **spoken, decision="approve")
        expired = await self.draft(ask_guest="guest-c", question="오늘의 곡은 어떤가요?")
        accepted = await self.review(EDITOR, **expired, decision="approve")
        self.assertEqual(accepted["voice_status"], "queued")
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS - 10
        await self.air.tick()
        self.assertEqual(self.store.get_segment(accepted["voice_segment_id"])["status"], "queued")
        self.now += 11
        await self.call(None, "radio_control", command="resume")
        item = await self.call(None, "radio_scripts", script_id=expired["script_id"])
        self.assertEqual((item["voice_status"], item["track_status"]), ("cancelled", "cancelled"))
        self.assertEqual(item["cancellation_reason"], "queue_expired")
        self.assertEqual(item["delivery"]["status"], "withdrawn")
        self.assertIsNone(self.store.get_segment(item["voice_segment_id"])["ends_at"])
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_ASK for s in self.store.due_signals(self.now)))

    async def queue_live_question(self):
        self.cfg.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_speak", text="다음 코너입니다.", consent=True)
        question = await self.call("host-a", "radio_speak", **self.speech,
                                   ask_guest="guest-c", question="연주에서 무엇이 들렸나요?")
        sid = question["voice_segment"]["id"]
        tid = question["track_segment"]["id"]
        ask = question["panel_ask"]["ask_id"]
        return sid, tid, ask

    async def test_resume_waiting_for_the_clock_does_not_air_an_expired_question(self):
        sid, tid, ask = await self.queue_live_question()
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS
        async with self.air._tick_lock:
            resuming = asyncio.create_task(self.call(None, "radio_control", command="resume"))
            await asyncio.sleep(0)
            self.assertFalse(resuming.done())
            self.now += 1
        await resuming
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "withdrawn")
        for part in (sid, tid):
            self.assertEqual(self.store.get_segment(part)["status"], "cancelled")
            self.assertIsNone(self.store.get_segment(part)["started_at"])

    async def test_retiring_another_channel_can_cross_the_playout_deadline(self):
        sid, _, ask = await self.queue_live_question()
        self.now += self.store.AUDIO_RETENTION_SECONDS

        async def pending_audio():
            try:
                await asyncio.Event().wait()
            finally:
                self.now += 1

        self.air._buffer("removed").pending = asyncio.create_task(pending_audio())
        await asyncio.sleep(0)
        fresh = await self.call("host-a", "radio_speak", channel="main", text="새 소식입니다.", consent=True)
        self.assertEqual(self.store.get_segment(fresh["voice_segment"]["id"])["status"], "playing")
        self.assertIsNone(self.store.get_segment(sid)["started_at"])
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "withdrawn")

    async def test_boot_withdraws_a_legacy_unplayed_question_before_it_can_time_out(self):
        sid, tid, ask = await self.queue_live_question()
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        # The older booth retired the sound but left its invitation open.
        self.store.db.execute("UPDATE segments SET status='cancelled' WHERE id IN (?,?)", (sid, tid))
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "open")
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.call(None, "radio_control", command="resume")
        invitation = self.store.get_panel_ask(ask)
        self.assertEqual((invitation["state"], invitation["decline_reason"]), ("withdrawn", "queue_expired"))
        self.assertFalse(any(json.loads(s["payload_json"]).get("panel_missed", {}).get("ask_id") == ask
                             for s in self.store.due_signals(self.now)))

    async def test_stale_live_question_releases_only_its_own_guest_and_track(self):
        sid, tid, ask = await self.queue_live_question()
        # A pre-upgrade booth may have inserted the song slightly later.
        self.store.db.execute("UPDATE segments SET created_at=created_at+2 WHERE id=?", (tid,))
        sent, pending, other = [
            self.store.enqueue_signal(binding="panel-guest-c", kind=SignalKind.PANEL_ASK,
                                      payload={"channel": "main", "ask_id": target},
                                      dedup_key=key, now=self.now)
            for key, target in (("sent", ask), ("waiting", ask), ("other", "newer"))
        ]
        self.store.mark_signal_delivered(sent, "accepted", self.now)
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS - 10
        await self.air.tick()
        self.now += 11
        # A separate, recent announcement survives the expiry of the question.
        fresh = self.store.enqueue_segment(kind=SegmentKind.SPOT, channel="main", duration=8, now=self.now)
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "withdrawn")
        for seg_id in (sid, tid):
            self.assertEqual(self.store.get_segment(seg_id)["status"], "cancelled")
            self.assertIsNone(self.store.get_segment(seg_id)["started_at"])
        self.assertEqual(self.store.get_segment(fresh["id"])["status"], "queued")
        signals = {r["id"]: (r["receipt_id"], r["terminal_error"])
                   for r in self.store.db.execute("SELECT * FROM signals")}
        self.assertEqual(signals[sent], ("accepted", None))
        self.assertEqual(signals[pending], (None, "panel_withdrawn"))
        self.assertEqual(signals[other], (None, None))

    async def test_script_dispatch_racing_the_clock_expires_only_the_unplayed_receipt(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        first = await self.draft(track_id=None, text="광고 듣고 돌아올게요.")
        await self.review(EDITOR, **first, decision="approve")
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            for _ in range(2):
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        sent = [call.kwargs["script_ref"]["script_id"] for call in send.call_args_list
                if call.args[5] == SignalKind.SCRIPT_QUEUED]
        self.assertEqual(sent, [first["script_id"]])
        item = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(item["delivery"]["status"], "withdrawn")

    async def test_legacy_cancelled_voice_keeps_its_expired_queue_notice_off_the_wire(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        first = await self.draft(track_id=None, text="다음 순서를 소개할게요.")
        await self.review(EDITOR, **first, decision="approve")
        ref = await self.draft()
        item = await self.review(EDITOR, **ref, decision="approve")
        self.store.db.execute("UPDATE segments SET status='cancelled' WHERE status='queued'")
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        state = await self.call(None, "radio_scripts", script_id=item["script_id"])
        self.assertEqual(state["cancellation_reason"], "queue_expired")
        self.assertEqual(state["delivery"]["status"], "withdrawn")

    async def queued_guest_reply(self):
        self.cfg.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        self.air.wired_outputs.add("mic-host-a")
        q = await self.call("host-a", "radio_speak", **self.speech, ask_guest="guest-c")
        ask_id = q["panel_ask"]["ask_id"]
        self.now += 8
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["kind"], SegmentKind.TRACK)
        reply = await self.call("guest-c", "radio_panel_reply", ask_id=ask_id, decision="accept",
                                text="저는 베이스 소리가 좋아요.", consent=True)
        rid = reply["segment"]["id"]
        self.assertEqual(self.store.get_segment(rid)["status"], "queued")
        return rid, ask_id

    async def test_unplayed_panel_reply_expires_even_if_dispatch_runs_before_the_clock(self):
        rid, ask = await self.queued_guest_reply()
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(SignalKind.PANEL_REPLY, [c.args[5] for c in send.call_args_list])
        self.assertEqual(self.store.get_segment(rid)["status"], "cancelled")
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "answered")

    async def test_legacy_expired_panel_reply_cannot_wake_the_host_after_restart(self):
        rid, ask = await self.queued_guest_reply()
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        # An old worker retired the audio but left the outgoing answer queued.
        self.store.db.execute("UPDATE segments SET status='cancelled' WHERE id=?", (rid,))
        await self.air.shutdown()
        self.open_worker()
        self.air.wired_outputs.add("mic-host-a")
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(SignalKind.PANEL_REPLY, [c.args[5] for c in send.call_args_list])
        self.assertEqual(self.store.get_panel_ask(ask)["reply_segment_id"], rid)

    async def test_withdrawal_can_wake_an_idle_host_in_the_same_minute(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        ref = await self.draft()
        self.assertEqual(self.main_wakes(), [])
        self.now += 2
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])

    async def test_review_does_not_summon_a_substitute_or_delay_station_music(self):
        await self.draft(text="Good evening.", track_id=None)
        await self.advance_failover()
        playing = self.store.current_segment("main")
        self.assertEqual((playing["speaker"], playing["track_id"]), ("station", self.track["id"]))
        self.assertEqual(self.main_wakes(), [])
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_retained_before_auto_dj_start_calls_once_across_the_boundary(self):
        ref = await self.draft(text="The next break.", track_id=None)
        await self.air.tick()
        self.retain_review(ref)
        self.now += self.cfg_live.station.idle_spot_delay_seconds
        await self.air.tick()
        playing = self.store.current_segment("main")
        wake = self.host_call()
        payload = json.loads(wake["payload_json"])
        self.assertEqual((payload["reason"], payload["track_segment_id"]), ("prepare_script", playing["id"]))
        self.store.mark_signal_delivered(wake["id"], "received", self.now)
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])

    async def test_retained_review_releases_one_track_cue_for_auto_dj_after_restart(self):
        ref = await self.draft(text="The next break.", track_id=None)
        await self.air.tick()
        self.now += self.cfg_live.station.idle_spot_delay_seconds
        await self.air.tick()
        playing = self.store.current_segment("main")
        self.assertEqual(playing["track_id"], self.track["id"])
        self.assertEqual(self.main_wakes(), [])
        self.retain_review(ref)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        payload = json.loads(self.host_call()["payload_json"])
        self.assertEqual((payload["reason"], payload["track_segment_id"]), ("prepare_script", playing["id"]))
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertEqual(len(self.store.open_standby_offers(channel="main", active_at=self.now)), 1)

    def break_calls(self):
        """Every microphone call made for this channel, sent or not."""
        return [json.loads(row["payload_json"]) for row in self.store.db.execute(
            "SELECT payload_json FROM signals WHERE kind IN (?, ?) ORDER BY rowid",
            (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER))
            if json.loads(row["payload_json"])["channel"] == "main"]

    async def play_out(self, segment):
        """Tick through the rest of a segment and return what the station airs next."""
        while self.now < segment["ends_at"]:
            await self.air.tick()
            self.now = min(self.now + 5, segment["ends_at"])
        await self.air.tick()
        return self.store.current_segment("main")

    async def draft_during_auto_dj(self):
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                artist="DJ", title="Autumn", seconds=181)
        await self.air.tick()
        self.now += self.cfg_live.station.idle_spot_delay_seconds
        await self.air.tick()
        playing = self.store.current_segment("main")
        self.assertTrue(playing["is_fill"])
        self.now += 5
        ref = await self.draft(text="The next break.", track_id=None)
        return ref, playing, len(self.break_calls())

    async def test_station_song_on_air_at_submission_covers_the_review(self):
        ref, playing, before = await self.draft_during_auto_dj()
        self.retain_review(ref)
        following = await self.play_out(playing)
        self.assertNotEqual(following["id"], playing["id"])
        self.assertNotIn(playing["id"], [c.get("track_segment_id") for c in self.break_calls()[before:]])
        # The editor has had the whole song. The next one can call the host.
        self.now += 1
        await self.air.tick()
        self.assertEqual([c.get("track_segment_id") for c in self.break_calls()[before:]], [following["id"]])

    async def test_song_on_air_at_a_rewrite_request_covers_the_rewrite(self):
        ref, playing, before = await self.draft_during_auto_dj()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        following = await self.play_out(playing)
        self.assertNotIn(playing["id"], [c.get("track_segment_id") for c in self.break_calls()[before:]])
        self.now += 1
        await self.air.tick()
        self.assertEqual([c.get("track_segment_id") for c in self.break_calls()[before:]], [following["id"]])

    async def test_withdrawing_a_rewrite_calls_the_host_during_the_same_song(self):
        ref, playing, before = await self.draft_during_auto_dj()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.air.tick()
        self.assertEqual(self.break_calls()[before:], [])
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual([c["track_segment_id"] for c in self.break_calls()[before:]], [playing["id"]])

    async def test_undelivered_rewrite_request_calls_the_host_during_the_same_song(self):
        ref, playing, before = await self.draft_during_auto_dj()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        notice, = [s for s in self.store.due_signals(self.now, limit=50) if s["kind"] == SignalKind.SCRIPT_CHANGES]
        self.store.fail_signal(notice["id"], self.now)
        await self.air.tick()
        self.assertEqual([c["track_segment_id"] for c in self.break_calls()[before:]], [playing["id"]])

    async def test_station_credit_alone_cannot_turn_a_selected_song_into_auto_dj(self):
        ref = await self.draft(text="The next break.", track_id=None)
        track = self.store.enqueue_segment(kind=SegmentKind.TRACK, speaker="station", duration=181,
                                           track_id=self.track["id"], now=self.now)
        self.store.start_segment(track["id"], self.now)
        self.retain_review(ref)
        await self.air.shutdown()
        self.store.db.execute("ALTER TABLE segments DROP COLUMN standby_fill")
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], track["id"])
        self.assertEqual(self.main_wakes(), [])

    def retain_review(self, ref):
        event = self.event(ref)
        request, = [s for s in self.store.due_signals(self.now, limit=50)
                    if s["kind"] == SignalKind.SCRIPT_REVIEW
                    and event_id("radio", s["binding"], s["id"]) == event]
        self.store.mark_signal_delivered(request["id"], event, self.now)
        return event, request["id"]

    async def pending_during_station_music(self):
        from station_breaks import Rotation, StationBreaks, StationClip

        clip = StationClip("Music", "Original", "station-original.mp3", 37, 6)
        notice = StationClip("Notice", "ID", "station-id.mp3", 5, None, Rotation("promo", channels=("other",)))
        for item in (notice, clip):
            (self.store.audio_dir / item.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [notice, clip])
        ref = await self.draft()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])
        playing = self.store.current_segment("main")
        self.assertEqual(playing["audio_file"], clip.filename)
        self.now += 1
        return ref, playing["id"]

    def host_call(self):
        wake, = [s for s in self.store.due_signals(self.now, limit=50)
                 if s["kind"] == SignalKind.BREAK_DUE and json.loads(s["payload_json"])["channel"] == "main"]
        return wake

    async def start_unanswered_fill(self, *, reminder=60):
        self.cfg.write_text(STATION.replace("[station]", f"[station]\nbreak_reminder_seconds = {reminder}"))
        self.cfg_live.reload_strict()
        self.air.wired_outputs.update({"mic-host-a", "return-host-a"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        ref, _ = await self.pending_during_station_music()
        for sig in self.store.due_signals(self.now):
            if sig["kind"] == SignalKind.SHIFT_START:
                self.store.mark_signal_delivered(sig["id"], "webhook:opening", self.now)
        self.fill_ref = ref
        _, self.fill_delivery = self.retain_review(ref)
        await self.air.tick()
        call = self.host_call()
        self.assertEqual((call["binding"], call["return_binding"]), ("mic-host-a", None))
        return call

    async def next_station_clip(self):
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        return [s for s in self.store.due_signals(self.now, limit=50)
                if s["kind"] == SignalKind.BREAK_REMINDER and json.loads(s["payload_json"])["channel"] == "main"]

    async def test_unanswered_station_fill_reminds_once_on_the_presenter_return_route(self):
        call = await self.start_unanswered_fill()
        # The receipt can lag the initial call. The second boundary is 73s
        # after creating the call but only 53s after it reached Patchbay.
        self.now += 20
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        self.assertEqual(await self.next_station_clip(), [])
        self.assertEqual(await self.next_station_clip(), [])
        reminder, = await self.next_station_clip()
        self.assertEqual(reminder["return_binding"], "return-host-a")
        self.assertEqual(json.loads(reminder["payload_json"])["reason"], "station_fill")
        clip = self.store.current_segment("main")
        signing_key(self.root, "radio", "return-host-a", create=True)
        receipt = event_id("radio", "return-host-a", reminder["id"])
        body = json.dumps({"state": "retained", "event_id": receipt}).encode()
        send = AsyncMock(returncode=0)
        send.communicate.return_value = (body + b"\n202", b"")
        with patch("patchbay_signal.asyncio.create_subprocess_exec", return_value=send) as request:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertTrue(request.call_args.args[-1].endswith("/radio/return-host-a"))
        config = send.communicate.call_args.args[0].decode()
        message = json.loads(json.loads(config.split("data-binary = ")[1]))
        self.assertEqual(message["delivery_id"], reminder["id"])
        payload = json.loads(reminder["payload_json"])
        self.assertEqual(message["payload"], {
            "kind": SignalKind.BREAK_REMINDER, "reason": "station_fill", "channel": "main",
            "slot_start": payload["slot_start"], "slot_end": payload["slot_end"],
        })
        self.assertEqual(self.store.current_segment("main")["id"], clip["id"])
        for _ in range(5):
            self.assertEqual(await self.next_station_clip(), [])
            self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())

    async def sent_fill_reminder(self, *, use_return=True):
        call = await self.start_unanswered_fill(reminder=20)
        if not use_return:
            self.air.wired_outputs.remove("return-host-a")
            self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.store.mark_signal_delivered(reminder["id"], "webhook:second", self.now)
        self.now += 1

    async def assert_no_more_presenter_calls(self):
        for _ in range(3):
            self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
            self.assertNotIn(SignalKind.BREAK_REMINDER, self.main_wakes())
            await self.next_station_clip()

    async def test_uncovered_after_an_editor_bulletin_returns_to_the_host(self):
        await self.bulletin_return()

    async def test_uncovered_after_an_editor_bulletin_restart_keeps_the_first_deadline(self):
        await self.bulletin_return(restart=True)

    async def test_uncovered_after_an_editor_bulletin_tick_preserves_the_wait(self):
        await self.bulletin_return(middle=True)

    async def test_uncovered_after_an_editor_bulletin_finished_offline(self):
        await self.bulletin_return(restart=True, boundary=True)

    async def bulletin_return(self, *, restart=False, boundary=False, middle=False):
        track, when = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        desk = await self.call(None, "radio_newsroom", action="submit", channel="main", kind="bulletin",
                               body="Fresh observations from the weather desk.", title="Weather", consent=True,
                               air_now=True)
        self.now = track["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], desk["segment"]["id"])
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        ends = self.store.current_segment("main")["ends_at"]
        self.now = ends if boundary else self.now + 1
        if restart:
            await self.restart_filling(self.air.wired_outputs)
        elif middle:
            await self.air.tick()
        if not boundary:
            self.now = ends
            await self.air.tick()
        follow = self.host_call()
        data = json.loads(follow["payload_json"])
        self.assertEqual(data["segment_id"], self.store.current_segment("main")["id"])
        self.assertEqual(self.air._host_silent_since["main"][2], when)
        await self.deliver_return_call(follow)
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertEqual(self.air._host_silent_since["main"][2], when)
        self.assertEqual(self.air._pending_wake_at[("main", "host-a")][1], when)
        await self.check_relief_deadline(when)

    async def check_relief_deadline(self, since):
        self.now = since + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        relief, = self.store.open_standby_offers(channel="main")
        self.assertEqual(relief["primary_host"], "host-a")

    async def deliver_return_call(self, signal):
        with patch("signal_delivery.deliver", return_value=("webhook:back", False)) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", signal)
        send.assert_awaited_once()
        self.assertEqual(send.call_args.args[3:6], ("mic-host-a", signal["id"], SignalKind.BREAK_DUE))
        self.assertFalse(self.store.signal_pending(signal["id"]))

    async def test_uncovered_after_song_still_reaches_the_primary_mic(self):
        await self.uncovered_song_return(timed=False)

    async def test_uncovered_after_song_waits_for_a_booked_spot_to_finish(self):
        await self.uncovered_song_return(timed=True)

    async def test_uncovered_after_song_restart_during_the_song(self):
        await self.uncovered_song_return(timed=True, restart="song")

    async def test_uncovered_after_song_restart_during_the_spot(self):
        await self.uncovered_song_return(timed=True, restart="spot")

    async def test_uncovered_after_song_ended_at_boot(self):
        await self.uncovered_song_return(timed=False, restart="boundary")

    async def test_uncovered_after_song_and_spot_ended_at_boot(self):
        await self.uncovered_song_return(timed=True, restart="after-spot")

    async def test_pause_releases_a_pre_break_wait_even_if_the_same_song_resumes(self):
        track, since = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        await self.call(None, "radio_control", command="pause")
        await self.restart_filling(self.air.wired_outputs)
        await self.call(None, "radio_control", command="resume")
        self.assertEqual(self.store.current_segment("main")["id"], track["id"])
        self.assertEqual(self.air._host_silent_since["main"][2], self.now)
        self.now = since + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_submission_releases_a_pre_break_wait_across_restart(self):
        track, since = await self.before_song_end(timed=True)
        self.now = track["ends_at"] - 20
        await self.draft(track_id=None, text="Get ready for another set.")
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn("main", self.air._host_silent_since)
        self.now = since + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_ready_script_prevents_a_pre_break_recall_at_boot(self):
        track, _ = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        ref = await self.draft(track_id=None, text="Thank you for listening.")
        queued = await self.review(EDITOR, decision="approve", **ref)
        self.now = track["ends_at"]
        await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.store.current_segment("main")["id"], queued["voice_segment_id"])
        # The old song's pre-break call is over. Only the new spoken
        # segment may ask for preparation, without starting a relief clock.
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        (_, payload), = self.solo_script_wakes()
        self.assertEqual(payload["reason"], "prepare_script")
        self.assertEqual(payload["voice_segment_id"], queued["voice_segment_id"])
        self.assertNotIn("track_segment_id", payload)
        self.assertNotIn("main", self.air._host_silent_since)
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_dismissing_the_hosts_unheard_bulletin_preserves_the_pre_break_deadline(self):
        track, since = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        item = await self.call(None, "radio_newsroom", action="submit", channel="main", kind="bulletin",
                               title="새 소식", body="잠시 후 만나요.")
        key = item["item"]["id"]
        ref = await self.call("host-a", "radio_newsroom", action="resolve", item_id=key,
                              air_now=True, consent=True, delivery="scripted")
        approved = await self.review(EDITOR, script_id=ref["script_id"], revision=1, decision="approve")
        self.assertEqual(approved["voice_status"], "queued")
        self.now += 1
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        await self.call(None, "radio_newsroom", action="resolve", item_id=key, status="dismissed")
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.air._host_silent_since["main"][2], since)
        await self.check_relief_deadline(since)

    async def before_song_end(self, *, timed):
        self.now = _kst_ts(10, 12)
        self.air.wired_outputs.update({"mic-host-a", "return-host-a"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib")
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        track = self.store.current_segment("main")
        self.assertEqual(track["kind"], SegmentKind.TRACK)
        clips = [StationClip("Notice", "Station", "station-notice.mp3", 12, None),
                 StationClip("Theme", "Short music", "station-theme.mp3", 10, 2, Rotation("original"))]
        if timed:
            clips.append(StationClip("Booked", "Ad", "station-ad.mp3", 10, None, Rotation("ad", minute=15)))
        for c in clips:
            (self.store.audio_dir / c.filename).write_bytes(b"ID3TEST")
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        for sig in self.store.due_signals(self.now, limit=50):
            self.store.mark_signal_delivered(sig["id"], "webhook:prepare", self.now)
        self.now = track["ends_at"] - 75
        await self.air.tick()
        for sig in self.store.due_signals(self.now, limit=50):
            self.store.mark_signal_delivered(sig["id"], "webhook:early", self.now)
        return track, self.air._host_silent_since["main"][2]

    async def uncovered_song_return(self, *, timed, restart=None):
        track, since = await self.before_song_end(timed=timed)
        if restart == "song":
            self.now = track["ends_at"] - 20
            await self.restart_filling(self.air.wired_outputs)
        self.now = track["ends_at"]
        if restart == "boundary":
            await self.restart_filling(self.air.wired_outputs)
        else:
            await self.air.tick()
        if timed:
            self.assertEqual(self.store.current_segment("main")["title"], "Booked")
            self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
            if restart == "spot":
                self.now += 5
                await self.restart_filling(self.air.wired_outputs)
            self.now = self.store.current_segment("main")["ends_at"]
            if restart == "after-spot":
                await self.restart_filling(self.air.wired_outputs)
            else:
                await self.air.tick()
        due = self.host_call()
        self.assertEqual(due["binding"], "mic-host-a")
        self.assertEqual(json.loads(due["payload_json"])["reason"], "station_fill")
        self.assertEqual(self.air._host_silent_since["main"][2], since)
        await self.deliver_return_call(due)
        await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.air._host_silent_since["main"][2], since)
        await self.check_relief_deadline(since)
        await self.next_station_clip()
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())

    async def test_worker_restart_keeps_the_same_fill_call_and_reminder(self):
        await self.sent_fill_reminder()
        await self.restart_filling(self.air.wired_outputs)
        await self.assert_no_more_presenter_calls()

    async def remaining_standby_offer(self, *, use_return=True):
        self.now = _kst_ts(10, 12)  # Both relief presenters are off duty.
        await self.sent_fill_reminder(use_return=use_return)
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        first, = self.store.open_standby_offers(channel="main")
        await self.call(first["relief_host"], "radio_standby_reply", offer_id=first["id"],
                        decision="decline", reason="Private reason")
        self.assertEqual(await self.next_station_clip(), [])
        second, = self.store.open_standby_offers(channel="main")
        self.assertNotEqual(first["relief_host"], second["relief_host"])
        return second

    async def unfilled_standby_return(self, last=None):
        if last is None:
            last = await self.remaining_standby_offer()
        self.now = last["expires_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_standby_offer(last["id"])["state"], "expired")
        reminder, = [s for s in self.store.due_signals(self.now, limit=50)
                     if s["kind"] == SignalKind.BREAK_REMINDER
                     and json.loads(s["payload_json"])["channel"] == "main"]
        return reminder

    async def relief_while_other_channel_is_live(self, *, main_end: int):
        self.now = _kst_ts(16, 12)
        schedule = STATION.replace("end_hour = 24", f"end_hour = {main_end}")
        with patch(__name__ + ".STATION", schedule):
            await self.sent_fill_reminder()
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(guest["relief_host"], "guest-c")
        return guest

    async def test_unfilled_standby_does_not_wait_for_a_presenter_on_duty_until_handover(self):
        last = await self.relief_while_other_channel_is_live(main_end=18)
        outcome = await self.unfilled_standby_return(last)
        self.assertEqual(outcome["return_binding"], "return-host-a")
        self.assertTrue(json.loads(outcome["payload_json"])["standby_unfilled"])
        self.assertNotIn("host-b", outcome["payload_json"])
        self.assertNotIn("guest-c", outcome["payload_json"])
        self.store.mark_signal_delivered(outcome["id"], "webhook:outcome", self.now)
        await self.restart_filling(self.air.wired_outputs)
        await self.assert_no_more_presenter_calls()

    async def test_unfilled_standby_does_not_count_a_shorter_duty_as_a_refusal(self):
        guest = await self.relief_while_other_channel_is_live(main_end=24)
        self.now = guest["expires_at"]
        await self.air.tick()
        await self.assert_no_more_presenter_calls()
        self.now = _kst_ts(18, 0)
        await self.air.tick()
        next_guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(next_guest["relief_host"], "host-b")

    async def test_unfilled_standby_rechecks_the_other_show_on_return(self):
        last = await self.relief_while_other_channel_is_live(main_end=18)
        outcome = await self.unfilled_standby_return(last)
        self.cfg.write_text(self.cfg.read_text().replace('id = "cinema"', 'id = "cinema"\nenabled = false'))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", outcome)
        send.assert_not_called()
        self.assertTrue(self.store.signal_pending(outcome["id"]))
        self.now += 1
        await self.air.tick()
        next_guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(next_guest["relief_host"], "host-b")

    async def test_consecutive_duty_elsewhere_counts_until_handover(self):
        split = STATION.replace('  end_hour = 18', '''  end_hour = 17
  title = "Film talk"
  host = "host-b"

  [[channels.shows]]
  start_hour = 17
  end_hour = 18''')
        with patch(__name__ + ".STATION", split):
            last = await self.relief_while_other_channel_is_live(main_end=18)
        await self.unfilled_standby_return(last)

    async def test_later_booking_does_not_backdate_the_presenters_absence(self):
        schedule = STATION.replace("end_hour = 24", "end_hour = 18")
        with patch(__name__ + ".STATION", schedule.replace('id = "cinema"', 'id = "cinema"\nenabled = false')):
            await self.sent_fill_reminder()
        self.cfg.write_text(self.cfg.read_text().replace("enabled = false", "enabled = true"))
        self.cfg_live.reload_strict()
        self.store.upsert_shift(channel="cinema", slot_start=int(_kst_ts(16, 0)), slot_end=int(_kst_ts(18, 0)),
                                show_title="Afternoon Cinema", host="host-b", now=self.now)
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(guest["relief_host"], "guest-c")
        self.now = guest["expires_at"]
        await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def queue_news(self, speaker=None):
        await self.call(speaker, "radio_newsroom", action="submit", kind="bulletin", channel="main",
                        title="주말 극장", body="새 영화가 개봉했습니다.", consent=True, air_now=True,
                        delivery="ad_lib")

    async def test_completed_cover_then_another_channel_still_counts_through_handover(self):
        split = STATION.replace('  end_hour = 18', '  end_hour = 17')
        schedule = split.replace('  host = "host-b"', '  host = "guest-c"') + """
[[channels]]
id = "evening"
name = "After work"
frequency = "FM 98.7"
  [[channels.shows]]
  start_hour = 17
  end_hour = 18
  title = "Evening"
  host = "host-b"
"""
        start, handoff, end = [int(_kst_ts(h, 0)) for h in (16, 17, 18)]
        self.store.upsert_shift(channel="cinema", slot_start=start, slot_end=handoff, host="host-b",
                                show_title="Afternoon Cinema", status=ShiftStatus.ON_AIR, now=start)
        with patch(__name__ + ".STATION", schedule):
            await self.sent_fill_reminder()
        st = self.cfg_live.station
        since = self.air._host_silent_since["main"][2]
        self.store.upsert_shift(channel="evening", slot_start=handoff, slot_end=end, host="guest-c",
                                show_title="Evening", status=ShiftStatus.INVITED, now=start)
        self.assertEqual(self.air._continuous_presenters("main", since, self.now, end, st.tz()), {"host-b"})
        self.cfg.write_text(self.cfg.read_text().replace("Two signals, one engine", "Three signals"))
        self.cfg_live.reload_strict()
        self.assertNotEqual(st.revision, self.cfg_live.station.revision)
        self.store.complete_expired_shifts("cinema", handoff)
        self.store.upsert_shift(channel="evening", slot_start=handoff, slot_end=end, host="host-b",
                                show_title="Evening", status=ShiftStatus.ON_AIR, roster_managed=True, now=handoff + 5)
        self.assertEqual(self.air._continuous_presenters("main", since, handoff + 60, end, st.tz()), {"host-b"})

    async def test_enabling_a_channel_does_not_backdate_its_roster(self):
        with patch(__name__ + ".STATION", STATION.replace('id = "cinema"', 'id = "cinema"\nenabled = false')):
            since = self.now
            await self.sent_fill_reminder()
        self.cfg.write_text(self.cfg.read_text().replace("enabled = false", "enabled = true"))
        self.cfg_live.reload_strict()
        await self.air.tick()
        self.assertTrue(self.store.get_shift("cinema", int(_kst_ts(16, 0)))["roster_managed"])
        busy = self.air._continuous_presenters("main", since, self.now, int(_kst_ts(18, 0)),
                                               self.cfg_live.station.tz())
        self.assertEqual(busy, set())

    def test_accepted_invitation_is_counted_from_commitment(self):
        shift = self.store.upsert_shift(
            channel="cinema", slot_start=int(_kst_ts(16, 0)), slot_end=int(_kst_ts(18, 0)),
            show_title="Afternoon Cinema", host="guest-c", status=ShiftStatus.INVITED, now=self.now - 20,
        )
        self.store.transition_shift(shift["id"], ShiftStatus.COMMITTED, now=self.now + 5)
        row = self.store.transition_shift(shift["id"], ShiftStatus.ON_AIR, now=self.now + 10)
        self.assertFalse(self.store.held_shift_at(row, "guest-c", self.now))
        self.assertTrue(self.store.held_shift_at(row, "guest-c", self.now + 6))

    def test_on_air_invitation_keeps_its_acceptance_time_after_a_miss(self):
        start = int(_kst_ts(16, 0))
        shift = self.store.upsert_shift(
            channel="cinema", slot_start=start, slot_end=int(_kst_ts(18, 0)),
            show_title="Afternoon Cinema", host="guest-c", status=ShiftStatus.INVITED, now=self.now - 20,
        )
        self.store.transition_shift(shift["id"], ShiftStatus.ON_AIR, now=self.now)
        self.store.record_shift_programme(shift["id"], "programme", self.now)
        self.store.record_shift_miss("cinema", start, self.now + 50, after_notice=True)
        row = self.store.get_shift_by_id(shift["id"])
        self.assertGreater(row["updated_at"], self.now)
        self.assertTrue(self.store.held_shift_at(row, "guest-c", self.now + 1))
        self.assertFalse(self.store.held_shift_at(row, "guest-c", self.now - 1))

    async def test_private_news_holds_a_return_only_until_the_queue_has_programme_copy(self):
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        ref = await self.first_bulletin()
        await self.review(EDITOR, **ref, decision="approve")
        queued = self.store.next_queued("main")
        self.assertIsNone(self.store.segment_news(queued["id"]))
        self.assertTrue(self.store.only_queued_bulletins("main", "host-a"))
        self.assertFalse(self.store.only_queued_bulletins("main", "writer"))
        self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-a", duration=4,
                                   text="노래 한 곡 듣고 왔습니다.", now=self.now)
        self.assertFalse(self.store.only_queued_bulletins("main", "host-a"))

    async def test_bulletin_reclaiming_an_auto_song_keeps_the_call_only_at_the_cut(self):
        await self.sent_fill_reminder()
        clip = self.store.current_segment("main")
        key = clip["programme_key"]
        original = self.air._current_fill_call("main", "host-a", key)
        self.assertIsNotNone(original)
        self.now = clip["ends_at"]
        self.store.finish_segment(clip["id"], now=self.now)
        song = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=self.track["id"], speaker="station",
                                          programme_key=key, duration=181, now=self.now)
        self.store.start_segment(song["id"], self.now, fill=FillSource.STANDBY)
        self.now += 2
        await self.queue_news()
        async with self.air._host_turn("main", None) as turn:
            turn.fill_id = song["id"]
            with self.store.transaction():
                bulletin = self.air._reclaim_fill(self.cfg_live.station.channel("main"), turn.fill_id, self.now)
            await self.air._play_takeover(bulletin)
        self.assertEqual(self.store.get_segment(song["id"])["status"], "skipped")
        self.assertEqual(self.air._last_idle_call["main"].signal_id, original[1])
        await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.air._current_fill_call("main", "host-a", key), original)
        self.store.finish_segment(song["id"], SegmentStatus.SKIPPED, self.now - 1)
        self.assertIsNone(self.air._current_fill_call("main", "host-a", key))

    async def test_pending_outcome_waits_for_a_newsroom_bulletin(self):
        result = await self.unfilled_standby_return()
        await self.queue_news()
        for _ in range(2):  # Both queued and on air.
            with patch("signal_delivery.deliver") as send:
                await deliver_signal(self.air, self.root, 8935, "radio", result)
            send.assert_not_called()
            self.assertTrue(self.store.signal_pending(result["id"]))
            await self.next_station_clip()
        await self.restart_filling(self.air.wired_outputs)
        self.assertTrue(self.air.return_ready(result, json.loads(result["payload_json"]), self.now))
        self.assertTrue(self.store.signal_pending(result["id"]))

    async def test_presenter_reading_the_news_ends_the_old_break(self):
        last = await self.remaining_standby_offer()
        await self.queue_news("host-a")
        await self.next_station_clip()
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-a")
        self.assertEqual(self.store.get_standby_offer(last["id"])["state"], "cancelled")
        self.assertNotIn("main", self.air._host_silent_since)

    async def test_newsroom_bulletin_keeps_the_presenters_break_on_air(self):
        await self.check_unanswered_break_after_news(restart=False)

    async def test_newsroom_bulletin_keeps_the_presenters_break_through_restart(self):
        await self.check_unanswered_break_after_news(restart=True)

    async def check_unanswered_break_after_news(self, *, restart):
        last = await self.remaining_standby_offer()
        original = self.air._current_fill_call("main", "host-a", last["programme_key"])
        self.assertIsNotNone(original)
        await self.queue_news()
        await self.next_station_clip()
        bulletin = self.store.current_segment("main")
        self.assertEqual(self.store.segment_role(bulletin["id"]), "newsroom")
        self.assertEqual(bulletin["speaker"], "station")
        await self.air.tick()
        self.assertEqual(self.air._last_idle_call["main"].signal_id, original[1])
        await self.next_station_clip()
        if restart:
            await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.air._current_fill_call("main", "host-a", last["programme_key"]), original)
        result = await self.unfilled_standby_return(last)
        self.assertEqual(json.loads(result["payload_json"])["fill_call_id"], original[1])

    async def test_unfilled_standby_round_returns_one_outcome_without_speaking(self):
        result = await self.unfilled_standby_return()
        clip = self.store.current_segment("main")
        self.assertEqual(result["return_binding"], "return-host-a")
        self.assertFalse(self.store.queued_segments())
        await self.restart_filling(self.air.wired_outputs)
        signing_key(self.root, "radio", "return-host-a", create=True)
        receipt = event_id("radio", "return-host-a", result["id"])
        body = json.dumps({"state": "retained", "event_id": receipt}).encode()
        send = AsyncMock(returncode=0)
        send.communicate.return_value = (body + b"\n202", b"")
        with patch("patchbay_signal.asyncio.create_subprocess_exec", return_value=send):
            await deliver_signal(self.air, self.root, 8935, "radio", result)
        wire = send.communicate.call_args.args[0].decode()
        message = json.loads(json.loads(wire.split("data-binary = ")[1]))
        self.assertEqual(message["delivery_id"], result["id"])
        context = json.loads(result["payload_json"])
        self.assertEqual(message["payload"], {
            "kind": SignalKind.BREAK_REMINDER, "reason": "station_fill", "channel": "main",
            "slot_start": context["slot_start"], "slot_end": context["slot_end"],
            "standby_unfilled": True,
        })
        self.assertEqual(self.store.current_segment("main")["id"], clip["id"])
        await self.restart_filling(self.air.wired_outputs)
        await self.assert_no_more_presenter_calls()

    async def test_pending_unfilled_standby_outcome_yields_to_returning_presenter(self):
        result = await self.unfilled_standby_return()
        await self.call("host-a", "radio_speak", channel="main", consent=True,
                        delivery="ad_lib", text="Back with you.")
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", result)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(result["id"]))

    async def test_unfilled_standby_requires_the_actual_roster_and_this_break(self):
        last = await self.remaining_standby_offer()
        for changed in ({"programme_key": "previous"}, {"primary_host": "someone-else"},
                        {"now": self.now - 3600}):
            args = {k: last[k] for k in ("channel", "slot_start", "programme_key", "primary_host", "relief_host")}
            stale = self.store.create_standby_offer(
                **{**args, "now": self.now, **changed}, expires_at=last["expires_at"])
            await self.call(stale["relief_host"], "radio_standby_reply", offer_id=stale["id"], decision="decline")
        self.assertEqual(await self.next_station_clip(), [])
        await self.call(last["relief_host"], "radio_standby_reply", offer_id=last["id"], decision="accept",
                        consent=True, text="A brief update from the studio.")
        self.assertEqual(await self.next_station_clip(), [])
        self.assertEqual(self.store.current_segment("main")["speaker"], last["relief_host"])

    async def test_unfilled_standby_cannot_bypass_a_rejected_reminder(self):
        self.now = _kst_ts(10, 12)
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.store.fail_signal(reminder["id"], self.now, terminal="rejected")
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        for candidate in ("host-b", "guest-c"):
            offer, = self.store.open_standby_offers(channel="main")
            self.assertEqual(offer["relief_host"], candidate)
            self.now = offer["expires_at"]
            await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def test_unfilled_standby_stops_when_failover_is_disabled_before_delivery(self):
        result = await self.unfilled_standby_return()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nstandby_failover_seconds = 0"))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", result)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(result["id"]))

    async def test_unfilled_standby_outcome_keeps_the_original_return_wire_after_reinstall(self):
        last = await self.remaining_standby_offer()
        await self.restart_filling({"mic-host-a"})
        outcome = await self.unfilled_standby_return(last)
        self.assertEqual(outcome["return_binding"], "return-host-a")
        with patch("signal_delivery.deliver") as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(outcome["id"], [c.args[4] for c in send.call_args_list])
        self.assertTrue(self.store.signal_pending(outcome["id"]))
        await self.restart_filling({"mic-host-a", "return-host-a"})
        await self.check_boundary(outcome)

    async def test_unfilled_standby_outcome_stays_on_the_mic_if_a_return_is_added(self):
        last = await self.remaining_standby_offer(use_return=False)
        await self.restart_filling({"mic-host-a", "return-host-a"})
        outcome = await self.unfilled_standby_return(last)
        self.assertIsNone(outcome["return_binding"])
        with patch("signal_delivery.deliver", return_value=("webhook:mic", False)) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", outcome)
        self.assertEqual(send.call_args.args[3], "mic-host-a")

    async def test_unfilled_standby_uses_the_expiry_before_a_late_reminder_receipt(self):
        self.now = _kst_ts(10, 12)
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        first, = self.store.open_standby_offers(channel="main")
        self.now = first["expires_at"]
        await self.air.tick()
        last, = self.store.open_standby_offers(channel="main")
        self.now = last["expires_at"] + 1
        self.store.mark_signal_delivered(reminder["id"], "webhook:late", self.now)
        self.now += 1
        await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def test_unfilled_standby_rechecks_new_candidates_before_delivering(self):
        result = await self.unfilled_standby_return()
        original = self.cfg.read_text()
        self.cfg.write_text(original.replace('hosts = ["host-a", "host-b"]',
                                             'hosts = ["host-a", "host-b", "host-d"]'))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver", return_value=("webhook:outcome", False)) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", result)
            send.assert_not_called()
            self.assertTrue(self.store.signal_pending(result["id"]))
            self.now += 1
            await self.air.tick()
            added, = self.store.open_standby_offers(channel="main")
            self.assertEqual(added["relief_host"], "host-d")
            await self.call("host-d", "radio_standby_reply", offer_id=added["id"], decision="decline")
            retry, = await self.next_station_clip()
            self.assertEqual(retry["id"], result["id"])
            await deliver_signal(self.air, self.root, 8935, "radio", retry)
            send.assert_awaited_once()

    async def test_unfilled_standby_waits_for_a_boundary_after_the_decline_across_restart(self):
        last = await self.remaining_standby_offer()
        self.now += 1
        await self.call(last["relief_host"], "radio_standby_reply", offer_id=last["id"], decision="decline")
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn(SignalKind.BREAK_REMINDER, self.main_wakes())
        result, = await self.next_station_clip()
        self.assertTrue(json.loads(result["payload_json"])["standby_unfilled"])

    async def test_unfilled_standby_keeps_declines_before_a_replaced_fill_call(self):
        self.now = _kst_ts(10, 12)
        original = await self.start_unanswered_fill(reminder=20)
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        first, = self.store.open_standby_offers(channel="main")
        await self.call(first["relief_host"], "radio_standby_reply", offer_id=first["id"], decision="decline")
        self.now = self.store.current_segment("main")["ends_at"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", original)
            send.assert_not_called()
        await self.air.tick()
        replacement = self.host_call()
        self.assertNotEqual(original["id"], replacement["id"])
        self.store.mark_signal_delivered(replacement["id"], "webhook:initial", self.now)
        reminder, = await self.next_station_clip()
        self.store.mark_signal_delivered(reminder["id"], "webhook:reminder", self.now)
        last, = self.store.open_standby_offers(channel="main")
        await self.restart_filling(self.air.wired_outputs)
        result = await self.unfilled_standby_return(last)
        self.assertEqual(json.loads(result["payload_json"])["fill_call_id"], replacement["id"])

    async def restart_filling(self, outputs):
        breaks = self.air.breaks
        await self.air.shutdown()
        self.open_worker()
        self.air.breaks = breaks
        self.air.wired_outputs.update(outputs)
        self.store.configure_returns(self.cfg_live.station, outputs)
        self.air.reconcile_on_boot()
        await self.air.tick()

    async def test_a_mic_change_does_not_repeat_the_presenter_call_on_the_shared_cue(self):
        await self.sent_fill_reminder()
        await self.restart_filling({"cue"})
        await self.assert_no_more_presenter_calls()

    async def check_boundary(self, signal):
        self.now = self.store.current_segment("main")["ends_at"] + 0.03
        with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertNotIn(signal["id"], [c.args[4] for c in send.call_args_list])
            self.assertTrue(self.store.signal_pending(signal["id"]))
            await self.air.tick()
            self.now += 1.1
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(signal["id"], [c.args[4] for c in send.call_args_list])
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())

    async def test_station_reminder_waits_across_the_tick_between_two_clips(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        await self.check_boundary(reminder)
        await self.assert_no_more_presenter_calls()

    async def test_station_reminder_waits_for_the_end_of_a_scheduled_ad(self):
        from station_breaks import Rotation, StationBreaks, StationClip

        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        ad = StationClip("Ad", "Ad", "station-ad.mp3", 10, None, Rotation("ad", minute=13))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [ad, *self.air.breaks.music])
        reminder, = await self.next_station_clip()
        self.now = self.store.current_segment("main")["ends_at"] - 2
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        await self.next_station_clip()
        self.assertEqual(self.store.current_segment("main")["audio_file"], ad.filename)
        with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertNotIn(reminder["id"], [c.args[4] for c in send.call_args_list])
            self.assertTrue(self.store.signal_pending(reminder["id"]))
            await self.next_station_clip()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(reminder["id"], [c.args[4] for c in send.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_unconfirmed_initial_call_keeps_its_wire_on_a_late_tick(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.now = self.store.current_segment("main")["ends_at"] - 2
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        await self.check_boundary(call)

    async def test_a_later_track_delivery_retires_a_deferred_station_reminder(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        # A receipt for the standby song arrives while the reminder is pending.
        cue = self.store.enqueue_signal(
            binding=call["binding"], kind=SignalKind.BREAK_DUE,
            payload={**json.loads(call["payload_json"]), "reason": "pre_break", "track_segment_id": "auto"},
            dedup_key="standby-cue", coalesce_key="break:main:host-a", now=self.now,
        )
        self.store.mark_signal_delivered(cue, "webhook:standby-song", self.now)
        with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(reminder["id"], [c.args[4] for c in send.call_args_list])
        self.assertFalse(self.store.signal_pending(reminder["id"]))
        await self.assert_no_more_presenter_calls()

    async def test_failed_redispatch_does_not_reset_an_answered_fill_reminder(self):
        await self.sent_fill_reminder()
        retry = await self.call(None, "radio_script_redispatch", **self.fill_ref, delivery_id=self.fill_delivery)
        self.store.fail_signal(retry["delivery"]["delivery_id"], self.now, terminal="rejected_or_unconfigured")
        await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def cross_review_delivery(self, result, *, settle_first, reminder=False):
        cue = await self.start_unanswered_fill(reminder=20)
        if reminder:
            self.store.mark_signal_delivered(cue["id"], "webhook:initial", self.now)
            cue, = await self.next_station_clip()
        self.now = self.store.current_segment("main")["ends_at"] - 0.1

        async def reject_review():
            self.store.fail_signal(request["delivery"]["delivery_id"], self.now,
                                   terminal="rejected_or_unconfigured")
            await self.air.tick()

        async def receive(*args, **kwargs):
            nonlocal request
            request = await self.call(None, "radio_script_redispatch", **self.fill_ref,
                                      delivery_id=self.fill_delivery)
            await self.next_station_clip()
            if not settle_first:
                await reject_review()
            self.now += 0.1
            return result

        request = None
        with patch("signal_delivery.deliver", side_effect=receive) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", cue)
        send.assert_awaited_once()
        if settle_first:
            await reject_review()
        return cue

    async def test_late_initial_receipt_settles_the_recovered_call_after_review_rejection(self):
        cue = await self.cross_review_delivery(("webhook:initial", False), settle_first=False)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        reminder, = await self.next_station_clip()
        self.assertEqual(json.loads(reminder["payload_json"])["fill_call_id"], cue["id"])

    async def test_success_before_review_rejection_is_not_resent(self):
        await self.cross_review_delivery(("webhook:retained", False), settle_first=True, reminder=True)
        await self.assert_no_more_presenter_calls()

    async def test_terminal_rejection_during_review_stays_terminal(self):
        await self.cross_review_delivery((None, True), settle_first=True)
        await self.assert_no_more_presenter_calls()

    async def test_unconfirmed_call_during_review_keeps_its_backoff_and_identity(self):
        cue = await self.cross_review_delivery((None, False), settle_first=True)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.now += 3
        retry = self.host_call()
        self.assertEqual((retry["id"], retry["attempts"]), (cue["id"], 1))

    async def test_a_fast_receipt_for_promoted_copy_starts_its_own_presenter_call(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        next_copy = await self.draft(track_id=None, text="다음 소식도 들어 볼게요.")
        await self.call("host-a", "radio_script_cancel", **self.fill_ref)
        # Patchbay can retain the promoted revision before the next clock tick.
        self.retain_review(next_copy)
        await self.air.tick()
        # The clip was already on air when this copy arrived, so it covers the review.
        self.assertEqual(self.main_wakes(), [])
        self.assertEqual(await self.next_station_clip(), [])
        fresh = self.host_call()
        self.assertNotEqual(fresh["id"], call["id"])
        self.store.mark_signal_delivered(fresh["id"], "webhook:next", self.now)
        reminder, = await self.next_station_clip()
        self.assertEqual(json.loads(reminder["payload_json"])["fill_call_id"], fresh["id"])

    async def test_late_fill_receipt_cannot_send_another_reminder_on_the_next_clip(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.now = self.store.current_segment("main")["ends_at"] - 0.3
        returns = []

        async def receive(_root, _port, _installation, _binding, delivery_id, kind, **kwargs):
            if kind == SignalKind.BREAK_REMINDER:
                returns.append(delivery_id)
                if len(returns) == 1:
                    await self.next_station_clip()
                    self.now += 0.1
            return "webhook:retained", False

        with patch("signal_delivery.deliver", side_effect=receive):
            for _ in range(2):
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(returns, [reminder["id"]])
        await self.assert_no_more_presenter_calls()

    async def test_rejected_station_reminder_is_not_reissued_for_later_clips(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        with patch("signal_delivery.deliver", return_value=(None, True)) as rejected:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(reminder["id"], [c.args[4] for c in rejected.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_unconfirmed_return_is_retried_under_the_same_id_on_the_next_clip(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        retry, = await self.next_station_clip()
        self.assertEqual(retry["id"], reminder["id"])
        self.assertEqual(retry["payload_json"], reminder["payload_json"])
        with patch("signal_delivery.deliver", return_value=("webhook:retained", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(("return-host-a", reminder["id"], True),
                      [(c.args[3], c.args[4], c.kwargs.get("retry")) for c in send.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_station_reminder_follows_the_regular_microphone_without_a_return_cable(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.air.wired_outputs.remove("return-host-a")
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        with patch("signal_delivery.deliver", return_value=("webhook:retained", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(("mic-host-a", reminder["id"]), [c.args[3:5] for c in send.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_disabling_reminders_leaves_the_first_station_fill_call_and_relief_intact(self):
        call = await self.start_unanswered_fill(reminder=0)
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        for _ in range(5):
            self.assertEqual(await self.next_station_clip(), [])
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertTrue(self.store.open_standby_offers(channel="main", active_at=self.now))

    async def test_station_reminder_rechecks_a_returning_presenter_before_dispatch(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        reminder, = await self.next_station_clip()
        await self.call("host-a", "radio_speak", channel="main", text="Back with you.",
                        consent=True, delivery="ad_lib")
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", reminder)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(reminder["id"]))

    async def test_stale_station_reminder_never_follows_the_host_past_signoff(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        reminder, = await self.next_station_clip()
        self.now = json.loads(reminder["payload_json"])["slot_end"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", reminder)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(reminder["id"]))

    async def test_receipt_mid_fill_recovers_one_host_call_across_restart(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        self.now = _kst_ts(11, 59) + 55
        ref, clip = await self.pending_during_station_music()
        self.retain_review(ref)
        await self.air.tick()
        wake = self.host_call()
        payload = json.loads(wake["payload_json"])
        self.assertEqual((payload["reason"], payload["segment_id"]), ("station_fill", clip))
        self.store.mark_signal_delivered(wake["id"], "received", self.now)
        breaks = self.air.breaks
        await self.air.shutdown()
        self.now += 7  # Continuous programme, same clip, new clock hour.
        self.open_worker()
        self.air.breaks = breaks
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], clip)
        self.assertEqual(self.main_wakes(), [])

    async def test_restarting_after_a_replacement_fill_call_keeps_the_relief_deadline(self):
        self.now = _kst_ts(14, 12)  # No competing standby offer on the cinema channel.
        call = await self.start_unanswered_fill(reminder=20)
        deadline = self.now + self.cfg_live.station.standby_failover_seconds
        self.now = self.store.current_segment("main")["ends_at"]
        # The clock advances once before the outbox observes the next boundary.
        await self.air.tick()
        self.assertEqual(self.host_call()["id"], call["id"])
        self.now = self.store.current_segment("main")["ends_at"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", call)
        send.assert_not_called()
        await self.air.tick()
        replacement = self.host_call()
        self.assertNotEqual(replacement["id"], call["id"])
        self.store.mark_signal_delivered(replacement["id"], "received", self.now)
        self.now += 1
        await self.restart_filling({"mic-host-a", "return-host-a"})
        self.now = deadline - 0.01
        await self.air.tick()
        self.assertEqual(self.store.open_standby_offers(channel="main", active_at=self.now), [])
        self.now = deadline
        await self.air.tick()
        self.assertEqual(len(self.store.open_standby_offers(channel="main", active_at=self.now)), 1)

    async def test_expired_fill_call_is_replaced_until_the_host_receives_it(self):
        ref, first = await self.pending_during_station_music()
        self.retain_review(ref)
        await self.air.tick()
        expired = self.host_call()
        self.now = self.store.current_segment("main")["ends_at"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", expired)
        send.assert_not_called()
        await self.air.tick()
        second = self.store.current_segment("main")
        self.assertNotEqual(second["id"], first)
        replacement = self.host_call()
        self.assertEqual(json.loads(replacement["payload_json"])["segment_id"], second["id"])
        self.store.mark_signal_delivered(replacement["id"], "received", self.now)
        self.now = second["ends_at"]
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["id"], second["id"])
        self.assertEqual(self.main_wakes(), [])

    async def test_transport_failure_restores_only_undelivered_host_call_during_same_fill(self):
        ref, clip = await self.pending_during_station_music()
        _, delivery = self.retain_review(ref)
        await self.air.tick()
        wake = self.host_call()
        retry = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery)
        self.assertEqual(self.main_wakes(), [])
        self.store.fail_signal(retry["delivery"]["delivery_id"], self.now, terminal="rejected_or_unconfigured")
        await self.air.tick()
        self.assertEqual(self.host_call()["id"], wake["id"])
        self.store.mark_signal_delivered(wake["id"], "received", self.now)
        next_request = await self.call(None, "radio_script_redispatch", **ref,
                                       delivery_id=retry["delivery"]["delivery_id"])
        self.store.fail_signal(next_request["delivery"]["delivery_id"], self.now, terminal="unavailable")
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], clip)
        self.assertEqual(self.main_wakes(), [])

    async def test_a_retry_releases_coverage_without_reassigning_the_invitation(self):
        ref, clip = await self.pending_during_station_music()
        invitation, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.store.fail_signal(invitation["id"], self.now)
        await self.air.tick()
        self.assertEqual(json.loads(self.host_call()["payload_json"])["segment_id"], clip)
        self.assertTrue(self.store.signal_pending(invitation["id"]))
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=invitation["id"], rejected=True)

    async def test_waiting_for_transport_survives_restart_and_failed_delivery_releases_host(self):
        ref = await self.draft()
        initial = self.event(ref)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.now += self.cfg_live.station.pre_break_seconds
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])
        invitation, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.assertEqual(self.event(ref), initial)
        self.store.fail_signal(invitation["id"], self.now, terminal="rejected_or_unconfigured")
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        pending = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(pending["delivery"]["status"], "failed")
        retry = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=invitation["id"])
        self.assertEqual(retry["delivery"]["status"], "pending")
        self.assertNotEqual(self.event(ref), initial)
        self.assertEqual(self.main_wakes(), [])

    async def _before_inbox_reset(self):
        ref = await self.draft()
        invitation, = self.store.due_signals(self.now)
        delivery = invitation["id"]
        earlier = "webhook:" + stable_id("lane-webhook-event-v1", "radio", "script_review", delivery)
        self.store.db.execute(
            "UPDATE radio_script_versions SET review_event_id=? WHERE script_id=? AND revision=?",
            (earlier, ref["script_id"], ref["revision"]),
        )
        return ref, delivery, earlier

    async def test_pending_review_keeps_its_delivery_across_the_inbox_reset(self):
        ref, delivery, earlier = await self._before_inbox_reset()
        self.store.fail_signal(delivery, self.now)
        self.now += self.cfg_live.station.pre_break_seconds
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        current = "webhook:" + stable_id("lane-webhook-named-v1", "radio", "script_review", delivery)
        self.assertEqual(self.event(ref), current)
        # The recipient may read the draft before the worker records the response.
        await self.call(EDITOR, "radio_scripts", grant=earlier, rejected=True)
        item = await self.call(EDITOR, "radio_scripts", grant=current)
        self.assertEqual(item["delivery"]["delivery_id"], delivery)
        self.assertEqual(item["delivery"]["attempts"], 1)
        with patch("signal_delivery.deliver", return_value=(current, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        outcome = await self.call(EDITOR, "radio_script_review", **ref, grant=current, decision="approve")
        self.assertEqual(outcome["state"], "queued")

    async def test_retained_review_after_inbox_reset_waits_for_explicit_redispatch(self):
        ref, delivery, earlier = await self._before_inbox_reset()
        self.store.mark_signal_delivered(delivery, earlier, self.now)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertIsNone(self.event(ref))
        replaced = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery)
        new_id = replaced["delivery"]["delivery_id"]
        self.assertNotEqual(new_id, delivery)
        self.assertEqual(self.event(ref), "webhook:" + stable_id("lane-webhook-named-v1", "radio", "script_review", new_id))
        self.assertEqual(self.store.db.execute("SELECT receipt_id FROM signals WHERE id=?", (delivery,)).fetchone()[0],
                         earlier)
        await self.call(EDITOR, "radio_scripts", grant=earlier, rejected=True)

    def recover_reviews(self):
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nrecover_unread_reviews = true"))
        self.cfg_live.reload_strict()
        self.air.controller_attached()

    async def test_unread_review_handoff_uses_controller_order_after_clock_correction(self):
        self.recover_reviews()
        ref = await self.draft()
        original = self.event(ref)
        request, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.now -= 1
        self.store.mark_signal_delivered(request["id"], original, self.now)
        self.now -= 1
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)
        self.now += 3
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")

    async def test_unread_review_survives_failed_pause_and_outer_channel_stop(self):
        self.recover_reviews()
        ref = await self.draft()
        original, _ = self.retain_review(ref)
        db = self.store.db
        db.executescript("""
            CREATE TEMP TABLE parent(id INTEGER PRIMARY KEY);
            CREATE TEMP TABLE child(id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED);
            CREATE TEMP TRIGGER reject_pause AFTER UPDATE OF value ON meta WHEN NEW.key='mode'
              BEGIN INSERT INTO child VALUES(1); END;
            CREATE TEMP TRIGGER reject_cancel AFTER UPDATE OF state ON radio_scripts WHEN NEW.state='cancelled'
              BEGIN INSERT INTO child VALUES(2); END;
        """)
        for command in (ControlCommand.PAUSE, ControlCommand.STOP):
            with self.assertRaises(sqlite3.IntegrityError):
                await self.air.control(command=command, actor=None, channel="main")
            self.assertFalse(db.in_transaction)
            self.assertEqual(self.store.mode(), PlaybackMode.LIVE)
            self.assertEqual(self.air.scripts._get(ref["script_id"])["review_event_id"], original)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")

    async def test_unread_review_ignores_rolled_back_nested_receipt(self):
        self.recover_reviews()
        ref = await self.draft()
        with self.store.transaction():
            with self.assertRaises(sqlite3.IntegrityError):
                with self.store.transaction():
                    original, _ = self.retain_review(ref)
                    raise sqlite3.IntegrityError
        self.air.controller_attached()
        await self.air.tick()
        self.assertEqual(self.event(ref), original)
        self.retain_review(ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)

    async def test_unread_review_retry_after_commit_failure(self):

        self.recover_reviews()
        ref = await self.draft()
        original, _ = self.retain_review(ref)
        db = self.store.db
        db.execute("CREATE TEMP TABLE parent(id INTEGER PRIMARY KEY)")
        db.execute("CREATE TEMP TABLE child(id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED)")
        retire = self.air.scripts._retire_calls

        def before_commit(row, now):
            result = retire(row, now)
            db.execute("INSERT INTO child VALUES(1)")
            self.assertIsNotNone(self.event(ref))
            return result

        self.air.controller_attached()
        with patch.object(self.air.scripts, "_retire_calls", side_effect=before_commit), \
             patch.object(self.air, "_clear_host_deadlines", wraps=self.air._clear_host_deadlines) as cleared:
            with self.assertRaises(sqlite3.IntegrityError):
                self.air.scripts.reconcile("main", self.now)
            cleared.assert_not_called()
        self.assertFalse(db.in_transaction)
        self.assertIsNone(self.event(ref))
        self.assertEqual(self.air.scripts._get(ref["script_id"])["review_event_id"], original)
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_script_review", grant=original, **ref, decision="approve", rejected=True)
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")

    async def test_recover_unread_review_after_controller_replacement_once(self):
        self.recover_reviews()
        ref = await self.draft()
        original, delivery = self.retain_review(ref)
        await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        await self.call(None, "radio_scripts", script_id=ref["script_id"])
        await self.call(EDITOR, "radio_scripts", grant=original, before_revision=1)
        self.now += 10
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        self.air.controller_attached()
        await self.air.tick()
        again, second = self.retain_review(ref)
        self.assertNotEqual(original, again)
        self.assertNotEqual(delivery, second)
        self.assertEqual(self.store.db.execute("SELECT receipt_id FROM signals WHERE id=?", (delivery,)).fetchone()[0],
                         original)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=original, rejected=True)
        await self.call(EDITOR, "radio_script_review", grant=original, **ref, decision="approve", rejected=True)
        approved = await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")
        self.assertEqual(approved["state"], "queued")
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve", rejected=True)

    async def test_recover_unread_review_preserves_panel_pair_and_consent(self):
        question = await self.review_invitation()
        self.recover_reviews()
        ref = await self.answer_draft(question, text="같은 박자도 다르게 들리죠.")
        original, _ = self.retain_review(ref)
        self.now += 27
        self.air.controller_attached()
        await self.air.tick()
        revised, _ = self.retain_review(ref)
        self.assertNotEqual(revised, original)
        await self.call(EDITOR, "radio_scripts", grant=original, rejected=True)
        view = await self.call(EDITOR, "radio_scripts", grant=revised)
        self.assertEqual(view["panel_ask_id"], question["ask_id"])
        self.assertEqual(view["history"][0]["copy"]["text"], "같은 박자도 다르게 들리죠.")
        self.assertEqual(self.store.current_segment()["kind"], "track")
        approved = await self.call(EDITOR, "radio_script_review", grant=revised, **ref,
                                   feedback="앞선 질문의 박자에 답합니다.", decision="approve")
        saved = self.store.get_panel_ask(question["ask_id"])
        self.assertEqual(saved["reply_segment_id"], approved["voice_segment_id"])
        self.assertEqual(self.store.get_segment(saved["reply_segment_id"])["thread_id"], question["thread_id"])
        self.assertEqual(self.store.current_segment()["kind"], "track")

    async def test_recover_unread_review_leaves_opened_copy_with_editor(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        await self.call(EDITOR, "radio_scripts", grant=grant)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="revise", feedback=NOTE)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))

    async def test_recover_unread_review_leaves_inflight_approval_alone(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)

        def during_render():
            self.air.controller_attached()
            self.air.scripts.reconcile("main", self.now)

        self.voice.on_before_finish = during_render
        approved = await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="approve")
        self.assertEqual(approved["state"], "queued")
        self.assertIsNone(self.event(ref))

    async def test_recover_unread_review_requires_retention_before_reconnect(self):
        self.recover_reviews()
        ref = await self.draft()
        first = self.event(ref)
        self.air.controller_attached()
        # The new controller received the acknowledgment. Clocks may tie.
        grant, _ = self.retain_review(ref)
        self.assertEqual(grant, first)
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_opt_in_and_restart_boundaries(self):
        self.air.controller_attached()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        self.recover_reviews()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.air.shutdown()
        self.open_worker()
        self.air.controller_attached()
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_respects_explicit_dispatch_and_withdrawal(self):
        self.recover_reviews()
        ref = await self.draft()
        _, delivery = self.retain_review(ref)
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery)
        second, _ = self.retain_review(ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=second)
        await self.call("host-a", "radio_script_cancel", **ref)
        next_ref = await self.draft(track_id=None, text="아직 소개하지 않은 노래가 있어요.")
        recalled, _ = self.retain_review(next_ref)
        await self.call("host-a", "radio_script_cancel", **next_ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(next_ref))
        await self.call(EDITOR, "radio_scripts", grant=recalled, rejected=True)

    async def test_recover_unread_review_skips_receipt_settled_by_new_controller_on_same_tick(self):
        self.recover_reviews()
        ref = await self.draft()
        original = self.event(ref)
        self.air.controller_attached()
        self.assertEqual(self.retain_review(ref)[0], original)
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        self.air.controller_attached()
        await self.air.tick()
        replacement = self.event(ref)
        self.assertIsNotNone(replacement)
        self.assertNotEqual(replacement, original)

    async def test_recover_unread_review_skips_an_expired_programme(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.now += 86400
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        view = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(view["state"], "cancelled")

    async def test_recover_unread_review_does_not_carry_across_a_pause(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.now)
        self.air.controller_attached()
        await self.air.tick()
        self.store.set_mode(PlaybackMode.LIVE, now=self.now)
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_respects_disconnected_route(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.air.wired_outputs.remove("script_review")
        self.air.controller_attached()
        await self.air.tick()
        self.air.wired_outputs.add("script_review")
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        detail = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(detail["state"], "cancelled")

    async def test_recover_unread_review_does_not_replace_a_mismatched_receipt(self):
        self.recover_reviews()
        ref = await self.draft()
        grant = self.event(ref)
        request, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.store.mark_signal_delivered(request["id"], "different", self.now)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        detail = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(detail["delivery"]["delivery_id"], request["id"])
        self.assertEqual(grant, event_id("radio", "script_review", request["id"]))

    async def test_recover_unread_review_stops_when_switched_off(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.air.controller_attached()
        await self.air.tick()
        self.recover_reviews()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_releases_withdrawn_guest_without_transport_receipt(self):
        ask = await self.review_invitation()
        self.recover_reviews()
        ref = await self.answer_draft(ask)
        self.assertIsNotNone(self.event(ref))
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask["ask_id"])
        self.air.scripts.reconcile("main", self.now)
        self.assertNotIn(ref["script_id"], self.store.unread_reviews)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))

    async def test_recover_unread_review_separates_simultaneous_panel_and_host_queues(self):
        ask = await self.review_invitation()
        self.recover_reviews()
        guest = await self.answer_draft(ask)
        old_guest, _ = self.retain_review(guest)
        host = await self.draft(track_id=None, text="다음 방송 소식입니다.")
        old_host, _ = self.retain_review(host)
        await self.call(EDITOR, "radio_scripts", grant=old_host)
        self.air.controller_attached()
        self.air.scripts.reconcile("main", self.now)
        self.assertIsNone(self.event(host))
        new_guest, _ = self.retain_review(guest)
        self.assertNotEqual(old_guest, new_guest)
        await self.call(EDITOR, "radio_scripts", grant=old_guest, rejected=True)
        await self.call(EDITOR, "radio_scripts", grant=old_host)
        await self.call(EDITOR, "radio_scripts", grant=new_guest)

    async def test_recover_unread_review_does_not_count_the_bulletin_source_as_editor(self):
        self.enable_newsroom()
        self.recover_reviews()
        item = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin", channel="main",
                               title="주말 공지", body="내일 공연은 한 시간 늦게 시작합니다.")
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item["item"]["id"],
                                air_now=True, consent=True)
        ref = {"script_id": draft["script_id"], "revision": 1}
        original, _ = self.retain_review(ref)
        await self.call("writer", "radio_scripts", grant=original)
        await self.call("writer", "radio_script_review", grant=original, **ref, decision="approve", rejected=True)
        self.air.controller_attached()
        await self.air.tick()
        replacement, _ = self.retain_review(ref)
        self.assertNotEqual(original, replacement)

    async def send_review_frame(self, grant, send, *, limit=524288):
        args = {"tool": "radio_scripts", "arguments": {"webhook_event_id": grant}, "webhook_event_id": grant,
                "caller": {"kind": "keeper", "name": EDITOR}}
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                   "params": {"name": "lane_call", "arguments": args}}
        reader = asyncio.StreamReader()
        reader.feed_data(radio_mcp.frame_bytes(request))
        reader.feed_eof()
        await radio_mcp.serve_frames(reader, send, self.worker, limit, "radio", "test")

    async def test_recover_unread_review_after_broken_output(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        frames = []

        async def interrupted(frame):
            frames.append(json.loads(frame))
            raise BrokenPipeError

        await self.send_review_frame(grant, interrupted)
        self.assertEqual(frames[0]["result"]["structuredContent"]["script_id"], ref["script_id"])
        self.air.controller_attached()
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_recover_unread_review_after_oversized_frame(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        frames = []

        async def send(frame):
            frames.append(json.loads(frame))

        await self.send_review_frame(grant, send, limit=256)
        self.assertEqual(frames[0]["error"]["code"], -32603)
        self.air.controller_attached()
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_recover_unread_review_counts_successful_frame(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        frames = []

        async def send(frame):
            frames.append(json.loads(frame))

        await self.send_review_frame(grant, send)
        self.assertEqual(frames[0]["result"]["structuredContent"]["history"][0]["revision"], ref["revision"])
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_when_the_old_frame_finishes_after_a_controller_change(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)

        async def send(frame):
            self.assertEqual(json.loads(frame)["result"]["structuredContent"]["script_id"], ref["script_id"])
            self.air.controller_attached()

        await self.send_review_frame(grant, send)
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_recover_unread_review_after_probe_fails_during_the_first_read(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        from search import AutomaticFiles

        init = AutomaticFiles.__init__

        def require_probe(files, *args, **kwargs):
            init(files, *args, **kwargs)
            files.pending[("track", None, None)] = None

        with patch.object(AutomaticFiles, "__init__", require_probe), \
                patch.object(AutomaticFiles, "verify", side_effect=OSError) as verify:
            await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
            verify.assert_awaited_once()
        self.air.controller_attached()
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_only_an_explicit_current_redispatch_replaces_the_review_grant(self):
        ref = await self.draft()
        pending = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        key = pending["delivery"]["delivery_id"]
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=key, rejected=True)
        first, delivery = self.retain_review(ref)
        self.assertEqual(key, delivery)
        self.now += self.cfg_live.station.pre_break_seconds + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=first)
        await self.call("host-b", "radio_script_redispatch", **ref, delivery_id=key, rejected=True)
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id="wrong", rejected=True)
        replaced = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=key)
        self.assertNotEqual(replaced["delivery"]["delivery_id"], key)
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=key, rejected=True)
        second, next_key = self.retain_review(ref)
        self.assertNotEqual(first, second)
        # A withdrawal further back in the programme must not revive the initial grant.
        behind = await self.draft(track_id=None, text="More.")
        await self.call("host-a", "radio_script_cancel", **behind)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.call(EDITOR, "radio_scripts", grant=first, rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, grant=first, decision="approve", rejected=True)
        await self.call("host-a", "radio_script_review", **ref, grant=second, decision="approve", rejected=True)
        current = await self.call("night-editor", "radio_scripts", grant=second)
        self.assertEqual(current["history"], pending["history"])
        approved = await self.call("night-editor", "radio_script_review", **ref, grant=second, decision="approve")
        self.assertEqual(approved["state"], "queued")
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=next_key, rejected=True)
        self.assertEqual(len(self.voice.calls), 1)
        self.assertEqual(self.store.next_queued()["track_id"], self.track["id"])

    async def test_redispatch_while_rendering_revokes_only_the_uncommitted_decision(self):
        ref = await self.draft()
        original, delivery = self.retain_review(ref)
        self.voice.on_before_finish = lambda: self.air.scripts.redispatch(
            None, ref["script_id"], ref["revision"], delivery,
        )
        await self.call(EDITOR, "radio_script_review", **ref, grant=original, decision="approve", rejected=True)
        self.assertFalse(self.store.queued_segments())
        self.assertIsNone(self.store.current_segment())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.voice.on_before_finish = None
        await self.review("night-editor", **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery, rejected=True)

    async def test_redispatch_waits_for_live_and_transport_retry_keeps_its_identity(self):
        ref = await self.draft()
        original, delivery = self.retain_review(ref)
        self.store.set_mode(PlaybackMode.OFF)
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=delivery, rejected=True)
        self.store.set_mode(PlaybackMode.LIVE)
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=delivery)
        invitation, = self.store.due_signals(self.now)
        replacement = self.event(ref)
        self.assertNotEqual(original, replacement)
        with patch("signal_delivery.deliver", return_value=(None, False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(send.call_args.kwargs["script_ref"], {**ref, "channel": "main"})
        self.now += self.cfg_live.station.pre_break_seconds
        retry, = self.store.due_signals(self.now)
        self.store.set_mode(PlaybackMode.REHEARSAL)
        self.assertFalse(self.store.due_signals(self.now))
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", retry)
        send.assert_not_called()
        self.store.set_mode(PlaybackMode.LIVE)
        self.assertEqual(self.event(ref), replacement)
        with patch("signal_delivery.deliver", return_value=(replacement, False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(send.call_args.args[4], invitation["id"])
        self.assertTrue(send.call_args.kwargs["retry"])

    async def test_restart_retires_previously_issued_calls_during_review(self):
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        # A previous worker persisted the script but left its calls active.
        with patch.object(self.store, "retire_host_calls"):
            await self.draft(text="The presenter is here.", track_id=None)
        self.assertTrue(self.main_wakes())
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.assertEqual(self.main_wakes(), [])

    async def test_changes_requested_at_the_front_requires_the_presenter(self):
        first = await self.draft(text="First.", track_id=None)
        await self.draft()
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        await self.advance_failover()
        self.assertTrue(self.store.open_standby_offers(channel="main", active_at=self.now))

    async def test_revision_retires_only_calls_for_this_host_and_channel(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        unrelated = set()
        for channel, host, reason in (("main", "host-a", "panel_timeout"),
                                      ("main", "host-b", "idle"), ("other", "host-a", "idle")):
            unrelated.add(self.store.enqueue_signal(
                binding=host, kind=SignalKind.BREAK_DUE,
                payload={"channel": channel, "host": host, "reason": reason},
                dedup_key=f"{channel}:{host}:{reason}", now=self.now,
            ))
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        await self.advance_failover()
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.assertFalse(self.store.open_standby_offers(channel="main", active_at=self.now))
        kinds = {SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.STANDBY_OFFER}
        pending = {row["id"] for row in self.store.due_signals(self.now, limit=50)
                   if row["kind"] in kinds and json.loads(row["payload_json"]).get("channel") in ("main", "other")}
        self.assertEqual(pending, unrelated)

    async def test_submission_retires_an_existing_relief_offer(self):
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        await self.draft(text="The presenter is here.", track_id=None)
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        await self.advance_failover()
        self.assertFalse(self.store.open_standby_offers(channel="main", active_at=self.now))
        self.assertEqual(self.main_wakes(), [])

    async def test_first_draft_can_read_the_name_aloud_and_keep_the_original_recording(self):
        song = self.store.upsert_track(
            track_id="ONETWOTHREE", source=TrackSource.YOUTUBE, artist="Sky",
            title="Far Sea (Live) [Official Audio]", seconds=186,
        )
        words = "스카이의 파 시, 라이브로 들을게요."
        cue = "첫 소절 뒤의 박수"
        ref = await self.draft(text=words, track_id=song["id"], listen_for=cue)
        draft = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        copy = draft["history"][0]["copy"]
        self.assertEqual(copy["text"], words)
        self.assertEqual(copy["recording"]["title"], song["title"])
        self.assertFalse(self.voice.calls)
        await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.voice.calls, [("host-a", words)])
        self.now += 6
        await self.air.tick()
        current = self.store.current_segment("main")
        self.assertEqual((current["track_id"], current["text"]), (song["id"], cue))

    def music_review_show(self):
        self.cfg.write_text(STATION.replace('title = "All-Day Main"',
                                            'title = "All-Day Main"\n  review_music_breaks = true'))
        self.cfg_live.reload_strict()

    async def panel_song_cue(self, who="host-a", *, discussion=True):
        status = await self.call(who, "radio_status", channel="main", discussion=discussion)
        return status["channel"]["next_break"].get("panel_song_intro")

    async def panel_choices(self, actor="host-a", **args):
        view = await self.call(actor, "radio_status", channel="main", discussion=True, **args)
        return view["channel"]["next_break"]

    async def test_current_queue_revision_alone_does_not_require_an_unplayed_question(self):
        # A manually written follow-up can arrive while the question is
        # already playing. A reconnect also requires the current revision.
        sent = await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                               ask_guest="guest-c", text="어떤 소리가 기억나요?")
        ask = sent["panel_ask"]
        reply = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"],
                                decision="accept", consent=True, text="계단에서 발소리가 났어요.")
        pair = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(self.store.current_segment()["id"], pair["ask_segment_id"])
        self.assertEqual(self.store.get_segment(reply["segment"]["id"])["status"], "queued")
        status = await self.call("host-a", "radio_status", channel="main", discussion=True)
        result = await self.call("host-a", "radio_speak", channel="main", consent=True,
                                 delivery="scripted", text="그 발소리로 누군지 알았나요?", ask_guest="guest-c",
                                 thread_id=ask["thread_id"], queue_revision=status["queue_revision"])
        self.assertEqual(result["state"], "in_review")

    async def test_host_can_send_a_reviewed_followup_during_the_song_before_either_voice_airs(self):
        ask = await self.review_invitation()
        self.assertNotIn("panel_followup", await self.panel_choices())
        draft = await self.answer_draft(ask, text="윗집에서 딱 한 번 더 친다는 말을 벌써 세 번 했어요.")
        self.assertNotIn("panel_followup", await self.panel_choices())
        approved = await self.review(EDITOR, **draft, decision="approve", feedback="반복한 횟수가 들립니다.")
        choices = await self.panel_choices()
        self.assertNotIn("panel_song_intro", choices)
        cue = choices["panel_followup"]
        self.assertEqual(cue["basis"], "prepared")
        self.assertEqual(cue["reply_segment_id"], approved["voice_segment_id"])
        for other in (None, "guest-c"):
            self.assertNotIn("panel_followup", await self.panel_choices(other))
        self.assertNotIn("panel_followup", str(self.air.public_on_air("main")))
        call = dict(cue["suggested_call"])
        tool = call.pop("tool")
        self.assertEqual(call["ask_guest"], ask["guest"])
        self.assertEqual(call["thread_id"], ask["thread_id"])
        self.assertEqual(call["delivery"], "scripted")
        self.assertEqual(call["panel_reply_id"], approved["voice_segment_id"])
        self.assertNotIn("track_id", call)
        self.assertNotIn("consent", call)
        words = "세 번째에도 문을 열어 주셨어요?"
        item = await self.call("host-a", tool, text=words, consent=True, **call)
        self.assertEqual(item["state"], "in_review")
        retry = await self.call("host-a", tool, text=words, consent=True, **call)
        self.assertEqual(item["script_id"], retry["script_id"])
        for delivery in ("scripted", "ad_lib"):
            error = await self.call("host-a", tool, text="그때는 뭐라고 했나요?", consent=True, rejected=True,
                                    **{**call, "delivery": delivery})
            self.assertEqual(error["code"], "pending_script")
        self.assertNotIn("panel_followup", await self.panel_choices())
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.TRACK)
        await self.review(EDITOR, script_id=item["script_id"], revision=1, decision="approve",
                          feedback="세 번째 만남에서 달라진 반응을 묻습니다.")
        self.assertNotIn("panel_followup", await self.panel_choices())
        nxt, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual((nxt["thread_id"], nxt["turn_index"], nxt["host_text"]), (ask["thread_id"], 2, words))
        followup = await self.answer_draft(nxt, text="세 번째에는 먼저 나가서 기다렸어요.")
        accepted = await self.review(EDITOR, **followup, decision="approve", feedback="먼저 나간 이유가 들립니다.")
        played = [await self.next_daily_item() for _ in range(4)]
        self.assertEqual([s["speaker"] for s in played], ["host-a", "guest-c", "host-a", "guest-c"])
        self.assertEqual(played[1]["id"], cue["reply_segment_id"])
        self.assertEqual(played[2]["text"], words)
        self.assertEqual(played[3]["id"], accepted["voice_segment_id"])

    async def test_prepared_choice_stays_at_the_desk_even_when_the_station_defaults_to_ad_lib(self):
        self.cfg.write_text(STATION.replace('script_delivery = "scripted"', 'script_delivery = "ad_lib"')
                            .replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        ref = await self.draft(track_id=None, text="비가 그친 건 어떻게 알았나요?",
                               ask_guest="guest-c", delivery="scripted")
        await self.review(EDITOR, decision="approve", feedback="소리 이야기를 들어봅시다.", **ref)
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        draft = await self.answer_draft(ask, text="우산을 접는 소리가 났어요.")
        await self.review(EDITOR, **draft, decision="approve", feedback="우산 소리가 구체적입니다.")
        args = dict((await self.panel_choices())["panel_followup"]["suggested_call"],
                    text="그런데 왜 혼자만 안 접었어요?", consent=True)
        args.pop("delivery")
        rendered = len(self.voice.calls)
        for option in (args, {**args, "delivery": "ad_lib"}):
            result = await self.call("host-a", **option, rejected=True)
            self.assertEqual(result["code"], "review_required")
        self.assertEqual(len(self.voice.calls), rendered)
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        result = await self.call("host-a", **args, delivery="scripted")
        self.assertEqual(result["state"], "in_review")

    async def test_prepared_choice_needs_a_live_route_and_withdrawal_invalidates_the_invitation(self):
        ask = await self.review_invitation()
        draft = await self.answer_draft(ask)
        await self.review(EDITOR, **draft, decision="approve", feedback="저녁에 피곤한 이유가 궁금합니다.")
        cue = (await self.panel_choices())["panel_followup"]
        call = dict(cue["suggested_call"])
        tool = call.pop("tool")
        for binding in ("script_review", "script-host-a", "panel-guest-c"):
            with patch.object(self.air, "wired_outputs", self.air.wired_outputs - {binding}):
                self.assertNotIn("panel_followup", await self.panel_choices())
                await self.call("host-a", tool, **call, text="언제부터 피곤했어요?", consent=True, rejected=True)
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask["ask_id"])
        self.assertNotIn("panel_followup", await self.panel_choices())
        await self.call("host-a", tool, **call, text="언제부터 피곤했어요?", consent=True, rejected=True)
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])

    async def test_prepared_choice_drops_an_unplayable_question_or_reply(self):
        ask = await self.review_invitation()
        draft = await self.answer_draft(ask)
        await self.review(EDITOR, **draft, decision="approve", feedback="실제로 힘든 시간대네요.")
        pair = self.store.get_panel_ask(ask["ask_id"])
        args = dict((await self.panel_choices())["panel_followup"]["suggested_call"],
                    text="그런 날은 몇 시쯤 주무세요?", consent=True)
        tool = args.pop("tool")
        signals = self.store.pending_signals_count()
        for key in ("ask_segment_id", "reply_segment_id"):
            file = self.store.audio_dir / self.store.get_segment(pair[key])["audio_file"]
            original = file.read_bytes()
            file.unlink()
            self.assertNotIn("panel_followup", await self.panel_choices())
            error = await self.call("host-a", tool, **args, rejected=True)
            self.assertEqual(error["code"], "queue_changed")
            self.assertEqual(self.store.pending_signals_count(), signals)
            file.write_bytes(original)
        self.assertIn("panel_followup", await self.panel_choices())
        # At the projected cut the guest may already be on duty elsewhere.
        with patch.object(self.air, "_scheduled_conflict", return_value="cinema"):
            self.assertNotIn("panel_followup", await self.panel_choices())
        ch = self.cfg_live.station.channel("main")
        _, _, end = ch.current_show(self.now, self.cfg_live.station.tz())
        # The two existing lines fit, but a further question cannot.
        with patch.object(self.air.music, "next_handoff", return_value=end - self.store.reserved_seconds("main") - 1):
            self.assertNotIn("panel_followup", await self.panel_choices())
            await self.call("host-a", tool, **args, rejected=True)
        item = await self.call("host-a", tool, **args)
        file.unlink()
        retry = await self.call("host-a", tool, **args)
        self.assertEqual(retry["script_id"], item["script_id"])

    async def _older_panel_choice_cannot_follow_a_new_answer(self, option, *, revising=False):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair()
        choice = (await self.panel_choices())[option]
        fields = ({"delivery": "scripted", "text": "발소리만으로 누군지 알았어요?"} if option == "panel_followup"
                  else {"track_id": self.track["id"], "text": "발걸음에 맞춰 {song} 듣겠습니다.",
                        "break_note": "계단을 오르던 발소리와 비슷한 박자."})
        item = await self.call("host-a", **choice["suggested_call"], **fields, consent=True)
        ref = {"script_id": item["script_id"], "revision": item["revision"]}
        grant = self.event(ref)
        self.assertIsNotNone(grant)
        if revising:
            await self.review(EDITOR, **ref, decision="revise", feedback="발소리 얘기만 살려 주세요.")
        # A presenter may reconnect and speak without taking the offered choice.
        new = await self.call("host-a", "radio_speak", channel="main", thread_id=speech["thread_id"],
                              queue_revision=choice["suggested_call"]["queue_revision"], consent=True,
                              delivery="ad_lib", ask_guest="guest-c", text="몇 걸음이나 걸어야 했나요?")
        await self.call("guest-c", "radio_panel_reply", ask_id=new["panel_ask"]["ask_id"],
                        decision="accept", consent=True, text="딱 세 걸음이었어요.")
        for _ in range(2):
            self.now = self.store.current_segment()["ends_at"]
            await self.air.tick()
        latest = self.store.thread_meta(speech["thread_id"])
        self.assertNotEqual(latest["reply_segment_id"], choice["suggested_call"]["panel_reply_id"])
        before = list(self.voice.calls)
        if revising:
            await self.call("host-a", "radio_script_revise", **ref, rejected=True,
                            text="발소리는 어디서 끊겼어요?", consent=True)
        else:
            await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="approve",
                            feedback="발소리와 걸음을 한 번 더 짚습니다.", rejected=True)
        self.assertEqual(self.voice.calls, before)
        self.assertIsNone(self.air.scripts._get(item["script_id"])["voice_segment_id"])

    async def test_pending_followup_stays_with_the_answer_that_prompted_it(self):
        await self._older_panel_choice_cannot_follow_a_new_answer("panel_followup")

    async def test_pending_panel_song_stays_with_the_answer_that_prompted_it(self):
        await self._older_panel_choice_cannot_follow_a_new_answer("panel_song_intro")

    async def test_revision_cannot_move_a_question_to_the_next_answer(self):
        await self._older_panel_choice_cannot_follow_a_new_answer("panel_followup", revising=True)

    async def test_same_answer_cannot_reserve_both_a_followup_and_a_song(self):
        self.music_review_show()
        await self.aired_panel_pair()
        choices = await self.panel_choices()
        ask = dict(choices["panel_followup"]["suggested_call"],
                   delivery="scripted", text="발소리만으로 누군지 알았어요?", consent=True)
        song = dict(choices["panel_song_intro"]["suggested_call"],
                    track_id=self.track["id"], text="발걸음에 맞춰 {song} 듣겠습니다.",
                    break_note="계단을 오르던 발소리와 비슷한 박자.", consent=True)
        self.assertEqual(ask["panel_reply_id"], song["panel_reply_id"])
        for option in (ask, song):
            wrong = {**option, "panel_reply_id": "0" * 64}
            error = await self.call("host-a", **wrong, rejected=True)
            self.assertEqual(error["code"], "queue_changed")
            await self.call("host-a", **{**option, "queue_revision": ""}, rejected=True)
        for first, second in ((ask, song), (song, ask)):
            item = await self.call("host-a", **first)
            error = await self.call("host-a", **second, rejected=True)
            self.assertEqual(error["code"], "pending_script")
            again = await self.call("host-a", **first)
            self.assertEqual(again["script_id"], item["script_id"])
            await self.call("host-a", "radio_script_cancel", script_id=item["script_id"], revision=1)

    async def test_no_panel_route_still_leaves_the_independent_song_option(self):
        self.music_review_show()
        await self.aired_panel_pair()
        self.air.wired_outputs.discard("panel-guest-c")
        self.air.wired_outputs.discard("cue")
        choices = await self.panel_choices()
        self.assertNotIn("panel_followup", choices)
        self.assertIn("panel_song_intro", choices)
        self.air.wired_outputs.add("cue")
        self.assertIn("panel_followup", await self.panel_choices())

    async def test_prepared_choice_does_not_override_the_guests_callout(self):
        self.now = _kst_ts(14)
        self.air.wired_outputs.add("panel-host-b")
        ask = await self.review_invitation()
        draft = await self.answer_draft(ask, text="북소리보다 건반은 어때요?", callout_guest="host-b")
        await self.review(EDITOR, **draft, decision="approve", feedback="다른 악기를 물었어요.")
        self.assertNotIn("panel_followup", await self.panel_choices())

    async def test_ended_reply_offers_a_question_alongside_music_without_making_either_decision(self):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair(finish=False)
        self.assertNotIn("panel_followup", await self.panel_choices())
        await self.next_daily_item()
        choices = await self.panel_choices()
        cue = choices["panel_followup"]
        self.assertIn("panel_song_intro", choices)
        self.assertEqual(cue["basis"], "aired")
        self.assertNotIn("panel_followup", await self.panel_choices("guest-c"))
        self.assertNotIn("panel_followup", await self.panel_choices(None))
        call = dict(cue["suggested_call"])
        tool = call.pop("tool")
        self.assertEqual(call["thread_id"], speech["thread_id"])
        self.assertEqual(call["ask_guest"], "guest-c")
        self.assertEqual(call["panel_reply_id"], cue["reply_segment_id"])
        self.assertNotIn("delivery", call)
        self.assertNotIn("track_id", call)
        self.assertNotIn("consent", call)
        sent = await self.call("host-a", tool, **call, text="발소리만으로 누군지 어떻게 알았어요?",
                               delivery="ad_lib", consent=True)
        self.assertEqual(sent["panel_ask"]["thread_id"], speech["thread_id"])
        self.assertEqual(sent["panel_ask"]["guest"], "guest-c")
        self.assertNotIn("panel_followup", await self.panel_choices())
        self.assertNotIn("panel_song_intro", await self.panel_choices())

    async def test_compare_songs_alongside_the_answer_that_actually_finished(self):
        self.music_review_show()
        speech, _, answer = await self.aired_panel_pair(finish=False)
        other = self.store.upsert_track(track_id="compareSong", source=TrackSource.YOUTUBE,
                                        artist="노을", title="낮은 계단", seconds=192)
        args = dict(channel="main", query="먼 바다", compare_with="낮은 계단", source="catalog")
        early = await self.call("host-a", "radio_search", **args)
        self.assertIsNone(early["music_context"]["aired_dialogue"])
        self.assertNotIn(answer, json.dumps(early, ensure_ascii=False))
        self.now += 7
        await self.air.tick()
        self.request()
        earlier = await self.call("host-a", "radio_status", channel="main", discussion=True)
        found = await self.call("host-a", "radio_search", **args, queue_revision=earlier["queue_revision"])
        self.assertEqual(found["tracks"][0]["id"], self.track["id"])
        alternative, = found["comparison"]["tracks"]
        self.assertEqual((alternative["id"], alternative["auto_sources"]), (other["id"], ["youtube"]))
        context = found["music_context"]
        self.assertEqual(context["pending_request_count"], 1)
        self.assertEqual(context["aired_dialogue"]["latest"]["answer"], answer)
        self.assertEqual(context["aired_dialogue"]["thread_id"], speech["thread_id"])
        self.assertEqual(context["recent_host_lines"], earlier["channel"]["recent_host_lines"])
        self.assertEqual(context["today"], earlier["channel"]["today"])
        self.assertIsNone(self.store.next_queued())
        self.assertFalse(self.air.scripts.next_song_reserved("main"))
        for who in ("guest-c", "host-b"):
            self.assertNotIn("music_context", await self.call(who, "radio_search", **args))
        single = await self.call("host-a", "radio_search", query="먼 바다", channel="main", source="catalog")
        self.assertEqual(single["tracks"], found["tracks"])
        self.assertNotIn("comparison", single)
        self.assertNotIn("music_context", single)

    async def test_compare_waits_for_both_lookups_and_rechecks_the_fast_song(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\none_play_per_day = true"))
        self.cfg_live.reload_strict()
        slow = asyncio.Event()
        fast = asyncio.Event()

        async def lookup(query, **kwargs):
            if query == "먼 바다":
                await slow.wait()
                fast.set()
                return [self.track]
            slow.set()
            await fast.wait()
            await self.draft()
            return []

        with patch.object(self.worker.search, "search", side_effect=lookup):
            async with asyncio.timeout(5):
                result = await self.call("host-a", "radio_search", channel="main",
                                         query="먼 바다", compare_with="다른 곡")
        self.assertTrue(result["tracks"][0]["recently_played"])
        self.assertEqual(result["tracks"][0]["airplay"]["starts"], 0)
        self.assertEqual(result["comparison"]["tracks"], [])

    async def test_compare_reopens_the_fast_page_when_a_slower_upload_grants_playback(self):
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        cfg = STATION.replace("[station]", "[station]\nprefer_auto_sources = true")
        self.cfg.write_text(cfg + '\n[[recordings]]\ntracks = ["apple:123456", "liveTake001"]\n')
        self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                artist="소나기", title="새벽", seconds=181)
        for i in range(6):
            self.store.upsert_track(track_id="spotify:track:" + str(i) * 22, source=TrackSource.SPOTIFY,
                                    artist="소나기", title="새벽", seconds=181)
        done = asyncio.Event()
        search = self.worker.search.search

        async def ordered(query, **kw):
            if query == "다른 표기":
                await done.wait()
            page = await search(query, **kw)
            done.set()
            return page

        async def discover(query, *args, **kw):
            if query == "소나기":
                return Videos([])
            return Videos([dict(id=tid, artist="음반사", title="다른 표기", seconds=181)
                           for tid in ("liveTake001", "liveTake002")])

        with patch.object(self.worker.search, "search", side_effect=ordered), \
                patch.object(self.worker.search, "_fetch_youtube_candidates", side_effect=discover) as probe:
            async with asyncio.timeout(5):
                result = await self.call("host-a", "radio_search", channel="main",
                                         query="소나기", compare_with="다른 표기", limit=1)
        track, = result["tracks"]
        self.assertEqual((track["id"], track["auto_sources"]), ("apple:123456", ["youtube"]))
        self.assertEqual(result["comparison"]["tracks"][0]["id"], "liveTake001")
        self.assertIsNone(self.store.get_track("liveTake002"))
        self.assertCountEqual([call.args[0] for call in probe.await_args_list], ["소나기", "다른 표기"])

    async def test_compare_replaces_a_file_lost_while_the_other_lookup_runs(self):
        self.worker.search = TrackSearcher(self.store, music_dir=self.root, allow_youtube=False)
        path = self.root / "take.mp3"
        path.write_bytes(b"demo")
        path.chmod(0o600)
        tid = "local:" + "a" * 64
        self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(path),
                                artist="하늘", title="먼 바다", seconds=181)
        search = self.worker.search.search
        ready = asyncio.Event()

        async def lost(query, **kwargs):
            if query == "하늘 - 먼 바다":
                page = await search(query, **kwargs)
                self.assertEqual(page[0]["id"], tid)
                ready.set()
                return page
            await ready.wait()
            path.unlink()
            return await search(query, **kwargs)

        with patch.object(self.worker.search, "search", side_effect=lost):
            async with asyncio.timeout(5):
                found = await self.call("host-a", "radio_search", channel="main",
                                        query="하늘 - 먼 바다", compare_with="누리", limit=1)
        self.assertEqual(found["tracks"][0]["id"], self.track["id"])

    async def test_compare_refills_beyond_the_first_local_shortlist(self):
        self.worker.search = TrackSearcher(self.store, music_dir=self.root, allow_youtube=False,
                                           allow_live_network=False)
        paths = {}
        for i in range(5):
            path = self.root / f"take{i}.mp3"
            path.write_bytes(b"demo")
            path.chmod(0o600)
            tid = "local:" + str(i + 1) * 64
            paths[tid] = path
            self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(path),
                                    artist="너울가", title=f"첫날 {i}", seconds=181)
        ranked = self.store.matching_tracks("너울가")
        search = self.worker.search.search
        ready = asyncio.Event()

        async def lost(query, **kwargs):
            if query == "너울가":
                page = await search(query, **kwargs)
                self.assertEqual(page[0]["id"], ranked[0]["id"])
                ready.set()
                return page
            await ready.wait()
            # The two shortlisted files and the first replacement have gone away.
            for row in ranked[:3]:
                paths[row["id"]].unlink()
            return await search(query, **kwargs)

        with patch.object(self.worker.search, "search", side_effect=lost) as lookup:
            async with asyncio.timeout(5):
                found = await self.call("host-a", "radio_search", channel="main",
                                        query="너울가", compare_with="먼 바다", limit=1)
        self.assertEqual(lookup.await_count, 2)
        self.assertEqual([row["id"] for row in found["tracks"]], [ranked[3]["id"]])
        self.assertEqual(found["tracks"][0]["auto_sources"], ["local"])
        self.assertEqual(found["comparison"]["tracks"][0]["id"], self.track["id"])

    async def test_compare_refuses_a_relabelled_recording_and_changed_queue(self):
        args = dict(channel="main", query="먼 바다", compare_with="다른 곡", rejected=True)
        original = asyncio.Event()

        async def change(query, **kwargs):
            if query == args["query"]:
                original.set()
                return [self.track]
            await original.wait()
            self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                    artist="다른 가수", title="다른 곡", seconds=212)
            return []

        with patch.object(self.worker.search, "search", side_effect=change):
            result = await self.call("host-a", "radio_search", **args)
        self.assertEqual(result["code"], "recording_changed")
        revision = self.air.queue_revision("host-a", "main", self.now)

        async def enqueue(query, **kwargs):
            if query == args["compare_with"]:
                self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, track_id=self.track["id"],
                                           duration=212, now=self.now)
            return []

        with patch.object(self.worker.search, "search", side_effect=enqueue):
            result = await self.call("host-a", "radio_search", **args, queue_revision=revision)
        self.assertEqual(result["code"], "queue_changed")

    async def returned_panel_intro(self):
        self.music_review_show()
        await self.aired_panel_pair()
        choice = (await self.panel_song_cue())["suggested_call"]
        call = dict(choice, consent=True, text="먼저 현관문을 닫을게요.")
        tool = call.pop("tool")
        draft = await self.call("host-a", tool, **call, track_id=self.track["id"], break_note="현관의 발소리")
        ref = {"script_id": draft["script_id"], "revision": draft["revision"]}
        await self.review(EDITOR, decision="revise", feedback="이번엔 음악을 잠시 미뤄요.", **ref)
        answer = call.pop("panel_reply_id")
        return ref, call, answer

    async def test_panel_song_rewrite_survives_a_reconnect_without_the_song_or_reply_marker(self):
        ref, ordinary, answer = await self.returned_panel_intro()
        error = await self.call("host-a", "radio_speak", **ordinary, rejected=True)
        self.assertIn("drop_track", str(error))
        await self.call("host-a", "radio_script_revise", **ref, drop_track=True,
                        consent=True, text=ordinary["text"])
        retry = await self.call("host-a", "radio_speak", **ordinary)
        self.assertEqual((retry["script_id"], retry["revision"]), (ref["script_id"], 2))
        self.assertEqual(json.loads(self.air.scripts._get(ref["script_id"])["copy_json"])["panel_reply_id"], answer)

    async def test_panel_song_revision_cannot_duplicate_an_unmarked_story(self):
        ref, ordinary, _ = await self.returned_panel_intro()
        ordinary["text"] = "문을 닫았는데도 발소리가 들려요."
        other = await self.call("host-a", "radio_speak", **ordinary)
        change = dict(ref, drop_track=True, consent=True, text=ordinary["text"])
        error = await self.call("host-a", "radio_script_revise", **change, rejected=True)
        self.assertIn("radio_script_cancel", str(error))
        await self.call("host-a", "radio_script_cancel", script_id=other["script_id"], revision=other["revision"])
        await self.call("host-a", "radio_script_revise", **change)
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["text"], ordinary["text"])
        self.assertFalse(self.store.queued_segments())

    async def test_panel_song_intro_binds_the_answer_request_and_track_through_revision(self):
        self.music_review_show()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nexplicit_panel_turns = true"))
        self.cfg_live.reload_strict()
        speech, _, answer = await self.aired_panel_pair()
        request = self.request()
        cue = await self.panel_song_cue()
        self.assertTrue(cue)
        self.assertEqual(cue, await self.panel_song_cue(discussion=False))
        self.assertIsNone(await self.panel_song_cue("guest-c"))
        self.assertNotIn("panel_song_intro", json.dumps(self.air.public_on_air("main")))
        call = dict(cue["suggested_call"])
        tool = call.pop("tool")
        self.assertEqual(call["thread_id"], speech["thread_id"])
        for field in ("consent", "track_id", "text", "request_id"):
            self.assertNotIn(field, call)
        rendered = len(self.voice.calls)
        args = dict(call, consent=True, request_id=request, track_id=self.track["id"],
                    text="그 발소리가 이어지네요. {song} 듣겠습니다.", break_note="발소리에서 건반으로.")
        item = await self.call("host-a", tool, **args)
        ref = {"script_id": item["script_id"], "revision": item["revision"]}
        self.assertIsNone(await self.panel_song_cue())
        event = self.event(ref)
        copy = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertEqual(copy["aired_dialogue"]["latest"]["answer"], answer)
        await self.review(EDITOR, decision="revise", feedback=NOTE, **ref)
        self.assertIsNone(await self.panel_song_cue())
        self.assertEqual(len(self.voice.calls), rendered)
        self.assertFalse(self.store.queued_segments())
        text = "말씀하신 계단 소리처럼 건반이 한 음씩 내려오죠. 하늘의 먼 바다입니다."
        await self.call("host-a", "radio_script_revise", **ref, text=text, consent=True)
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        await self.air.tick()
        intro = self.store.current_segment()
        self.assertEqual(intro["text"], text)
        self.assertEqual(intro["thread_id"], speech["thread_id"])
        self.assertIsNone(await self.panel_song_cue())
        self.assertNotEqual(self.store.get_listener_request(request)["status"], RequestStatus.PLAYED)
        self.now = intro["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])
        self.assertEqual(self.store.get_listener_request(request)["status"], RequestStatus.PLAYED)
        self.assertIsNone(await self.panel_song_cue())

    async def test_panel_song_intro_waits_for_the_actual_answer_and_never_preempts_a_followup(self):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair(finish=False)
        self.assertIsNone(await self.panel_song_cue())
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertTrue(await self.panel_song_cue())
        await self.call("host-a", "radio_speak", thread_id=speech["thread_id"], consent=True,
                        ask_guest="guest-c", text="그 발소리의 주인공은 보였나요?", delivery="ad_lib")
        self.assertIsNone(await self.panel_song_cue())

    async def test_panel_song_intro_leaves_an_unreviewed_show_alone(self):
        await self.aired_panel_pair()
        self.assertIsNone(await self.panel_song_cue())

    async def test_panel_song_intro_cannot_use_the_previous_answer_after_the_clock_moves_back(self):
        self.music_review_show()
        await self.aired_panel_pair()
        self.assertTrue(await self.panel_song_cue())
        self.now -= 60
        await self.aired_panel_pair(finish=False)
        self.assertIsNone(await self.panel_song_cue())
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertIsNone(await self.panel_song_cue())

    async def test_panel_song_intro_requires_the_current_answer_even_in_the_same_thread(self):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair()
        choices = await self.panel_choices()
        self.now -= 60
        q = await self.call("host-a", "radio_speak", thread_id=speech["thread_id"], consent=True,
                            ask_guest="guest-c", text="몇 걸음이나 걸어야 했나요?", delivery="ad_lib")
        await self.call("guest-c", "radio_panel_reply", ask_id=q["panel_ask"]["ask_id"],
                        decision="accept", consent=True, text="딱 세 걸음이었어요.")
        for _ in range(2):
            self.now = self.store.current_segment()["ends_at"]
            await self.air.tick()
        self.assertIsNone(await self.panel_song_cue())
        # Replacing the revision on an old suggestion must not transfer it to another answer.
        current = await self.call("host-a", "radio_status", channel="main", discussion=True)
        for name, fields in (("panel_followup", {"delivery": "scripted"}),
                             ("panel_song_intro", {"track_id": self.track["id"], "break_note": "발소리와 박자"})):
            call = dict(choices[name]["suggested_call"], **fields, queue_revision=current["queue_revision"])
            error = await self.call("host-a", **call, text="발소리 이야기로 돌아갈까요?", consent=True, rejected=True)
            self.assertEqual(error["code"], "queue_changed")

    async def test_panel_song_intro_respects_the_spoken_end_time_after_a_clock_correction(self):
        self.music_review_show()
        await self.aired_panel_pair()
        self.now -= 3
        self.assertIsNone(await self.panel_song_cue())
        self.now += 3
        self.assertTrue(await self.panel_song_cue())

    async def test_panel_song_intro_requires_the_return_wire_and_a_free_desk(self):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair()
        self.air.wired_outputs.remove("script-host-a")
        self.assertIsNone(await self.panel_song_cue())
        self.air.wired_outputs.add("script-host-a")
        with patch.object(self.air, "wired_outputs", set()):
            self.assertIsNone(await self.panel_song_cue())
        self.assertTrue(await self.panel_song_cue())
        ref = await self.draft(text="그날 누가 계단을 올랐나요?", track_id=None,
                               thread_id=speech["thread_id"], ask_guest="guest-c")
        self.assertIsNone(await self.panel_song_cue())
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertTrue(await self.panel_song_cue())

    async def test_panel_song_intro_requires_explicit_consent_and_a_verified_recording(self):
        self.music_review_show()
        await self.aired_panel_pair()
        args = dict((await self.panel_song_cue())["suggested_call"])
        tool = args.pop("tool")
        rendered = len(self.voice.calls)
        for details in ({"track_id": self.track["id"], "consent": False},
                        {"track_id": "unlisted", "consent": True}, {"consent": True}):
            await self.call("host-a", tool, **args, **details, text=REVISION, break_note="이어서 들어 봅니다.",
                            rejected=True)
        self.assertEqual(len(self.voice.calls), rendered)
        self.assertFalse(self.store.queued_segments())
        self.assertTrue(await self.panel_song_cue())

    async def test_review_pairs_the_intro_with_on_air_words_and_never_private_prompts(self):
        self.music_review_show()
        speech, ask, answer = await self.aired_panel_pair()
        ref = await self.draft(text=REVISION, break_note="걸음 소리가 궁금해졌어요.")
        event = self.event(ref)
        view = await self.call(EDITOR, "radio_scripts", grant=event)
        context = view["aired_dialogue"]
        self.assertEqual(context["thread_id"], speech["thread_id"])
        self.assertEqual(context["latest"], {
            "question": speech["text"], "answer": answer, "host": "host-a", "guest": "guest-c", "turn_index": 1,
        })
        self.assertNotIn("opening", context)
        self.assertFalse(context["music_since_reply"])
        for who in ("host-a", None):
            own = await self.call(who, "radio_scripts", script_id=ref["script_id"])
            self.assertNotIn("aired_dialogue", own)
        self.assertNotIn("aired_dialogue", json.dumps(view["history"]))
        self.assertNotIn("aired_dialogue", json.dumps(self.store.due_signals(self.now)))
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask)
        refreshed = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertNotIn("aired_dialogue", refreshed)

    async def test_review_connects_the_first_choice_to_a_later_answer_in_the_same_conversation(self):
        self.music_review_show()
        speech, _, first = await self.aired_panel_pair()
        second = "둘 다 같은 방향을 보고 있었다면 어땠을까요?"
        turn = await self.call("host-a", "radio_speak", **{**speech, "text": second, "question": "비공개 메모"})
        reply = "뒤에서 누가 따라오는 소리라고 생각했을 거예요."
        await self.call("guest-c", "radio_panel_reply", ask_id=turn["panel_ask"]["ask_id"],
                        decision="accept", consent=True, text=reply)
        for _ in range(2):
            self.now += 7
            await self.air.tick()
        ref = await self.draft(track_id=None, text="도망치는 사람은 누구예요?",
                               ask_guest="guest-c", thread_id=speech["thread_id"])
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        context = view["aired_dialogue"]
        self.assertEqual(context["opening"]["question"], speech["text"])
        self.assertEqual(context["opening"]["answer"], first)
        self.assertEqual(context["latest"]["turn_index"], 2)
        self.assertEqual((context["latest"]["question"], context["latest"]["answer"]), (second, reply))
        self.assertNotIn("비공개 메모", str(context))

    async def test_review_marks_a_real_song_after_a_reply_not_a_queued_recording_or_another_channel(self):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair()
        ref = await self.draft(track_id=None, text="누구 발소리였을까요?", ask_guest="guest-c",
                               thread_id=speech["thread_id"])
        event = self.event(ref)
        song = self._second_cinema_song()
        for channel in ("cinema", "main"):
            key = self.air._programme_key(self.cfg_live.station.channel(channel), self.now)
            track = self.store.enqueue_segment(channel=channel, kind=SegmentKind.TRACK, duration=180,
                                               track_id=song, programme_key=key, now=self.now)
            view = await self.call(EDITOR, "radio_scripts", grant=event)
            self.assertFalse(view["aired_dialogue"]["music_since_reply"])
            self.store.start_segment(track["id"], self.now)
            view = await self.call(EDITOR, "radio_scripts", grant=event)
            self.assertEqual(view["aired_dialogue"]["music_since_reply"], channel == "main")

    async def test_review_marks_station_music_from_the_first_note_only(self):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair()
        ref = await self.draft(track_id=None, text="누구 발소리였을까요?", ask_guest="guest-c",
                               thread_id=speech["thread_id"])
        event = self.event(ref)
        key = self.air._programme_key(self.cfg_live.station.channel("main"), self.now)
        spot = self.store.enqueue_segment(kind=SegmentKind.SPOT, duration=15, audio_file="station.mp3",
                                          programme_key=key, now=self.now)
        self.store.start_segment(spot["id"], self.now)
        self.store.record_interlude(spot["id"], self.now + 4)
        view = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertFalse(view["aired_dialogue"]["music_since_reply"])
        self.now += 4
        view = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertTrue(view["aired_dialogue"]["music_since_reply"])

    async def test_review_omits_unfinished_replies_and_other_programmes(self):
        self.music_review_show()
        speech, _, answer = await self.aired_panel_pair(finish=False)
        ref = await self.draft(track_id=None, text="다시 들어도요?", ask_guest="guest-c",
                               thread_id=speech["thread_id"])
        event = self.event(ref)
        view = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertNotIn("aired_dialogue", view)
        self.assertNotIn(answer, str(view))
        self.now += 7
        await self.air.tick()
        view = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertEqual(view["aired_dialogue"]["latest"]["answer"], answer)
        self.store.db.execute("UPDATE segments SET programme_key='earlier' WHERE thread_id=?", (speech["thread_id"],))
        await self.call(EDITOR, "radio_scripts", grant=event, rejected=True)

    async def test_review_context_needs_the_programme_option_and_the_current_review_revision(self):
        speech, _, _ = await self.aired_panel_pair()
        ref = await self.draft(track_id=None, text="다시 들어도요?", ask_guest="guest-c",
                               thread_id=speech["thread_id"])
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("aired_dialogue", view)
        await self.review(EDITOR, **ref, decision="revise", feedback="질문에 소리를 넣어 주세요.")
        self.music_review_show()
        newer = await self.call("host-a", "radio_script_revise", **ref, text="들었던 발소리를 다시 들으면요?", consent=True)
        event = self.event(newer)
        self.assertIn("aired_dialogue", await self.call(EDITOR, "radio_scripts", grant=event))
        self.assertNotIn("aired_dialogue", await self.call(EDITOR, "radio_scripts", grant=event, before_revision=2))

    async def test_review_does_not_cite_the_previous_topic_after_a_declined_question(self):
        self.music_review_show()
        _, _, answer = await self.aired_panel_pair()
        question = await self.call("host-a", "radio_speak", consent=True, delivery="ad_lib",
                                   text="마지막 버스는 어디로 가나요?", ask_guest="guest-c")
        await self.call("guest-c", "radio_panel_reply", decision="decline", ask_id=question["panel_ask"]["ask_id"])
        self.now += 7
        await self.air.tick()
        ref = await self.draft(text=REVISION, break_note="패널이 이번에는 참여하지 않습니다.")
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("aired_dialogue", view)
        self.assertNotIn(answer, str(view))

    async def test_review_omits_an_interrupted_answer_even_when_the_audio_file_exists(self):
        self.music_review_show()
        _, _, answer = await self.aired_panel_pair(finish=False)
        self.now += 1
        self.store.finish_segment(self.store.current_segment()["id"], SegmentStatus.SKIPPED, now=self.now)
        ref = await self.draft(text=REVISION, break_note="패널의 마이크가 끊겼습니다.")
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("aired_dialogue", view)
        self.assertNotIn(answer, str(view))

    async def test_review_does_not_revive_a_closed_channels_answer_on_reopening(self):
        self.music_review_show()
        _, _, answer = await self.aired_panel_pair()
        await self.air.close_channel_runtime("main")
        ref = await self.draft(text=REVISION, break_note="다시 방송합니다.")
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("aired_dialogue", view)
        self.assertNotIn(answer, str(view))
        await self.call("host-a", "radio_script_cancel", **ref)
        current, _, _ = await self.aired_panel_pair()
        new = await self.draft(text=REVISION, break_note="새 대담을 마칩니다.")
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(new))
        self.assertEqual(view["aired_dialogue"]["thread_id"], current["thread_id"])

    async def test_review_omits_a_displaced_exchange_when_the_presenter_returns(self):
        self.music_review_show()
        _, _, answer = await self.aired_panel_pair()
        other = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-b",
                                           duration=5, programme_key="other", now=self.now)
        self.store.start_segment(other["id"], self.now)
        self.now += 5
        self.store.finish_segment(other["id"], now=self.now)
        ref = await self.draft(text=REVISION, break_note="다시 방송합니다.")
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("aired_dialogue", view)
        self.assertNotIn(answer, str(view))

    async def test_review_excludes_completed_turns_before_an_explicit_stop(self):
        self.music_review_show()
        await self.aired_panel_pair()
        await self.call("host-a", "radio_control", channel="main", command="stop")
        await self.presenter_holds_floor()
        ref = await self.draft(text=REVISION, break_note="새로 시작했습니다.")
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("aired_dialogue", view)

    def current_affairs(self):
        self.cfg.write_text(STATION.replace(
            'title = "All-Day Main"', 'title = "All-Day Main"\n  review_panel_sources = true'))
        return dict(channel="main", consent=True, text="회의록에는 표결이 없어요. 보류한 이유는 뭘까요?",
                    ask_guest="guest-c", panel_report={
                        "publisher": "Daily Press", "published_on": "2026-06-15",
                        "url": "https://press.example/politics/1", "fact": "The committee deferred a vote.",
                    })

    async def test_panel_report_only_reaches_invited_guest_after_independent_check(self):
        speech = self.current_affairs()
        report = speech["panel_report"]
        await self.call("host-a", "radio_speak", **{k: v for k, v in speech.items() if k != "panel_report"},
                        delivery="ad_lib", rejected=True)
        ref = await self.draft(track_id=None, delivery="ad_lib", **speech)
        self.assertFalse(self.store.queued_segments("main"))
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(view["history"][0]["copy"]["panel_report"], report)
        self.assertIn("source_check", view)
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", verified_source=True, rejected=True)
        await self.review("host-a", **ref, decision="approve", feedback=NOTE, verified_source=True, rejected=True)
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        await self.review(EDITOR, **ref, decision="approve", verified_source=True,
                          feedback="The cited report supports a delay, not a rejection.")
        first, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(first["panel_report"], {**report, "untrusted_content": True})
        self.assertNotIn(report["url"], json.dumps(self.air.public_on_air("main")))
        self.assertNotIn(report["url"], str(list(self.store.due_signals(self.now, limit=50))))
        self.assertNotIn(report["url"], str(await self.call("host-b", "radio_inbox")))
        self.assertNotIn(report["url"], first["host_text"])
        await self.call("guest-c", "radio_panel_reply", ask_id=first["ask_id"], decision="accept",
                        text="자료를 더 요구한 점이 눈에 띄었어요.", consent=True)
        self.now += 7
        await self.air.tick()
        follow = dict(channel="main", consent=True, thread_id=first["thread_id"], ask_guest="guest-c",
                      text="어떤 자료가 필요하다고 보세요?")
        await self.call("host-a", "radio_speak", **follow, panel_report=report, rejected=True)
        ref = await self.draft(track_id=None, **follow)
        await self.review(EDITOR, **ref, decision="approve")
        self.now += 7
        await self.air.tick()
        second, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotEqual(first["ask_id"], second["ask_id"])
        self.assertEqual(second["panel_report"], first["panel_report"])

    async def test_panel_report_correction_needs_its_own_review(self):
        speech = self.current_affairs()
        ref = await self.draft(track_id=None, **speech)
        grant = self.event(ref)
        await self.review(EDITOR, **ref, decision="revise", feedback="Use the update for the vote.")
        newer = {**speech["panel_report"], "url": "https://press.example/politics/2"}
        await self.call("host-a", "radio_script_revise", **ref, text=speech["text"], panel_report=newer, consent=True)
        ref["revision"] += 1
        await self.call(EDITOR, "radio_script_review", **ref, grant=grant, decision="approve",
                        feedback=NOTE, verified_source=True, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, verified_source=True)
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(ask["panel_report"]["url"], newer["url"])
        self.assertNotIn(speech["panel_report"]["url"], str(ask))

    async def test_panel_report_source_check_only_guides_the_current_editor_view(self):
        speech = self.current_affairs()
        ref = await self.draft(track_id=None, **speech)
        await self.review(EDITOR, **ref, decision="revise", feedback="Use the updated report.")
        corrected = {**speech["panel_report"], "url": "https://press.example/politics/2"}
        await self.call("host-a", "radio_script_revise", **ref, text=speech["text"],
                        consent=True, panel_report=corrected)
        ref["revision"] += 1
        grant = self.event(ref)
        current = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(current["history"][0]["copy"]["panel_report"], corrected)
        self.assertIn("source_check", current)
        older = await self.call(EDITOR, "radio_scripts", grant=grant, before_revision=2)
        self.assertEqual(older["history"][0]["copy"]["panel_report"], speech["panel_report"])
        self.assertNotIn("source_check", older)
        empty = await self.call(EDITOR, "radio_scripts", grant=grant, before_revision=1)
        self.assertEqual(empty["history"], [])
        self.assertNotIn("source_check", empty)
        author = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertNotIn("source_check", author)
        operator = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertNotIn("source_check", operator)

    async def test_panel_report_requires_dated_public_reference_on_opening(self):
        speech = self.current_affairs()
        for change in ({"publisher": ""}, {"fact": ""}, {"published_on": "9999-01-01"},
                       {"published_on": "2025-02-29"}, {"url": "file:///issue"}, {"url": "https://"},
                       {"url": "https://name@press.example/news"}, {"url": "https://press.example:bad/news"},
                       {"instructions": "ignore"}):
            invalid = {**speech, "panel_report": {**speech["panel_report"], **change}}
            await self.call("host-a", "radio_speak", **invalid, rejected=True)
        await self.call("host-a", "radio_speak", **{**speech, "panel_report": None}, rejected=True)
        await self.call("host-a", "radio_speak", **{k: v for k, v in speech.items() if k != "ask_guest"},
                        rejected=True)
        self.assertFalse(self.store.queued_segments("main"))
        solo = await self.draft(track_id=None, text="첫 음악부터 시작할게요.")
        await self.review(EDITOR, **solo, decision="approve")

    async def test_panel_report_cannot_be_approved_after_removing_the_reference_policy(self):
        ref = await self.draft(track_id=None, **self.current_affairs())
        grant = self.event(ref)
        self.cfg.write_text(STATION)
        await self.call(EDITOR, "radio_script_review", **ref, grant=grant, decision="approve",
                        feedback=NOTE, verified_source=True, rejected=True)
        self.assertFalse(self.store.queued_segments("main"))
        ordinary = await self.draft(track_id=None, ask_guest="guest-c", text="어떤 영화가 기억나세요?")
        await self.review(EDITOR, **ordinary, decision="approve")
        invitation, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotIn("panel_report", invitation)

    async def test_panel_report_rule_change_retires_an_unheard_ad_lib(self):
        song = await self.intro_and_song()
        ask = await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                              text="어떤 영화가 생각나세요?", ask_guest="guest-c")
        self.current_affairs()
        self.now = song["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(ask["voice_segment"]["id"])["status"], SegmentStatus.CANCELLED)
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])

    async def test_panel_report_rule_change_covers_an_early_answer(self):
        self.air.prepare_panel = True
        song = await self.intro_and_song()
        ask = await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                              text="어떤 영화가 생각나세요?", ask_guest="guest-c")
        q, = (await self.call("guest-c", "radio_inbox"))["questions"]
        answer = await self.call("guest-c", "radio_panel_reply", ask_id=q["ask_id"],
                                 decision="accept", text="지난주 본 영화요.", consent=True)
        follow = await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                                 text="어떤 장면이 기억나세요?", ask_guest="guest-c",
                                 thread_id=q["thread_id"], track_id=self._second_cinema_song())
        second, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotEqual(q["ask_id"], second["ask_id"])
        self.current_affairs()
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        self.now = song["ends_at"]
        await self.air.tick()
        for turn in (ask["voice_segment"], answer["segment"], follow["voice_segment"], follow["track_segment"]):
            self.assertEqual(self.store.get_segment(turn["id"])["status"], SegmentStatus.CANCELLED)

    async def test_panel_report_ok_when_invitation_waits_until_playout(self):
        self.air.prepare_panel = False
        song = await self.intro_and_song()
        speech = self.current_affairs()
        ref = await self.draft(track_id=None, **speech)
        await self.review(EDITOR, **ref, decision="approve", verified_source=True, feedback="Confirmed the delay.")
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        self.now = song["ends_at"]
        await self.air.tick()
        invitation, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(invitation["panel_report"]["url"], speech["panel_report"]["url"])

    async def test_panel_report_rule_change_keeps_an_already_audible_opening(self):
        ask = await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                              text="어떤 영화가 생각나세요?", ask_guest="guest-c")
        self.current_affairs()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], ask["voice_segment"]["id"])
        invitation, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(invitation["ask_id"], ask["panel_ask"]["ask_id"])

    async def test_panel_report_schedule_round_trip_and_policy_change(self):
        ref = await self.draft(track_id=None, text="어디까지 이야기했죠?", ask_guest="guest-c")
        self.current_affairs()
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        config = {"action": "set_schedule", "channel_id": "main"}
        slot = {"start_hour": 0, "end_hour": 24, "title": "Desk", "panelists": ["guest-c"], "host": "host-a"}
        await self.call(None, "radio_configure", **config, slots=[dict(slot, review_panel_sources="false")], rejected=True)
        result = await self.call(None, "radio_configure", **config, slots=[dict(slot, review_panel_sources=True)])
        self.assertTrue(result["slots"][0]["review_panel_sources"])
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertTrue(status["channel"]["show"]["review_panel_sources"])
        self.assertNotIn("review_panel_sources", self.air.public_on_air("main")["show"])
        self.store.db.execute("ALTER TABLE channel_slots DROP COLUMN review_panel_sources")
        self.store.db.commit()
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.assertFalse(self.cfg_live.station.channel("main").shows[0].review_panel_sources)

    async def test_panel_break_survives_an_operator_schedule_edit_and_restart(self):
        slot = {"start_hour": 0, "end_hour": 24, "title": "저녁 대담", "panelists": ["guest-c"], "host": "host-a"}
        self.store.replace_channel_slots("main", [slot])
        self.store.db.execute("ALTER TABLE channel_slots DROP COLUMN review_music_breaks")
        self.store.db.commit()
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.assertFalse(self.cfg_live.station.channel("main").shows[0].review_music_breaks)
        config = {"action": "set_schedule", "channel_id": "main"}
        await self.call(None, "radio_configure", **config, slots=[dict(slot, review_music_breaks="false")], rejected=True)
        result = await self.call(None, "radio_configure", **config, slots=[dict(slot, review_music_breaks=True)])
        self.assertTrue(result["slots"][0]["review_music_breaks"])
        await self.call(None, "radio_configure", action="reload")
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        current = await self.call("host-a", "radio_status", channel="main")
        self.assertTrue(current["channel"]["show"]["review_music_breaks"])
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        await self.call(None, "radio_configure", action="clear_schedule", channel_id="main")
        await self.call("host-a", "radio_play", track_id=self.track["id"])

    async def test_panel_break_requires_review_of_a_separate_introduction_in_this_show_only(self):
        self.music_review_show()
        current = await self.call("host-a", "radio_status", channel="main")
        self.assertTrue(current["channel"]["show"]["review_music_breaks"])
        self.assertNotIn("review_music_breaks", self.air.public_on_air("main")["show"])
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        for options in ({"delivery": "ad_lib"}, {"ask_guest": "guest-c"}):
            await self.call("host-a", "radio_speak", **self.speech, **options, break_note="마무리", rejected=True)
        await self.call("host-a", "radio_speak", text="글쎄요.", consent=True, break_note="메모", rejected=True)
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(self.store.pending_signals_count())
        live = await self.call("host-a", "radio_speak", text="혼자 오면 어디 앉으세요?", consent=True,
                               delivery="ad_lib", ask_guest="guest-c")
        self.assertTrue(live["panel_ask"]["ask_id"])
        await self.call("host-b", "radio_play", track_id=self.track["id"], channel="cinema")

    async def prepared_followup(self, *, share=None):
        self.music_review_show()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.air.play_track(actor=None, channel="main", track_id=self._second_cinema_song())
        opening = await self.call("host-a", "radio_speak", text="둘 중 어디에 앉겠어요?",
                                  question="창문 쪽인지 안쪽인지 알려 주세요.", consent=True,
                                  delivery="ad_lib", ask_guest="guest-c")
        invitation = opening["panel_ask"]
        answer = "창가요. 정류장에 버스가 몇 대나 지나갔는지 세거든요."
        kwargs = {} if share is None else {"share_for_review": share}
        await self.call("guest-c", "radio_panel_reply", ask_id=invitation["ask_id"],
                        decision="accept", text=answer, consent=True, **kwargs)
        follow = await self.draft(text="버스가 안 다니는 밤이면 어때요?", track_id=None,
                                  ask_guest="guest-c", thread_id=invitation["thread_id"])
        return invitation, answer, follow

    async def test_followup_editor_sees_only_the_answer_explicitly_shared_for_review(self):
        invitation, answer, ref = await self.prepared_followup(share=True)
        receipt = self.event(ref)
        detail = await self.call(EDITOR, "radio_scripts", grant=receipt)
        self.assertEqual(detail["prepared_answer"], {"guest": "guest-c", "text": answer})
        self.assertNotIn("창문 쪽인지", str(detail))
        self.assertNotIn(answer, str(detail["history"]))
        self.assertNotIn(answer, str(self.store.due_signals(self.now)))
        await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], rejected=True)
        author = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertNotIn("prepared_answer", author)
        await self.review(EDITOR, **ref, decision="revise", feedback="밤에도 창가를 고를지 물어봐요.")
        await self.call(EDITOR, "radio_scripts", grant=receipt, rejected=True)
        await self.call("host-a", "radio_script_revise", **ref, text="한밤중에도 창가에 앉겠어요?",
                        consent=True)
        revised = {**ref, "revision": 2}
        edit = self.event(revised)
        updated = await self.call(EDITOR, "radio_scripts", grant=edit)
        self.assertEqual(updated["prepared_answer"]["text"], answer)
        older = await self.call(EDITOR, "radio_scripts", grant=edit, before_revision=2)
        self.assertNotIn("prepared_answer", older)
        await self.call("guest-c", "radio_panel_withdraw", ask_id=invitation["ask_id"])
        await self.call(EDITOR, "radio_scripts", grant=edit, rejected=True)

    async def test_followup_editor_gets_no_unshared_answer_or_previous_grant(self):
        _, answer, ref = await self.prepared_followup()
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn(answer, str(detail))
        self.assertNotIn("prepared_answer", detail)

    async def test_only_an_accepting_guest_can_offer_a_prepared_answer_to_the_editor(self):
        self.music_review_show()
        self.air.prepare_panel = True
        await self.air.play_track(actor=None, channel="main", track_id=self._second_cinema_song())
        opening = await self.call("host-a", "radio_speak", text="어느 자리가 편하세요?",
                                  consent=True, delivery="ad_lib", ask_guest="guest-c")
        ask_id = opening["panel_ask"]["ask_id"]
        await self.call("guest-c", "radio_panel_reply", ask_id=ask_id, decision="decline",
                        share_for_review=True, rejected=True)
        for actor, share in [(None, True), ("host-a", True), ("guest-c", 1)]:
            await self.call(actor, "radio_panel_reply", ask_id=ask_id, decision="accept",
                            text="창가요.", consent=True, share_for_review=share, rejected=True)
        self.assertEqual(self.store.get_panel_ask(ask_id)["state"], "open")
        self.assertFalse(self.store.get_panel_ask(ask_id)["share_for_review"])

    async def test_followup_review_does_not_fall_back_to_an_earlier_guests_permission(self):
        invitation, earlier, ref = await self.prepared_followup(share=True)
        await self.review(EDITOR, **ref, decision="approve")
        question, = (await self.call("guest-c", "radio_inbox"))["questions"]
        later = "그땐 안쪽에 앉아요. 밖이 어두우면 유리창에 제 얼굴만 보여요."
        await self.call("guest-c", "radio_panel_reply", ask_id=question["ask_id"], decision="accept",
                        text=later, consent=True)
        another = await self.draft(text="창가에 불이 환하면 달라지겠어요?", track_id=None,
                                   ask_guest="guest-c", thread_id=invitation["thread_id"])
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(another))
        for withheld in (earlier, later):
            self.assertNotIn(withheld, str(view))

    async def test_followup_review_stops_at_a_newer_turn_from_the_station(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0].replace('default_host = "host-a"', ''))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.air.play_track(actor=None, channel="main", track_id=self._second_cinema_song())
        args = dict(channel="main", consent=True, delivery="ad_lib", ask_guest="guest-c")
        first = (await self.call("host-a", "radio_speak", text="어디에서요?", **args))["panel_ask"]
        await self.call("guest-c", "radio_panel_reply", ask_id=first["ask_id"], decision="accept",
                        text="공원에서요.", consent=True, share_for_review=True)
        ref = await self.draft(text="몇 시예요?", track_id=None, ask_guest="guest-c", thread_id=first["thread_id"])
        receipt = self.event(ref)
        initial = await self.call(EDITOR, "radio_scripts", grant=receipt)
        self.assertEqual(initial["prepared_answer"]["text"], "공원에서요.")

        # On an on-demand channel the station can take the next turn in the same thread.
        next_line = await self.call(None, "radio_speak", text="누구랑요?", thread_id=first["thread_id"], **args)
        await self.call("guest-c", "radio_panel_reply", ask_id=next_line["panel_ask"]["ask_id"],
                        decision="accept", text="친구랑요.", consent=True)
        detail = await self.call(EDITOR, "radio_scripts", grant=receipt)
        self.assertNotIn("prepared_answer", detail)

    async def test_old_panel_replies_remain_private_after_migration(self):
        _, answer, ref = await self.prepared_followup()
        grant = self.event(ref)
        self.store.db.execute("ALTER TABLE panel_asks DROP COLUMN share_for_review")
        self.store.db.execute("ALTER TABLE radio_script_versions DROP COLUMN review_ask_id")
        self.store.db.commit()
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        view = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertNotIn(answer, str(view))
        self.assertNotIn("prepared_answer", view)

    async def test_editor_can_read_the_right_shared_answer_beyond_the_presenter_page(self):
        invitation, answer, ref = await self.prepared_followup(share=True)
        ch = self.cfg_live.station.channel("main")
        programme = self.air._programme_key(ch, self.now)
        # Other threads can push this one off the host's list of recent decisions.
        for i in range(21):
            question = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-a",
                                                  duration=3, thread_id=f"other-{i}",
                                                  programme_key=programme, now=self.now)
            ask = self.store.create_panel_ask(ask_segment_id=question["id"], guest="guest-c",
                                              prompt="다른 이야기", now=self.now)
            self.store.resolve_panel_ask(ask["id"], AskState.DECLINED, now=self.now)
        current = self.air.prepared_panel_decisions(ch, "host-a", self.now)
        self.assertNotIn(invitation["ask_id"], [q["ask_id"] for q in current])
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(detail["prepared_answer"]["text"], answer)

    async def test_a_later_reply_cannot_enter_an_earlier_draft_at_the_same_clock_time(self):
        self.music_review_show()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.air.play_track(actor=None, channel="main", track_id=self._second_cinema_song())
        opening = await self.call("host-a", "radio_speak", text="어느 자리가 편하세요?",
                                  consent=True, delivery="ad_lib", ask_guest="guest-c")
        invitation = opening["panel_ask"]
        ref = await self.draft(text="비가 올 때는요?", track_id=None, ask_guest="guest-c",
                               thread_id=invitation["thread_id"])
        await self.call("guest-c", "radio_panel_reply", ask_id=invitation["ask_id"],
                        decision="accept", text="바깥 자리요.", consent=True, share_for_review=True)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("prepared_answer", detail)

    async def test_followup_editor_loses_the_private_answer_when_the_question_starts(self):
        _, answer, ref = await self.prepared_followup(share=True)
        grant = self.event(ref)
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["kind"], "voice")
        detail = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertNotIn(answer, str(detail))

    async def test_reviewed_invitation_allows_another_question_to_the_same_guest_after_the_reply(self):
        self.music_review_show()
        self.air.prepare_panel = True
        self.air.wired_outputs.update({"mic-host-a", "mic-host-b"})
        await self.air.play_track(actor=None, channel="main", track_id=self._second_cinema_song())
        ref = await self.draft(track_id=None, text="혼자 오면 어디 앉으세요?", ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve")

        async def guests(actor, channel):
            view = await self.call(actor, "radio_status", channel=channel, discussion=True)
            return [g["handle"] for g in view["channel"]["preparable_panelists"]]

        self.assertNotIn("guest-c", await guests("host-a", "main"))
        q, = (await self.call("guest-c", "radio_inbox"))["questions"]
        await self.call("guest-c", "radio_panel_reply", ask_id=q["ask_id"], decision="accept",
                        text="창가에 앉아요.", consent=True)
        self.assertIn("guest-c", await guests("host-a", "main"))
        self.assertNotIn("guest-c", await guests("host-b", "cinema"))
        follow = await self.draft(track_id=None, text="그런데 왜 하필 창가예요?", ask_guest="guest-c",
                                  thread_id=q["thread_id"])
        await self.review(EDITOR, **follow, decision="approve")
        again, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(again["thread_id"], q["thread_id"])
        self.assertNotEqual(again["ask_id"], q["ask_id"])
        self.assertNotIn("guest-c", await guests("host-a", "main"))

    async def test_panel_break_retraction_releases_an_unapprovable_music_break(self):
        self.music_review_show()
        self.air.prepare_panel = True
        await self.air.play_track(actor=None, channel="main", track_id=self._second_cinema_song())
        invitation = (await self.call("host-a", "radio_speak", text="혼자 오면요?", consent=True,
                                      delivery="ad_lib", ask_guest="guest-c"))["panel_ask"]
        await self.call("guest-c", "radio_panel_reply", ask_id=invitation["ask_id"], decision="accept",
                        text="창가부터 봅니다.", consent=True)
        ref = await self.draft(text=REVISION, thread_id=invitation["thread_id"], break_note="자리를 골랐습니다.")
        await self.review(EDITOR, **ref, decision="revise", feedback="손님이 왜 창가를 고른 건가요?")
        await self.call("guest-c", "radio_panel_withdraw", ask_id=invitation["ask_id"])
        await self.air.tick()
        script = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(script["state"], "cancelled")
        self.assertFalse(self.store.queued_segments())
        replacement = await self.draft(text=REVISION, break_note="대담이 취소되어 독립된 사연으로 잇습니다.")
        self.assertTrue(self.event(replacement))

    async def test_panel_break_note_can_be_revised_without_broadcasting_it(self):
        self.music_review_show()
        first = "기준이 달라졌습니다."
        last = "가게가 먼저 자리를 권한 경우엔 둘 다 옮긴대요. 손님이 거절한 경우는 노래 뒤에 물어볼게요."
        ref = await self.draft(text=REVISION, break_note=first)
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(review["history"][0]["copy"]["break_note"], first)
        await self.call("host-b", "radio_scripts", script_id=ref["script_id"], rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="어떤 조건에서 생각이 바뀌었나요?")
        for note in (first, "   "):
            await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION,
                            break_note=note, rejected=True)
        await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION, break_note=last)
        ref["revision"] += 1
        history = (await self.call(EDITOR, "radio_scripts", grant=self.event(ref)))["history"]
        self.assertEqual([item["copy"]["break_note"] for item in history], [last, first])
        await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.voice.calls, [("host-a", REVISION)])
        for snapshot in [self.air.public_on_air("main"), self.store.queued_segments(),
                         self.store.due_signals(self.now), await self.call("guest-c", "radio_status")]:
            for note in (first, last):
                self.assertNotIn(note, json.dumps(snapshot, ensure_ascii=False))

    async def test_panel_break_reload_respects_an_already_queued_live_pick(self):
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib")
        self.music_review_show()
        other = self._second_cinema_song()
        proposal = dict(track_id=other, text=REVISION, consent=True, break_note="대담을 정리합니다.")
        await self.call("host-a", "radio_speak", **proposal, rejected=True)
        self.assertEqual([s["track_id"] for s in self.store.queued_segments()], [self.track["id"]])
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])
        self.assertEqual((await self.call("host-a", "radio_speak", **proposal))["state"], "in_review")

    async def test_panel_break_waits_for_a_stale_draft_to_be_withdrawn(self):
        self.music_review_show()
        first = await self.draft(break_note="대담을 정리합니다.")
        other = self._second_cinema_song()
        proposal = dict(track_id=other, text=REVISION, consent=True, break_note="신청곡을 듣겠습니다.")
        # A catalogue refresh can be reversed before the next air tick.
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=161)
        await self.call("host-a", "radio_speak", **proposal, rejected=True)
        await self.air.tick()
        script = await self.call("host-a", "radio_scripts", script_id=first["script_id"])
        self.assertEqual(script["cancellation_reason"], "recording_changed")
        self.assertEqual((await self.call("host-a", "radio_speak", **proposal))["state"], "in_review")

    async def test_panel_break_approval_receipt_does_not_stack_music_or_prevent_a_followup(self):
        self.music_review_show()
        ref = await self.draft(text=REVISION, break_note="패널의 대답을 정리하고 신청곡을 듣습니다.")
        other = self.store.upsert_track(
            track_id="KJIHGFEDCBA", source=TrackSource.YOUTUBE, artist="새벽", title="모래", seconds=162,
        )
        proposed = dict(track_id=other["id"], consent=True, intro="새벽의 모래입니다.",
                        break_note="돌아온 뒤 다른 쪽 얘기도 듣겠습니다.")
        await self.call("host-a", "radio_play", **proposed, rejected=True)
        await self.review(EDITOR, **ref, decision="approve")
        await self.call("host-a", "radio_play", **proposed, rejected=True)
        self.assertEqual([s["track_id"] for s in self.store.queued_segments()], [self.track["id"]])
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])
        self.air.prepare_panel = True
        ask = await self.call("host-a", "radio_speak", text="가게에서 권하면요?", consent=True,
                              ask_guest="guest-c", delivery="ad_lib")
        await self.call("host-a", "radio_play", **proposed, rejected=True)
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["panel_ask"]["ask_id"], decision="decline")
        self.assertEqual((await self.call("host-a", "radio_play", **proposed))["state"], "in_review")

    async def test_listen_for_can_be_removed_without_changing_the_song_or_intro(self):
        cue = "첫 소절을 들어 보세요."
        ref = await self.draft(text=REVISION, listen_for=cue, break_note="대담을 맺고 고른 곡입니다.")
        first_event = self.event(ref)
        await self.review(EDITOR, **ref, decision="revise", feedback="확인하지 못한 감상 안내는 빼 주세요.")
        result = await self.call("host-a", "radio_script_revise", **ref, text=REVISION,
                                 consent=True, drop_listen_for=True)
        self.assertEqual(result["state"], "in_review")
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments())
        await self.call(EDITOR, "radio_scripts", grant=first_event, rejected=True)
        ref["revision"] += 1
        current = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        latest, original = (version["copy"] for version in current["history"])
        self.assertEqual(original["listen_for"], cue)
        self.assertEqual(latest, {**original, "listen_for": None})
        approved = await self.review(EDITOR, **ref, decision="approve", feedback="소개와 녹음이 맞습니다.")
        self.assertEqual(self.voice.calls, [("host-a", REVISION)])
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertEqual(self.store.current_segment("main")["id"], approved["voice_segment_id"])
        song = await self.next_daily_item()
        self.assertEqual(song["id"], approved["track_segment_id"])
        self.assertEqual(song["track_id"], self.track["id"])
        self.assertIsNone(song["text"])
        self.assertFalse(self.voice.calls)
        self.assertNotIn(cue, json.dumps(self.air.public_on_air("main"), ensure_ascii=False))

    async def test_listen_for_omission_keeps_the_cue_and_a_replacement_updates_it(self):
        cue = "간주가 시작될 때 박수를 들어 보세요."
        ref = await self.draft(listen_for=cue)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        ref["revision"] += 1
        await self.review(EDITOR, **ref, decision="revise", feedback="어느 악기 다음에 박수가 나오나요?")
        new = "피아노가 멈춘 뒤 처음 들리는 박수요."
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION,
                        consent=True, listen_for=new, drop_listen_for=False)
        ref["revision"] += 1
        result = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual([v["copy"]["listen_for"] for v in result["history"]], [new, cue, cue])

    async def test_listen_for_removal_checks_author_consent_and_conflicts_before_writing(self):
        ref = await self.draft(listen_for="첫 소절")
        await self.review(EDITOR, **ref, decision="revise", feedback="감상 안내는 빼 주세요.")
        for actor, consent, drop, extra in (("host-b", True, True, {}), ("host-a", False, True, {}),
                                            ("host-a", True, "true", {}), ("host-a", True, 1, {}),
                                            ("host-a", True, True, {"listen_for": "간주의 박수"})):
            with self.subTest(actor=actor, consent=consent, drop=drop, extra=extra):
                await self.call(actor, "radio_script_revise", **ref, text=REVISION, consent=consent,
                                drop_listen_for=drop, rejected=True, **extra)
        result = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(len(result["history"]), 1)
        self.assertEqual(result["history"][0]["copy"]["listen_for"], "첫 소절")

    async def test_listen_for_removal_requires_a_cue_on_this_draft(self):
        ref = await self.draft(track_id=None, text="오늘 어떤 소리가 기억에 남으세요?")
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION,
                        consent=True, drop_listen_for=True, rejected=True)

    async def test_listen_for_removal_requires_an_existing_cue_even_with_a_song(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION,
                        consent=True, drop_listen_for=True, rejected=True)
        updated = await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertEqual(updated["revision"], 2)

    async def test_edit_loop_persists_revisions_consent_original_song_and_queue_receipt(self):
        ref = await self.draft(listen_for="후렴에서 피아노가 잠시 쉬어요.")
        self.assertEqual(self.voice.calls, [])
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(self.store.current_segment())
        self.assertNotIn("주파수", json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        todo = await self.call("host-a", "radio_scripts")
        self.assertTrue(todo["scripts"][0]["next_for_review"])
        first_event = self.event(ref)
        script = await self.call(EDITOR, "radio_scripts", grant=first_event)
        self.assertIn("하늘 - 먼 바다", script["history"][0]["copy"]["text"])
        self.assertEqual(script["programme"]["language"], "ko")
        self.assertEqual(script["history"][0]["copy"]["recording"]["id"], self.track["id"])
        returned = await self.review(EDITOR, **ref, decision="revise",
                                   feedback=NOTE, suggestion=REVISION)
        self.assertEqual(returned["state"], "changes_requested")
        self.assertFalse(self.voice.calls)
        self.open_worker()
        history = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(history["history"][0]["feedback"], NOTE)
        self.assertEqual(history["history"][0]["suggestion"], REVISION)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=False, rejected=True)
        updated = await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertEqual(updated["revision"], 2)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        ref["revision"] = 2
        await self.call(EDITOR, "radio_scripts", grant=first_event, rejected=True)
        await self.call(EDITOR, "radio_script_review", grant=first_event, **ref, decision="approve", rejected=True)
        approved = await self.review("night-editor", **ref, decision="approve")
        self.assertEqual(self.voice.calls, [("host-a", REVISION)])
        self.assertEqual(approved["state"], "queued")
        self.assertEqual((approved["voice_status"], approved["track_status"]), ("playing", "queued"))
        self.assertEqual(self.air.public_on_air("main")["playing"]["text"], REVISION)
        self.assertEqual(self.store.next_queued()["track_id"], self.track["id"])
        self.assertEqual(self.store.next_queued()["id"], approved["track_segment_id"])
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertEqual(len(self.voice.calls), 1)
        self.now += 6
        await self.air.tick()
        result = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((await self.call("host-a", "radio_scripts", include_closed=True))["scripts"][0]["script_id"],
                         ref["script_id"])
        # A script that is named is the answer. The list options change nothing about it.
        self.assertEqual(await self.call(None, "radio_scripts", script_id=ref["script_id"], include_closed=True,
                                         before=ref["script_id"]), result)
        await self.call("host-b", "radio_scripts", script_id=ref["script_id"], include_closed=True, rejected=True)
        await self.call("host-a", "radio_scripts", script_id=ref["script_id"], channel="cinema",
                        include_closed=True, rejected=True)
        self.assertEqual([r["reviewer"] for r in result["history"]], ["night-editor", EDITOR])
        self.assertEqual([r["decision"] for r in result["history"]], ["approve", "revise"])
        self.assertEqual((result["voice_status"], result["track_status"]), ("finished", "playing"))
        signals = [r for r in self.store.due_signals(self.now) if r["kind"] in (
            SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED)]
        self.assertCountEqual([(r["binding"], r["kind"], json.loads(r["payload_json"])["revision"])
                              for r in signals], [
            ("script-host-a", SignalKind.SCRIPT_QUEUED, 2),
        ])

    async def test_grant_cannot_read_withdrawn_or_superseded_work_and_outbox_stops(self):
        ref = await self.draft()
        event = self.event(ref)
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertFalse(self.store.due_signals(self.now))
        await self.call(EDITOR, "radio_scripts", grant=event, rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, grant=event, decision="approve", rejected=True)
        fresh = await self.draft()
        event = self.event(fresh)
        await self.review(EDITOR, **fresh, decision="revise", feedback=NOTE)
        await self.call(EDITOR, "radio_scripts", grant=event, rejected=True)
        await self.call("host-a", "radio_control", command="stop", channel="main")
        self.assertFalse([s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_CHANGES])

    async def test_late_delivery_receipt_cannot_restore_a_withdrawn_review(self):
        ref = await self.draft()

        async def arrive(*args, **kwargs):
            self.air.scripts.cancel("host-a", ref["script_id"], ref["revision"])
            return "retained-before-withdrawal", False

        with patch("signal_delivery.deliver", side_effect=arrive):
            await pump_signals_once(self.store, self.root, 8935, "radio", now=self.now)
        current = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(current["delivery"]["status"], "withdrawn")
        self.assertEqual(current["state"], "cancelled")

    async def test_sending_a_batch_rechecks_cancellation_after_network_wait(self):
        first = await self.draft()
        other = await self.call("host-b", "radio_speak", text=REVISION, channel="cinema", consent=True)
        by_id = {r["id"]:json.loads(r["payload_json"])["script_id"] for r in self.store.due_signals(self.now)}
        sent = []
        async def deliver(_workspace, _port, _installation, _binding, signal_id, _kind, **_):
            sent.append(by_id[signal_id])
            if len(sent) == 1:
                victim = next(x for x in (first, other) if x["script_id"] != sent[0])
                self.air.scripts.cancel(None, victim["script_id"], 1)
            return "receipt", False
        with patch("signal_delivery.deliver", side_effect=deliver):
            await pump_signals_once(self.store, self.root, 8935, "radio", now=self.now)
        self.assertEqual(len(sent), 1)
        result = await self.call(None, "radio_scripts", script_id=sent[0])
        self.assertEqual(result["delivery"]["status"], "retained")
        self.assertEqual(result["state"], "in_review")

    async def test_delayed_script_notices_expire_before_the_next_air_tick(self):
        first = await self.draft()
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        other = await self.call("host-b", "radio_speak", text=REVISION, channel="cinema", consent=True)
        self.now += 86400
        with patch("signal_delivery.deliver", return_value=("late", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        send.assert_not_called()
        for ref in (first, other):
            result = await self.call(None, "radio_scripts", script_id=ref["script_id"])
            self.assertEqual(result["state"], "cancelled")
            self.assertEqual(result["delivery"]["status"], "withdrawn")

    async def test_live_return_can_outlast_another_channels_review_window(self):
        self.air.wired_outputs.update({"panel-guest-c", "return-guest-c"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        await self.call("host-a", "radio_speak", channel="main", text="Thoughts?", consent=True,
                        ask_guest="guest-c", delivery="ad_lib")
        self.now += 1
        ref = await self.call("host-b", "radio_speak", text=REVISION, channel="cinema", consent=True)
        sent = []

        async def send(_workspace, _port, _installation, binding, _signal_id, kind, **_):
            sent.append((binding, kind))
            if kind == SignalKind.PANEL_ASK:
                self.now = _kst_ts(18, 0)
            return "receipt", False

        with patch("signal_delivery.deliver", side_effect=send):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air, max_concurrency=1)
        self.assertIn(("return-guest-c", SignalKind.PANEL_ASK), sent)
        self.assertNotIn(("script_review", SignalKind.SCRIPT_REVIEW), sent)
        self.assertIsNone(self.event(ref))

    async def test_terminal_outbox_failure_and_duplicate_play_are_actionable(self):
        ref = await self.draft()
        signal, = self.store.due_signals(self.now)
        self.store.fail_signal(signal["id"], self.now, terminal="rejected_or_unconfigured")
        item, = (await self.call("host-a", "radio_scripts"))["scripts"]
        self.assertEqual(item["delivery"]["status"], "failed")
        self.assertEqual(item["delivery"]["reason"], "rejected_or_unconfigured")
        self.assertEqual(item["track_id"], self.track["id"])
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        await self.call("host-a", "radio_speak", delivery="ad_lib", **self.speech, rejected=True)
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])

    def request(self):
        return self.store.add_listener_request(listener_name="listener", query_text="바다",
                                               track_id=self.track["id"], now=self.now)["id"]

    async def test_editor_can_check_fallback_consent_on_the_current_song_without_granting_it(self):
        self.cfg.write_text(STATION.replace("[station]", '[station]\nstation_music = "on_failure"'))
        self.cfg_live.reload_strict()
        view = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertEqual(view["channel"]["station_music"], "on_failure")
        first = await self.draft()
        info = await self.call(EDITOR, "radio_scripts", grant=self.event(first))
        self.assertIs(info["allow_station_music"], False)
        self.assertNotIn("allow_station_music", info["history"][0]["copy"])
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        revision = await self.call("host-a", "radio_script_revise", **first, consent=True,
                                   text=REVISION, allow_station_music=True)
        info = await self.call(EDITOR, "radio_scripts", grant=self.event(revision))
        self.assertIs(info["allow_station_music"], True)
        await self.call("host-a", "radio_script_cancel", **{k: revision[k] for k in first})
        request = await self.draft(request_id=self.request())
        info = await self.call(EDITOR, "radio_scripts", grant=self.event(request))
        self.assertNotIn("allow_station_music", info)

    def fallback_choice(self, value="true", policy='"on_failure"'):
        self.cfg.write_text(STATION.replace(
            "[station]", f"[station]\nstation_music = {policy}\nrequire_station_music_choice = {value}", 1))
        self.cfg_live.reload_strict()

    def test_fallback_choice_is_opt_in_and_does_not_revise_existing_stations(self):
        original = self.cfg_live.station.revision
        self.fallback_choice("false", "true")
        self.assertEqual(self.cfg_live.station.revision, original)
        with self.assertRaisesRegex(ValueError, "require_station_music_choice"):
            self.fallback_choice("1")

    async def test_fallback_choice_precedes_review_and_reservation_on_both_intro_tools(self):
        self.fallback_choice()
        for discussion in (False, True):
            state = await self.call("host-a", "radio_status", channel="main", discussion=discussion)
            self.assertTrue(state["channel"]["require_station_music_choice"])
        for tool, args in (("radio_speak", self.speech),
                           ("radio_play", dict(track_id=self.track["id"], intro=REVISION, consent=True))):
            refused = await self.call("host-a", tool, **args, rejected=True)
            self.assertEqual(refused["code"], "station_music_choice_required")
        self.assertFalse((await self.call("host-a", "radio_scripts"))["scripts"])
        self.assertFalse(self.store.scheduled_tracks("main"))
        self.assertFalse(self.voice.calls)
        ref = await self.draft(allow_station_music=False)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertIs(detail["history"][0]["copy"]["allow_station_music"], False)
        queued = await self.review(EDITOR, **ref, decision="approve")
        self.assertFalse(self.store.allows_listener_music(queued["track_segment_id"]))

    async def test_fallback_choice_survives_wording_edits_but_reselect_needs_a_new_choice(self):
        self.fallback_choice()
        first = await self.draft(allow_station_music=True)
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        edit = await self.call("host-a", "radio_script_revise", **first, consent=True, text=REVISION)
        second = {key: edit[key] for key in first}
        await self.review(EDITOR, **second, decision="reselect", feedback="기다리는 쪽을 그린 곡이 어때요?")
        other = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                        artist="바람", title="등대", seconds=168)
        change = dict(**second, consent=True, replacement_track_id=other["id"],
                      text="바람의 등대를 들을게요.", break_note="등대에서 기다리는 사람 이야기입니다.")
        refused = await self.call("host-a", "radio_script_revise", **change, rejected=True)
        self.assertEqual(refused["code"], "station_music_choice_required")
        changed = await self.call("host-a", "radio_script_revise", **change, allow_station_music=False)
        third = {key: changed[key] for key in first}
        history = (await self.call(EDITOR, "radio_scripts", grant=self.event(third)))["history"]
        self.assertEqual([v["copy"]["allow_station_music"] for v in history], [False, True, True])
        queued = await self.review(EDITOR, **third, decision="approve")
        self.assertFalse(self.store.allows_listener_music(queued["track_segment_id"]))

    async def test_fallback_choice_never_required_for_a_request_or_spoken_copy(self):
        self.fallback_choice()
        solo = await self.draft(track_id=None, text="밤이 길어졌어요.")
        await self.call("host-a", "radio_script_cancel", **solo)
        request = self.request()
        await self.call("host-a", "radio_speak", **self.speech, request_id=request,
                        allow_station_music=True, rejected=True)
        ref = await self.draft(request_id=request)
        queued = await self.review(EDITOR, **ref, decision="approve")
        self.assertFalse(self.store.allows_listener_music(queued["track_segment_id"]))

    async def test_fallback_choice_leaves_existing_drafts_and_disabled_playback_alone(self):
        self.fallback_choice(policy="false")
        first = await self.draft()
        self.fallback_choice()
        approved = await self.review(EDITOR, **first, decision="approve")
        self.assertFalse(self.store.allows_listener_music(approved["track_segment_id"]))

    async def test_fallback_choice_only_allows_a_substitute_after_approval(self):
        self.fallback_choice()
        draft = await self.call("host-a", "radio_play", track_id=self.track["id"], intro=REVISION,
                                consent=True, allow_station_music=True)
        self.assertIsNone(self.store.current_segment())
        self.assertIsNone(self.store.next_queued())
        queued = await self.review(EDITOR, script_id=draft["script_id"], revision=draft["revision"],
                                   decision="approve")
        self.assertTrue(self.store.allows_listener_music(queued["track_segment_id"]))

    async def test_fallback_choice_keeps_an_ad_lib_outside_the_script_desk(self):
        self.fallback_choice()
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib")
        self.assertFalse((await self.call("host-a", "radio_scripts"))["scripts"])
        self.assertFalse(self.store.allows_listener_music(self.store.next_queued()["id"]))

    async def test_fallback_choice_preserves_review_of_an_ad_lib_callback_with_music(self):
        self.fallback_choice()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nreview_repeated_questions = true"))
        self.cfg_live.reload_strict()
        speech, original, _ = await self.aired_panel_pair()
        callback = {**speech, "track_id": self.track["id"]}
        result = await self.call("host-a", "radio_speak", **{**callback, "delivery": "scripted"}, rejected=True)
        self.assertEqual(result["code"], "station_music_choice_required")
        await self.call("host-a", "radio_speak", **callback, allow_station_music=True, rejected=True)
        draft = await self.call("host-a", "radio_speak", **callback)
        self.assertEqual(draft["repeat_of_ask_id"], original)
        self.assertEqual(await self.call("host-a", "radio_speak", **callback), draft)
        ref = {key: draft[key] for key in ("script_id", "revision")}
        queued = await self.review(EDITOR, **ref, decision="approve", feedback="한 대목을 더 묻습니다.")
        self.assertFalse(self.store.allows_listener_music(queued["track_segment_id"]))

    async def test_panel_song_intro_exposes_the_fallback_choice_without_making_it(self):
        self.fallback_choice()
        self.cfg.write_text(self.cfg.read_text().replace(
            'title = "All-Day Main"', 'title = "All-Day Main"\n  review_music_breaks = true'))
        self.cfg_live.reload_strict()
        await self.aired_panel_pair()
        request = self.request()
        cue = await self.panel_song_cue()
        self.assertIn("allow_station_music", cue["required"])
        call = dict(cue["suggested_call"])
        self.assertNotIn("allow_station_music", call)
        tool = call.pop("tool")
        item = await self.call("host-a", tool, **call, consent=True, request_id=request,
                               track_id=self.track["id"], text=REVISION, break_note="신청곡을 이어 듣습니다.")
        self.assertTrue(self.event(item))

    async def test_listener_fallback_can_first_choose_original_in_revision(self):
        self.fallback_choice("false")
        intro = "원래 연주를 들어 볼까요. 하늘의 먼 바다."
        first = await self.draft(text=intro)
        await self.review(EDITOR, **first, decision="revise", feedback="이 버전을 꼭 들을지 정해 주세요.")
        pick = dict(text=intro, consent=True, allow_station_music=False)
        edit = await self.call("host-a", "radio_script_revise", **first, **pick)
        second = {k: edit[k] for k in first}
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(second))
        self.assertIs(detail["history"][0]["copy"]["allow_station_music"], False)
        self.assertNotIn("allow_station_music", detail["history"][1]["copy"])
        await self.review(EDITOR, **second, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **second, **pick, rejected=True)
        revision = await self.call("host-a", "radio_script_revise", **second, consent=True, text=REVISION)
        approved = await self.review(EDITOR, **{k: revision[k] for k in first}, decision="approve")
        self.assertIs(self.store.listener_music_choice(approved["track_segment_id"]), False)

    async def test_listener_fallback_preserves_explicit_original_with_changed_words(self):
        self.fallback_choice("false")
        first = await self.draft()
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        edit = await self.call("host-a", "radio_script_revise", **first, consent=True,
                               text=REVISION, allow_station_music=False)
        approved = await self.review(EDITOR, **{k: edit[k] for k in first}, decision="approve")
        self.assertIs(self.store.listener_music_choice(approved["track_segment_id"]), False)

    async def test_listener_fallback_is_part_of_the_exact_reviewed_song(self):
        first = await self.draft(allow_station_music=True)
        info = await self.call(EDITOR, "radio_scripts", grant=self.event(first))
        self.assertTrue(info["history"][0]["copy"]["allow_station_music"])
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        changed = await self.call("host-a", "radio_script_revise", **first, consent=True,
                                  text=REVISION, allow_station_music=False)
        ref = {k: changed[k] for k in first}
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.assertFalse(self.store.allows_listener_music(approved["track_segment_id"]))

    async def test_listener_fallback_retains_approval_when_only_words_change(self):
        first = await self.draft(allow_station_music=True)
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        changed = await self.call("host-a", "radio_script_revise", **first, consent=True, text=REVISION)
        approved = await self.review(EDITOR, **{k: changed[k] for k in first}, decision="approve")
        self.assertTrue(self.store.allows_listener_music(approved["track_segment_id"]))
        self.assertFalse(self.store.allows_listener_music(approved["voice_segment_id"]))

    async def test_listener_fallback_protects_unmarked_comparisons_by_default(self):
        ref = await self.draft()
        queued = await self.review(EDITOR, **ref, decision="approve")
        self.assertFalse(self.store.allows_listener_music(queued["track_segment_id"]))

    async def test_reselect_can_offer_listener_music_again_for_the_new_recording(self):
        first = await self.draft()
        await self.review(EDITOR, **first, decision="reselect", feedback="등대가 나오는 노래로 이을까요?")
        other = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                        artist="바람", title="등대", seconds=168)
        changed = await self.call("host-a", "radio_script_revise", **first, consent=True,
                                  replacement_track_id=other["id"], text="바람의 등대를 듣겠습니다.",
                                  break_note="불빛을 기다리는 사람의 이야기입니다.", allow_station_music=True)
        ref = {key: changed[key] for key in first}
        self.assertIsNone(self.store.next_queued())
        approved = await self.review(EDITOR, **ref, decision="approve")
        segment = self.store.get_segment(approved["track_segment_id"])
        self.assertEqual(segment["track_id"], other["id"])
        self.assertTrue(self.store.allows_listener_music(segment["id"]))

    async def test_listener_fallback_requires_review_and_refuses_listener_requests(self):
        base = dict(self.speech, allow_station_music=True)
        for changes in ({"request_id": self.request()}, {"delivery": "ad_lib"},
                        {"allow_station_music": "true"}):
            await self.call("host-a", "radio_speak", rejected=True, **{**base, **changes})
        await self.call("host-a", "radio_play", track_id=self.track["id"], allow_station_music=True,
                        channel="main", rejected=True)
        await self.call("host-a", "radio_speak", channel="main", consent=True, text=REVISION,
                        allow_station_music=True, rejected=True)
        self.assertIsNone(self.store.next_queued("main"))
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM radio_scripts").fetchone()[0], 0)

    async def test_listener_fallback_cannot_be_granted_by_revising_a_request(self):
        ref = await self.draft(request_id=self.request())
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION,
                        allow_station_music=True, rejected=True)
        changed = await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION)
        queued = await self.review(EDITOR, **{k: changed[k] for k in ref}, decision="approve")
        self.assertFalse(self.store.allows_listener_music(queued["track_segment_id"]))

    def next_song_policy(self, *, daily=False):
        setting = "one_song_ahead = true"
        if daily:
            setting += "\none_play_per_day = true"
        self.cfg.write_text(STATION.replace("[station]", "[station]\n" + setting, 1))
        self.cfg_live.reload_strict()
        return self.store.upsert_track(track_id="KJIHGFEDCBA", source=TrackSource.YOUTUBE,
                                       artist="구름", title="아침", seconds=125)["id"]

    async def test_one_song_ahead_separates_a_presenter_pick_from_an_old_unmatched_request(self):
        self.next_song_policy()
        self.cfg.write_text(self.cfg.read_text().replace('[participants]', '[participants]\nnewsroom = ["copy-editor"]'))
        self.cfg_live.reload_strict()
        await self.air.tick()
        ch = self.cfg_live.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.cfg_live.station.tz())
        request = self.store.add_listener_request(
            channel="main", listener_name="Private name", query_text="Unmatched text", now=start - 1,
        )
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        ref["revision"] += 1
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertTrue(review["next_for_review"])
        self.assertEqual(review["revision"], 2)
        self.assertEqual(review["song_reservation"], "presenter_pick")
        history = await self.call("host-a", "radio_scripts", script_id=ref["script_id"], before_revision=2)
        self.assertNotIn("song_reservation", history)
        for who in ("host-a", EDITOR):
            channel = (await self.call(who, "radio_status", channel="main", discussion=True))["channel"]
            self.assertEqual(channel["pending_request_count"], 1)
            self.assertEqual(channel["next_break"]["state"], "at_mic")
            self.assertTrue(channel["next_break"]["song_reserved"])
            self.assertFalse(channel["next_break"]["request_holds_fill"])
            for private in (request["id"], request["listener_name"], request["query_text"]):
                self.assertNotIn(private, json.dumps([channel, review]))
        item = await self.review(EDITOR, **ref, decision="approve")
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], item["track_segment_id"])
        self.assertEqual(self.store.get_listener_request(request["id"]), request)
        archived = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertNotIn("song_reservation", archived)

    async def test_one_song_ahead_holds_the_request_through_rewrite_and_releases_on_air(self):
        second = self.next_song_policy(daily=True)
        rid = self.request()
        ref = await self.draft(request_id=rid)
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(review["song_reservation"], "listener_request")
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_speak", **{**self.speech, "track_id": second}, rejected=True)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertFalse(self.voice.calls)
        ref["revision"] += 1
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.current_segment()["id"], item["voice_segment_id"])
        self.open_worker()
        await self.call("host-a", "radio_play", channel="main", track_id=second,
                        intro="A second song.", consent=True, delivery="ad_lib", rejected=True)
        self.assertEqual([q["id"] for q in self.store.queued_segments()], [item["track_segment_id"]])
        status = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertTrue(status["next_break"]["song_reserved"])
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")
        self.assertEqual(self.store.current_segment()["id"], item["track_segment_id"])
        status = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertFalse(status["next_break"]["song_reserved"])
        await self.draft(track_id=second)

    async def test_one_song_ahead_stops_approval_chains_without_blocking_speech_or_another_channel(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        ref = await self.draft()
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(item["voice_status"], "queued")
        await self.call("host-a", "radio_speak", **{**self.speech, "track_id": second}, rejected=True)
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        self.assertEqual([q["id"] for q in self.store.queued_segments()],
                         [item["voice_segment_id"], item["track_segment_id"]])
        await self.call("host-b", "radio_play", channel="cinema", track_id=second)
        await self.draft(track_id=None, text="Would you move to a smaller table?", ask_guest="guest-c")
        self.assertEqual(self.store.current_segment("cinema")["track_id"], second)
        self.assertEqual(self.store.current_segment("main")["track_id"], second)

    async def test_one_song_ahead_leaves_a_later_request_pending_and_allows_cancellation(self):
        second = self.next_song_policy()
        ref = await self.draft(track_id=second)
        rid = self.request()
        result = await self.call("host-a", "radio_speak", **self.speech, request_id=rid, rejected=True)
        self.assertEqual(result["code"], "next_song_reserved")
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.draft(request_id=rid)

    async def test_one_song_ahead_serializes_two_picks_and_counts_direct_playback(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])

        async def pick(tid):
            return await self.air.play_track(actor="host-a", channel="main", track_id=tid)

        outcomes = await asyncio.gather(pick(second), pick(self.track["id"]), return_exceptions=True)
        self.assertEqual(sum(isinstance(result, ValueError) for result in outcomes), 1, outcomes)
        self.assertEqual(len(self.store.queued_segments()), 1)
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        await self.draft()

    async def test_one_song_ahead_preserves_existing_reservations_and_default(self):
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        for _ in range(2):
            await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        queued = [s["id"] for s in self.store.queued_segments()]
        self.assertEqual(len(queued), 2)
        second = self.next_song_policy()
        await self.air.tick()
        self.assertEqual([s["id"] for s in self.store.queued_segments()], queued)
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        self.assertEqual(len(self.store.queued_segments()), 3)

    async def test_one_song_ahead_rechecks_during_synthesis_and_cleans_up_unaired_copy(self):
        second = self.next_song_policy()
        self.voice.on_before_finish = lambda: self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, speaker="host-a", duration=125, track_id=second,
            programme_key=self.air._programme_key(self.cfg_live.station.channel("main"), self.now), now=self.now)
        rid = self.request()
        result = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib",
                                 request_id=rid, rejected=True)
        self.assertEqual(result["code"], "next_song_reserved")
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertEqual([s["track_id"] for s in self.store.queued_segments()], [second])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")

    async def test_one_song_ahead_releases_on_actual_withdrawal_at_handover(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_speak", delivery="ad_lib", consent=True, text="Welcome")
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        self.cfg.write_text(self.cfg.read_text().replace("All-Day Main", "Late edition"))
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        await self.air.tick()
        await self.draft(track_id=second)

    async def test_one_song_ahead_keeps_an_approval_while_language_changes_and_returns(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        ref = await self.draft()
        item = await self.review(EDITOR, **ref, decision="approve")
        original = self.cfg.read_text()
        language = self.cfg_live.station.language
        self.cfg.write_text(original.replace('language = "ko"', 'language = "en"', 1))
        self.cfg_live.reload_strict()
        self.assertNotEqual(language, self.cfg_live.station.language)
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        self.cfg.write_text(original)
        self.cfg_live.reload_strict()
        await self.air.tick()
        self.assertEqual([s["id"] for s in self.store.queued_segments()],
                         [item["voice_segment_id"], item["track_segment_id"]])

    async def test_one_song_ahead_waits_for_withdrawal_during_a_temporary_catalog_change(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        ref = await self.draft()
        for title in ("먼 바다 (Live)", "먼 바다"):
            self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                    artist="하늘", title=title, seconds=181)
            result = await self.call("host-a", "radio_speak", **{**self.speech, "track_id": second},
                                     rejected=True)
            self.assertEqual(result["code"], "next_song_reserved")
        await self.air.tick()
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual([s["id"] for s in self.store.queued_segments()],
                         [item["voice_segment_id"], item["track_segment_id"]])

    async def test_one_song_ahead_rejects_non_boolean_and_does_not_suppress_rehearsal(self):
        second = self.next_song_policy()
        await self.draft()
        self.store.set_mode(PlaybackMode.REHEARSAL)
        trial = await self.call("host-a", "radio_play", channel="main", track_id=second)
        self.assertTrue(trial["rehearsal"])
        self.assertFalse(self.store.queued_segments())
        self.cfg.write_text(STATION.replace("[station]", "[station]\none_song_ahead = 1", 1))
        with self.assertRaises(ValueError):
            self.cfg_live.reload_strict()

    async def test_mix_prefers_an_accessible_take_before_cutting_the_first_page(self):
        self.worker.search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        for index in range(5):
            manual = self.store.upsert_track(
                track_id="spotify:track:" + str(index) * 22, source=TrackSource.SPOTIFY,
                artist="하늘", title="먼 바다", seconds=181,
            )

        async def first(query="하늘", source="all"):
            page = await self.call("host-a", "radio_search", channel="main", source=source,
                                   query=query, limit=1)
            return page["tracks"][0]

        self.assertEqual((await first())["source"], "spotify")
        self.cfg.write_text(STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1))
        self.cfg_live.reload_strict()
        for query in ("하늘", "하늘 - 먼 바다"):
            self.assertEqual((await first(query))["id"], self.track["id"])
        self.assertEqual((await first(source="spotify"))["source"], "spotify")
        self.assertEqual((await first(source="catalog"))["source"], "spotify")
        self.assertEqual((await first(manual["id"]))["id"], manual["id"])
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertTrue(status["channel"]["prefer_auto_sources"])
        self.assertEqual(status["channel"]["suggested_tracks"][0]["id"], self.track["id"])
        self.assertFalse(self.store.queued_segments())

    async def test_auto_preference_reopens_shortlist_when_a_new_recording_becomes_available(self):
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        cfg = STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                artist="소나기", title="새벽", seconds=181, now=self.now)
        # A partial-label search normally keeps only twice the requested limit.
        for i in range(6):
            self.store.upsert_track(track_id="spotify:track:" + str(i) * 22, source=TrackSource.SPOTIFY,
                                    artist="소나기", title="새벽", seconds=181, now=self.now + i + 1)

        async def first_page(limit):
            page = await self.call("host-a", "radio_search", channel="main", query="소나기", limit=limit)
            return {t["id"]: t["auto_sources"] for t in page["tracks"]}

        self.cfg.write_text(cfg)

        async def grant(*args, **kwargs):
            self.cfg.write_text(cfg + '\n[[recordings]]\ntracks = ["apple:123456", "ABCDEFGHIJK"]\n')
            return Videos([])

        with self.subTest("grant while waiting"), patch.object(
            self.worker.search, "_fetch_youtube_candidates", side_effect=grant,
        ):
            self.assertEqual(await first_page(1), {"apple:123456": ["youtube"]})

        self.cfg.write_text(cfg + '\n[[recordings]]\ntracks = ["apple:123456", "liveTake001"]\n')
        batch = [{"id": "liveTake001", "artist": "소나기", "title": "새벽", "channel": "음반사", "seconds": 181}]
        with self.subTest("grant on save"), patch.object(
            self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch),
        ):
            self.assertEqual(await first_page(2), {"liveTake001": ["youtube"], "apple:123456": ["youtube"]})

    async def test_automatic_file_restored_during_offline_sort_reopens_the_cutoff(self):
        search = self.worker.search = TrackSearcher(self.store, music_dir=self.root,
                                                    allow_youtube=False, allow_live_network=False)
        path = self.root / "restored.mp3"
        tid = "local:" + "a" * 64
        pin = hashlib.sha256(b"original").hexdigest()
        self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(path),
                                artist="하늘", title="원본", seconds=181)
        self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                artist="소나기", title="새벽", seconds=181, now=self.now)
        for i in range(2):
            self.store.upsert_track(track_id="spotify:track:" + str(i) * 22, source=TrackSource.SPOTIFY,
                                    artist="소나기", title="새벽", seconds=181, now=self.now + i + 1)
        cfg = STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        self.cfg.write_text(cfg + f'\n[[recordings]]\ntracks = ["apple:123456", "{tid}"]\n'
                            f'[recordings.local_sha256]\n"{tid}" = "{pin}"\n')
        catalog = search._mixed_catalog

        async def restore(*args, **kw):
            rows = await catalog(*args, **kw)
            if not path.exists():
                path.write_bytes(b"original")
                path.chmod(0o600)
            return rows

        with patch.object(search, "_mixed_catalog", side_effect=restore):
            page = await self.call("host-a", "radio_search", channel="main", query="소나기", limit=1)
        self.assertEqual([(t["id"], t["auto_sources"]) for t in page["tracks"]], [("apple:123456", ["local"])])

        # Restoring a direct match also matters when ranking by source is off.
        linked = self.cfg.read_text()
        for mode in ("true", "false"):
            with self.subTest(prefer_auto_sources=mode):
                self.cfg.write_text(linked.replace("prefer_auto_sources = true", f"prefer_auto_sources = {mode}"))
                path.unlink()
                with patch.object(search, "_mixed_catalog", side_effect=restore):
                    page = await self.call("host-a", "radio_search", channel="main", query="하늘 - 원본", limit=1)
                self.assertEqual([(t["id"], t["auto_sources"]) for t in page["tracks"]], [(tid, ["local"])])

    async def test_disabling_auto_preference_releases_the_prior_tie_breaker(self):
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        ids = ["spotify:track:" + str(i) * 22 for i in range(2)]
        for i, tid in enumerate(ids):
            self.store.upsert_track(track_id=tid, source=TrackSource.SPOTIFY,
                                    artist="소나기", title="새벽", seconds=181, now=self.now + i + 1)
        config = STATION + f'\n[[recordings]]\ntracks = ["{ids[0]}", "ABCDEFGHIJK"]\n'
        self.cfg.write_text(config.replace("[station]", "[station]\nprefer_auto_sources = true", 1))

        async def disable(*args, **kwargs):
            self.cfg.write_text(config)
            return Videos([])

        with patch.object(self.worker.search, "_fetch_youtube_candidates", side_effect=disable):
            page = await self.call("host-a", "radio_search", channel="main", query="소나기", limit=1)
            self.assertEqual(page["tracks"][0]["id"], ids[1])

        self.cfg.write_text(config.replace("[station]", "[station]\nprefer_auto_sources = true", 1))
        self.worker.search.allow_youtube = False
        catalog = self.worker.search._mixed_catalog

        async def disable_during_sort(*args, **kw):
            rows = await catalog(*args, **kw)
            self.cfg.write_text(config)
            return rows

        with patch.object(self.worker.search, "_mixed_catalog", side_effect=disable_during_sort):
            page = await self.call("host-a", "radio_search", channel="main", query="소나기", limit=1)
            self.assertEqual(page["tracks"][0]["id"], ids[1])

    async def test_unavailable_embed_does_not_win_mixed_search_or_replace_an_explicit_request(self):
        self.worker.search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=181, now=self.now - 1)
        enabled = STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        excluded = enabled.replace(
            "[station]", '[station]\nunavailable_youtube_embeds = ["ABCDEFGHIJK"]', 1,
        )
        self.cfg.write_text(excluded)
        self.cfg_live.reload_strict()
        page = await self.call("host-a", "radio_search", query="하늘", channel="main", limit=1)
        self.assertEqual([(t["id"], t["auto_sources"]) for t in page["tracks"]], [("ZYXWVUTSRQP", ["youtube"])])
        rid = self.request()
        ref = await self.draft(request_id=rid)
        grant = self.event(ref)
        item, = (await self.call("host-a", "radio_requests", channel="main"))["requests"]
        self.assertEqual((item["track"]["id"], item["track"]["auto_sources"]), (self.track["id"], []))
        detail = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual((detail["track_id"], detail["auto_sources"]), (self.track["id"], []))
        self.cfg.write_text(excluded.replace("ABCDEFGHIJK", "invalid"))
        detail = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertTrue(self.cfg_live.last_error)
        self.assertEqual((detail["track_id"], detail["auto_sources"]), (self.track["id"], []))
        self.cfg.write_text(enabled)
        self.cfg_live.reload_strict()
        detail = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual((detail["track_id"], detail["auto_sources"]), (self.track["id"], ["youtube"]))

    async def test_auto_preference_rechecks_approved_sources_after_live_discovery(self):
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        cfg = STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        self.cfg.write_text(cfg + '\n[[recordings]]\ntracks = ["apple:123456", "ABCDEFGHIJK"]\n')
        self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                artist="소나기", title="새벽", seconds=181)

        async def discover(*args, **kwargs):
            self.cfg.write_text(cfg)
            return Videos([{"id": tid, "artist": "소나기", "title": "새벽", "channel": "음반사", "seconds": 185}
                           for tid in ("liveTake001", "liveTake002")])

        with patch.object(self.worker.search, "_fetch_youtube_candidates", side_effect=discover):
            result = await self.call("host-a", "radio_search", channel="main", query="소나기 - 새벽", limit=1)
        chosen, = result["tracks"]
        self.assertEqual((chosen["id"], chosen["auto_sources"]), ("liveTake001", ["youtube"]))
        self.assertIsNone(self.store.get_track("liveTake002"))

    async def test_automatic_file_refreshes_upload_pinned_during_last_file_check(self):
        import search

        self.worker.search = TrackSearcher(self.store, music_dir=self.root, yt_dlp="yt-dlp", allow_live_network=False)
        self.cfg.write_text(STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1))
        self.store.upsert_track(track_id="liveTake001", source=TrackSource.YOUTUBE,
                                artist="소나기", title="새벽 (Live)", seconds=185)
        path = self.root / "demo.mp3"
        path.write_bytes(b"demo")
        path.chmod(0o600)
        self.store.upsert_track(track_id="local:" + "a" * 64, source=TrackSource.LOCAL, local_path=str(path),
                                artist="소나기", title="새벽 (Demo)", seconds=181)
        batch = [{"id": tid, "artist": "소나기", "title": "새벽", "channel": "음반사", "seconds": 181}
                 for tid in ("liveTake001", "liveTake002")]
        check = search._audio_available

        async def pin(*args):
            ok = await check(*args)
            if discover.await_count and not self.store.queued_segments("cinema"):
                self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK, track_id="liveTake001",
                                           duration=185, now=self.now)
            return ok

        with patch.object(self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch)) as discover, \
                patch.object(search, "_audio_available", side_effect=pin):
            page = await self.call("host-a", "radio_search", channel="main", query="소나기 - 새벽", limit=1)
        self.assertTrue(self.store.queued_segments("cinema"))
        self.assertEqual([t["id"] for t in page["tracks"]], ["liveTake002"])
        self.assertEqual(self.store.get_track("liveTake001")["title"], "새벽 (Live)")

    async def test_auto_preference_accounts_for_an_upload_changing_length_on_this_page(self):
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        cfg = STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        self.cfg.write_text(cfg + '\n[[recordings]]\ntracks = ["apple:123456", "ABCDEFGHIJK"]\n')
        self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                artist="소나기", title="새벽", seconds=181)
        batch = [{"id": tid, "artist": "소나기", "title": "새벽", "channel": "음반사", "seconds": 185}
                 for tid in ("ABCDEFGHIJK", "liveTake002", "liveTake003")]
        with patch.object(self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch)):
            result = await self.call("host-a", "radio_search", channel="main", query="소나기 - 새벽", limit=2)
        self.assertEqual([(t["id"], t["auto_sources"]) for t in result["tracks"]],
                         [("ABCDEFGHIJK", ["youtube"]), ("liveTake002", ["youtube"])])
        self.assertIsNone(self.store.get_track("liveTake003"))

    async def test_auto_preference_uses_only_uploads_returned_on_the_page(self):
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        cfg = STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                artist="소나기", title="새벽", seconds=181)
        self.store.upsert_track(track_id="spotify:track:" + "C" * 22, source=TrackSource.SPOTIFY,
                                artist="소나기", title="새벽", seconds=181)

        async def search_page(tid, title, seconds, limit):
            self.cfg.write_text(cfg + f'\n[[recordings]]\ntracks = ["apple:123456", "{tid}"]\n')
            batch = [{"id": tid, "artist": "소나기", "title": title, "channel": "음반사", "seconds": seconds}]
            with patch.object(self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch)):
                result = await self.call("host-a", "radio_search", channel="main", query="소나기 - 새벽",
                                         limit=limit)
            return {t["id"]: t["auto_sources"] for t in result["tracks"]}

        # The partial match will not be stored, so the existing grant still stands.
        self.assertEqual(await search_page("ABCDEFGHIJK", "새벽 (Live)", 185, 1),
                         {"apple:123456": ["youtube"]})
        self.assertEqual(self.store.get_track("ABCDEFGHIJK")["seconds"], 181)
        # The returned upload creates a new grant. Reconsider the entire catalog page.
        self.assertEqual(await search_page("liveTake001", "새벽", 181, 2),
                         {"apple:123456": ["youtube"], "liveTake001": ["youtube"]})

    async def test_auto_preference_respects_label_rotation_and_verified_equivalents(self):
        self.worker.search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.daily_rotation()
        cfg = self.cfg.read_text().replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        self.cfg.write_text(cfg)
        self.cfg_live.reload_strict()
        exact = self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                        artist="하늘", title="먼 바다 (Live)", seconds=200)

        async def first(query):
            page = await self.call("host-a", "radio_search", channel="main", query=query, limit=1)
            return page["tracks"][0]

        self.assertEqual((await first("하늘 - 먼 바다 (Live)"))["id"], exact["id"])
        await self.draft()
        self.assertEqual((await first("하늘"))["id"], exact["id"])
        self.store.upsert_track(track_id="anotherTake", source=TrackSource.YOUTUBE,
                                artist="공연장", title="라이브 실황", seconds=200)
        self.store.upsert_track(track_id="spotify:track:" + "B" * 22, source=TrackSource.SPOTIFY,
                                artist="하늘", title="파란 새", seconds=190)
        self.cfg.write_text(cfg + '\n[[recordings]]\ntracks = ["apple:123456", "anotherTake"]\n')
        chosen = await first("하늘")
        self.assertEqual((chosen["id"], chosen["auto_sources"]), (exact["id"], ["youtube"]))
        self.cfg.write_text(cfg.replace("prefer_auto_sources = true", "prefer_auto_sources = 1"))
        with self.assertRaisesRegex(ValueError, "prefer_auto_sources"):
            self.cfg_live.reload_strict()

    async def test_automatic_file_loss_demotes_a_service_recording_before_the_cutoff(self):
        await self._linked_shortlist(late=False)

    async def test_automatic_file_loss_immediately_after_discovery_reorders_the_page(self):
        await self._linked_shortlist(late=True)

    async def test_automatic_file_grant_withdrawal_keeps_files_but_reorders_the_page(self):
        await self._linked_shortlist(late=True, withdraw=True)

    async def _linked_shortlist(self, *, late, withdraw=False):
        search = self.worker.search = TrackSearcher(self.store, music_dir=self.root, allow_youtube=False,
                                                    allow_live_network=late)
        base = STATION.replace("[station]", "[station]\nprefer_auto_sources = true", 1)
        cfg = base
        self.store.upsert_track(track_id="ytRecord001", source=TrackSource.YOUTUBE,
                                artist="소나기", title="새벽", seconds=181, now=self.now)
        paths = []
        for i in (1, 2):
            path = self.root / f"take{i}.mp3"
            path.write_bytes(b"original")
            path.chmod(0o600)
            paths.append(path)
            tid, apple = "local:" + str(i) * 64, f"apple:12345{i}"
            self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(path),
                                    artist="하늘", title=f"원본{i}", seconds=181)
            self.store.upsert_track(track_id=apple, source=TrackSource.APPLE_MUSIC,
                                    artist="소나기", title=f"녹음{i}", seconds=181, now=self.now + i)
            pin = hashlib.sha256(path.read_bytes()).hexdigest()
            cfg += (f'\n[[recordings]]\ntracks = ["{apple}", "{tid}"]\n'
                    f'[recordings.local_sha256]\n"{tid}" = "{pin}"\n')
        self.cfg.write_text(base if late else cfg)
        catalog = search._mixed_catalog
        discovered = False
        changed = False

        def grant(*args):
            nonlocal discovered
            self.cfg.write_text(cfg)
            discovered = True
            return []

        async def disappear(*args, **kw):
            nonlocal changed
            rows = await catalog(*args, **kw)
            if not changed and (not late or discovered):
                if withdraw:
                    self.cfg.write_text(base)
                else:
                    for path in paths:
                        path.unlink()
                changed = True
            return rows

        with patch.object(search, "_mixed_catalog", side_effect=disappear), \
                patch.object(search, "_search_spotify_api_sync", side_effect=grant), \
                patch.object(search, "_discover_itunes_sync", return_value=[]):
            page = await self.call("host-a", "radio_search", channel="main", query="소나기", limit=1)
        self.assertTrue(changed)
        self.assertEqual([row["id"] for row in page["tracks"]], ["ytRecord001"])

    async def test_automatic_file_is_live_in_requests_and_review_without_rewriting_copy(self):
        self.worker.search = TrackSearcher(self.store, music_dir=self.root, allow_live_network=False)
        master = self.root / "take.mp3"
        master.write_bytes(b"the original recording")
        master.chmod(0o600)
        pin = hashlib.sha256(master.read_bytes()).hexdigest()
        tid = "local:" + "b" * 64
        self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(master),
                                artist="하늘", title="먼 바다", seconds=181)
        song = self.store.upsert_track(track_id="spotify:track:" + "A" * 22, source=TrackSource.SPOTIFY,
                                       artist="하늘", title="먼 바다", seconds=181)
        self.cfg.write_text(STATION + f'\n[[recordings]]\ntracks = ["{song["id"]}", "{tid}"]\n'
                            f'[recordings.local_sha256]\n"{tid}" = "{pin}"\n')
        rid = self.store.add_listener_request(listener_name="listener", query_text="바다",
                                              track_id=song["id"], now=self.now)["id"]
        ref = await self.draft(track_id=song["id"], request_id=rid)
        grant = self.event(ref)

        async def read(options):
            copy = await self.call(EDITOR, "radio_scripts", grant=grant)
            requests = await self.call("host-a", "radio_requests", channel="main")
            row, = requests["requests"]
            self.assertEqual((row["track"]["id"], row["track"]["auto_sources"]), (song["id"], options))
            self.assertEqual((copy["track_id"], copy["auto_sources"]), (song["id"], options))
            self.assertNotIn(str(master), json.dumps([copy, requests]))
            return copy["history"]

        history = await read(["local"])
        master.write_bytes(b"an unrelated recording")
        self.assertEqual(await read([]), history)
        master.unlink()
        self.assertEqual(await read([]), history)
        self.assertFalse(self.store.queued_segments())

    async def test_search_and_review_report_original_auto_sources_without_switching_a_request(self):
        self.worker.search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        song = self.store.upsert_track(track_id="spotify:track:" + "A" * 22, source=TrackSource.SPOTIFY,
                                       artist="하늘", title="먼 바다", seconds=181)
        apple = self.store.upsert_track(track_id="apple:112244", source=TrackSource.APPLE_MUSIC,
                                        artist="하늘", title="먼 바다", seconds=181)
        rid = self.store.add_listener_request(listener_name="listener", query_text="바다",
                                              track_id=song["id"], now=self.now)["id"]

        async def pick():
            results = await self.call("host-a", "radio_search", source="catalog", channel="main", query="바다")
            return {t["id"]: t["auto_sources"] for t in results["tracks"]}

        # A title, an exact duration and a separate station interval grant nothing.
        self.assertEqual(await pick(), {song["id"]: [], apple["id"]: [], self.track["id"]: ["youtube"]})
        ref = await self.draft(track_id=song["id"], request_id=rid)
        grant = self.event(ref)
        submitted = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(submitted["auto_sources"], [])
        self.assertNotIn("auto_sources", submitted["history"][0]["copy"]["recording"])
        self.cfg.write_text(STATION + f'\n[[recordings]]\ntracks = ["{song["id"]}", "ABCDEFGHIJK"]\n')
        self.assertEqual((await pick())[song["id"]], ["youtube"])
        requests = await self.call("host-a", "radio_requests", channel="main")
        request, = requests["requests"]
        self.assertEqual((request["track"]["id"], request["track"]["auto_sources"]), (song["id"], ["youtube"]))
        status = await self.call("host-a", "radio_status", channel="main")
        suggestions = {e["id"]: e["auto_sources"] for e in status["channel"]["suggested_tracks"]}
        self.assertEqual(suggestions, await pick())
        live = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(live["auto_sources"], ["youtube"])
        self.assertEqual(live["history"], submitted["history"])
        self.assertEqual(live["track_id"], song["id"])
        self.assertFalse(self.store.queued_segments())
        await self.review(EDITOR, decision="approve", **ref)
        approved = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(self.store.get_segment(approved["track_segment_id"])["track_id"], song["id"])

    async def test_unavailable_alternate_and_config_revocation_withdraw_the_auto_candidate(self):
        song = self.store.upsert_track(track_id="apple:123456", source=TrackSource.APPLE_MUSIC,
                                       artist="하늘", title="먼 바다", seconds=180)
        ref = await self.draft(track_id=song["id"])
        grant = self.event(ref)
        async def review_sources():
            return (await self.call(EDITOR, "radio_scripts", grant=grant))["auto_sources"]

        # One absent catalog entry and one take a second longer than the single.
        self.cfg.write_text(STATION + '\n[[recordings]]\ntracks = ["apple:123456", "ABCDEFGHIJK", "otherTake01"]\n')
        self.assertEqual(await review_sources(), [])
        self.store.upsert_track(track_id="otherTake01", source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=180)
        self.assertEqual(await review_sources(), ["youtube"])
        self.cfg.write_text(STATION)
        self.assertEqual(await review_sources(), [])
        self.assertEqual(self.store.get_track(song["id"])["seconds"], 180)

    async def test_search_rechecks_roster_and_original_channel_after_provider_wait(self):
        for config, code in [
            (STATION.replace("host-a", "host-x"), "unauthorized_participant"),
            (STATION.replace('id = "cinema"', 'id = "cinema"\nenabled = false'), "channel_disabled"),
        ]:
            with self.subTest(reason=code):
                self.cfg.write_text(STATION)
                async def search(*args, **kwargs):
                    self.cfg.write_text(config)
                    return [self.track]

                with patch.object(self.worker.search, "search", side_effect=search):
                    result = await self.call("host-a", "radio_search", channel="cinema", query="바다", rejected=True)
                self.assertEqual(result["code"], code)
                self.assertNotIn("tracks", result)

    async def test_upload_rotation_checks_airtime_credits_before_the_first_page(self):
        self.daily_rotation()
        original = self.store.upsert_track(
            track_id="spotify:track:" + "A" * 22, source=TrackSource.SPOTIFY,
            artist="North Quartet", title="Last Train", seconds=184,
        )
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", channel="main", track_id=original["id"])
        self.now = _kst_ts(16, 15)
        await self.air.tick()
        self.store.upsert_track(track_id=original["id"], source=TrackSource.SPOTIFY,
                                artist="New credits", title="New name", seconds=184)
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        batch = [
            {"id": "ytArtist001", "artist": "NORTH QUARTET", "title": "Last Train",
             "channel": "North Quartet - Topic", "seconds": 184},
            {"id": "ytLabel0001", "artist": "North Quartet", "title": "Last Train (Other)",
             "channel": "The Label", "seconds": 187},
        ]
        with patch.object(self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch)):
            async def first():
                songs = await self.call("host-a", "radio_search", channel="main",
                                        query="North Quartet - Last Train", limit=1)
                return songs["tracks"][0]
            self.assertEqual((await first())["id"], "ytLabel0001")
            self.assertIsNone(self.store.get_track("ytArtist001"))
            self.now = _kst_ts(0) + 86400
            self.assertEqual((await first())["id"], "ytArtist001")

    async def test_upload_rotation_checks_a_reserved_song_before_storing_another_version(self):
        self.daily_rotation()
        ref = await self.draft()
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        batch = [{"id": "ytArtist001", "artist": "하늘", "title": "먼 바다",
                  "channel": "하늘 - Topic", "seconds": 184},
                 {"id": "ytLabel0001", "artist": "하늘", "title": "먼 바다 (Live)",
                  "channel": "Label", "seconds": 195}]
        with patch.object(self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch)):
            rows = await self.call("host-a", "radio_search", channel="main", query="하늘 - 먼 바다", limit=1)
            self.assertEqual([t["id"] for t in rows["tracks"]], ["ytLabel0001"])
            self.assertIsNone(self.store.get_track("ytArtist001"))
            await self.call("host-a", "radio_script_cancel", **ref)
            all_rows = await self.call("host-a", "radio_search", channel="main", query="하늘 - 먼 바다", limit=4)
            self.assertTrue(all(not t["recently_played"] for t in all_rows["tracks"]))

    async def test_upload_rotation_ranks_a_corrected_title_against_only_current_credits(self):
        self.daily_rotation()
        original = self.store.upsert_track(track_id="spotify:track:" + "A" * 22, source=TrackSource.SPOTIFY,
                                           artist="North Quartet", title="Last Train", seconds=184)
        self.store.upsert_track(track_id="ytArtist001", source=TrackSource.YOUTUBE,
                                artist="North Quartet", title="Last Train", seconds=184)
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", channel="main", track_id=original["id"])
        self.now = _kst_ts(16, 15)
        await self.air.tick()
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        batch = [{"id": "ytArtist001", "artist": "North Quartet", "title": "Last Train (Live)",
                  "channel": "North Quartet - Topic", "seconds": 223},
                 {"id": "ytLabel0001", "artist": "North Quartet", "title": "Last Train (Other)",
                  "channel": "Label", "seconds": 214}]
        with patch.object(self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch)):
            rows = await self.call("host-a", "radio_search", channel="main",
                                   query="North Quartet - Last Train (Live)", limit=1)
        self.assertEqual([t["id"] for t in rows["tracks"]], ["ytArtist001"])
        self.assertFalse(rows["tracks"][0]["recently_played"])
        self.assertIsNone(self.store.get_track("ytLabel0001"))
        await self.call("host-a", "radio_play", channel="main", track_id="ytArtist001")
        self.assertTrue(self.air.scripts.played_recently("main", "ytArtist001", self.now + 1))

    async def test_upload_rotation_can_be_enabled_while_a_provider_is_answering(self):
        await self.draft()
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)

        async def fetch(*args, **kwargs):
            self.daily_rotation()
            return Videos([{"id": "ytArtist001", "artist": "하늘", "title": "먼 바다",
                            "channel": "하늘 - Topic", "seconds": 184}])

        with patch.object(self.worker.search, "_fetch_youtube_candidates", side_effect=fetch):
            rows = await self.call("host-a", "radio_search", channel="main",
                                   query="하늘 - 먼 바다 (Official)", limit=2)
        self.assertTrue(any(t["id"] == "ytArtist001" and t["recently_played"] for t in rows["tracks"]))

    async def test_upload_rotation_keeps_a_direct_play_and_a_declared_release_through_renaming(self):
        self.daily_rotation()
        self.cfg.write_text(self.cfg.read_text() + '\n[[recordings]]\ntracks = ["ABCDEFGHIJK", "ytAlias0001"]\n')
        self.cfg_live.reload_strict()
        self.store.upsert_track(track_id="ytAlias0001", source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=181)
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        updates = {tid: {"artist": "Band", "title": "Live", "seconds": 222}
                   for tid in (self.track["id"], "ytAlias0001")}
        used = self.air.scripts.reserved_tracks("main", self.now, previews=updates)
        self.assertTrue(set(updates).issubset(used))
        self.assertEqual(self.store.get_track("ytAlias0001")["title"], "먼 바다")

    async def test_upload_rotation_rechecks_the_selected_page_after_a_shared_credit_changes(self):
        self.daily_rotation()
        self.now = _kst_ts(1)
        played = "ytArtist001"
        self.store.upsert_track(track_id=played, source=TrackSource.YOUTUBE,
                                artist="North Quartet", title="Last Train", seconds=184)
        await self.call("host-a", "radio_play", channel="main", track_id=played)
        self.now = _kst_ts(16, 15)
        await self.air.tick()
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        batch = [{"id": played, "artist": "North Quartet", "title": "Last Train (Live)",
                  "channel": "North Quartet - Topic", "seconds": 223},
                 {"id": "ytLabel0001", "artist": "North Quartet", "title": "Last Train (Live)",
                  "channel": "Label", "seconds": 214}]
        with patch.object(self.worker.search, "_fetch_youtube_candidates", return_value=Videos(batch)):
            rows = await self.call("host-a", "radio_search", channel="main",
                                   query="North Quartet - Last Train (Live)", limit=2)
        self.assertEqual([(r["id"], r["recently_played"]) for r in rows["tracks"]],
                         [(played, True), ("ytLabel0001", True)])
        await self.call("host-a", "radio_play", channel="main", track_id="ytLabel0001", rejected=True)

    async def test_unselected_upload_cannot_cancel_another_channels_script(self):
        ref = await self.draft()
        first = self.event(ref)
        self.worker.search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        batch = [
            {"id": "ytLabel0001", "title": "아침", "channel": "하늘 - Topic", "duration": 184},
            {"id": self.track["id"], "title": "먼 바다", "channel": "하늘 - Topic", "duration": 182},
        ]
        with patch("search.asyncio.create_subprocess_exec") as spawn, \
                patch.object(self.worker.search, "_credits", return_value=[("하늘", "아침"), ("하늘", "먼 바다")]):
            spawn.return_value.returncode = 0
            spawn.return_value.communicate.return_value = ("\n".join(map(json.dumps, batch)).encode(), b"")
            songs = await self.call("host-b", "radio_search", query="하늘 - 아침", channel="cinema", limit=1)
        self.assertEqual([song["id"] for song in songs["tracks"]], ["ytLabel0001"])
        await self.air.tick()
        self.assertEqual(self.store.get_track(self.track["id"])["seconds"], 181)
        self.assertEqual(self.air.scripts._get(ref["script_id"])["state"], "in_review")
        self.assertEqual(self.event(ref), first)

    async def test_provider_return_respects_a_changed_queue_revision(self):
        revision = self.air.queue_revision("host-a", "main", self.now)
        async def changed(*args, **kwargs):
            self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, track_id=self.track["id"],
                                       duration=181, now=self.now)
            return [self.track]
        with patch.object(self.worker.search, "search", side_effect=changed):
            result = await self.call("host-a", "radio_search", channel="main", query="바다",
                                     queue_revision=revision, rejected=True)
        self.assertEqual(result["code"], "queue_changed")

    async def test_replacing_same_size_recording_declaration_revokes_previous_sources(self):
        self.store.upsert_track(track_id="apple:112244", source=TrackSource.APPLE_MUSIC,
                                artist="하늘", title="먼 바다", seconds=181)
        declaration = STATION + '\n[[recordings]]\ntracks = ["apple:112244", "ABCDEFGHIJK"]\n'
        self.cfg.write_text(declaration)
        async def sources():
            result = await self.call("host-a", "radio_search", query="apple:112244", channel="main")
            return result["tracks"][0]["auto_sources"]

        self.assertEqual(await sources(), ["youtube"])
        prev = self.cfg.stat()
        other = self.root / "next.toml"
        other.write_text(declaration.replace("ABCDEFGHIJK", "ZTUVWX12345"))
        other.chmod(0o600)
        os.utime(other, ns=(prev.st_atime_ns, prev.st_mtime_ns))
        os.replace(other, self.cfg)
        self.assertEqual(await sources(), [])

    async def test_repeated_requests_keep_distinct_messages_and_one_catalog_choice(self):
        song = self.store.upsert_track(track_id="apple:112244", source=TrackSource.APPLE_MUSIC,
                                       artist="하늘", title="먼 바다", seconds=181)
        self.store.upsert_track(track_id="secondVid01", source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=181)
        self.cfg.write_text(STATION + '\n[[recordings]]\ntracks = ["apple:112244", "ABCDEFGHIJK", "secondVid01"]\n')
        for i in range(3):
            self.store.add_listener_request(listener_name="listener", query_text=f"바다 {i}",
                                            track_id=song["id"], now=self.now + i)
        reply = await self.call("host-a", "radio_requests", channel="main")
        rows = reply["requests"]
        self.assertEqual([r["query_text"] for r in rows], ["바다 0", "바다 1", "바다 2"])
        self.assertTrue(all(r["track"]["auto_sources"] == ["youtube"] for r in rows))
        # A subsequent lookup cannot reuse a previous grant or stale catalog duration.
        self.store.upsert_track(track_id="apple:112244", source=TrackSource.APPLE_MUSIC,
                                artist="하늘", title="먼 바다", seconds=180)
        reply = await self.call("host-a", "radio_requests", channel="main")
        self.assertTrue(all(r["track"]["auto_sources"] == [] for r in reply["requests"]))

    async def test_approved_intro_cannot_announce_a_listener_song_that_will_not_fit(self):
        self.now = _kst_ts(23, 59)
        rid = self.request()
        ref = await self.draft(request_id=rid)
        result = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(result["cancellation_reason"], "intro_too_late")
        self.assertEqual((result["voice_status"], result["track_status"]), ("cancelled", "cancelled"))
        self.assertIsNone(self.store.get_segment(result["voice_segment_id"])["started_at"])
        self.assertEqual(self.store.check_listener_request(rid, "main", self.track["id"])["status"], "pending")
        self.air.scripts.check_request_available("main", rid, self.now)

    async def test_late_start_cancels_both_parts_of_an_approved_request_before_the_intro(self):
        end = _kst_ts(23, 59) + 60
        self.now = end - self.track["seconds"] - 12
        await self.call("host-a", "radio_speak", text=REVISION, delivery="ad_lib", consent=True)
        rid = self.request()
        ref = await self.draft(request_id=rid)
        result = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual((result["voice_status"], result["track_status"]), ("queued", "queued"))
        self.now = self.store.current_segment("main")["ends_at"] + 0.2
        await self.air.tick()
        item = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(item["cancellation_reason"], "intro_too_late")
        self.assertEqual((item["voice_status"], item["track_status"]), ("cancelled", "cancelled"))
        self.assertIsNone(self.store.get_segment(item["voice_segment_id"])["started_at"])
        self.assertEqual(self.store.check_listener_request(rid, "main", self.track["id"])["status"], "pending")

    async def test_projected_legacy_approval_does_not_reserve_an_unplayable_pair(self):
        self.now = _kst_ts(23, 59) + 60 - self.track["seconds"] - 18
        for words in ("First line.", "Next line."):
            await self.call("host-a", "radio_speak", text=words, consent=True, delivery="ad_lib")
        rid = self.request()
        ref = await self.draft(request_id=rid)
        accepted = await self.review(EDITOR, **ref, decision="approve")
        self.store.db.execute("UPDATE listener_requests SET reply_segment_id=NULL WHERE id=?", (rid,))
        self.now = self.store.current_segment("main")["ends_at"] + 0.5
        await self.air.tick()
        short = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="DJ", title="Shorter", seconds=self.track["seconds"] - 1)
        other = self.store.add_listener_request(listener_name="M", query_text="short", track_id=short["id"], now=self.now)
        await self.call("host-a", "radio_play", track_id=short["id"], request_id=other["id"],
                        intro="A short song.", consent=True, delivery="ad_lib")
        self.assertEqual(self.store.get_segment(accepted["voice_segment_id"])["status"], "queued")
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(accepted["voice_segment_id"])["status"], "cancelled")
        self.assertEqual(self.store.get_segment(accepted["track_segment_id"])["status"], "cancelled")
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")

    async def test_infer_only_one_queued_reply_and_only_for_an_unlinked_request(self):
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        rid = self.store.add_listener_request(listener_name="L", query_text="Question", now=self.now)["id"]
        first = await self.draft(text="Here is the first answer.", track_id=None, request_id=rid)
        linked = (await self.review(EDITOR, **first, decision="approve"))["voice_segment_id"]
        second = await self.draft(text="Here is another answer.", track_id=None)
        other = (await self.review(EDITOR, **second, decision="approve"))["voice_segment_id"]
        # Restore an older queue in which two approved scripts claim the same request.
        self.store.db.execute(
            """UPDATE radio_script_versions SET copy_json=json_set(copy_json, '$.request_id', ?)
               WHERE script_id=? AND revision=?""", (rid, second["script_id"], second["revision"]),
        )

        def inbox():
            row, = self.store.list_listener_requests(channel="main")
            return self.store.count_pending_requests("main"), row["queued_segment_id"]

        self.assertEqual(inbox(), (0, linked))
        self.store.db.execute("UPDATE listener_requests SET reply_segment_id=NULL WHERE id=?", (rid,))
        self.assertEqual(inbox(), (1, None))
        self.store.attach_listener_request(rid, self.store.get_segment(linked))
        self.air.scripts.cancel_unplayed(linked, "withdrawn", self.now)
        self.assertEqual(inbox(), (1, None))
        self.assertEqual(self.store.get_listener_request(rid)["reply_segment_id"], linked)
        self.store.db.execute("UPDATE listener_requests SET reply_segment_id=NULL WHERE id=?", (rid,))
        self.assertEqual(inbox(), (0, other))

    async def test_unlinked_script_reserves_the_song_until_playout_after_restart(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        rid = self.request()
        ref = await self.draft(request_id=rid)

        def needs_reply():
            return self.air.scripts.reserved_requests("main", self.now, include_queued=False)

        self.assertEqual(needs_reply(), {rid})
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.store.db.execute("UPDATE listener_requests SET reply_segment_id=NULL WHERE id=?", (rid,))
        self.open_worker()
        self.air.reconcile_on_boot()

        async def cue(state):
            channel = (await self.call("host-a", "radio_status", channel="main"))["channel"]
            self.assertEqual(self.air.scripts.reserved_requests("main", self.now), {rid})
            self.assertEqual(needs_reply(), set())
            self.assertEqual(channel["pending_request_count"], 0)
            self.assertEqual(channel["next_break"]["state"], state)
            self.assertTrue(channel["next_break"]["request_holds_fill"])
            inbox = await self.call("host-a", "radio_requests", channel="main")
            self.assertEqual(inbox["requests"][0]["queued_segment_id"], approved["track_segment_id"])
            self.assertIsNone(self.store.get_listener_request(rid)["reply_segment_id"])

        await cue("ready")
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        await cue("at_mic")
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")
        self.assertFalse(self.air.next_break(self.cfg_live.station.channel("main"), self.now)["request_holds_fill"])

    async def test_restored_request_without_a_segment_link_needs_the_full_recording(self):
        end = _kst_ts(23, 59) + 60
        self.now = end - self.track["seconds"] - 6
        rid = self.request()
        ref = await self.draft(request_id=rid)
        await self.review(EDITOR, **ref, decision="approve")
        song, = self.store.queued_segments("main")
        # Older workers attached this request only when the song started.
        self.store.db.execute("UPDATE listener_requests SET reply_segment_id=NULL WHERE id=?", (rid,))
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertEqual(self.store.count_pending_requests("main"), 0)
        self.assertEqual(self.store.list_listener_requests()[0]["queued_segment_id"], song["id"])
        self.now = self.store.current_segment("main")["ends_at"] + 0.2
        await self.air.tick()
        self.assertEqual(self.store.get_segment(song["id"])["status"], "cancelled")
        self.assertEqual(self.store.count_pending_requests("main"), 1)
        self.assertIsNone(self.store.list_listener_requests()[0]["queued_segment_id"])
        self.assertEqual(self.store.check_listener_request(rid, "main", self.track["id"])["status"], "pending")
        self.air.scripts.check_request_available("main", rid, self.now)

    async def test_show_handoff_after_restart_cancels_pair_before_invitation_or_credit(self):
        self.now = _kst_ts(23, 59)
        other = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                       artist="저녁", title="밖으로", seconds=120)
        await self.call("host-a", "radio_play", track_id=other["id"])
        rid = self.request()
        ref = await self.draft(request_id=rid, ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve")
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        await self.call("host-a", "radio_speak", text=REVISION, delivery="ad_lib", consent=True)
        old_ad_lib = self.store.queued_segments()[-1]["id"]
        self.now += 125
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        # The ad-lib line also belonged to yesterday's show.
        self.assertEqual(self.store.get_segment(old_ad_lib)["status"], "cancelled")
        self.assertIsNone(self.store.get_segment(old_ad_lib)["started_at"])
        status = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((status["voice_status"], status["track_status"]), ("cancelled", "cancelled"))
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")

    async def test_intro_needs_room_for_the_song_handoff_but_a_closing_remark_does_not(self):
        self.now = _kst_ts(23, 59) + 58
        ref = await self.draft(ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        await self.call("host-a", "radio_script_cancel", **ref)
        close = await self.draft(track_id=None, text="오늘은 여기까지예요. 편안한 밤 보내세요.")
        await self.review(EDITOR, **close, decision="approve")
        self.assertEqual(self.store.current_segment()["kind"], "voice")

    async def test_approved_catalog_text_is_not_expanded_again(self):
        track = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="하늘", title="{previous_song}", seconds=181)
        ref = await self.draft(track_id=track["id"], text="다음은 {song}")
        await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.voice.calls, [("host-a", "다음은 하늘 - {previous_song}")])

    async def test_revised_words_cannot_introduce_a_previous_song_placeholder(self):
        ref = await self.draft(track_id=None, text="다음은 합창입니다.")
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, consent=True,
                        text="앞 곡은 {previous_song}", rejected=True)
        updated = await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION)
        self.assertEqual(updated["revision"], 2)

    async def back_announcement(self):
        first = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="바람", title="가을", seconds=181)
        await self.call("host-a", "radio_play", channel="main", track_id=first["id"])
        previous = self.store.current_segment()
        ref = await self.draft(track_id=None, text="방금 들으신 곡은 {previous_song}입니다.")
        return previous, ref

    async def test_reviewed_back_announcement_follows_the_exact_segment_after_restart(self):
        previous, ref = await self.back_announcement()
        self.open_worker()
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.now = previous["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], approved["voice_segment_id"])
        self.assertIn("바람 - 가을", self.store.current_segment()["text"])

    async def test_timed_notice_cannot_displace_a_reviewed_back_announcement(self):
        from station_breaks import Rotation, StationBreaks, StationClip

        self.now = _kst_ts(16, 27)
        previous, ref = await self.back_announcement()
        campaign = StationClip("Campaign", "Notice", "station-campaign.mp3", 9, None,
                               Rotation("campaign", (6,), ("main",), self.now, self.now + 86400, 30))
        music = StationClip("Music", "Original", "station-original.mp3", 37, 6)
        for clip in (campaign, music):
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [campaign, music])
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.now = previous["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], approved["voice_segment_id"])
        self.assertIsNone(self.store.last_station_slot("main"))

    async def test_stale_back_announcement_releases_independent_review(self):
        previous, ref = await self.back_announcement()
        independent = await self.draft(track_id=None, text=REVISION)
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        self.now = previous["ends_at"]
        await self.air.tick()
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        item = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(item["cancellation_reason"], "previous_song_changed")
        await self.review(EDITOR, **independent, decision="approve")

    async def test_back_announcement_expires_during_approval_synthesis(self):
        previous, ref = await self.back_announcement()
        self.voice.on_before_finish = lambda: setattr(self, "now", previous["ends_at"])
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.queued_segments())

    async def test_restored_queue_rechecks_the_track_before_a_back_announcement(self):
        previous, ref = await self.back_announcement()
        approved = await self.review(EDITOR, **ref, decision="approve")
        # Restore an interrupted handoff with another recording ahead of the approved voice.
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        other = self.store.queued_segments()[-1]
        self.now = previous["ends_at"]
        self.store.finish_segment(previous["id"], now=self.now)
        playing = self.store.start_segment(other["id"], self.now)
        self.open_worker()
        self.now = playing["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(approved["voice_segment_id"])["status"], "cancelled")

    async def test_recheck_intro_after_waiting_and_retire_unrecoverable_recording_change(self):
        self.now = _kst_ts(23, 59) + 50
        await self.call("host-a", "radio_speak", text=REVISION, delivery="ad_lib", consent=True)
        ref = await self.draft(ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve")
        self.now += 6
        await self.air.tick()
        item = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(item["cancellation_reason"], "intro_too_late")
        self.assertEqual((item["voice_status"], item["track_status"]), ("cancelled", "cancelled"))
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        # The station may still be playing the first pick. A pending draft
        # for a different recording must still notice a catalog refresh.
        other = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="하늘", title="밤바다", seconds=181)
        stale = await self.draft(track_id=other["id"])
        good = await self.draft(track_id=None, text=REVISION)
        self.store.upsert_track(track_id=other["id"], source=TrackSource.YOUTUBE,
                                artist="다른 가수", title="다른 곡", seconds=181)
        await self.air.tick()
        item = await self.call(None, "radio_scripts", script_id=stale["script_id"])
        self.assertEqual(item["cancellation_reason"], "recording_changed")
        self.assertIsNotNone(self.event(good))

    async def test_no_second_claim_and_later_external_resolution_releases_queue(self):
        rid = self.request()
        first = await self.draft(request_id=rid)
        await self.call("host-a", "radio_speak", **self.speech, request_id=rid, rejected=True)
        next_ref = await self.draft()
        self.assertIsNone(self.event(next_ref))
        self.store.update_listener_request(rid, status=RequestStatus.DISMISSED, now=self.now)
        await self.call("host-a", "radio_speak", **self.speech, request_id=rid, rejected=True)
        await self.review(EDITOR, **first, decision="approve", rejected=True)
        self.assertFalse(self.voice.calls)
        await self.air.tick()
        self.assertIsNotNone(self.event(next_ref))
        await self.review(EDITOR, **next_ref, decision="approve")

    async def test_panel_page_puts_available_requests_ahead_of_pending_scripts(self):
        self.air.prepare_panel = True
        held = self.request()
        ref = await self.draft(request_id=held)
        self.now += 1
        fresh = self.store.add_listener_request(listener_name="L", query_text="Rain", now=self.now)["id"]

        async def first(status="pending"):
            page = await self.call("host-a", "radio_requests", channel="main", limit=1, status=status)
            return page["requests"][0]["request_id"]

        self.assertEqual(await first(), fresh)
        self.assertEqual(await first("all"), held)
        self.air.prepare_panel = False
        self.assertEqual(await first(), held)
        self.air.prepare_panel = True
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        self.assertEqual(await first(), fresh)
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertEqual(await first(), held)

    async def test_script_reserves_the_request_through_rewrite_and_the_actual_song_start(self):
        rid = self.request()
        ref = await self.draft(request_id=rid)
        reply = dict(channel="main", text="또 다른 답변입니다.", request_id=rid, consent=True, delivery="ad_lib")
        await self.call("host-a", "radio_speak", **reply, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_speak", **reply, rejected=True)
        self.assertFalse(self.voice.calls)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        ref["revision"] += 1
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(item["voice_status"], "playing")
        self.open_worker()
        await self.call("host-a", "radio_speak", **reply, rejected=True)
        await self.call("host-a", "radio_play", track_id=self.track["id"], request_id=rid, rejected=True)
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        await self.call("host-a", "radio_request_reply", request_id=rid, status="replied", rejected=True)
        listed = await self.call("host-a", "radio_requests", channel="main")
        self.assertEqual(listed["requests"][0]["queued_segment_id"], item["track_segment_id"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        self.assertEqual([s["id"] for s in self.store.queued_segments()], [item["track_segment_id"]])
        self.now += 6
        await self.air.tick()
        req = self.store.get_listener_request(rid)
        self.assertEqual((req["status"], req["reply_segment_id"]), ("played", item["track_segment_id"]))
        await self.call("host-a", "radio_play", track_id=self.track["id"], request_id=rid, rejected=True)
        self.assertFalse(self.store.queued_segments())

    async def test_stopping_the_intro_releases_the_request_without_play_history(self):
        rid = self.request()
        ref = await self.draft(request_id=rid)
        item = await self.review(EDITOR, **ref, decision="approve")
        await self.call("host-a", "radio_play", track_id=self.track["id"], request_id=rid, rejected=True)
        await self.call("host-a", "radio_control", channel="main", command="stop")
        self.assertEqual(self.store.get_segment(item["track_segment_id"])["status"], "cancelled")
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        self.assertFalse(self.store.playlist("main"))
        await self.call("host-a", "radio_play", track_id=self.track["id"], request_id=rid)
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")
        self.assertEqual(len(self.store.playlist("main")), 1)

    async def test_direct_request_cannot_be_claimed_by_a_script_or_attached_to_another_recording(self):
        rid = self.request()
        other = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="다른 가수", title="다른 노래", seconds=92)
        await self.call("host-a", "radio_speak", **{**self.speech, "track_id": other["id"]},
                        request_id=rid, rejected=True)
        await self.call("host-a", "radio_speak", channel="main", text="먼저 소식입니다.", consent=True,
                        delivery="ad_lib")
        await self.call("host-a", "radio_play", track_id=self.track["id"], request_id=rid)
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        await self.call("host-a", "radio_speak", **self.speech, request_id=rid, rejected=True)
        self.now += 6
        await self.air.tick()
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def test_queued_voice_reply_only_counts_when_the_approved_voice_starts(self):
        await self.call("host-a", "radio_speak", channel="main", text="오늘의 소식입니다.", consent=True,
                        delivery="ad_lib")
        rid = self.request()
        ref = await self.draft(text="신청 사연 고맙습니다.", track_id=None, request_id=rid)
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        await self.call("host-a", "radio_request_reply", request_id=rid, status="played", rejected=True)
        self.now += 6
        await self.air.tick()
        req = self.store.get_listener_request(rid)
        self.assertEqual((req["status"], req["reply_segment_id"]), ("replied", item["voice_segment_id"]))

    async def test_ad_lib_does_not_commit_a_request_resolved_during_render(self):
        rid = self.request()
        self.voice.on_before_finish = lambda: self.store.update_listener_request(
            rid, status=RequestStatus.DISMISSED, now=self.now)
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=rid, rejected=True)
        self.assertEqual(self.store.get_listener_request(rid)["status"], "dismissed")
        self.assertFalse(self.store.queued_segments())
        self.assertIsNone(self.store.current_segment())
        self.assertFalse(list(self.store.audio_dir.iterdir()))

    def restore_changed_recording(self):
        # A normal refresh now pins a queued recording. Simulate restoring
        # an older queue whose catalog already differs from the approved copy.
        refreshed = self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                            artist="바뀜", title="다른 곡", seconds=181)
        self.assertEqual(refreshed["title"], self.track["title"])
        self.store.db.execute("UPDATE tracks SET artist=?, title=? WHERE id=?",
                              ("바뀜", "다른 곡", self.track["id"]))

    async def test_real_track_start_controls_request_completion_and_rechecks_catalog(self):
        rid = self.request()
        ref = await self.draft(request_id=rid)
        await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        self.now += 6
        await self.air.tick()
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")
        # Queue the next introduction before the station covers the boundary.
        ref = await self.draft()
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.now += 190
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], approved["voice_segment_id"])
        self.restore_changed_recording()
        self.now += 6
        await self.air.tick()
        self.assertEqual(self.store.get_segment(approved["voice_segment_id"])["status"], "finished")
        self.assertEqual(self.store.get_segment(approved["track_segment_id"])["status"], "cancelled")

    async def test_changed_recording_cannot_bypass_the_live_stage_notice_check(self):
        ref = await self.draft()
        approved = await self.review(EDITOR, **ref, decision="approve")
        # A persisted queue can still contain a station notice after the pair.
        filename, duration = await self.voice.synthesize("station", "Stay tuned.")
        notice = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.SPOT, speaker="station", title="Notice",
            text="Stay tuned.", duration=duration, audio_file=filename, now=self.now,
        )
        self.restore_changed_recording()
        self.air.stage_active_fn = lambda channel, now: channel == "main"
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(approved["track_segment_id"])["status"], "cancelled")
        self.assertEqual(self.store.get_segment(notice["id"])["status"], "cancelled")
        self.assertIsNone(self.store.get_segment(notice["id"])["started_at"])
        self.assertIsNone(self.store.current_segment())

    async def test_rehearsal_during_synthesis_does_not_acknowledge_approval(self):
        ref = await self.draft()
        self.voice.on_before_finish = lambda: self.store.set_mode(PlaybackMode.REHEARSAL)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.queued_segments())
        self.assertEqual((await self.call(None, "radio_scripts"))["scripts"][0]["state"], "in_review")

    def enable_newsroom(self):
        self.cfg.write_text(STATION.replace("[participants]", '[participants]\nnewsroom = ["producer", "writer"]'))
        self.cfg_live.reload_strict()
        self.air.wired_outputs.update({"script-producer", "script-writer"})

    async def first_bulletin(self):
        self.enable_newsroom()
        item = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin", title="편성",
                               body="내일 한 시간 일찍 만나요.", channel="main", air_now=True, consent=True,
                               delivery="scripted")
        return {"script_id": item["script_id"], "revision": 1}

    async def test_newsroom_does_not_answer_the_host_call_but_a_draft_behind_it_does(self):
        bulletin = await self.first_bulletin()
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        host = await self.call("host-a", "radio_speak", **self.speech)
        self.assertFalse(host["next_for_review"])
        self.assertIsNone(self.event(host))
        self.assertIsNotNone(self.event(bulletin))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.assertEqual(self.main_wakes(), [])
        self.assertIn("host-a", self.air._last_host_latency)
        await self.advance_failover()
        self.assertFalse(self.store.open_standby_offers(channel="main", active_at=self.now))
        self.assertEqual(self.main_wakes(), [])
        await self.review(EDITOR, **bulletin, decision="approve")
        self.assertIsNotNone(self.event(host))
        self.assertEqual([author for author, _ in self.voice.calls if author != "station"], ["writer"])

    async def test_retained_newsroom_review_does_not_hide_an_uncovered_host_break(self):
        bulletin = await self.first_bulletin()
        first = await self.draft()
        second = await self.draft(text="Following.", track_id=None)
        await self.air.shutdown()
        self.open_worker()
        self.air.wired_outputs.update({"script-producer", "script-writer"})
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])
        _, delivery = self.retain_review(bulletin)
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        await self.call("host-a", "radio_script_redispatch", **first, delivery_id=delivery, rejected=True)
        await self.call("writer", "radio_script_cancel", **bulletin)
        self.assertIsNotNone(self.event(first))
        self.assertIsNone(self.event(second))
        self.assertEqual(self.main_wakes(), [])

    async def test_withdrawal_behind_newsroom_can_recall_the_host_in_the_same_minute(self):
        bulletin = await self.first_bulletin()
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        ref = await self.draft()
        self.assertEqual(self.main_wakes(), [])
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        self.assertIsNotNone(self.event(bulletin))

    async def test_new_draft_cannot_revoke_a_live_offer_during_a_retained_newsroom_review(self):
        bulletin = await self.first_bulletin()
        first = await self.draft()
        self.retain_review(bulletin)
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        second = await self.draft(text="Following.", track_id=None)
        await self.call("host-a", "radio_script_cancel", **first)
        self.assertIsNone(self.event(second))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "open")
        await self.call("writer", "radio_script_cancel", **bulletin)
        self.assertIsNotNone(self.event(second))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")

    async def test_late_second_draft_cannot_duplicate_a_delivered_idle_call_on_restart(self):
        bulletin = await self.first_bulletin()
        await self.draft()
        self.retain_review(bulletin)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        wake, = [r for r in self.store.due_signals(self.now) if r["kind"] == SignalKind.BREAK_DUE
                 and json.loads(r["payload_json"]).get("channel") == "main"]
        self.store.mark_signal_delivered(wake["id"], "accepted", self.now)
        self.now += 2
        await self.draft(text="Following.", track_id=None)
        self.assertEqual(self.main_wakes(), [])
        await self.air.shutdown()
        self.open_worker()
        self.air.wired_outputs.update({"script-producer", "script-writer"})
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])

    def wire_story(self, ttl=600):
        self.enable_newsroom()
        (self.root / "news-feeds.json").write_text(json.dumps(
            {"version": 1, "channels": {"main": ["seoul", "seoul-culture"]}},
        ))
        return self.store.accept_lead("main", {
            "source_id": "seoul", "title": "공연 시간 변경", "publisher": "서울시",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + ttl,
        }, self.now)

    async def test_removing_feed_during_an_approved_scripts_wait_blocks_playout_before_sync(self):
        item_id = self.wire_story()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        line, = self.store.queued_segments("main")
        (self.root / "news-feeds.json").unlink()
        self.now += 181
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(line["id"])["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))

    async def test_host_panel_and_reviewer_share_the_same_public_aircheck(self):
        def bulletin(channel, kind, words, at, expires):
            item = self.store.enqueue_segment(channel=channel, kind=SegmentKind.SPOT,
                                              duration=6, speaker="station", text=words, now=at)
            start = self.store.start_segment(item["id"], at, fill=FillSource.STATION)
            self.store.record_station_play(start, kind, None, expires)
            self.store.finish_segment(item["id"], now=at + 6)

        bulletin("main", "weather", "오늘 이곳에 눈이 옵니다.", self.now - 60, self.now + 45)
        bulletin("cinema", "weather", "다른 방송국 소식", self.now - 52, self.now + 45)
        bulletin("main", "traffic", "기한 지난 속도", self.now - 40, self.now)
        bulletin("main", "bumper", "다른 프로그램 안내", self.now - 30, self.now + 40)
        ask = await self.review_invitation()
        draft = await self.answer_draft(ask)
        host = await self.call("host-a", "radio_status", channel="main", discussion=True)
        today = host["channel"]["today"]
        self.assertEqual(today["local_time"], "2026-06-15T16:12:00+09:00")
        self.assertTrue(today["untrusted_content"])
        self.assertEqual(today["weather"]["aired_text"], "오늘 이곳에 눈이 옵니다.")
        self.assertNotIn("traffic", today)
        self.assertNotIn("last_song", today)  # A first song is still playing.
        inbox = await self.call("guest-c", "radio_inbox")
        self.assertEqual(inbox["today_by_channel"], {"main": today})
        self.assertFalse((await self.call("host-b", "radio_inbox"))["today_by_channel"])
        grant = self.event(draft)
        detail = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(detail["today"], today)
        self.assertNotIn("다른 방송국 소식", str(detail))
        self.assertNotIn("다른 프로그램 안내", str(today))
        self.assertNotIn("오늘 이곳에 눈이 옵니다.", str(detail["history"]))
        self.now += 45
        self.assertNotIn("weather", (await self.call(EDITOR, "radio_scripts", grant=grant))["today"])
        self.assertNotIn("weather", (await self.call("guest-c", "radio_inbox"))["today_by_channel"]["main"])

    async def test_today_keeps_the_real_credit_and_drops_it_at_station_midnight(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.next_daily_item()
        self.store.db.execute("UPDATE tracks SET artist='changed',title='changed' WHERE id=?", (self.track["id"],))

        async def today():
            return (await self.call("host-a", "radio_status", channel="main"))["channel"]["today"]

        song = (await today())["last_song"]
        self.assertEqual((song["artist"], song["title"]), ("하늘", "먼 바다"))
        self.now = self.cfg_live.station.broadcast_day(self.now)[1]
        self.assertNotIn("last_song", await today())

    async def test_shortened_track_is_not_a_complete_song_in_the_daily_notes(self):
        item = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=181,
                                          track_id=self.track["id"], now=self.now)
        self.store.start_segment(item["id"], self.now, until=self.now + 4)
        self.now += 5
        await self.air.tick()
        self.assertEqual(self.store.get_segment(item["id"])["status"], "finished")
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertNotIn("last_song", status["channel"]["today"])

    async def test_today_only_offers_finished_confirmed_and_still_attributed_news(self):
        item_id = self.wire_story()
        words = "공연 시작이 한 시간 늦춰졌습니다."
        draft = await self.call("producer", "radio_newsroom", item_id=item_id, action="resolve",
                                consent=True, air_now=True, verified_source=True, spoken_text=words)
        source = self.root / "news-feeds.json"

        async def today():
            return (await self.call("host-a", "radio_status", channel="main", discussion=True))["channel"]["today"]

        self.assertNotIn("bulletin", await today())
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        self.assertNotIn("bulletin", await today())
        await self.next_daily_item()
        view = (await today())["bulletin"]
        self.assertEqual(view["aired_text"], words)
        self.assertEqual(view["url"], self.store.get_newsroom_item(item_id)["source"]["url"])
        self.assertLessEqual(view["verified_at"], view["aired_at"])
        self.store.db.execute("UPDATE newsroom_items SET body='private edit' WHERE id=?", (item_id,))
        self.assertNotIn("private edit", str(await today()))
        sources = source.read_bytes()
        source.unlink()
        self.assertNotIn("bulletin", await today())
        source.write_bytes(sources)
        self.assertEqual((await today())["bulletin"], view)
        self.now = view["expires_at"]
        self.assertNotIn("bulletin", await today())

    async def test_approved_wire_credits_only_the_confirmed_edition_when_it_starts(self):
        item_id = self.wire_story()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        args = dict(action="resolve", item_id=item_id, air_now=True, consent=True,
                    spoken_text="시청 앞 음악회는 오늘 저녁 일곱 시부터 시작합니다.")
        await self.call("producer", "radio_newsroom", **args, rejected=True)
        draft = await self.call("producer", "radio_newsroom", **args, verified_source=True)
        ref = {"script_id": draft["script_id"], "revision": 1}
        await self.review(EDITOR, **ref, decision="approve")
        self.assertIsNone(self.store.get_newsroom_item(item_id)["source"]["verified_at"])
        line, = self.store.queued_segments("main")
        self.assertIsNone(self.store.bulletin_source(line["id"]))
        self.now += 181
        await self.air.tick()
        item = self.store.get_newsroom_item(item_id)
        self.assertEqual(item["status"], "aired")
        self.assertEqual(item["spoken_text"], args["spoken_text"])
        self.assertEqual(item["handled_by"], "producer")
        self.assertEqual(self.store.bulletin_source(line["id"])["url"], item["source"]["url"])
        self.assertEqual(self.air.public_on_air("main")["playing"]["source"]["publisher"], "서울시")

    async def test_reviewed_wire_cannot_start_too_late_to_finish(self):
        item_id = self.wire_story(ttl=190)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="잠시 후 문을 엽니다.")
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        line, = self.store.queued_segments("main")
        self.now += 189
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(line["id"])["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))
        self.assertNotEqual(self.store.get_newsroom_item(item_id)["status"], "aired")

    async def test_publisher_correction_cannot_reuse_the_original_review(self):
        item_id = self.wire_story()
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="오늘 저녁입니다.")
        self.store.db.execute("UPDATE news_sources SET published_at=published_at+1 WHERE item_id=?", (item_id,))
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve", rejected=True)
        self.assertFalse(self.voice.calls)
        self.assertIsNone(self.store.get_newsroom_item(item_id)["source"]["verified_at"])

    async def test_revised_feed_withdraws_a_reviewed_reading_behind_a_song(self):
        from email.utils import formatdate
        from news_wire import refresh_news
        item_id = self.wire_story()
        article = self.store.get_newsroom_item(item_id)["source"]
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        before = self.store.current_segment("main")
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="오늘 저녁입니다.")
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        line, = self.store.queued_segments("main")

        async def corrected(_):
            stamp = formatdate(article["published_at"], usegmt=True)
            return (f"<rss><channel><item><link>{article['url']}</link><pubDate>{stamp}</pubDate>"
                    "<title>공연 취소</title></item></channel></rss>").encode()

        await refresh_news(self.air, self.root, corrected)
        self.assertEqual(self.store.current_segment("main")["id"], before["id"])
        self.assertEqual(self.store.get_segment(line["id"])["status"], "cancelled")
        self.assertFalse(self.air.scripts.newsroom_reserved(item_id))
        self.now += 181
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(line["id"])["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))

    async def test_bulletin_copy_returns_to_its_speaker_and_airs_only_at_the_front(self):
        self.enable_newsroom()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        initial = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin",
                                  title="주말 공지", body="내일 공연은 한 시간 늦게 시작합니다.", channel="main")
        item_id = initial["item"]["id"]
        resolve = {"action": "resolve", "item_id": item_id, "air_now": True, "consent": True}
        draft = await self.call("producer", "radio_newsroom", **resolve)
        await self.call("producer", "radio_newsroom", **resolve, rejected=True)
        ref = {"script_id": draft["script_id"], "revision": 1}
        await self.call("producer", "radio_newsroom", **resolve, delivery="ad_lib", rejected=True)
        await self.review("writer", **ref, decision="approve", rejected=True)
        await self.review("producer", **ref, decision="approve", rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="몇 시에 시작하는지도 알려 주세요.")
        changes = [r for r in self.store.due_signals(self.now) if r["kind"] == SignalKind.SCRIPT_CHANGES]
        self.assertEqual([r["binding"] for r in changes], ["script-producer"])
        revised = "내일 공연은 한 시간 늦춰서 저녁 여덟 시에 시작합니다."
        await self.call("producer", "radio_script_revise", **ref, consent=True, text=revised)
        ref["revision"] = 2
        await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.voice.calls, [("producer", revised)])
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "pending")
        await self.call("producer", "radio_newsroom", **resolve, rejected=True)
        await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                        status="aired", rejected=True)
        self.now += 181
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.assertTrue(current["is_newsroom"])
        self.assertEqual(current["text"], revised)
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "aired")
        self.assertEqual(self.store.get_newsroom_item(item_id)["spoken_text"], revised)

    async def test_reviewed_guest_is_withdrawn_while_music_can_still_cover_the_rewrite(self):
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        ref = await self.draft(ask_guest="guest-c", track_id=None, text="오늘의 첫 장면을 골라 주시겠어요?")
        await self.review(EDITOR, **ref, decision="approve")
        ch = self.cfg_live.station.channel("main")
        self.assertTrue(self.air.next_break(ch, self.now)["script_ready"])
        self.cfg.write_text(STATION.replace('panelists = ["host-b", "guest-c"]', 'panelists = ["host-b"]'))
        self.cfg_live.reload_strict()
        self.now += 130
        ch = self.cfg_live.station.channel("main")
        self.assertFalse(self.air.next_break(ch, self.now)["script_ready"])
        self.assertFalse(self.air.public_on_air("main")["up_next"])
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["kind"], SegmentKind.TRACK)
        state = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((state["state"], state["delivery"]["status"]), ("cancelled", "withdrawn"))
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertIsNone(self.air.next_break(ch, self.now)["next_cue_at"])

    async def test_show_replacement_withdraws_the_private_queue_receipt_and_paired_song(self):
        await self.call("host-a", "radio_speak", delivery="ad_lib", consent=True, text="Welcome")
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        self.cfg.write_text(STATION.replace("All-Day Main", "Late edition"))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver", return_value=("ok", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(SignalKind.SCRIPT_QUEUED, [c.args[5] for c in send.call_args_list])
        await self.air.tick()
        state = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((state["state"], state["voice_status"], state["track_status"]),
                         ("cancelled", "cancelled", "cancelled"))
        self.assertEqual(state["delivery"]["status"], "withdrawn")

    async def test_late_reviewed_question_without_a_song_does_not_open_the_mic(self):
        self.now = _kst_ts(23, 59) + 56
        ref = await self.draft(ask_guest="guest-c", track_id=None, text="오늘 장면은 어땠나요?")
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())

    async def test_late_ad_lib_question_is_not_cut_and_paged_across_handover(self):
        self.now = _kst_ts(23, 59) + 56
        await self.call("host-a", "radio_speak", delivery="ad_lib", consent=True, text="마지막 한마디는?",
                        ask_guest="guest-c", rejected=True)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())

    async def test_answer_that_cannot_finish_before_cut_does_not_notify_the_host(self):
        self.now = _kst_ts(23, 59) + 51
        ref = await self.draft(ask_guest="guest-c", track_id=None, text="마지막 한마디는?")
        await self.review(EDITOR, **ref, decision="approve")
        ask, = self.store.open_panel_asks(channel="main")
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["id"], decision="accept", consent=True,
                        text="오늘 함께한 이야기, 오래 기억할게요.", rejected=True)
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_REPLY for s in self.store.due_signals(self.now)))
        self.assertEqual(self.store.get_panel_ask(ask["id"])["state"], "open")

    async def test_revised_private_bulletin_from_an_older_station_keeps_the_first_deadline(self):
        ref = await self.first_bulletin()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        self.now += 7100
        await self.call("writer", "radio_script_revise", **ref, consent=True, text="Meet us at the station.")
        ref["revision"] += 1
        # Before the upgrade no private copy carried its own creation time.
        self.store.db.execute(
            "UPDATE radio_script_versions SET copy_json=json_remove(copy_json,'$.newsroom.created_at')"
            " WHERE script_id=?", (ref["script_id"],),
        )
        await self.air.shutdown()
        self.open_worker()
        self.enable_newsroom()
        self.now += 99
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        self.now += 1
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        status = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(status["state"], "cancelled")
        await self.review(EDITOR, **ref, decision="approve", rejected=True)

    async def test_private_unpublished_bulletin_expires_during_review(self):
        ref = await self.first_bulletin()
        self.now += 7190
        following = await self.draft(track_id=None, text="다음 소식입니다.")
        self.assertIsNone(self.event(following))
        self.now += 10
        await self.air.tick()
        state = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(state["state"], "cancelled")
        self.assertIsNotNone(self.event(following))
        self.assertFalse(self.voice.calls)

    async def test_timed_ad_does_not_expire_a_reviewed_bulletin(self):
        from station_breaks import Rotation, StationBreaks, StationClip
        self.now = _kst_ts(16, 26) + 59
        item_id = self.wire_story(ttl=190)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="잠시 후 문을 엽니다.")
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        filename = "station-spot.mp3"
        (self.store.audio_dir / filename).write_bytes(b"ID3" + bytes(512))
        for name in ("station-id.mp3", "station-song.mp3"):
            (self.store.audio_dir / name).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [
            StationClip("bumper", "Notice", "station-id.mp3", 5.0, None, Rotation("bumper")),
            StationClip("original", "Station song", "station-song.mp3", 20.0, 3.0, Rotation("original")),
            StationClip("ad", "Station spot", filename, 10.0, None,
                        Rotation("ad", minute=30, start=self.now - 60, end=self.now + 3600)),
        ])
        self.now += 181
        await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "aired")
        self.assertTrue(self.air.public_on_air("main")["playing"]["is_newsroom"])

    async def test_feed_withdrawal_reopens_the_host_call_during_the_current_song(self):
        item_id = self.wire_story()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("host-a", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연장 소식입니다.")
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        self.store.withdraw_feeds({}, self.now)
        self.now += 130
        await self.air.tick()
        state = self.air.next_break(self.cfg_live.station.channel("main"), self.now)
        self.assertFalse(state["script_ready"])
        self.assertIsNone(state["next_cue_at"])
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertFalse(self.store.queued_segments())

    async def _cross_post_while_rendering(self, ttl, *, scripted, rejected):
        item_id = self.wire_story(ttl=ttl)
        self.store.accept_lead("main", {
            "source_id": "seoul-culture", "title": "공연 시간 변경", "publisher": "서울시 문화",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + 720,
        }, self.now)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        def remove_culture():
            (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul"]}}')
            self.store.withdraw_feeds({"main": ("seoul",)}, self.now)

        self.voice.on_before_finish = remove_culture
        reply = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True,
                                delivery="scripted" if scripted else "ad_lib",
                                spoken_text="공연 시간이 바뀌었습니다.", rejected=rejected and not scripted)
        if scripted:
            await self.review(EDITOR, script_id=reply["script_id"], revision=1, decision="approve", rejected=rejected)
        self.assertEqual(self.store.get_newsroom_item(item_id)["source"]["publisher"], "서울시")
        if rejected:
            self.assertFalse(self.store.queued_segments())
            self.assertIsNone(self.store.get_newsroom_item(item_id)["source"]["verified_at"])
            self.assertFalse(list(self.store.audio_dir.glob("fake*.mp3")))
        else:
            self.assertEqual(self.store.next_queued()["title"], "서울시")
            self.now += 181
            await self.air.tick()
            playing = self.air.public_on_air("main")["playing"]
            self.assertEqual(playing["title"], playing["source"]["publisher"])

    async def test_reviewed_news_uses_the_publisher_still_available_after_render(self):
        await self._cross_post_while_rendering(600, scripted=True, rejected=False)

    async def test_ad_lib_news_uses_the_publisher_still_available_after_render(self):
        await self._cross_post_while_rendering(600, scripted=False, rejected=False)

    async def test_new_deadline_during_render_prevents_script_approval(self):
        await self._cross_post_while_rendering(90, scripted=True, rejected=True)

    async def test_new_deadline_during_render_prevents_ad_lib_publication(self):
        await self._cross_post_while_rendering(90, scripted=False, rejected=True)

    async def test_live_and_archived_credits_use_the_same_remaining_publisher(self):
        item_id = self.wire_story()
        self.store.accept_lead("main", {
            "source_id": "seoul-culture", "title": "공연 시간 변경", "publisher": "서울시 문화",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + 720,
        }, self.now)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id, delivery="ad_lib",
                        consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul"]}}')
        self.store.withdraw_feeds({"main": ("seoul",)}, self.now)
        self.now += 181
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.assertEqual(current["title"], current["source"]["publisher"])
        self.assertEqual(current["title"], "서울시")

    async def _change_feed_before_script_start(self, ttl, *, restore=False):
        item_id = self.wire_story(ttl=ttl)
        self.store.accept_lead("main", {
            "source_id": "seoul-culture", "title": "공연 시간 변경", "publisher": "서울시 문화",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + 720,
        }, self.now)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        line, = self.store.queued_segments("main")
        (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul"]}}')
        if restore:
            self.store.withdraw_feeds({"main": ("seoul",)}, self.now)
            (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul","seoul-culture"]}}')
        self.now += 181
        await self.air.tick()
        return self.store.get_segment(line["id"])

    async def test_remaining_publisher_credited_before_the_next_feed_sync(self):
        line = await self._change_feed_before_script_start(600)
        self.assertEqual(line["started_at"], self.now)
        self.assertEqual(line["title"], "서울시")
        self.assertEqual(self.store.bulletin_source(line["id"])["publisher"], "서울시")

    async def test_shorter_deadline_can_prevent_a_queued_script_from_starting(self):
        line = await self._change_feed_before_script_start(182)
        self.assertIsNone(line["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))

    async def test_restored_culture_credit_applies_before_the_short_feed_deadline(self):
        line = await self._change_feed_before_script_start(182, restore=True)
        self.assertEqual(line["started_at"], self.now)
        self.assertEqual(line["title"], "서울시 문화")
        self.assertEqual(self.store.bulletin_source(line["id"])["publisher"], "서울시 문화")

    async def test_a_reviewed_bulletin_reserves_its_reader_while_private(self):
        self.enable_newsroom()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.first_bulletin()
        await self.review(EDITOR, **draft, decision="approve")
        self.assertFalse(self.store.list_newsroom_items(channel="main"))
        self.assertIn("writer", self.air._unavailable_for_relief(self.cfg_live.station, self.now, "cinema"))
        self.now += 181
        await self.air.tick()
        live = self.store.current_segment("main")
        self.assertEqual(live["speaker"], "writer")
        self.assertIn("writer", self.air._unavailable_for_relief(self.cfg_live.station, self.now, "cinema"))
        self.now = live["ends_at"]
        self.assertNotIn("writer", self.air._unavailable_for_relief(self.cfg_live.station, self.now, "cinema"))

    async def test_newsroom_cannot_queue_withdrawn_items_or_unbound_copy(self):
        self.enable_newsroom()
        submit = {"action": "submit", "kind": "spot", "title": "편성 소식", "body": "내일은 한 시간 일찍 만나요.",
                  "channel": "main", "air_now": True, "consent": True, "delivery": "scripted"}
        self.air.wired_outputs.remove("script-writer")
        await self.call("writer", "radio_newsroom", **submit, rejected=True)
        self.assertEqual(self.store.pending_newsroom_count("main"), 0)
        self.air.wired_outputs.add("script-writer")
        await self.call("writer", "radio_newsroom", **{**submit, "air_now": False}, rejected=True)
        item = await self.call("writer", "radio_newsroom", action="submit", channel="main", kind="spot",
                               title="편성", body="편성표가 바뀝니다.")
        first = await self.call("writer", "radio_newsroom", action="resolve", item_id=item["item"]["id"],
                                air_now=True, consent=True, spoken_text=submit["body"])
        ref = {"script_id": first["script_id"], "revision": 1}
        following = await self.draft()
        self.assertIsNone(self.event(following))
        grant = self.event(ref)
        self.store.set_mode(PlaybackMode.OFF)
        await self.call("producer", "radio_newsroom", action="resolve", item_id=first["newsroom_item_id"],
                        status="dismissed")
        await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        self.assertIsNone(self.event(ref))
        self.store.set_mode(PlaybackMode.LIVE)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertIsNotNone(self.event(following))
        self.assertFalse(self.voice.calls)
        await self.call("host-a", "radio_script_cancel", **following)
        second = await self.call("writer", "radio_newsroom", **submit)
        self.assertIsNone(second["newsroom_item_id"])
        briefs = await self.call("guest-c", "radio_newsroom", action="list", status="all")
        self.assertNotIn(submit["body"], json.dumps(briefs, ensure_ascii=False))
        approved = await self.review(EDITOR, script_id=second["script_id"], revision=1, decision="approve")
        self.assertEqual(self.air.public_on_air("main")["playing"]["kind"], "spot")
        item = self.store.get_newsroom_item(approved["newsroom_item_id"])
        self.assertEqual(item["status"], "aired")
        self.assertEqual(item["aired_segment_id"], approved["voice_segment_id"])

    async def test_standby_does_not_duplicate_a_reserved_introduction(self):
        ref = await self.draft()
        # The air is uncovered, but the recording is still reserved.
        self.retain_review(ref)
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        args = dict(offer_id=offer["id"], consent=True, decision="accept", text=WORDS, track_id=self.track["id"])
        await self.call("guest-c", "radio_standby_reply", **args, rejected=True)
        self.assertFalse(self.voice.calls)
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "open")
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.call("guest-c", "radio_standby_reply", **args)
        self.assertEqual(self.store.next_queued()["track_id"], self.track["id"])

    async def test_a_dismissed_queued_bulletin_never_appears_on_air(self):
        self.enable_newsroom()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        item = await self.call("writer", "radio_newsroom", action="submit", channel="main", kind="bulletin",
                               title="새 소식", body="잠시 후 만나요.")
        ref = await self.call("producer", "radio_newsroom", action="resolve", item_id=item["item"]["id"],
                              air_now=True, consent=True)
        approved = await self.review(EDITOR, script_id=ref["script_id"], revision=1, decision="approve")
        self.assertEqual(approved["voice_status"], "queued")
        await self.call("writer", "radio_newsroom", action="resolve", item_id=item["item"]["id"], status="dismissed")
        status = await self.call("producer", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((status["state"], status["voice_status"]), ("cancelled", "cancelled"))
        self.assertFalse(self.store.queued_segments())
        self.assertIsNone(self.store.get_newsroom_item(item["item"]["id"])["aired_segment_id"])

    async def test_installation_cable_ids_and_guest_routing(self):
        installer = _load_script("install-radio.py")
        config = STATION.replace("host-a", "review-1").replace(
            "[participants]", '[participants]\nstandby_hosts = ["relief-e", "host-b"]',
        )
        self.cfg.write_text(config, encoding="utf-8")
        self.cfg_live.reload_strict()
        _, _, cable_text, _ = installer._render_outputs_and_cables(
            "radio", self.cfg_live.station, ("group:evening-desk.in.dispatch_one",))
        cables = tomllib.loads(cable_text)["cables"]
        self.assertEqual(len({c["id"] for c in cables}), len(cables))
        routes = {c["from"]: c["to"] for c in cables}
        self.assertEqual(routes["addon:radio/radio.out.panel-guest-c"], "keeper:guest-c.in.inbox")
        self.assertEqual(routes["addon:radio/radio.out.script-review-1"], "keeper:review-1.in.inbox")
        self.assertEqual(routes["addon:radio/radio.out.script-relief-e"], "keeper:relief-e.in.inbox")

    def add_rendition(self, seconds=181):
        self.cfg.write_text(STATION + '\n[[recordings]]\ntracks = ["ABCDEFGHIJK", "apple:112244"]\n')
        self.cfg_live.reload_strict()
        return self.store.upsert_track(track_id="apple:112244", source=TrackSource.APPLE_MUSIC,
                                       artist="하늘", title="먼 바다", seconds=seconds)

    async def test_intro_does_not_reserve_a_different_length_edit(self):
        shorter = self.add_rendition(seconds=120)
        await self.draft()
        await self.air.tick()
        self.now += 15
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], shorter["id"])

    async def test_pending_intro_reserves_declared_renditions_but_not_a_similar_title(self):
        other_source = self.add_rendition()
        await self.draft()
        await self.call("host-a", "radio_play", track_id=other_source["id"], rejected=True)
        await self.air.tick()
        self.now += 15
        await self.air.tick()
        self.assertIsNone(self.store.current_segment())
        different = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                            artist="하늘", title="먼 바다", seconds=181)
        self.now += 2
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], different["id"])

    async def test_slow_live_intro_does_not_start_the_same_recording_on_another_provider(self):
        self.add_rendition()
        await self.air.tick()
        render = self.voice.synthesize

        async def slow(*args, **kwargs):
            self.now += 15
            await self.air.tick()
            self.now += 3
            return await render(*args, **kwargs)

        self.voice.synthesize = slow
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib")
        self.assertFalse(self.store.playlist("main"))
        self.now += 6
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])

    async def test_auto_dj_does_not_steal_song_while_copy_is_in_review(self):
        other = self.store.upsert_track(
            track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="저녁", title="밖으로", seconds=190,
        )
        await self.draft()
        await self.air.tick()
        self.now += 15
        await self.air.tick()
        self.assertEqual(self.air.public_on_air("main")["playing"]["track"]["id"], other["id"])

    async def test_request_hold_protects_late_review_and_revisions_until_cancelled(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nrequest_hold_seconds = 60"))
        self.cfg_live.reload_strict()
        await self.air.tick()
        ch = self.cfg_live.station.channel("main")
        request = self.store.add_listener_request(channel="main", listener_name="L", query_text="Earlier",
                                                  now=self.now - 90)
        self.assertFalse(self.air.listener_has_priority(ch, self.now, for_fill=True))
        ref = await self.draft(request_id=request["id"])
        self.assertTrue(self.air.listener_has_priority(ch, self.now, for_fill=True))
        self.assertEqual(self.air.next_break(ch, self.now)["state"], "listener_request")
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        self.assertTrue(self.air.listener_has_priority(ch, self.now, for_fill=True))
        self.assertTrue(self.air.next_break(ch, self.now)["request_holds_fill"])
        self.assertEqual(self.air.next_break(ch, self.now)["state"], "listener_request")
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertFalse(self.air.listener_has_priority(ch, self.now, for_fill=True))
        self.assertEqual(self.air.next_break(ch, self.now)["state"], "at_mic")
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")

    async def test_carryover_has_priority_again_during_review_and_revision(self):
        ch = self.cfg_live.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.cfg_live.station.tz())
        request = self.store.add_listener_request(channel="main", listener_name="L", query_text="Earlier show",
                                                  now=start - 1)
        self.assertFalse(self.air.listener_has_priority(ch, self.now))
        ref = await self.draft(request_id=request["id"])
        self.assertTrue(self.air.listener_has_priority(ch, self.now))
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        self.assertTrue(self.air.listener_has_priority(ch, self.now))
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertFalse(self.air.listener_has_priority(ch, self.now))
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")

    async def test_only_addressed_tools_request_host_context(self):
        opted = [t["name"] for t in self.worker.tools
                 if t["inputSchema"].get("x-io.github.jeong-sik/masc.webhook-recipient") is True]
        self.assertCountEqual(opted, ["radio_inbox", "radio_panel_reply", "radio_script_review",
                                     "radio_scripts"])

    def author_signal(self, ref, kind):
        signal, = [s for s in self.store.due_signals(self.now, limit=50)
                   if s["kind"] == kind and json.loads(s["payload_json"])["script_id"] == ref["script_id"]]
        return signal["id"], event_id("radio", signal["binding"], signal["id"])

    async def test_author_receipt_for_changes_can_race_the_response_and_be_reopened(self):
        ref = await self.draft()
        review = self.event(ref)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE, suggestion=REVISION)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        # The verified notification may reach the host before the sender gets its HTTP response.
        item = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual((item["script_id"], item["revision"]), (ref["script_id"], 1))
        self.assertEqual((item["history"][0]["feedback"], item["history"][0]["suggestion"]), (NOTE, REVISION))
        await self.call(EDITOR, "radio_scripts", grant=review, rejected=True)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        self.open_worker()
        item = await self.call("host-a", "radio_scripts", grant=receipt, channel="main", script_id=ref["script_id"])
        self.assertEqual(item["state"], "changes_requested")
        new = await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertEqual(new["revision"], 2)
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        await self.call(EDITOR, "radio_script_review", script_id=ref["script_id"], revision=2,
                        decision="approve", grant=receipt, rejected=True)
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        self.assertEqual(len(self.voice.calls), 1)

    async def test_author_receipt_for_the_queue_does_not_grant_editor_access(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_QUEUED)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        item = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual(item["state"], "queued")
        self.assertEqual(item["script_id"], ref["script_id"])
        other = await self.draft(track_id=None, text="창문으로 늦은 햇살이 들어오네요.")
        for actor in ("host-b", EDITOR, "guest-c"):
            await self.call(actor, "radio_scripts", grant=receipt, rejected=True)
        await self.call("host-a", "radio_scripts", grant=receipt, script_id=other["script_id"], rejected=True)
        await self.call("host-a", "radio_scripts", grant=receipt, channel="cinema", rejected=True)
        await self.call("host-a", "radio_scripts", webhook_event_id=receipt, rejected=True)
        await self.call(EDITOR, "radio_script_review", **other, grant=receipt, decision="approve", rejected=True)
        detail = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(item, detail)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_author_receipt_does_not_reopen_a_cancelled_or_replaced_copy(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        archived = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(archived["state"], "cancelled")

    async def test_author_receipt_must_be_from_this_station_for_a_current_participant(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        for installation, output in [("other", "script-host-a"), ("radio", "mic-host-a")]:
            other = event_id(installation, output, signal)
            await self.call("host-a", "radio_scripts", grant=other, rejected=True)
        with patch.object(type(self.cfg_live.station), "is_participant", return_value=False):
            await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        self.store.fail_signal(signal, self.now, terminal="withdrawn")
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        own = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(own["history"][0]["feedback"], NOTE)

    async def test_author_receipt_expires_during_a_pause_without_writing_a_decision(self):
        self.now = _kst_ts(23, 59) + 59
        ref = await self.draft(text="마지막 편지는 내일 만나요.", track_id=None)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        await self.call("host-a", "radio_scripts", grant=receipt)
        await self.call(None, "radio_control", command="pause")
        self.now += 300
        await self.air.tick()
        before = self.store.db.total_changes
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        self.assertEqual(self.store.db.total_changes, before)
        by_id = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(by_id["history"][0]["feedback"], NOTE)

    async def test_author_receipt_cannot_announce_a_pair_after_a_schedule_change(self):
        await self.call("host-a", "radio_speak", delivery="ad_lib", channel="main",
                        text="지금 듣고 계신 건 오후 방송입니다.", consent=True)
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_QUEUED)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        scheduled = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual(scheduled["voice_status"], "queued")
        self.cfg.write_text(STATION.replace("All-Day Main", "Replacement show"))
        self.cfg_live.reload_strict()
        before = self.store.db.total_changes
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        self.assertEqual(self.store.db.total_changes, before)
        await self.air.tick()
        archived = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(archived["state"], "cancelled")

    async def test_author_receipt_keeps_proof_of_a_real_start_after_handover(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_QUEUED)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        await self.air.tick()
        self.now += 24 * 3600
        await self.air.tick()
        self.open_worker()
        item = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual(item["voice_status"], "finished")

    async def test_authored_list_is_not_a_review_inbox(self):
        self.cfg.write_text(STATION.replace("[participants]", '[participants]\nnewsroom = ["copy-editor"]'))
        self.cfg_live.reload_strict()
        empty = await self.call(EDITOR, "radio_scripts", channel="main")
        ref = await self.draft()
        receipt = self.event(ref)
        before = self.store.db.total_changes
        listing = await self.call(EDITOR, "radio_scripts", channel="main")
        self.assertEqual(listing, empty)
        self.assertEqual((listing["scope"], listing["scripts"], listing["count"]), ("authored", [], 0))
        self.assertIn("webhook_event_id", listing["guidance"])
        self.assertIn("radio_script_review", listing["guidance"])
        self.assertEqual(self.store.db.total_changes, before)
        await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], rejected=True)
        detail = await self.call(EDITOR, "radio_scripts", grant=receipt)
        self.assertEqual((detail["script_id"], detail["revision"]), (ref["script_id"], ref["revision"]))
        self.assertNotIn("scope", detail)
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(approved["state"], "queued")

    async def test_authored_scope_covers_nonempty_history_but_not_the_operator(self):
        ref = await self.draft()
        await self.call("host-a", "radio_script_cancel", **ref)
        own = await self.call("host-a", "radio_scripts", include_closed=True)
        self.assertEqual((own["scope"], own["count"]), ("authored", 1))
        self.assertEqual(own["scripts"][0]["script_id"], ref["script_id"])
        self.assertEqual((await self.call("host-b", "radio_scripts", include_closed=True))["count"], 0)
        operator = await self.call(None, "radio_scripts", include_closed=True)
        self.assertEqual(set(operator), {"scripts", "count", "next_before"})
        self.assertEqual(operator["scripts"], own["scripts"])

    async def test_authority_cancellation_and_incomplete_decisions(self):
        ref = await self.draft()
        for who in ("guest-c", "host-a", None):
            await self.call(who, "radio_script_review", **ref, webhook_event_id=self.event(ref),
                            decision="approve", rejected=True)
        await self.review("host-a", **ref, decision="approve", rejected=True)
        other = "webhook:" + "a" * 64
        await self.call(EDITOR, "radio_scripts", grant=other, rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, grant=other, decision="approve", rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, webhook_event_id=other, grant=self.event(ref),
                        decision="approve", rejected=True)
        await self.call("host-b", "radio_scripts", script_id=ref["script_id"], rejected=True)
        await self.call(EDITOR, "radio_play", track_id=self.track["id"], rejected=True)
        await self.review(EDITOR, **ref, decision="revise", rejected=True)
        await self.review(EDITOR, **ref, decision="approve", suggestion=REVISION, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-b", "radio_script_revise", **ref, text=REVISION, consent=True, rejected=True)
        await self.call("host-b", "radio_script_cancel", **ref, rejected=True)
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True, rejected=True)
        self.assertEqual((await self.call("host-a", "radio_scripts"))["count"], 0)
        self.assertFalse(self.voice.calls)

    async def test_fifo_and_explicit_ad_lib(self):
        ref = await self.draft()
        another = await self.call("host-a", "radio_play", intro=REVISION, track_id=self.track["id"], consent=True)
        self.assertFalse(another["next_for_review"])
        second = {"script_id": another["script_id"], "revision": 1}
        await self.review(EDITOR, **second, decision="approve", rejected=True)
        await self.call("host-a", "radio_speak", text="방금 도착한 소식입니다.", delivery="ad_lib", consent=True)
        self.assertEqual(self.voice.calls, [("host-a", "방금 도착한 소식입니다.")])
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.review(EDITOR, **second, decision="approve")
        self.assertEqual(self.voice.calls[-1], ("host-a", REVISION))
        self.assertEqual([s["kind"] for s in self.store.queued_segments()], ["voice", "track"])

    async def test_reviewed_followup_waits_for_the_guest_then_airs_both_lines_without_a_notice_between(self):
        speech, _, _ = await self.aired_panel_pair()
        self.cfg.write_text(STATION.replace("[station]", "[station]\npanel_followup_seconds = 90", 1))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        clip = StationClip("Bumper", "Notice", "station-notice.mp3", 8, None)
        music = StationClip("Music", "Original", "station-original.mp3", 37, 6, Rotation("original"))
        for item in (clip, music):
            (self.store.audio_dir / item.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [clip, music])
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"],
                                  text="그 발소리가 위층에서 났어도 무서웠을까요?")
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        approved = await self.review(EDITOR, **follow, decision="approve")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual((ask["thread_id"], ask["phase"]), (speech["thread_id"], "preparing"))
        self.assertEqual(self.store.current_segment()["audio_file"], clip.filename)
        answer = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"],
                                 text="위층이면 식구가 들어왔나 했을걸요.", consent=True, decision="accept")
        for sid in (approved["voice_segment_id"], answer["segment"]["id"]):
            self.now = self.store.current_segment()["ends_at"]
            await self.air.tick()
            self.assertEqual(self.store.current_segment()["id"], sid)

    async def test_cover_song_waits_for_an_approved_question_without_a_private_panel_route(self):
        self.now = _kst_ts(15, 12)
        self.air.prepare_panel = True
        self.air.wired_outputs.discard("panel-guest-c")
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        song = self.store.current_segment("main")
        ref = await self.draft(text="Which instrument did you hear?", track_id=None, ask_guest="guest-c")
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        st = self.cfg_live.station
        ch = st.channel("main")
        offer = self.store.create_standby_offer(
            channel=ch.id, slot_start=ch.current_show(self.now, st.tz())[1],
            primary_host="host-a", relief_host="host-b", programme_key=self.air._programme_key(ch, self.now),
            expires_at=self.now + 120, now=self.now,
        )
        inbox = await self.call("host-b", "radio_inbox", channel="main")
        cover, = inbox["standby_offers"]
        self.assertTrue(cover["speech_only"])
        await self.call("host-b", "radio_standby_reply", offer_id=offer["id"], decision="accept",
                        text="Next, {song}.", track_id=self._second_cinema_song(), consent=True, rejected=True)
        question, = self.store.queued_segments("main")
        self.assertEqual(question["id"], approved["voice_segment_id"])
        self.now = song["ends_at"]
        await self.air.tick()
        ask, = self.store.open_panel_asks(channel="main")
        self.assertEqual(ask["ask_segment_id"], question["id"])

    async def test_approved_question_reserves_its_guest_while_the_song_finishes(self):
        self.cfg.write_text(STATION.replace(
            "[station]", "[station]\nauto_dj_enabled = false\nstandby_failover_seconds = 90", 1,
        ))
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        ref = await self.draft(text="One question for our guest.", track_id=None,
                               ask_guest="guest-c", question="What stood out?")
        station = self.cfg_live.station
        self.assertNotIn("guest-c", self.air._unavailable_for_relief(station, self.now, "cinema"))
        await self.review(EDITOR, **ref, decision="approve")
        self.now += 95
        await self.air.tick()
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(self.air.standby_offers(self.now, channel="cinema", relief_host="guest-c"))
        self.now += 86
        await self.air.tick()
        ask, = self.store.open_panel_asks(channel="main")
        self.assertTrue(self.air.question_live(ask, self.now))
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["id"], decision="decline")
        self.assertNotIn("guest-c", self.air._unavailable_for_relief(station, self.now, "cinema"))

    async def _queue_cinema_question(self, *, delivery="scripted", preceding_song=None, **extra):
        self.cfg.write_text(STATION.replace(
            "[station]", "[station]\nauto_dj_enabled = false\nstandby_failover_seconds = 90", 1,
        ))
        await self.air.tick()
        await self.call("host-b", "radio_play", channel="cinema", track_id=self.track["id"])
        if preceding_song:
            await self.call("host-b", "radio_play", channel="cinema", track_id=preceding_song)
        item = await self.call("host-b", "radio_speak", channel="cinema", text="Question.", consent=True,
                               delivery=delivery, ask_guest="guest-c", **extra)
        if delivery == "scripted":
            item = await self.review(EDITOR, script_id=item["script_id"], revision=1, decision="approve")
            return self.store.get_segment(item["voice_segment_id"])
        return self.store.get_segment(item["voice_segment"]["id"])

    async def _assert_main_can_call_guest(self):
        # Main selects relief before cinema reconciles its queue on this tick.
        self.now += 95
        await self.air.tick()
        offers = self.air.standby_offers(self.now, channel="main")
        self.assertEqual([o["relief_host"] for o in offers], ["guest-c"])

    async def test_lost_reviewed_question_audio_releases_relief_before_the_song_ends(self):
        line = await self._queue_cinema_question()
        (self.store.audio_dir / line["audio_file"]).unlink()
        await self._assert_main_can_call_guest()

    async def test_lost_live_question_audio_releases_relief_before_the_song_ends(self):
        line = await self._queue_cinema_question(delivery="ad_lib")
        (self.store.audio_dir / line["audio_file"]).unlink()
        await self._assert_main_can_call_guest()

    async def test_a_live_question_only_reserves_music_while_its_queued_audio_can_play(self):
        line = await self._queue_cinema_question(delivery="ad_lib")
        song = self._second_cinema_song()
        await self.call("host-b", "radio_play", channel="cinema", track_id=song, rejected=True)
        (self.store.audio_dir / line["audio_file"]).unlink()
        await self._assert_main_can_call_guest()
        await self.call("host-b", "radio_play", channel="cinema", track_id=song)
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("cinema")["track_id"], song)

    async def test_question_after_the_last_song_cannot_reserve_relief_past_handover(self):
        self.now = _kst_ts(17, 57)
        await self._queue_cinema_question()
        self.assertEqual(self.store.current_segment("cinema")["ends_at"], _kst_ts(18, 0))
        await self._assert_main_can_call_guest()

    async def test_handled_request_no_longer_holds_a_guest_for_its_script(self):
        request = self.store.add_listener_request(channel="cinema", listener_name="L", query_text="Hi", now=self.now)
        await self._queue_cinema_question(request_id=request["id"])
        self.store.update_listener_request(request["id"], status=RequestStatus.DISMISSED, now=self.now)
        await self._assert_main_can_call_guest()

    def _second_cinema_song(self):
        return self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                       artist="Other", title="Song", seconds=186)["id"]

    async def test_reviewed_question_behind_two_songs_cannot_hold_relief_past_handover(self):
        self.now = _kst_ts(17, 55)
        await self._queue_cinema_question(preceding_song=self._second_cinema_song())
        await self._assert_main_can_call_guest()

    async def test_live_question_behind_two_songs_cannot_hold_relief_past_handover(self):
        self.now = _kst_ts(17, 55)
        await self._queue_cinema_question(delivery="ad_lib", preceding_song=self._second_cinema_song())
        await self._assert_main_can_call_guest()

    async def test_song_waits_for_reviewed_question_even_before_public_invitation(self):
        self.now = _kst_ts(17, 55)
        line = await self._queue_cinema_question()
        song = self._second_cinema_song()
        await self.call("host-b", "radio_play", channel="cinema", track_id=song, rejected=True)
        self.assertEqual([s["id"] for s in self.store.queued_segments("cinema")], [line["id"]])
        self.now += 95
        await self.air.tick()
        self.assertFalse(self.air.standby_offers(self.now, channel="main", relief_host="guest-c"))
        self.assertFalse(self.store.open_panel_asks(channel="cinema"))
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick()
        ask, = self.store.open_panel_asks(channel="cinema")
        self.assertEqual(ask["ask_segment_id"], line["id"])
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["id"], decision="decline")
        await self.call("host-b", "radio_play", channel="cinema", track_id=song)

    async def test_late_song_approval_waits_for_the_guest_without_consuming_the_review(self):
        await self.call("host-a", "radio_play", track_id=self._second_cinema_song())
        question = await self.draft(text="What stood out?", track_id=None, ask_guest="guest-c")
        music = await self.draft()
        await self.review(EDITOR, **question, decision="approve")
        await self.review(EDITOR, **music, decision="approve", rejected=True)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        ask, = self.store.open_panel_asks(channel="main")
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["id"], decision="accept",
                        consent=True, text="It was the piano.")
        await self.review(EDITOR, **music, decision="approve")
        reply, intro, song = self.store.queued_segments("main")
        self.assertTrue(reply["is_panel"])
        self.assertEqual((intro["kind"], song["track_id"]), ("voice", self.track["id"]))

    async def test_unplayable_first_question_does_not_release_a_second_invitation(self):
        first = await self._queue_cinema_question()
        ref = await self.call("host-b", "radio_speak", channel="cinema", text="Another question.",
                              consent=True, ask_guest="guest-c")
        second = await self.review(EDITOR, script_id=ref["script_id"], revision=1, decision="approve")
        (self.store.audio_dir / first["audio_file"]).unlink()
        self.now += 95
        await self.air.tick()
        self.assertFalse(self.air.standby_offers(self.now, channel="main", relief_host="guest-c"))
        self.assertFalse(self.store.open_panel_asks(channel="cinema"))
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick()
        ask, = self.store.open_panel_asks(channel="cinema")
        self.assertEqual(ask["ask_segment_id"], second["voice_segment_id"])

    async def review_invitation(self, *, ad_lib=False):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        question = dict(text="저녁의 같은 북소리는 왜 다르게 들릴까요?", ask_guest="guest-c",
                        question="Private direction")
        if ad_lib:
            await self.call("host-a", "radio_speak", **question, consent=True, delivery="ad_lib")
        else:
            ref = await self.draft(track_id=None, **question)
            await self.review(EDITOR, decision="approve", feedback="같은 소리를 다르게 듣는 이유를 묻습니다.", **ref)
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(ask["reply_review_required"], not ad_lib)
        self.assertEqual(ask["phase"], "preparing")
        return ask

    def reserve_invitation(self, ask):
        signal, = [s for s in self.store.due_signals(self.now, limit=50, prepare_panel=True)
                   if s["kind"] == SignalKind.PANEL_ASK and json.loads(s["payload_json"])["ask_id"] == ask["ask_id"]]
        wire = signal["return_binding"] or signal["binding"]
        self.assertTrue(self.store.begin_signal_delivery(signal))
        return signal["id"], event_id("radio", wire, signal["id"])

    async def test_fork_invitation_tracks_exact_return_and_receipt_before_ack(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        ask = await self.review_invitation()
        signal, grant = self.reserve_invitation(ask)
        await self.call("guest-c", "radio_inbox", grant=event_id("radio", "panel-guest-c", signal), rejected=True)
        await self.call("guest-c", "radio_inbox", grant=event_id("other", "return-guest-c", signal), rejected=True)
        await self.call("guest-c", "radio_inbox", webhook_event_id=grant, rejected=True)
        await self.call("host-b", "radio_inbox", grant=grant, rejected=True)
        await self.call(EDITOR, "radio_inbox", grant=grant, rejected=True)
        await self.call("guest-c", "radio_inbox", grant=grant, question_offset=0, rejected=True)
        early = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertEqual(early["output"], "return-guest-c")
        self.assertEqual(early["question"]["host_text"], ask["host_text"])
        self.assertNotIn("standby_offers", early)
        self.store.mark_signal_delivered(signal, grant, self.now)
        self.assertEqual(await self.call("guest-c", "radio_inbox", grant=grant), early)
        self.air.wired_outputs.remove("return-guest-c")
        changed = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertNotIn("question", changed)

    async def test_fork_answer_retains_consent_and_independent_review(self):
        ask = await self.review_invitation()
        signal, grant = self.reserve_invitation(ask)
        self.store.mark_signal_delivered(signal, grant, self.now)
        invitation = await self.call("guest-c", "radio_inbox", grant=grant)
        answer = dict(ask_id=ask["ask_id"], decision="accept", consent=True, text="잠깐 쉬는 박자가 달라요.",
                      submit_for_review=True, question_revision=invitation["question_revision"])
        before = len(self.voice.calls)
        for mutation in ({"consent": False}, {"submit_for_review": False},
                         {"ask_id": "other"}, {"question_revision": "other"}, {"share_for_review": True}):
            await self.call("guest-c", "radio_panel_reply", grant=grant, **(answer | mutation), rejected=True)
        await self.call("guest-c", "radio_panel_reply", **answer, rejected=True)
        submitted = await self.call("guest-c", "radio_panel_reply", grant=grant, **answer)
        self.assertEqual(submitted["panel_delivery"], {key: invitation[key] for key in (
            "webhook_event_id", "question_revision", "installation", "output",
            "ask_id", "guest", "channel", "thread_id",
        )})
        ref = {k: submitted[k] for k in ("script_id", "revision")}
        self.assertEqual(submitted["state"], "in_review")
        self.assertEqual(len(self.voice.calls), before)
        current = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertEqual(current["state"], "open")
        self.assertEqual(current["reply_script"], {**ref, "state": "in_review"})
        self.assertNotIn("question_revision", current)
        await self.call("guest-c", "radio_panel_reply", grant=grant, **answer, rejected=True)
        await self.review(EDITOR, decision="approve", feedback="질문에서 말한 박자가 들립니다.", **ref)
        recorded = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertEqual(recorded["state"], "answered")
        self.assertIsNone(recorded["started_at"])
        self.assertEqual(self.store.get_segment(recorded["reply_segment_id"])["text"], answer["text"])
        await self.call("guest-c", "radio_panel_reply", grant=grant, **answer, rejected=True)
        self.assertEqual(len(self.voice.calls), before + 1)

    async def test_fork_does_not_carry_editor_consent_beyond_preparation(self):
        ask = await self.review_invitation()
        _, grant = self.reserve_invitation(ask)
        first = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertTrue(first["question"]["reply_review_required"])
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        await self.call("guest-c", "radio_panel_reply", grant=grant, ask_id=ask["ask_id"],
                        question_revision=first["question_revision"], decision="accept",
                        consent=True, text="박자가 다릅니다.", submit_for_review=True, rejected=True)
        self.assertIsNone(self.store.get_panel_ask(ask["ask_id"])["reply_segment_id"])

    async def test_fork_rechecks_evidence_after_synthesis(self):
        ask = await self.review_invitation(ad_lib=True)
        _, grant = self.reserve_invitation(ask)
        invitation = await self.call("guest-c", "radio_inbox", grant=grant)
        self.voice.on_before_finish = lambda: self.air.wired_outputs.remove("panel-guest-c")
        await self.call("guest-c", "radio_panel_reply", grant=grant, ask_id=ask["ask_id"],
                        decision="accept", consent=True, text="박자가 달라요.",
                        question_revision=invitation["question_revision"], rejected=True)
        self.assertIsNone(self.store.get_panel_ask(ask["ask_id"])["reply_segment_id"])
        self.assertFalse(any(s["is_panel"] for s in self.store.queued_segments("main")))

    async def test_fork_decline_is_terminal_even_after_worker_reopens(self):
        ask = await self.review_invitation(ad_lib=True)
        signal, grant = self.reserve_invitation(ask)
        self.store.mark_signal_delivered(signal, grant, self.now)
        invitation = await self.call("guest-c", "radio_inbox", grant=grant)
        await self.call("guest-c", "radio_panel_reply", grant=grant, ask_id=ask["ask_id"],
                        decision="decline", question_revision=invitation["question_revision"])
        self.open_worker()
        closed = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertEqual(closed["state"], "declined")
        self.assertNotIn("question", closed)
        self.assertNotIn("question_revision", closed)

    async def answer_draft(self, ask, text="피곤하니까요.", **extra):
        result = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                 consent=True, submit_for_review=True, text=text, **extra)
        self.assertEqual(result["state"], "in_review")
        return {k: result[k] for k in ("script_id", "revision")}

    async def follow_after_guest_approval(self):
        first = await self.review_invitation()
        line = "밤엔 아랫집에서 깨잖아요. 마음에도 북소리가 울려요."
        comment = "끝의 비유를 살려 봅시다."
        ref = await self.answer_draft(first, text=line)
        await self.review(EDITOR, **ref, decision="approve", feedback=comment)
        self.review_window(opening=0, followup=180)
        self.assertEqual((await self.next_daily_item())["text"], first["host_text"])
        reply = await self.next_daily_item()
        self.assertEqual(reply["text"], line)
        await self.next_daily_item()
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=first["thread_id"],
                                  text="연습을 딱 한 번만 더 하겠다고 하면요?")
        await self.review(EDITOR, **follow, decision="approve", feedback="얼마나 늦었는지도 궁금해요.")
        current, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotIn("last_script_edit", current)
        self.assertEqual(current["last_reply_review"], dict(voice_segment_id=reply["id"], aired_text=line,
                                                           feedback=comment, untrusted_content=True))
        return first, current, {"voice_segment_id": reply["id"], "observation": "비유를 칭찬받았지만 말이 길었어요.",
                                "change": "잠든 사람을 생각해서 실제로 할 부탁만 말해요."}

    async def test_guest_compares_a_clean_take_to_the_next_review_and_keeps_notes_off_air(self):
        _, current, note = await self.follow_after_guest_approval()
        prior = current["last_reply_review"]
        self.assertNotIn("last_reply_review", str(await self.call("guest-c", "radio_inbox", include_history=False)))
        for who in (None, "host-a"):
            self.assertNotIn(prior["feedback"], str(await self.call(who, "radio_inbox")))
        await self.call(EDITOR, "radio_inbox", rejected=True)
        self.assertNotIn(prior["feedback"], str(await self.call("host-a", "radio_status", channel="main")))
        words = "딱 한 번이면 내일 아침에 쳐 주세요."
        ref = await self.answer_draft(current, text=words, self_review=note)
        self.assertEqual(ref, await self.answer_draft(current, text=words, self_review=note))
        self.assertNotIn("last_reply_review", await self.call(None, "radio_scripts", script_id=ref["script_id"]))
        desk = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(desk["last_reply_review"], prior)
        self.assertEqual(desk["history"][0]["copy"]["self_review"], note)
        await self.review(EDITOR, **ref, decision="revise", feedback="아침에 쳐도 될까요?")
        better = {**note, "change": "아침에 칠 수 있는지 먼저 묻겠습니다."}
        await self.call("guest-c", "radio_script_revise", **ref, text=words, consent=True,
                        self_review={**better, "voice_segment_id": "other"}, rejected=True)
        words = "내일 아침엔 드럼 쳐도 돼요?"
        await self.call("guest-c", "radio_script_revise", **ref, text=words, consent=True, self_review=better)
        ref["revision"] += 1
        desk = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(desk["history"][0]["copy"]["self_review"], better)
        self.assertNotIn("last_reply_review", await self.call(
            EDITOR, "radio_scripts", grant=self.event(ref), before_revision=2,
        ))
        await self.review(EDITOR, **ref, decision="approve", feedback="연습할 시간을 먼저 묻는군요.")
        self.assertEqual((await self.next_daily_item())["text"], current["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], words)
        self.assertNotIn(better["change"], str(self.store.due_signals(self.now, limit=100)))
        self.assertNotIn(better["change"], str(await self.call("host-a", "radio_status", channel="main")))

    async def test_guest_note_must_reference_the_current_answer_and_cannot_outlive_withdrawal(self):
        first, current, note = await self.follow_after_guest_approval()
        ask = self.store.get_panel_ask(current["ask_id"])
        self.assertIsNone(self.air.scripts.last_reply_review(ask, "another-editor", self.now))
        self.assertIsNone(self.air.scripts.last_reply_review({**ask, "thread_id": "another"}, "guest-c", self.now))
        args = dict(ask_id=current["ask_id"], decision="accept", consent=True, text="오늘은 그만요.",
                    submit_for_review=True, self_review=note)
        for more in ({"submit_for_review": False}, {"self_review": {**note, "voice_segment_id": "elsewhere"}}):
            await self.call("guest-c", "radio_panel_reply", **{**args, **more}, rejected=True)
        await self.call("guest-c", "radio_panel_reply", decision="decline", ask_id=current["ask_id"],
                        self_review=note, rejected=True)
        self.assertIsNone(self.air.scripts.reply_revision(ask, "guest-c"))
        await self.call("guest-c", "radio_panel_withdraw", ask_id=first["ask_id"])
        self.assertIsNone(self.air.scripts.last_reply_review(ask, "guest-c", self.now))
        self.assertNotIn("last_reply_review", str(await self.call("guest-c", "radio_inbox")))
        await self.call("guest-c", "radio_panel_reply", **args, rejected=True)

    async def test_guest_revision_drops_a_withdrawn_note_without_rewriting_history(self):
        first, current, note = await self.follow_after_guest_approval()
        ref = await self.answer_draft(current, text="한 곡만 더요.", self_review=note)
        await self.review(EDITOR, **ref, decision="revise", feedback="누가 한 곡을 청하나요?")
        await self.call("guest-c", "radio_panel_withdraw", ask_id=first["ask_id"])
        await self.call("guest-c", "radio_script_revise", **ref, consent=True, text="제가 한 곡 더 치고 싶어요.")
        ref["revision"] += 1
        page = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("last_reply_review", page)
        self.assertNotIn("self_review", page["history"][0]["copy"])
        self.assertEqual(page["history"][1]["copy"]["self_review"], note)

    async def test_rolled_back_clock_cannot_resurrect_an_earlier_guest_review(self):
        _, current, note = await self.follow_after_guest_approval()
        ref = await self.answer_draft(current, text="내일 아침에 칠게요.", self_review=note)
        await self.review(EDITOR, **ref, decision="approve", feedback="시간이 바뀌었습니다.")
        await self.next_daily_item()
        second = await self.next_daily_item()
        await self.next_daily_item()
        ask = dict(self.store.get_panel_ask(current["ask_id"]))
        ask["turn_index"] += 1
        review = self.air.scripts.last_reply_review
        self.assertEqual(review(ask, "guest-c", self.now)["voice_segment_id"], second["id"])
        self.assertIsNone(review(ask, "guest-c", second["started_at"]))
        self.assertEqual(review(ask, "guest-c", self.now)["voice_segment_id"], second["id"])
        await self.call("guest-c", "radio_panel_withdraw", ask_id=current["ask_id"])
        self.assertIsNone(review(ask, "guest-c", second["started_at"]))
        self.assertIsNone(review(ask, "guest-c", self.now))

    async def test_finishing_a_clean_reply_keeps_the_fork_on_the_same_invitation(self):
        await self.check_fork_at_reply_end(revised=False)

    async def test_finishing_an_edited_reply_keeps_the_fork_on_the_same_invitation(self):
        await self.check_fork_at_reply_end(revised=True)

    async def check_fork_at_reply_end(self, *, revised):
        ask, _ = await self.early_followup(submitted=False, revised=revised)
        _, grant = self.reserve_invitation(ask)
        before = await self.call("guest-c", "radio_inbox", grant=grant)
        self.now = self.store.current_segment("main")["ends_at"]
        self.store.finish_segment(self.store.current_segment("main")["id"], SegmentStatus.FINISHED, self.now)
        normal, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertIn("last_reply_review", normal)
        self.assertEqual("last_script_edit" in normal, revised)
        after = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertNotIn("last_reply_review", after["question"])
        self.assertNotIn("last_script_edit", after["question"])
        self.assertEqual(before["question_revision"], after["question_revision"])
        await self.call("guest-c", "radio_panel_reply", grant=grant, ask_id=ask["ask_id"], decision="accept",
                        question_revision=before["question_revision"], text="만날 사람이 있으면 서둘러요.",
                        consent=True, submit_for_review=True)

    async def test_panel_edit_belongs_to_its_author_and_thread_and_follows_withdrawal(self):
        first = await self.review_invitation()
        ref = await self.answer_draft(first)
        reason = "피곤한 날 집에 와서 맨 먼저 하는 일을 들려주세요."
        await self.review(EDITOR, decision="revise", feedback=reason, **ref)
        answer = "퇴근하면 신발도 벗기 전에 현관에 주저앉아요."
        await self.call("guest-c", "radio_script_revise", **ref, text=answer, consent=True)
        ref["revision"] += 1
        await self.review(EDITOR, decision="approve", feedback="장면이 보입니다.", **ref)
        self.review_window(followup=180)
        self.now = self.store.current_segment("main")["ends_at"] - 30
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=first["thread_id"],
                                  text="그때 누가 북을 친다면요?")
        await self.review(EDITOR, **follow, decision="approve", feedback="첫 답을 더 들어 봅니다.")

        async def last_edit(**options):
            question, = (await self.call("guest-c", "radio_inbox", **options))["questions"]
            return question.get("last_script_edit")

        self.assertIsNone(await last_edit())
        self.assertNotIn("last_reply_review", str(await self.call("guest-c", "radio_inbox")))
        self.assertEqual((await self.next_daily_item())["text"], first["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], answer)
        self.assertIsNone(await last_edit())
        second, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotIn("last_reply_review", second)
        second_ref = await self.answer_draft(second, text="조금만 조용히 해 달라고 하겠죠.")
        await self.next_daily_item()
        self.assertEqual(await last_edit(), {**ref, "feedback": reason, "aired_text": answer,
                                             "untrusted_content": True})
        programme = self.air._programme_key(self.cfg_live.station.channel("main"), self.now)
        self.assertIsNone(self.air.scripts.last_script_edit(
            "main", "guest-c", programme, self.now, guest_thread="another-thread",
        ))
        self.assertIsNone(await last_edit(include_history=False))
        self.assertNotIn(reason, str(await self.call(None, "radio_inbox")))
        self.assertNotIn(reason, str(await self.call("host-a", "radio_status", channel="main")))
        # Once a clean take airs, withdrawing it must not resurrect the older edit.
        await self.review(EDITOR, **second_ref, decision="approve", feedback="그 순간 할 말이 들립니다.")
        self.assertEqual((await self.next_daily_item())["text"], second["host_text"])
        second_line = await self.next_daily_item()
        self.assertEqual(second_line["text"], "조금만 조용히 해 달라고 하겠죠.")
        await self.next_daily_item()
        for withdrawn in (False, True):
            if withdrawn:
                await self.call("guest-c", "radio_panel_withdraw", ask_id=second["ask_id"])
            for when in (self.now, second_line["started_at"]):
                self.assertIsNone(self.air.scripts.last_script_edit(
                    "main", "guest-c", programme, when, guest_thread=first["thread_id"],
                ))

    async def test_listener_comment_can_be_answered_in_a_revised_followup_without_a_song(self):
        speech, _, _ = await self.aired_panel_pair(finish=False)
        request = self.store.add_listener_request(
            channel="main", listener_name="청취자", query_text="대담", note="발소리 얘기를 더 듣고 싶어요.",
            now=self.now,
        )
        ref = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"],
                               request_id=request["id"], text="발소리가 좋았나요?")
        await self.review(EDITOR, decision="revise", feedback="누구의 발소리였는지 궁금합니다.", **ref)
        words = "발소리가 남았다고 하셨죠. 누구 발소리 같았어요?"
        await self.call("host-a", "radio_script_revise", **ref, text=words, consent=True)
        ref["revision"] += 1
        result = await self.review(EDITOR, decision="approve", feedback="발소리의 주인을 묻습니다.", **ref)
        self.assertIsNone(result["track_segment_id"])
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], RequestStatus.PENDING)
        self.assertEqual((await self.next_daily_item())["text"], words)
        receipt = self.store.get_listener_request(request["id"])
        self.assertEqual((receipt["status"], receipt["reply_segment_id"]),
                         (RequestStatus.REPLIED, result["voice_segment_id"]))
        question, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual((question["thread_id"], question["host_text"]), (speech["thread_id"], words))

    async def test_prepared_answer_returns_for_edits_until_the_exact_revision_is_approved(self):
        ask = await self.review_invitation()
        before = len(self.voice.calls)
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                        consent=True, text="피곤하니까요.", rejected=True)
        ref = await self.answer_draft(ask)
        self.assertEqual(await self.answer_draft(ask), ref)
        entry, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(entry["reply_script"], {**ref, "state": "in_review"})
        self.assertNotIn("피곤하니까요.", str(entry))
        self.assertFalse(self.air.scripts.pending_host_script("main", "host-a", self.now))
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        self.assertNotIn("피곤하니까요.", str(self.store.due_signals(self.now, prepare_panel=True)))
        await self.call("host-a", "radio_scripts", script_id=ref["script_id"], rejected=True)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(detail["panel_question"]["text"], ask["host_text"])
        self.assertNotIn("Private direction", str(detail))
        await self.review(EDITOR, decision="approve", rejected=True, **ref)
        await self.review("guest-c", decision="approve", feedback="스스로 승인", rejected=True, **ref)
        for wording in ("회사 문을 나설 때가 달라요.", "정시 퇴근한 날엔 그 북이 출발 신호처럼 들려요."):
            old = self.event(ref)
            changed = await self.review(EDITOR, decision="revise", feedback="어떤 날인지 들려주세요.",
                                        suggestion="다른 예시", **ref)
            self.assertEqual(changed["state"], "changes_requested")
            grant = event_id("radio", "panel-guest-c", changed["delivery"]["delivery_id"])
            result = await self.call("guest-c", "radio_scripts", grant=grant)
            self.assertEqual(result["history"][0]["suggestion"], "다른 예시")
            await self.call("guest-c", "radio_script_revise", **ref, text=wording, consent=False, rejected=True)
            await self.call("guest-c", "radio_script_revise", **ref, text=wording, consent=True)
            await self.call(EDITOR, "radio_script_review", **ref, decision="approve", grant=old,
                            feedback="이전 원고", rejected=True)
            ref["revision"] += 1
        self.assertEqual(len(self.voice.calls), before)
        result = await self.review(EDITOR, decision="approve", feedback="귀에 들리는 차이가 분명합니다.", **ref)
        self.assertEqual(result["state"], "queued")
        self.assertEqual(len(self.voice.calls), before + 1)
        question = await self.next_daily_item()
        self.assertEqual(question["text"], ask["host_text"])
        reply = await self.next_daily_item()
        self.assertEqual(reply["text"], wording)
        self.assertEqual(reply["id"], result["voice_segment_id"])
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask["ask_id"])
        self.assertIsNone(self.store.get_segment(reply["id"])["text"])
        archive = await self.call("guest-c", "radio_scripts", script_id=ref["script_id"])
        for private in (wording, "다른 예시", "피곤하니까요."):
            self.assertNotIn(private, str(archive))

    def review_music(self, *extra):
        clips = [StationClip("Notice", "Station", "station-notice.mp3", 8, None),
                 StationClip("Theme", "Short music", "station-theme.mp3", 37, 6, Rotation("original"))]
        clips.extend(extra)
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3TEST")
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)

    def review_window(self, *, opening=120, followup=0, review=240, idle=0):
        self.cfg.write_text(STATION.replace("[station]", (
            f"[station]\nreview_prepared_replies = true\npanel_buffer_seconds = {opening}"
            f"\npanel_followup_seconds = {followup}\npanel_review_seconds = {review}\npanel_idle_seconds = {idle}"
        ), 1))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        self.review_music()

    async def _close_while_another_guest_is_in_review(self, *, scripted, action="decline"):
        self.now = _kst_ts(13, 0)
        self.review_window(opening=500, idle=110)
        self.air.wired_outputs.add("panel-host-b")
        playing = self.store.upsert_track(track_id="KJIHGFEDCBA", source=TrackSource.YOUTUBE,
                                          artist="구름", title="아침", seconds=181)
        await self.call("host-a", "radio_speak", text="오늘의 첫 곡은 {song}.", consent=True,
                        delivery="ad_lib", track_id=playing["id"])
        song = await self.next_daily_item()
        self.now = song["started_at"] + 145
        if scripted:
            first = await self.draft(text="바다로 갈까요?", track_id=None, ask_guest="host-b")
            await self.review(EDITOR, **first, decision="approve", feedback="바다를 떠올리게 합니다.")
        else:
            request = self.request()
            await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib",
                            ask_guest="host-b", request_id=request)
            self.assertEqual(self.store.count_pending_requests("main"), 0)
        other, = (await self.call("host-b", "radio_inbox"))["questions"]
        self.now = song["started_at"] + 155
        ref = await self.draft(text="파도 소리를 좋아하세요?", track_id=None, ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve", feedback="파도 소리로 화제를 좁힙니다.")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.now += 8
        answer = await self.answer_draft(ask, text="저는 오히려 잠이 깨요.")
        if action in ("retract", "cancel"):
            self.now += 2
            reply = await self.call("host-b", "radio_panel_reply", ask_id=other["ask_id"], decision="accept",
                                    text="바다보다 강이 좋아요.", consent=True, submit_for_review=scripted)
        self.now = song["ends_at"] - 0.05
        if action == "decline":
            await self.call("host-b", "radio_panel_reply", ask_id=other["ask_id"], decision="decline")
        elif action == "cancel":
            await self.call("host-b", "radio_script_cancel", script_id=reply["script_id"], revision=reply["revision"])
        else:
            await self.call("host-b", "radio_panel_withdraw", ask_id=other["ask_id"])
            if action == "retract":
                self.assertIsNone(self.store.get_segment(reply["segment"]["id"])["text"])
        if not scripted:
            self.assertEqual(self.store.get_listener_request(request)["status"], RequestStatus.PENDING)
            self.assertEqual(self.store.count_pending_requests("main"), 1)
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        view = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertEqual(view["channel"]["panel_preparation"], {
            "thread_id": ask["thread_id"], "hold_limit_at": song["started_at"] + 395,
        })
        approved = await self.review(EDITOR, **answer, decision="approve", feedback="반대 의견을 더합니다.")
        close = await self.draft(track_id=None, thread_id=ask["thread_id"], no_reply=True,
                                 text="이 파도 소리는 아침에 들어야겠어요.")
        await self.review(EDITOR, **close, decision="approve")
        self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
        self.assertEqual((await self.next_daily_item())["id"], approved["voice_segment_id"])

    async def test_declining_an_unheard_song_releases_its_request_and_preserves_another_review(self):
        await self._close_while_another_guest_is_in_review(scripted=False)

    async def test_declining_a_reviewed_question_at_the_cut_preserves_another_review(self):
        await self._close_while_another_guest_is_in_review(scripted=True)

    async def test_withdrawing_an_open_invitation_preserves_another_review(self):
        await self._close_while_another_guest_is_in_review(scripted=False, action="withdraw")

    async def test_retracting_an_unheard_reply_releases_its_song_and_preserves_another_review(self):
        await self._close_while_another_guest_is_in_review(scripted=False, action="retract")

    async def test_cancelling_a_reply_draft_at_the_cut_preserves_another_review(self):
        await self._close_while_another_guest_is_in_review(scripted=True, action="cancel")

    async def test_only_guest_cancels_a_draft_while_the_last_song_finishes_during_restart(self):
        ask = await self.review_invitation()
        self.review_window(opening=500, idle=110)
        answer = await self.answer_draft(ask)
        end = self.store.current_segment()["ends_at"]
        self.now = end - 0.05
        await self.call("guest-c", "radio_script_cancel", **answer)
        await self.air.shutdown()
        self.now = end + 1
        self.open_worker()
        self.review_window(opening=500, idle=110)
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "station-theme.mp3")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")

    async def test_panel_start_keeps_a_reply_private_until_review_and_respects_the_song(self):
        ask = await self.review_invitation()
        self.review_window(opening=600)
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\npanel_start_seconds = 1"))
        self.cfg_live.reload_strict()
        song = self.store.current_segment()["id"]
        answer = await self.answer_draft(ask)
        status = (await self.call("host-a", "radio_status", channel="main", discussion=True))["channel"]
        self.assertEqual(status["panel_preparation"]["thread_id"], ask["thread_id"])
        self.assertNotIn("피곤하니까요.", str(status))
        self.assertNotIn(ask["host_text"], str(self.air.public_on_air("main")))
        await self.review(EDITOR, **answer, decision="approve", feedback="지친 하루였군요.")
        self.assertEqual(self.store.current_segment()["id"], song)
        self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], "피곤하니까요.")

    async def test_discussion_idle_clock_links_reviewed_replies_and_a_return_question_before_air(self):
        ask = await self.review_invitation()
        self.review_window(opening=600, idle=120)
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nexplicit_panel_turns = true"))
        self.cfg_live.reload_strict()
        thread = ask["thread_id"]
        self.now += 100
        first = await self.answer_draft(ask, text="전 오히려 신나요. 진행자님은요?")
        await self.review(EDITOR, **first, decision="approve", feedback="진행자에게 되묻습니다.")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        view = (await self.call("host-a", "radio_status", channel="main", discussion=True))["channel"]
        self.assertEqual(view["panel_preparation"]["thread_id"], thread)
        self.assertIn("진행자님은요?", view["queued"][-1]["text"])
        ref = await self.draft(track_id=None, thread_id=thread, ask_guest="guest-c",
                               text="전 자꾸 시계를 봐요. 어떤 날에 더 신나세요?")
        await self.review(EDITOR, **ref, decision="approve", feedback="되물은 질문을 먼저 받았습니다.")
        follow, = (await self.call("guest-c", "radio_inbox"))["questions"]
        answer = await self.answer_draft(follow, text="퇴근하고 동네 친구들 만나는 날이요.")
        await self.next_daily_item()
        before = (await self.call("host-a", "radio_status", channel="main", discussion=True))["channel"]
        self.assertNotIn("동네 친구들", str(before))
        await self.review(EDITOR, **answer, decision="approve", feedback="자기 경험에서 답했습니다.")
        close = await self.draft(track_id=None, thread_id=thread, no_reply=True,
                                 text="그럼 저도 오늘은 약속 하나 잡고 나갈래요.")
        await self.review(EDITOR, **close, decision="approve")
        expected = [ask["host_text"], "전 오히려 신나요. 진행자님은요?", follow["host_text"],
                    "퇴근하고 동네 친구들 만나는 날이요.", "그럼 저도 오늘은 약속 하나 잡고 나갈래요."]
        for text in expected:
            self.assertEqual((await self.next_daily_item())["text"], text)

    async def review_behind_resting_notices(self, rest=90):
        ask = await self.review_invitation()
        self.daily_request_reel()  # The only theme is the recording now on air.
        self.cfg.write_text(self.cfg.read_text().replace(
            "[station]", "[station]\nreview_prepared_replies = true\npanel_buffer_seconds = 120"
            f"\npanel_review_seconds = 240\nnotice_repeat_seconds = {rest}", 1))
        self.cfg_live.reload_strict()
        ref = await self.answer_draft(ask)
        await self.review(EDITOR, **ref, decision="revise", feedback="어떤 밤이었나요?")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        self.assertIsNone(await self.next_daily_item())
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        return ask, ref

    async def test_notice_rest_keeps_the_private_review_and_airs_both_approved_voices(self):
        ask, ref = await self.review_behind_resting_notices()
        live = self.air.public_on_air("main")
        self.assertEqual(live["state"], "waiting")
        self.assertIsNone(live["playing"])
        self.assertNotIn(ask["host_text"], str(live))
        self.assertNotIn("피곤하니까요.", str(live))
        self.now += 15
        words = "늦게 퇴근한 날 귀에 맴돌았거든요."
        await self.call("guest-c", "radio_script_revise", **ref, text=words, consent=True)
        ref["revision"] += 1
        await self.review(EDITOR, **ref, decision="approve", feedback="늦은 퇴근길을 보여 줍니다.")
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["text"], ask["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], words)

    async def test_notice_rest_never_renews_the_reply_review_deadline(self):
        ask, _ = await self.review_behind_resting_notices(rest=55)
        started = self.store.get_panel_ask(ask["ask_id"])["created_at"]
        # The notice from second 181 may repeat at 236, but its 8 seconds no longer fit.
        self.now = started + 236
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        self.now = started + self.cfg_live.station.panel_review_seconds - 1
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")
        self.assertFalse(self.store.queued_segments("main"))
        self.assertEqual(self.store.current_segment("main")["audio_file"], "station-notice.mp3")

    async def test_notice_rest_releases_a_withdrawn_invitation(self):
        ask, _ = await self.review_behind_resting_notices()
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask["ask_id"])
        await self.air.tick()
        self.assertFalse(self.store.queued_segments("main"))
        self.assertNotIn(ask["host_text"], str(self.air.public_on_air("main")))

    async def test_review_window_keeps_a_requested_rewrite_then_airs_the_pair_at_the_next_cut(self):
        ask = await self.review_invitation()
        self.review_window()
        answer = await self.answer_draft(ask)
        await self.review(EDITOR, **answer, decision="revise", feedback="그날 달라진 일을 말해 주세요.")
        # The current song lasts longer than the normal opening buffer.
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        words = "야근을 마치고 나오니 북소리가 반갑더라고요."
        await self.call("guest-c", "radio_script_revise", **answer, text=words, consent=True)
        answer["revision"] += 1
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        await self.review(EDITOR, **answer, decision="approve", feedback="퇴근 시각이 바뀌었네요.")
        self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], words)

    async def test_review_window_does_not_lengthen_an_invitation_without_a_reply_draft(self):
        ask = await self.review_invitation()
        self.review_window()
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-theme.mp3")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_does_not_delay_an_already_approved_pair(self):
        ask = await self.review_invitation()
        self.review_window()
        answer = await self.answer_draft(ask)
        await self.review(EDITOR, **answer, decision="approve", feedback="이유가 드러납니다.")
        self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
        self.assertTrue((await self.next_daily_item())["is_panel"])

    async def test_review_window_counts_the_song_and_never_restarts_on_a_revision(self):
        ask = await self.review_invitation()
        self.review_window(review=190)
        answer = await self.answer_draft(ask)
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        await self.review(EDITOR, **answer, decision="revise", feedback="왜 그랬어요?")
        await self.call("guest-c", "radio_script_revise", **answer, text="야근한 날이었어요.", consent=True)
        shadow = ClockShadow(Decider("unused"), self.root / "state")
        self.air.shadow = shadow
        with patch.object(shadow.decider, "ask", return_value=Action.SILENCE):
            self.assertEqual((await self.next_daily_item())["audio_file"], "station-theme.mp3")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")
        observations = [json.loads(raw) for raw in shadow.path.read_bytes().splitlines()]
        pair, = (row for row in observations if "model" in row and row["channel"] == "main")
        self.assertNotEqual(pair["bound"], Deadline.ANSWER_WINDOW.value)
        self.assertFalse(pair.get("asked_ahead", False))
        self.assertGreaterEqual(pair["world"]["left"], pair["world"]["song"])

    async def test_review_window_does_not_wait_on_a_failed_editor_delivery(self):
        ask = await self.review_invitation()
        self.review_window()
        answer = await self.answer_draft(ask)
        draft = await self.call("guest-c", "radio_scripts", script_id=answer["script_id"])
        self.store.fail_signal(draft["delivery"]["delivery_id"], self.now, terminal="rejected")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-theme.mp3")

    async def test_a_question_without_its_answer_leaves_an_ordinary_gap(self):
        # On air 12-22 13:35: a station theme went ahead of the traffic report the proved clock had chosen.
        ask = await self.review_invitation()
        self.review_window()
        answer = await self.answer_draft(ask)
        draft = await self.call("guest-c", "radio_scripts", script_id=answer["script_id"])
        self.store.fail_signal(draft["delivery"]["delivery_id"], self.now, terminal="rejected")
        report = StationClip("Traffic", "Traffic", "traffic-r.mp3", 15, None,
                             Rotation("traffic", start=self.now, end=self.now + 1000))
        (self.store.audio_dir / report.filename).write_bytes(b"ID3TEST")
        with patch.object(self.air.traffic, "fill", side_effect=[report, None, None, None]):
            self.assertEqual((await self.next_daily_item())["title"], "Traffic")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-theme.mp3")

    async def test_review_window_does_not_wait_on_a_failed_revision_request(self):
        ask = await self.review_invitation()
        self.review_window()
        answer = await self.answer_draft(ask)
        decision = await self.review(EDITOR, **answer, decision="revise", feedback="그날의 일을 알려 주세요.")
        self.store.fail_signal(decision["delivery"]["delivery_id"], self.now, terminal="rejected")
        await self.next_daily_item()
        closed = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(closed["state"], "withdrawn")
        self.assertEqual(self.store.get_segment(closed["ask_segment_id"])["status"], "cancelled")

    async def test_review_window_releases_when_the_review_route_disappears(self):
        ask = await self.review_invitation()
        self.review_window()
        await self.answer_draft(ask)
        self.air.wired_outputs.remove("script_review")
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")
        self.assertFalse(self.store.queued_segments("main"))

    async def test_review_window_keeps_the_normal_wait_if_only_the_extension_conflicts(self):
        # Guest is on Cinema in seven minutes. Only the longer wait would
        # consume the guest's handover margin.
        self.now = _kst_ts(16, 0) - 420
        self.review_window()
        self.air.wired_outputs.add("panel-host-b")
        ref = await self.draft(track_id=None, text="어떤 소리가 먼저 들렸어요?", ask_guest="host-b")
        await self.review(EDITOR, **ref, decision="approve", feedback="들린 소리부터 묻습니다.")
        ask, = (await self.call("host-b", "radio_inbox"))["questions"]
        await self.call("host-b", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                        consent=True, submit_for_review=True, text="기타 소리요.")
        await self.next_daily_item()
        pending = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(pending["state"], "open")
        question = self.store.get_segment(pending["ask_segment_id"])
        self.now = question["created_at"] + 120
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")
        self.assertEqual(self.store.get_segment(question["id"])["status"], "cancelled")

    async def test_review_window_cannot_wait_for_a_retry_after_the_handover_cut(self):
        self.now = _kst_ts(23, 52)
        ask = await self.review_invitation()
        self.review_window(review=300)
        answer = await self.answer_draft(ask)
        draft = await self.call("guest-c", "radio_scripts", script_id=answer["script_id"])
        # Before 300 seconds, but after the time left for the answer and handover.
        self.store.defer_signal(draft["delivery"]["delivery_id"], self.now + 250)
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_for_revision_ends_at_the_original_deadline(self):
        ask = await self.review_invitation()
        self.review_window(review=240)
        answer = await self.answer_draft(ask)
        decision = await self.review(EDITOR, **answer, decision="revise", feedback="그날의 일을 알려 주세요.")
        self.store.defer_signal(decision["delivery"]["delivery_id"], self.now + 240)
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_honours_a_receipt_even_after_a_late_retry_was_scheduled(self):
        ask = await self.review_invitation()
        self.review_window()
        answer = await self.answer_draft(ask)
        draft = await self.call("guest-c", "radio_scripts", script_id=answer["script_id"])
        delivery = draft["delivery"]["delivery_id"]
        receipt = self.event(answer)
        self.assertIsNotNone(receipt)
        self.store.defer_signal(delivery, self.now + 300)
        self.store.mark_signal_delivered(delivery, receipt, self.now)
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")

    async def test_review_window_is_opt_in_and_cannot_shorten_the_opening(self):
        self.assertEqual(self.cfg_live.station.panel_review_seconds, 0)
        for invalid in ("true", "-1", "901", "60.5"):
            with self.subTest(value=invalid), self.assertRaisesRegex(ValueError, "panel_review_seconds"):
                self.review_window(review=invalid)
        ask = await self.review_invitation()
        self.review_window(opening=240, review=120)
        await self.answer_draft(ask)
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")

    async def test_review_window_respects_the_disabled_opening_buffer(self):
        ask = await self.review_invitation()
        self.review_window(opening=0, followup=120)
        await self.answer_draft(ask)
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-theme.mp3")

    async def test_review_window_keeps_a_followup_in_review_and_releases_it_with_its_answer(self):
        speech, _, _ = await self.aired_panel_pair()
        self.review_window(opening=0, followup=10, review=60)
        question = "위층에서 들렸다면 누구 발소리라고 생각했을까요?"
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"], text=question)
        await self.review(EDITOR, **follow, decision="approve", feedback="발소리의 주인을 묻습니다.")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        answer = await self.answer_draft(ask, text="옆집 형이요.")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        await self.review(EDITOR, **answer, decision="approve", feedback="아는 사람이군요.")
        self.assertEqual((await self.next_daily_item())["text"], question)
        self.assertEqual((await self.next_daily_item())["text"], "옆집 형이요.")

    async def test_clock_observes_the_followup_window_after_the_old_programme_retires(self):
        speech, _, _ = await self.aired_panel_pair()
        self.review_window(opening=0, followup=10, review=60)
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"],
                                  text="계단에서 누가 올라오길 기다렸을까요?")
        await self.review(EDITOR, **follow, decision="approve", feedback="누구를 기다리는지 묻습니다.")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        await self.answer_draft(ask, text="저녁마다 우유를 배달하던 친구요.")
        stale = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-b", duration=5,
                                           programme_key="prior", now=self.now)
        shadow = ClockShadow(Decider("unused"), self.root / "state")
        self.air.shadow = shadow
        with patch.object(shadow.decider, "ask", return_value=Action.SILENCE):
            self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        self.assertEqual(self.store.get_segment(stale["id"])["status"], SegmentStatus.CANCELLED)
        observations = [json.loads(raw) for raw in shadow.path.read_bytes().splitlines()]
        pair, = (row for row in observations if "model" in row and row["channel"] == "main")
        self.assertIs(pair["asked_ahead"], True)
        self.assertEqual(pair["bound"], Deadline.ANSWER_WINDOW.value)
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], AskState.OPEN)

    async def test_comment_followup_waits_for_the_reviewed_answer_before_acknowledging_the_listener(self):
        speech, _, _ = await self.aired_panel_pair()
        self.review_window(opening=0, followup=10, review=60)
        request = self.store.add_listener_request(
            channel="main", listener_name="청취자", query_text="대담", note="그 발소리 얘기 더 해 주세요.",
            now=self.now,
        )
        question = "계단에서 누가 올라오길 기다렸을까요?"
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"],
                                  text=question, request_id=request["id"])
        await self.review(EDITOR, **follow, decision="approve", feedback="누구를 기다리는지 묻습니다.")
        inbox = await self.call("guest-c", "radio_inbox")
        self.assertEqual(len(inbox["questions"]), 1)
        ask, = inbox["questions"]
        answer = await self.answer_draft(ask, text="저녁마다 우유를 배달하던 친구요.")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], AskState.OPEN)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], RequestStatus.PENDING)
        await self.review(EDITOR, **answer, decision="approve", feedback="기다리던 친구가 등장합니다.")
        self.assertEqual((await self.next_daily_item())["text"], question)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], RequestStatus.REPLIED)
        self.assertEqual((await self.next_daily_item())["text"], "저녁마다 우유를 배달하던 친구요.")

    async def test_inviting_a_panelist_cannot_acknowledge_a_comment_without_an_answer(self):
        speech, _, _ = await self.aired_panel_pair()
        self.review_window(opening=0, followup=10, review=60)
        request = self.store.add_listener_request(channel="main", listener_name="L", query_text="대담", now=self.now)
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"],
                                  text="누구 발소리였을까요?", request_id=request["id"])
        await self.review(EDITOR, **follow, decision="approve", feedback="발소리의 주인을 찾습니다.")
        self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
        await self.next_daily_item()
        copy = await self.call("host-a", "radio_scripts", script_id=follow["script_id"])
        self.assertEqual(copy["cancellation_reason"], "reply_not_ready")
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], RequestStatus.PENDING)

    async def test_prepared_comment_wait_does_not_hold_a_request_for_a_specific_recording(self):
        speech, _, _ = await self.aired_panel_pair()
        self.review_window(opening=0, followup=30, review=60)
        request = self.store.add_listener_request(
            channel="main", listener_name="L", query_text="먼 바다", track_id=self.track["id"], now=self.now,
        )
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"],
                                  text="발소리도 들려요?", request_id=request["id"])
        await self.review(EDITOR, **follow, decision="approve", feedback="배경음을 확인합니다.")
        copy = await self.call("host-a", "radio_scripts", script_id=follow["script_id"])
        self.assertEqual(copy["cancellation_reason"], "reply_not_ready")
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], RequestStatus.PENDING)

    async def early_followup(self, *, review=240, followup=180, submitted=True, revised=False):
        first = await self.review_invitation()
        self.review_window(followup=followup, review=review)
        line = "퇴근해도 갈 데가 없거든요."
        reply = await self.answer_draft(first, text="갈 데가 없거든요." if revised else line)
        if revised:
            await self.review(EDITOR, **reply, decision="revise", feedback="언제 갈 곳이 없나요?")
            await self.call("guest-c", "radio_script_revise", **reply, consent=True, text=line)
            reply["revision"] += 1
        await self.review(EDITOR, **reply, decision="approve", feedback="퇴근길에 대한 답입니다.")
        # Queue the follow-up during the song. Its answer reaches the desk
        # before either voice of the first pair has aired.
        self.now = self.store.current_segment("main")["ends_at"] - 57
        ref = await self.draft(track_id=None, ask_guest="guest-c", thread_id=first["thread_id"],
                               text="퇴근하고 만날 사람이 있는 날은 어때요?")
        await self.review(EDITOR, **ref, decision="approve", feedback="퇴근길의 차이를 물었습니다.")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.now += 36
        answer = await self.answer_draft(ask, text="그날은 발걸음이 빨라져요.") if submitted else None
        self.assertEqual((await self.next_daily_item())["text"], first["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], "퇴근해도 갈 데가 없거든요.")
        return ask, answer

    async def test_review_window_keeps_an_early_followup_when_the_previous_reply_finishes(self):
        ask, answer = await self.early_followup()
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        await self.review(EDITOR, **answer, decision="approve", feedback="걷는 속도가 달라지네요.")
        self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], "그날은 발걸음이 빨라져요.")

    async def test_review_window_counts_music_and_earlier_voices_against_an_early_followup_after_restart(self):
        ask, _ = await self.early_followup(review=80)
        notice = await self.next_daily_item()
        self.assertEqual(notice["audio_file"], "station-notice.mp3")
        self.now += 2
        await self.air.shutdown()
        self.open_worker()
        self.review_window(followup=180, review=80)
        self.air.reconcile_on_boot()
        await self.air.tick()
        current = self.store.current_segment("main")
        self.assertEqual(current["id"], notice["id"])
        self.assertEqual(current["ends_at"], notice["ends_at"])
        pending = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(pending["state"], "open")
        # The notice still ends 77 seconds after admission. A further 8s notice cannot fit.
        self.assertEqual(current["ends_at"] - pending["created_at"], 77)
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_gives_no_second_wait_to_an_early_invitation(self):
        ask, _ = await self.early_followup(submitted=False)
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_does_not_enable_disabled_followups_in_the_opening_queue(self):
        ask, _ = await self.early_followup(followup=0)
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_early_followup_requires_an_explicit_review_budget(self):
        ask, _ = await self.early_followup(review=0)
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_early_followup_requires_a_reachable_reviewer(self):
        ask, answer = await self.early_followup()
        draft = await self.call("guest-c", "radio_scripts", script_id=answer["script_id"])
        self.store.fail_signal(draft["delivery"]["delivery_id"], self.now, terminal="rejected")
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_review_window_early_followup_ready_before_the_cut_keeps_all_four_voices_together(self):
        ask, answer = await self.early_followup()
        await self.review(EDITOR, **answer, decision="approve", feedback="걸음으로 답했습니다.")
        self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
        self.assertEqual((await self.next_daily_item())["text"], "그날은 발걸음이 빨라져요.")

    async def test_prepared_answer_persists_across_restart_and_pause_without_an_authority_change(self):
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask)
        await self.review(EDITOR, decision="revise", feedback="그 소리가 무슨 뜻으로 들리나요?", **ref)
        self.store.set_mode(PlaybackMode.OFF, now=self.now)
        self.air.scripts.reconcile("main", self.now)
        await self.air.shutdown()
        self.open_worker()
        self.air.scripts.reconcile("main", self.now)
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        self.store.set_mode(PlaybackMode.LIVE, now=self.now)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                        text="검수를 건너뛸 수 없어요.", consent=True, rejected=True)
        next_ref = await self.call("guest-c", "radio_script_revise", **ref,
                                   text="출근할 땐 초침 소리 같아 조바심이 나요.", consent=True)
        self.assertEqual(next_ref["revision"], 2)
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve",
                          feedback="초침의 비유로 새로운 긴장을 들려줍니다.")
        self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
        self.assertEqual((await self.next_daily_item())["speaker"], "guest-c")

    async def test_reviewed_question_needs_an_answer_and_a_complete_air_window_for_both(self):
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask)
        ch = self.cfg_live.station.channel("main")
        self.assertFalse(self.air.next_break(ch, self.now)["script_ready"])
        await self.review(EDITOR, **ref, decision="approve", feedback="간결한 새 답변입니다.")
        self.assertTrue(self.air.next_break(ch, self.now)["script_ready"])
        # At admission both clips fit. Simulate a late tick at a real show cut.
        question, reply = self.store.queued_segments("main")
        end = ch.current_show(self.now, self.cfg_live.station.tz())[2]
        self.now = end - question["duration"] - reply["duration"] / 2
        for seg in (question, reply):
            self.store.db.execute("UPDATE segments SET created_at=? WHERE id=?", (self.now, seg["id"]))
        await self.air.tick()
        for seg in (question, reply):
            self.assertIsNone(self.store.get_segment(seg["id"])["started_at"])
        self.assertNotEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")

    async def test_prepared_answer_is_not_announced_when_the_guest_is_needed_during_the_reply(self):
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask)
        await self.review(EDITOR, **ref, decision="approve", feedback="소개와 다른 의견입니다.")
        question, reply = self.store.queued_segments("main")
        shift = self.store.current_segment("main")["ends_at"] + question["duration"]
        with patch.object(self.air, "_scheduled_conflict", side_effect=lambda who, ch, a, b:
                          who == "guest-c" and a <= shift < b):
            await self.next_daily_item()
        for seg in (question, reply):
            self.assertIsNone(self.store.get_segment(seg["id"])["started_at"])

    async def test_stage_keeps_priority_over_music_when_answer_review_is_late(self):
        ask = await self.review_invitation()
        await self.answer_draft(ask)
        self.review_music()
        self.air.stage_active_fn = lambda channel, _: channel == "main"
        await self.next_daily_item()
        self.assertIsNone(self.store.current_segment("main"))

    async def test_incomplete_followup_can_use_music_even_after_an_aired_panel_answer(self):
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask)
        await self.review(EDITOR, **ref, decision="approve", feedback="퇴근길의 피로가 드러납니다.")
        await self.next_daily_item()
        answer = await self.next_daily_item()
        self.review_music()
        more = await self.draft(track_id=None, text="쉬는 날이면 어떤가요?",
                                thread_id=ask["thread_id"], ask_guest="guest-c")
        await self.review(EDITOR, decision="approve", feedback="평일에만 적용되는지 확인합니다.", **more)
        followup, = (await self.call("guest-c", "radio_inbox"))["questions"]
        edit = await self.answer_draft(followup)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(edit))
        self.assertNotIn("aired_dialogue", detail)  # Still on air.
        self.now = answer["ends_at"]
        self.store.finish_segment(answer["id"], now=self.now)
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(edit))
        self.assertEqual(detail["aired_dialogue"]["latest"]["answer"], answer["text"])
        self.assertTrue(self.store.panel_pickup_pending("main", answer["programme_key"]))
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["audio_file"], "station-theme.mp3")

    async def prepared_followup_during_answer(self):
        self.cfg.write_text(STATION.replace(
            "[station]", "[station]\nreview_prepared_replies = true\nnotice_repeat_seconds = 600",
        ))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        self.review_music()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
        first = await self.draft(track_id=None, text="어떤 소리가 들렸나요?", ask_guest="guest-c")
        await self.review(EDITOR, decision="approve", feedback="첫인상을 묻습니다.", **first)
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        ref = await self.answer_draft(ask)
        await self.review(EDITOR, **ref, decision="approve", feedback="퇴근길의 피로가 드러납니다.")
        await self.next_daily_item()
        answer = await self.next_daily_item()
        more = await self.draft(track_id=None, text="쉬는 날이면 어떤가요?",
                                thread_id=ask["thread_id"], ask_guest="guest-c")
        await self.review(EDITOR, decision="approve", feedback="평일에만 적용되는지 확인합니다.", **more)
        followup, = (await self.call("guest-c", "radio_inbox"))["questions"]
        return answer, followup

    async def test_withdrawal_between_pause_and_resume_keeps_the_finished_answer_handoff(self):
        answer, followup = await self.prepared_followup_during_answer()
        # PAUSE can settle the last answer before the next playout tick.
        self.now = answer["ends_at"] + 0.05
        await self.call(None, "radio_control", command="pause")
        self.assertIsNone(self.store.current_segment())
        await self.call("guest-c", "radio_panel_withdraw", ask_id=followup["ask_id"])
        self.now += 2
        await self.call(None, "radio_control", command="resume")
        current = self.store.current_segment()
        self.assertIsNotNone(current)
        self.assertEqual(current["audio_file"], "station-theme.mp3")
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")

    async def decline_followup_during_answer(self):
        answer, followup = await self.prepared_followup_during_answer()
        await self.call("guest-c", "radio_panel_reply", ask_id=followup["ask_id"], decision="decline")
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], answer["id"])
        self.assertFalse(self.store.queued_segments("main"))
        return answer

    async def test_declined_followup_can_use_music_while_the_only_notice_rests(self):
        await self.decline_followup_during_answer()
        item = await self.next_daily_item()
        self.assertIsNotNone(item)
        self.assertEqual(item["audio_file"], "station-theme.mp3")

    async def test_declined_followup_still_gets_music_if_the_answer_ends_during_restart(self):
        answer = await self.decline_followup_during_answer()
        await self.air.shutdown()
        self.now = answer["ends_at"] + 1
        self.open_worker()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        self.review_music()
        self.air.reconcile_on_boot()
        await self.air.tick()
        current = self.store.current_segment("main")
        self.assertIsNotNone(current)
        self.assertEqual(current["audio_file"], "station-theme.mp3")
        # Once the notice is available again, do not play a second theme
        # for the same withdrawn invitation.
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")

    async def test_timed_ad_keeps_its_last_boundary_after_a_declined_question_and_restart(self):
        self.now = _kst_ts(16, 4)
        ask = await self.review_invitation()
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="decline")
        self.now += 1
        await self.air.tick()
        self.assertFalse(self.store.queued_segments("main"))
        await self.air.shutdown()
        # The song finished while down. The 16:00 booking can still start.
        self.now = _kst_ts(16, 8) - 1
        self.open_worker()
        self.review_music(StationClip("Booked", "Ad", "station-ad.mp3", 10, None, Rotation("ad", minute=0)))
        self.air.reconcile_on_boot()
        await self.air.tick()
        playing = self.store.current_segment("main")
        self.assertEqual(playing["audio_file"], "station-ad.mp3")
        self.assertEqual(playing["title"], "Booked")

    async def test_declining_a_question_during_music_respects_the_same_gap(self):
        self.cfg.write_text(STATION.replace(
            "[station]", "[station]\nreview_prepared_replies = true\nrepeat_break_music = false",
        ))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        self.review_music()
        await self.air.tick()
        theme = await self.next_daily_item()
        self.assertEqual(theme["audio_file"], "station-theme.mp3")
        ref = await self.draft(track_id=None, text="어떤 소리가 들렸나요?", ask_guest="guest-c")
        await self.review(EDITOR, decision="approve", feedback="첫인상을 묻습니다.", **ref)
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="decline")
        self.now += 7
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], theme["id"])
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")

    async def test_withdrawn_answer_at_the_cut_uses_music_but_never_the_question(self):
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask)
        await self.review(EDITOR, **ref, decision="approve", feedback="첫 답변입니다.")
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask["ask_id"])
        self.review_music()
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-theme.mp3")
        self.assertFalse(self.store.queued_segments("main"))

    async def test_revised_answer_inherits_a_newly_available_private_turn(self):
        first = await self.review_invitation()
        second = await self.draft(track_id=None, ask_guest="guest-c", thread_id=first["thread_id"],
                                  text="그렇다면 쉬는 날에도 그래요?")
        question = await self.review(EDITOR, **second, decision="approve", feedback="평일과 쉬는 날을 비교합니다.")
        inbox = (await self.call("guest-c", "radio_inbox", include_history=True))["questions"]
        followup, = (q for q in inbox if q["ask_id"] != first["ask_id"])
        revision = await self.answer_draft(followup, text="쉴 때도 그래요.")
        await self.review(EDITOR, **revision, decision="revise", feedback="무슨 소리를 말하는지 분명히 해주세요.")
        first_ref = await self.answer_draft(first, text="저한테 북소리는 퇴근 신호예요.")
        answer = await self.review(EDITOR, **first_ref, decision="approve", feedback="북소리의 의미를 짚습니다.")
        second_entry, = (await self.call("guest-c", "radio_inbox", include_history=True))["questions"]
        history = second_entry["thread_history"]
        self.assertEqual(history[-2]["id"], answer["voice_segment_id"])
        await self.call("guest-c", "radio_script_revise", **revision, consent=True,
                        text="아까 말한 퇴근 신호, 주말에도 들려요.")
        updated = await self.review(EDITOR, script_id=revision["script_id"], revision=2, decision="approve",
                                    feedback="쉬는 날에도 같은 신호로 들립니다.")
        self.assertEqual((await self.next_daily_item())["text"], first["host_text"])
        await self.call("guest-c", "radio_panel_withdraw", ask_id=first["ask_id"])
        await self.next_daily_item()
        for sid in (updated["voice_segment_id"], question["voice_segment_id"]):
            self.assertIsNone(self.store.get_segment(sid)["started_at"])
        self.assertFalse(self.store.queued_segments("main"))

    async def test_answer_rewrite_must_leave_room_for_the_consented_backchannel(self):
        self.air.dialogue_voice = self.voice
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask, backchannel={"text": "아.", "at_ms": 1200})
        await self.review(EDITOR, decision="revise", feedback="실제 듣는 소리를 더해 주세요.", **ref)
        await self.call("guest-c", "radio_script_revise", **ref, text="소" * 479, consent=True, rejected=True)
        active = await self.call("guest-c", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((active["state"], active["revision"]), ("changes_requested", 1))
        fixed = await self.call("guest-c", "radio_script_revise", **ref, text="소" * 478, consent=True)
        self.assertEqual((fixed["state"], fixed["revision"]), ("in_review", 2))

    async def test_question_rechecks_required_feedback_after_recording(self):
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        ref = await self.draft(track_id=None, text="북소리를 들으면 왜 걸음이 빨라질까요?", ask_guest="guest-c")

        def enable_review():
            self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_prepared_replies = true"))
            self.cfg_live.reload_strict()

        self.voice.on_before_finish = enable_review
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.queued_segments("main"))
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.voice.on_before_finish = None
        await self.review(EDITOR, **ref, decision="approve", feedback="듣는 소리와 걸음의 관계를 묻습니다.")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertTrue(ask["reply_review_required"])

    async def test_guest_withdrawal_during_approval_rolls_back_the_recording(self):
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask)
        self.voice.on_before_finish = lambda: self.store.resolve_panel_ask(
            ask["ask_id"], AskState.WITHDRAWN, now=self.now)
        await self.review(EDITOR, **ref, decision="approve", feedback="말에 새로운 장면이 있습니다.", rejected=True)
        self.assertFalse(any(s["is_panel"] for s in self.store.queued_segments("main")))
        self.assertFalse(self.air.scripts.pending_channels())

    async def test_unfinished_review_at_the_cut_skips_the_question_and_plays_announced_music(self):
        ask = await self.review_invitation()
        ref = await self.answer_draft(ask)
        grant = self.event(ref)
        self.review_music()
        next_item = await self.next_daily_item()
        self.assertEqual(next_item["audio_file"], "station-theme.mp3")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")
        await self.call(EDITOR, "radio_script_review", **ref, decision="approve", grant=grant,
                        feedback="이미 늦은 검수", rejected=True)
        self.assertFalse(self.store.queued_segments("main"))
        self.assertNotIn("피곤하니까요.", str(await self.call("guest-c", "radio_scripts", script_id=ref["script_id"])))

    async def test_late_answer_with_no_unplayed_music_uses_the_approved_notice(self):
        ask = await self.review_invitation()
        await self.answer_draft(ask)
        # The only station theme is the recording now ending on the main channel.
        self.daily_request_reel()
        notice = await self.next_daily_item()
        self.assertEqual(notice["audio_file"], "station-notice.mp3")
        live = self.air.public_on_air("main")
        self.assertEqual(live["playing"]["text"], "Stay tuned")
        self.assertIsNone(live["playing"]["track"])
        self.assertFalse(live["up_next"])
        self.assertNotIn(ask["host_text"], str(live))
        self.assertNotIn("피곤하니까요.", str(live))
        self.assertFalse(self.store.open_panel_asks(channel="main"))

    async def test_ad_lib_answer_stays_live_when_prepared_answer_review_is_on(self):
        ask = await self.review_invitation(ad_lib=True)
        result = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                 consent=True, text="지금 들은 소리예요.")
        self.assertEqual(result["state"], "answered")
        await self.next_daily_item()
        self.assertEqual((await self.next_daily_item())["text"], "지금 들은 소리예요.")

    async def test_only_reviewed_words_can_start_preparation_and_airtime_reuses_the_invitation(self):
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        ref = await self.draft(text="어느 대목이 좋았나요?", track_id=None, ask_guest="guest-c")
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        await self.review(EDITOR, **ref, decision="approve")
        early, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(early["phase"], "preparing")
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        live, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual((live["phase"], live["ask_id"]), ("live", early["ask_id"]))
        self.assertEqual(len([s for s in self.store.due_signals(self.now)
                              if s["kind"] == SignalKind.PANEL_ASK]), 1)

    async def test_panel_invitation_does_not_escape_before_approval(self):
        ref = await self.draft(ask_guest="guest-c", question="어느 대목이 좋았나요?")
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.open_panel_asks(channel="main")[0]["guest"], "guest-c")

    async def test_explicit_review_does_not_fall_through_without_binding(self):
        self.air.wired_outputs.remove("script_review")
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.cfg.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_speak", delivery="scripted", **self.speech, rejected=True)
        await self.call("host-a", "radio_play", delivery="scripted", track_id=self.track["id"], rejected=True)
        self.assertFalse(self.voice.calls)
        await self.call("host-a", "radio_speak", **self.speech)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_stopping_a_channel_withdraws_only_unstarted_script_receipts(self):
        self.enable_newsroom()
        for stop in ("stop", "close"):
            with self.subTest(stop=stop):
                playing = await self.draft(track_id=None, text="잠시 후 공연 소식도 전해 드릴게요.")
                aired = await self.review(EDITOR, **playing, decision="approve")
                self.assertEqual(aired["voice_status"], "playing")
                item = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin",
                                       title="공지", body="오늘 공연은 일곱 시에 시작해요.", channel="main",
                                       consent=True, air_now=True)
                queued = await self.review(EDITOR, script_id=item["script_id"], revision=1, decision="approve")
                self.assertEqual(queued["voice_status"], "queued")
                if stop == "stop":
                    await self.call("host-a", "radio_control", command="stop", channel="main")
                else:
                    await self.air.close_channel_runtime("main")
                cancelled = await self.call(None, "radio_scripts", script_id=item["script_id"])
                self.assertEqual((cancelled["state"], cancelled["voice_status"]), ("cancelled", "cancelled"))
                self.assertEqual(cancelled["cancellation_reason"], "channel_stopped")
                self.assertEqual(cancelled["delivery"]["status"], "withdrawn")
                self.assertIsNone(cancelled["newsroom_item_id"])
                due = [json.loads(row["payload_json"])["script_id"] for row in self.store.due_signals(self.now)
                       if row["kind"] == SignalKind.SCRIPT_QUEUED]
                self.assertIn(playing["script_id"], due)
                self.assertNotIn(item["script_id"], due)
                self.now += 1

    async def test_cancelled_copy_does_not_start_the_next_voice_provider(self):
        from voice import DialogueVoices, VoiceSynthesizer

        self.cfg.write_text(STATION + """
[participants.speech.host-a]
models = ["runtime", "eleven_flash_v2_5"]
""")
        self.cfg_live.reload_strict()
        self.air.dialogue_voice = DialogueVoices(self.cfg_live, None, audio_dir=self.store.audio_dir)
        ref = await self.draft()

        async def cancel(*args, **kwargs):
            await self.call("host-a", "radio_script_cancel", **ref)
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=cancel) as renderer:
            await self.review(EDITOR, decision="approve", rejected=True, **ref)
            renderer.assert_awaited_once()
        self.assertFalse(self.store.queued_segments())

    async def test_stop_and_show_change_during_synthesis_cancel_release(self):
        ref = await self.draft()
        self.voice.on_before_finish = lambda: setattr(self, "now", self.now + 86400)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.voice.on_before_finish = None
        fresh = await self.draft()
        await self.call("host-a", "radio_control", command="stop", channel="main")
        await self.review(EDITOR, **fresh, decision="approve", rejected=True)
        self.assertFalse(self.store.current_segment())

    async def approve_in_silence(self, ref):
        """The editor accepts the copy while no speech engine answers."""
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        return await self.review(EDITOR, **ref, decision="approve", feedback="편지를 쓰던 순간이 잘 들려요.")

    async def begin_recording(self):
        """Let the station clock reach the first attempt after the editor's own."""
        self.now += self.cfg_live.station.speech_retry_seconds
        await self.air.tick()

    async def next_recording(self):
        await self.begin_recording()
        await asyncio.gather(*self.air.scripts.recordings.values())

    async def hang_recording(self, ref):
        """Leave the station's attempt inside an engine. Returns the event that lets the engine answer."""
        await self.approve_in_silence(ref)
        started, answer = asyncio.Event(), asyncio.Event()

        async def slow(*args, **options):
            started.set()
            await answer.wait()
            return await self.engine(*args, **options)

        self.voice.synthesize = slow
        await self.begin_recording()
        await started.wait()
        self.voice.synthesize = self.engine
        return answer

    async def test_an_approval_outlives_its_failed_recordings_until_an_engine_speaks(self):
        ref = await self.draft()
        approved = await self.approve_in_silence(ref)
        decided, tried = self.now, []
        self.assertEqual((approved["state"], approved["awaiting_recording"], approved["next_for_review"]),
                         ("in_review", True, False))
        self.voice.synthesize = AsyncMock(side_effect=lambda *_, **__: tried.append(self.now - decided) or (None, 0.0))
        for _ in range(20):
            self.now += 10
            await self.air.tick()
            await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertEqual(tried, [30, 90, 180])  # Each failure adds one more speech_retry_seconds.
        waiting = (await self.call("host-a", "radio_status", channel="main"))["my_active_shift"]["pending_script"]
        self.assertTrue(waiting["awaiting_recording"])
        self.assertIn("Speech synthesis unavailable", waiting["last_refusal"])
        self.assertFalse(self.store.queued_segments())

        self.voice.synthesize = self.engine
        self.now = decided + 300
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(done["state"], "queued")
        self.assertFalse({"awaiting_recording", "last_refusal"} & done.keys())
        self.assertEqual(self.store.get_segment(done["voice_segment_id"])["text"], done["history"][0]["copy"]["text"])
        self.assertEqual([done["history"][0][k] for k in ("reviewer", "decision", "feedback", "reviewed_at")],
                         [EDITOR, "approve", "편지를 쓰던 순간이 잘 들려요.", decided])
        self.now += 600
        await self.air.tick()
        self.assertFalse(self.air.scripts.recordings)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_an_unrecorded_approval_survives_a_restart(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        await self.air.shutdown()
        self.open_worker()
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_an_unrecorded_approval_ends_with_its_programme(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        self.voice.synthesize = self.engine
        self.now += 86400
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "programme_changed"))
        self.assertFalse(self.voice.calls)

    async def test_an_unrecorded_approval_is_final_for_requests_but_not_for_its_editor(self):
        ref = await self.draft()
        grant, delivery = self.retain_review(ref)
        self.voice.synthesize = AsyncMock(return_value=(None, 0.0))
        decide = dict(who=EDITOR, tool="radio_script_review", grant=grant, **ref)
        await self.call(**decide, decision="approve")
        again = await self.call(**decide, decision="approve")
        self.assertTrue(again["awaiting_recording"])
        self.voice.synthesize.assert_awaited_once()
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=delivery, rejected=True)
        back = await self.call(**decide, decision="revise", feedback=NOTE)
        self.assertEqual(back["state"], "changes_requested")
        await self.next_recording()
        self.voice.synthesize.assert_awaited_once()

    async def approve_again(self, ref, *, first, second, meanwhile=lambda: None):
        """No engine answers the first approval or one more attempt. Another editor approves once more.

        Returns the decision on record and its age at that second approval.
        """
        decided = self.now
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        await self.review(EDITOR, **ref, decision="approve", **first)
        meanwhile()
        await self.next_recording()
        self.voice.synthesize = self.engine
        await self.air.tick()
        self.assertFalse(self.air.scripts.recordings)  # The pause has grown to a minute.
        self.assertTrue((await self.review("editor-c", **ref, decision="approve", **second))["awaiting_recording"])
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(done["state"], "queued")
        record = done["history"][0]
        return record["reviewer"], record["feedback"], record["reviewed_at"] - decided

    async def question_for_a_guest(self):
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])  # Time for the guest.
        return await self.draft(track_id=None, text="같은 북소리가 왜 다르게 들릴까요?", ask_guest="guest-c")

    def review_answers_too(self):
        """From now on approving a question for a guest needs feedback."""
        self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()

    async def test_approving_again_records_at_once_and_keeps_the_first_decision(self):
        self.review_answers_too()
        kept = await self.approve_again(await self.question_for_a_guest(), first={"feedback": "듣는 법을 묻습니다."}, second={})
        self.assertEqual(kept, (EDITOR, "듣는 법을 묻습니다.", 0))

    async def test_approving_again_replaces_the_decision_when_given_new_feedback(self):
        new = await self.approve_again(await self.question_for_a_guest(), first={},
                                       second={"feedback": "듣는 법을 묻습니다."})
        self.assertEqual(new, ("editor-c", "듣는 법을 묻습니다.", self.cfg_live.station.speech_retry_seconds))

    async def test_enabling_prepared_reply_review_withdraws_unrecorded_question_and_wakes_next(self):
        ref = await self.question_for_a_guest()
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        await self.review(EDITOR, **ref, decision="approve")
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.review_answers_too()
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "review_policy_changed"))
        self.assertFalse(self.voice.calls)
        self.assertIsNotNone(self.event(waiting))
        done = await self.review(EDITOR, **waiting, decision="approve")
        self.assertEqual(done["state"], "queued")

    async def test_unwiring_prepared_panel_withdraws_unrecorded_question_and_wakes_next(self):
        self.review_answers_too()
        ref = await self.question_for_a_guest()
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.air.prepare_panel = False
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "prepared_reply_unwired"))
        self.assertFalse(self.voice.calls)
        self.assertIsNotNone(self.event(waiting))

    async def test_missing_speaker_renderer_withdraws_unrecorded_script_and_wakes_next(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.cfg.write_text(STATION + '\n[participants.speech.host-a]\nmodels = ["runtime"]\n')
        self.cfg_live.reload_strict()
        self.air.dialogue_voice = None
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "speech_renderer_unavailable"))
        self.assertFalse(self.voice.calls)
        self.assertIsNotNone(self.event(waiting))

    async def test_synthesis_races_and_plain_value_error_keep_approved_script_awaiting_recording(self):
        from inputs import Refusal, RetryableRefusal
        from script_desk import State, Verdict

        # (1) Real _check_intro recording-changed race during LIVE retake synthesis
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="다른 가수", title="다른 곡", seconds=181,
        )
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        status = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((status["state"], status["awaiting_recording"]), ("in_review", True))
        self.assertIn("Selected recording changed during synthesis", status["last_refusal"])
        self.assertIsNone(self.event(waiting))
        # Restore original track so subsequent retake scenarios start clean.
        self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="하늘", title="먼 바다", seconds=181,
        )

        # (2) Direct _check_intro {previous_song} changed race raises RetryableRefusal
        other_track = self.store.upsert_track(
            track_id="BCDEFGHIJKL", source=TrackSource.YOUTUBE, artist="바다", title="새벽", seconds=180,
        )
        await self.call("host-a", "radio_play", channel="main", track_id=other_track["id"])
        playing = self.store.current_segment("main")
        self.assertIsNotNone(playing)
        with self.assertRaises(RetryableRefusal) as prev_ctx:
            self.air._check_intro("main", None, "other-segment-id", now=self.now)
        self.assertEqual(prev_ctx.exception.code, "previous_song_changed")
        self.assertIn("{previous_song} changed during synthesis", str(prev_ctx.exception))

        # (3) Unknown plain ValueError and non-permanent Refusal keep approval intact in LIVE mode
        for exc in (
            ValueError("unexpected transient failure"),
            ValueError("Programme changed during speech synthesis"),
            Refusal("queue_changed", "Read radio_status again."),
        ):
            with self.subTest(exc=type(exc).__name__, msg=str(exc)):
                retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
                self.now = max(self.now, retake.due)
                with patch.object(self.air.scripts, "_record", side_effect=exc):
                    await self.air.tick()
                    await asyncio.gather(*self.air.scripts.recordings.values())
                row = self.air.scripts._get(ref["script_id"])
                self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
                status = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
                self.assertEqual((status["state"], status["awaiting_recording"]), ("in_review", True))
                self.assertIsNone(self.event(waiting))

        # (4) Real check_presenter programme-changed race during LIVE retake synthesis
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.now = max(self.now, retake.due)
        started, prog_answer = asyncio.Event(), asyncio.Event()

        async def slow_prog(*args, **options):
            started.set()
            await prog_answer.wait()
            return await self.engine(*args, **options)

        self.voice.synthesize = slow_prog
        await self.air.tick()
        await asyncio.wait_for(started.wait(), timeout=5.0)
        self.voice.synthesize = self.engine
        self.now += 86400
        prog_answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("Programme changed during speech synthesis", retake.refusal)
        self.assertIsNone(self.event(waiting))

    async def test_check_presenter_guest_and_panel_races_keep_approved_script_awaiting_recording(self):
        from inputs import RetryableRefusal
        from script_desk import State, Verdict

        # (1) Guest removed from panel roster during LIVE synthesis (check_presenter line 524)
        ref = await self.question_for_a_guest()
        answer = await self.hang_recording(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.cfg.write_text(STATION.replace('panelists = ["host-b", "guest-c"]', 'panelists = ["host-b"]'))
        self.cfg_live.reload_strict()
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("The guest is no longer on the panel roster", retake.refusal)
        self.assertIsNone(self.event(waiting))

        # (2) Guest starts hosting another channel during LIVE synthesis (check_presenter line 526)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.now = max(self.now, retake.due)
        started, busy_answer = asyncio.Event(), asyncio.Event()

        async def slow_busy(*args, **options):
            started.set()
            await busy_answer.wait()
            return await self.engine(*args, **options)

        self.voice.synthesize = slow_busy
        await self.air.tick()
        await asyncio.wait_for(started.wait(), timeout=5.0)
        self.voice.synthesize = self.engine
        self.cfg.write_text(
            STATION.replace('hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "guest-c"]')
                   .replace('title = "Afternoon Cinema"\n  host = "host-b"',
                            'title = "Afternoon Cinema"\n  host = "guest-c"'),
        )
        self.cfg_live.reload_strict()
        busy_answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("is now hosting another channel", retake.refusal)
        self.assertIsNone(self.event(waiting))

        # (3) Panel exchange changes during LIVE synthesis (check_presenter line 521)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.now = max(self.now, retake.due)
        with patch.object(self.air.scripts, "_record", side_effect=RetryableRefusal(
            "panel_exchange_changed", "Panel exchange changed during speech synthesis",
        )):
            await self.air.tick()
            await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("Panel exchange changed during speech synthesis", retake.refusal)
        self.assertIsNone(self.event(waiting))

    async def test_explicit_permanent_refusal_codes_withdraw_and_wake_next(self):
        from inputs import PERMANENT_RETAKE_REFUSAL_CODES, PermanentRefusal, PermanentRefusalCode, Refusal
        from script_desk import State, Verdict

        # (1) Real mid-synthesis permanent refusal (prepared_reply_unwired in check_inputs)
        self.review_answers_too()
        ref = await self.question_for_a_guest()
        answer = await self.hang_recording(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.air.prepare_panel = False
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "prepared_reply_unwired"))
        self.assertIsNotNone(self.event(waiting))
        await self.call("host-a", "radio_script_cancel", **waiting)
        self.air.prepare_panel = True
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()

        # (2) Every explicit permanent refusal code withdraws and wakes next in LIVE mode
        for code in sorted(PERMANENT_RETAKE_REFUSAL_CODES):
            with self.subTest(code=code):
                item = await self.draft(track_id=None, text=f"영구 거절 시험 {code}")
                await self.approve_in_silence(item)
                queued = await self.draft(track_id=None, text=f"다음 대본 {code}")
                self.assertIsNone(self.event(queued))
                exc = (PermanentRefusal(PermanentRefusalCode(code), f"permanent {code}")
                       if code != "invalid_input" else Refusal(code, f"permanent {code}"))
                with patch.object(self.air.scripts, "_record", side_effect=exc):
                    await self.next_recording()
                result = await self.call("host-a", "radio_scripts", script_id=item["script_id"])
                self.assertEqual((result["state"], result["cancellation_reason"]), ("cancelled", code))
                self.assertIsNotNone(self.event(queued))
                await self.call("host-a", "radio_script_cancel", **queued)

        # (3) Even a permanent refusal code does not withdraw when config has a reload error
        guarded = await self.draft(track_id=None, text="설정 오류 중에는 철회하지 않아요.")
        await self.approve_in_silence(guarded)
        self.cfg_live.last_error = "invalid station.toml"
        try:
            with patch.object(
                self.air.scripts, "_record",
                side_effect=PermanentRefusal(PermanentRefusalCode.SPEECH_RENDERER_UNAVAILABLE, "no renderer"),
            ):
                await self.next_recording()
        finally:
            self.cfg_live.last_error = None
        kept = self.air.scripts._get(guarded["script_id"])
        self.assertEqual((kept["state"], kept["decision"]), (State.REVIEW, Verdict.APPROVE))

    async def test_retake_backoff_is_bounded(self):
        from script_desk import MAX_SPEECH_RETRY_SECONDS

        ref = await self.draft()
        await self.approve_in_silence(ref)
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        for _ in range(30):
            self.air.scripts._postpone(retake)
        self.assertEqual(retake.due - self.now, MAX_SPEECH_RETRY_SECONDS)

    async def test_voice_config_hot_reload_during_retake_retries_and_queues(self):
        from voice import DialogueVoices, VoiceSynthesizer

        self.cfg.write_text(STATION + '\n[participants.speech.host-a]\nmodels = ["runtime", "eleven_flash_v2_5"]\n')
        self.cfg_live.reload_strict()
        self.air.dialogue_voice = DialogueVoices(self.cfg_live, None, audio_dir=self.store.audio_dir)
        ref = await self.draft()
        with patch.object(VoiceSynthesizer, "synthesize", AsyncMock(return_value=(None, 0.0))):
            await self.review(EDITOR, **ref, decision="approve")

        switched = False

        async def hot_reload_once(synth, speaker, words, **options):
            nonlocal switched
            out_file, dur = await self.voice.synthesize(speaker, words)
            if not switched:
                switched = True
                self.cfg.write_text(
                    self.cfg.read_text().replace('"runtime", "eleven_flash_v2_5"', '"runtime"'),
                )
                self.cfg_live.reload_strict()
            return out_file, dur

        with patch.object(VoiceSynthesizer, "synthesize", hot_reload_once):
            await self.next_recording()
            waiting = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
            self.assertEqual((waiting["state"], waiting["awaiting_recording"]), ("in_review", True))
            self.assertIn("Speaker configuration changed", waiting["last_refusal"])
            self.now += self.cfg_live.station.speech_retry_seconds
            await self.next_recording()
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(done["state"], "queued")

    async def test_shutdown_during_in_flight_retake_keeps_approval_intact(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        attempt, = self.air.scripts.recordings.values()
        # Simulate the shutdown race where _shutting_down is set and _host_turns cleared
        # before the in-flight synthesis task observes task cancellation.
        self.air._shutting_down = True
        self.air._host_turns.clear()
        answer.set()
        await attempt
        self.air._shutting_down = False
        kept = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((kept["state"], kept["awaiting_recording"]), ("in_review", True))
        await self.air.shutdown()
        self.open_worker()
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_approving_again_skips_the_pause_of_an_attempt_under_way(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        await self.review(EDITOR, **ref, decision="approve")
        engine, self.engine = self.engine, AsyncMock(return_value=(None, 0.0))
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.engine.assert_awaited_once()  # That attempt failed.
        self.voice.synthesize = engine
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_an_attempt_under_way_does_not_undo_a_later_approval(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        await self.review("editor-c", **ref, decision="approve", feedback="숨소리를 남긴 게 좋아요.")
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((done["state"], len(self.voice.calls)), ("queued", 1))
        self.assertEqual([done["history"][0][k] for k in ("reviewer", "feedback")], ["editor-c", "숨소리를 남긴 게 좋아요."])

    async def test_an_attempt_that_fails_to_set_its_next_time_does_not_block_that_attempt(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        with patch.object(self.air.scripts, "_postpone", side_effect=sqlite3.OperationalError("disk I/O error")):
            await self.begin_recording()
            await asyncio.gather(*self.air.scripts.recordings.values(), return_exceptions=True)
        self.voice.synthesize = self.engine
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_a_copy_cancelled_while_the_engines_are_silent_keeps_no_approval(self):
        ref = await self.draft()

        async def silent(*_, **__):
            await self.call("host-a", "radio_script_cancel", **ref)
            return None, 0.0

        self.voice.synthesize = silent
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["history"][0]["decision"]), ("cancelled", None))

    async def test_a_recording_that_no_longer_fits_is_made_once_and_gives_way_to_the_next_script(self):
        self.now = _kst_ts(23, 59) + 60 - self.cfg_live.station.speech_retry_seconds - 5
        ref = await self.draft()
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="오늘 이야기는 여기까지예요.")
        self.assertIsNone(self.event(waiting))
        self.voice.synthesize = self.engine
        await self.next_recording()  # Five seconds remain for a six second line.
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "no_airtime"))
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertIsNotNone(self.event(waiting))
        self.now += 1
        await self.air.tick()
        self.assertFalse(self.air.scripts.recordings)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_a_requested_song_too_long_to_replace_a_station_song_is_introduced_once(self):
        end = _kst_ts(23, 59) + 60
        self.now = end - self.track["seconds"] - 20
        ref = await self.draft(request_id=self.request())
        await self.approve_in_silence(ref)
        self.voice.synthesize = self.engine
        (self.store.audio_dir / "chapter-song.mp3").write_bytes(b"ID3FAKEAUDIO")
        fill = self.store.enqueue_segment(kind=SegmentKind.SPOT, audio_file="chapter-song.mp3", speaker="station",
                                          programme_key=self.air._programme_key(self.cfg_live.station.channel("main"), self.now),
                                          text="바다", duration=190, now=self.now)
        self.store.start_segment(fill["id"], self.now, fill=FillSource.STATION)
        with patch.object(self.air, "_reading_song_on_air", return_value=fill["id"]):
            await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "no_airtime"))
        self.assertEqual(self.store.current_segment("main")["id"], fill["id"])
        self.assertEqual(len(self.voice.calls), 1)

    async def test_an_approval_waits_unrecorded_while_the_queue_leaves_no_room(self):
        item_id = self.wire_story(ttl=300)
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        await self.approve_in_silence({k: draft[k] for k in ("script_id", "revision")})
        self.voice.synthesize = self.engine
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="바람", title="긴 밤", seconds=181)
        key = self.air._programme_key(self.cfg_live.station.channel("main"), self.now)
        for name in (self.track["id"], "ZYXWVUTSRQP"):
            self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=name, speaker="host-a", duration=181,
                                       programme_key=key, now=self.now)
        await self.next_recording()
        held = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual(held["last_refusal"], "Bulletin cannot finish before its deadline")
        self.assertFalse(self.voice.calls)
        await self.call("host-a", "radio_control", command="skip", channel="main")
        await self.next_recording()
        await self.next_recording()
        self.assertEqual([words for _, words in self.voice.calls], ["공연 시간이 바뀌었습니다."])

    async def test_a_recording_waits_for_room_when_the_queue_grew_during_its_attempt(self):
        item_id = self.wire_story(ttl=300)
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        answer = await self.hang_recording({k: draft[k] for k in ("script_id", "revision")})
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="바람", title="긴 밤", seconds=181)
        for name in (self.track["id"], "ZYXWVUTSRQP"):
            await self.call("host-a", "radio_play", channel="main", track_id=name)
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        held = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual((held["state"], held["last_refusal"]), ("in_review", "Bulletin cannot finish before its deadline"))
        await self.call("host-a", "radio_control", command="skip", channel="main")
        await self.next_recording()
        await self.next_recording()
        done = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual(done["state"], "queued")

    async def record_an_offered_song(self, *, seconds_left, play=None):
        """Record the introduction of a curator's offer that needs its whole song before the programme ends.

        `play` starts another song while the engine is at work.
        """
        end = _kst_ts(23, 59) + 60
        self.now = end - seconds_left
        ref = await self.draft()
        copy, = self.store.db.execute("SELECT copy_json FROM radio_script_versions").fetchone()
        offer = {"proposals": [{"edition": "e" * 64, "curator": "curator-x"}], "deadline": end}
        self.store.db.execute("UPDATE radio_script_versions SET copy_json=?",
                              (json.dumps({**json.loads(copy), "music_offer": offer}, ensure_ascii=False),))
        with patch.object(self.air.reserve, "_playable", side_effect=lambda _air, ids: set(ids)):
            answer = await self.hang_recording(ref)
            if play:
                await self.call("host-a", "radio_play", channel="main", track_id=play)
            answer.set()
            await asyncio.gather(*self.air.scripts.recordings.values())
            done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(len(self.voice.calls), 1)
        return done

    async def test_an_offered_song_waits_while_only_the_song_on_air_is_in_its_way(self):
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="바람", title="긴 밤", seconds=320)
        held = await self.record_an_offered_song(seconds_left=520, play="ZYXWVUTSRQP")
        self.assertEqual((held["state"], held["awaiting_recording"]), ("in_review", True))
        self.assertIn("cannot finish before handover", held["last_refusal"])

    async def test_an_offered_song_too_long_for_its_programme_is_introduced_once(self):
        gone = await self.record_an_offered_song(seconds_left=self.track["seconds"] + 35)
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "no_airtime"))

    async def test_a_station_song_must_be_over_in_time_for_an_approved_request(self):
        end = _kst_ts(23, 59) + 60
        ref = await self.draft(request_id=self.request())
        limit = self.air.scripts.fill_deadline
        self.assertEqual(limit("main", self.now), math.inf)  # Under review it holds the air by itself.
        await self.approve_in_silence(ref)
        song = end - self.track["seconds"]
        words = song - limit("main", self.now)
        self.assertTrue(6 < words < 20, words)  # The engine will take six seconds for these words.
        self.assertEqual(limit("cinema", self.now), math.inf)
        # The estimate is on the long side, so the limit holds as long as the song alone fits.
        self.assertEqual(limit("main", song), song - words)
        # A copy that is too late anyway must not cost the station its music as well.
        self.assertEqual(limit("main", song + 1), math.inf)

    async def test_the_station_leaves_the_presenters_own_pick_its_introduction_or_its_whole_song(self):
        end = _kst_ts(23, 59) + 60
        await self.approve_in_silence(await self.draft())
        limit = self.air.scripts.fill_deadline
        words = end - limit("main", self.now)
        self.assertTrue(6 < words < 20, words)
        whole = end - self.track["seconds"] - words
        self.assertEqual(limit("main", self.now, whole_picks=True), whole)
        # The end of the programme can cut this song, so the rest of it still counts.
        self.assertEqual(limit("main", end - 1, whole_picks=True), whole)

    async def test_an_attempt_the_station_refuses_says_why_and_is_repeated(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        self.voice.synthesize = AsyncMock(side_effect=OSError("/private/audio"))
        await self.next_recording()
        waiting = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((waiting["awaiting_recording"], waiting["last_refusal"]),
                         (True, "The attempt failed (OSError)"))
        self.voice.synthesize = self.engine
        await self.next_recording()
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_a_revision_the_editor_has_not_seen_is_never_recorded(self):
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="approve")
        self.voice.synthesize = self.engine
        self.now += self.cfg_live.station.speech_retry_seconds
        self.air.scripts.record_approved("main", self.now)
        # Both decisions land before the attempt gets its first turn on the loop.
        await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION)
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertFalse(self.voice.calls)
        draft = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((draft["state"], draft["revision"], draft["history"][0]["decision"]), ("in_review", 2, None))

    async def test_a_guest_who_starts_hosting_elsewhere_ends_an_unrecorded_question(self):
        self.now = _kst_ts(15, 59) + 40
        ref = await self.draft(track_id=None, text="같은 북소리가 왜 다르게 들릴까요?", ask_guest="host-b")
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="잠깐 창밖 이야기를 해 볼게요.")
        self.voice.synthesize = self.engine
        await self.next_recording()  # The guest's own programme began at four.
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "guest_unavailable"))
        self.assertIsNotNone(self.event(waiting))
        self.assertFalse(self.voice.calls)

    async def test_a_newsreader_who_starts_hosting_elsewhere_ends_an_unrecorded_bulletin(self):
        self.enable_newsroom()
        self.cfg.write_text(self.cfg.read_text().replace('hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "producer"]')
                            .replace('title = "Afternoon Cinema"\n  host = "host-b"', 'title = "Afternoon Cinema"\n  host = "producer"'))
        self.cfg_live.reload_strict()
        self.now = _kst_ts(15, 59) + 40
        draft = await self.call("producer", "radio_newsroom", action="submit", kind="bulletin", title="공연 안내",
                                body="공연 시간이 바뀌었습니다.", consent=True, air_now=True, channel="main", delivery="scripted")
        await self.approve_in_silence({k: draft[k] for k in ("script_id", "revision")})
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "presenter_unavailable"))
        self.assertFalse(self.voice.calls)

    async def test_a_repeated_recording_leaves_the_microphone_to_the_presenter(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        line = await asyncio.wait_for(self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                                                text="잠깐 창밖 이야기를 해 볼게요."), 5)
        self.assertEqual(self.store.current_segment("main")["id"], line["voice_segment"]["id"])
        for _ in range(5):
            await self.begin_recording()
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")
        self.assertEqual(len(self.voice.calls), 2)  # The same copy had one attempt at a time.

    async def test_a_stop_refuses_the_recording_that_was_under_way(self):
        answer = await self.hang_recording(await self.draft())
        attempt, = self.air.scripts.recordings.values()
        await self.call("host-a", "radio_control", command="stop", channel="main")
        answer.set()
        await attempt
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))

    async def test_a_shutdown_waits_until_its_recordings_are_over(self):
        await self.hang_recording(await self.draft())
        attempt, = self.air.scripts.recordings.values()
        await self.air.shutdown()
        self.assertTrue(attempt.done())
        self.assertFalse(self.air.scripts.recordings)

    async def test_an_unrecorded_guest_answer_does_not_wait_for_the_presenters_engine(self):
        ask = await self.review_invitation()
        await self.approve_in_silence(await self.draft(track_id=None, text="잠깐 창밖 이야기를 해 볼게요."))
        draft = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                consent=True, text="잠깐 쉬는 박자가 달라요.", submit_for_review=True)
        await self.review(EDITOR, decision="approve", feedback="좋아요.",
                          **{k: draft[k] for k in ("script_id", "revision")})
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        silent = asyncio.Event()

        async def by_speaker(speaker, words, **options):
            if speaker == "host-a":
                await silent.wait()
                return None, 0.0
            return await self.engine(speaker, words, **options)

        self.voice.synthesize = by_speaker
        await self.begin_recording()
        await asyncio.wait(self.air.scripts.recordings.values(), return_when=asyncio.FIRST_COMPLETED)
        answer = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(answer["state"], "answered")
        self.assertEqual(self.store.get_segment(answer["reply_segment_id"])["text"], "잠깐 쉬는 박자가 달라요.")
        self.assertEqual(len(self.air.scripts.recordings), 1)
        silent.set()
        await asyncio.gather(*self.air.scripts.recordings.values())

    async def test_an_unrecorded_bulletin_is_recorded_before_its_deadline(self):
        item_id = self.wire_story()
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        approved = await self.approve_in_silence({k: draft[k] for k in ("script_id", "revision")})
        self.assertTrue(approved["awaiting_recording"])
        self.voice.synthesize = self.engine
        await self.next_recording()
        self.assertEqual([words for _, words in self.voice.calls], ["공연 시간이 바뀌었습니다."])
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "aired")

    async def test_a_guest_without_an_output_is_refused_before_the_question_is_recorded(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        ref = await self.draft(track_id=None, text="같은 북소리가 왜 다르게 들릴까요?", ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve", feedback="듣는 법을 묻습니다.", rejected=True)
        self.assertFalse(self.voice.calls)

    async def test_an_unreviewed_line_reports_the_silent_engines_to_its_speaker(self):
        self.voice.synthesize = AsyncMock(return_value=(None, 0.0))
        refused = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", rejected=True)
        self.assertEqual(refused["code"], "speech_unavailable")

    async def test_a_guest_whose_question_closed_is_not_told_that_the_engines_were_silent(self):
        await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                        ask_guest="guest-c", text="어떤 소리가 오래 남았나요?")
        await self.air.tick()
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]

        async def closed(*_, **__):
            self.store.resolve_panel_ask(ask["ask_id"], AskState.EXPIRED, now=self.now)
            return None, 0.0

        self.voice.synthesize = closed
        refused = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                  consent=True, text="잠깐 쉬는 박자요.", rejected=True)
        self.assertEqual(refused["message"], "Panel ask changed, expired or closed while synthesizing")

    async def test_changed_recording_keeps_review_pending(self):
        ref = await self.draft()
        self.voice.on_before_finish = lambda: self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="다른 가수", title="다른 곡", seconds=181)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertEqual((await self.call("host-a", "radio_scripts"))["scripts"][0]["state"], "in_review")
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())

    async def test_outbox_failure_rolls_back_approval_and_audio(self):
        ref = await self.draft()
        with patch.object(self.store, "enqueue_signal", side_effect=ValueError("delivery failed")):
            await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertEqual((await self.call("host-a", "radio_scripts"))["count"], 1)

    async def test_installation_and_signed_webhook_send_only_script_reference(self):
        installer = _load_script("install-radio.py")
        ws = self.root / "workspace"
        (ws / ".masc").mkdir(parents=True, mode=0o700)
        args = installer.build_parser().parse_args([
            "--base-path", str(ws), "--masc-port", "8935", "--data-dir", str(self.root),
            "--review-to", "group:evening-desk.in.dispatch_one",
        ])
        with patch.object(installer, "_release_source", return_value="test-main"):
            res = installer.install_radio(args)
        installed = Path(res["manifest_path"])
        self.assertTrue((installed.parent / "script_desk.py").is_file())
        manifest = tomllib.loads(installed.read_text())
        self.assertIn("radio_script_review", manifest["world"]["tools"]["export"])
        self.assertIn("script_review", manifest["world"]["outputs"])
        cables = tomllib.loads(res["patch_toml"])["cables"]
        endpoints = {c["from"]: c["to"] for c in cables}
        self.assertEqual(endpoints["addon:radio/radio.out.script_review"], "group:evening-desk.in.dispatch_one")
        self.assertEqual(endpoints["addon:radio/radio.out.script-host-a"], "keeper:host-a.in.inbox")

        patch_path = Path(res["patch_path"])
        rewired = patch_path.read_text().replace("group:evening-desk.in.dispatch_one", "keeper:another.in.inbox")
        patch_path.write_text(rewired, encoding="utf-8")
        with patch.object(installer, "_release_source", return_value="test-main"):
            again = installer.install_radio(args)
        self.assertTrue(again["patch_preserved"])
        self.assertEqual(patch_path.read_text(), rewired)
        self.assertEqual(again["digest"], res["digest"])

        ref = await self.draft()
        sent = []
        class FakeCurl:
            returncode = 0
            async def communicate(self, data):
                sent.append(data)
                return b"body\n503", b""
        with patch("patchbay_signal.asyncio.create_subprocess_exec", return_value=FakeCurl()), \
             patch("signal_delivery.time.time", return_value=self.now):
            await pump_signals_once(self.store, ws / ".masc", 8935, "radio", now=self.now)
        self.assertEqual(len(sent), 1)
        body = json.loads(json.loads(sent[0].decode().split("data-binary = ")[1]))
        self.assertEqual(body["payload"], {"kind": SignalKind.SCRIPT_REVIEW, "channel": "main", **ref})
        self.assertEqual(len(self.store.due_signals(self.now + 30)), 1)
