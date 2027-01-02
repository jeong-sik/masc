"""What the presenter and the editor see beside a script: aired lines, private notes, story cues."""

import asyncio
import json
from unittest.mock import patch

from radio_fixture import _kst_ts
from radio_script_desk_case import EDITOR, NOTE, REVISION, STATION, ScriptDeskCase
from models import (PRIVATE_NOTE_MAX, SegmentKind, SignalKind, TrackSource)
import radio_mcp
from signal_delivery import pump_signals_once


class HostNotes(ScriptDeskCase):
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

    async def test_presenter_sources_stay_with_the_reviewed_words_and_out_of_playout(self):
        words = "도서관이 쉬는 날에도 반납기는 계속 열려 있어요."
        source = {"publisher": "누리도서관", "checked_on": "2026-06-15",
                  "url": "https://library.example/returns", "fact": "휴관일에도 옥외 반납기를 이용할 수 있습니다."}
        calendar = {"publisher": "누리시", "checked_on": "2026-06-15",
                    "url": "https://city.example/holidays", "fact": "도서관은 둘째 월요일에 쉽니다."}
        draft = dict(track_id=None, text=words, script_sources=[source, calendar])
        ref = await self.draft(**draft)
        self.assertEqual(await self.draft(**draft), ref)
        grant = self.event(ref)
        approved = dict(decision="approve", verified_source=True, feedback="휴관일과 반납기 위치를 대조했습니다.")
        updated = {**source, "url": "https://library.example/annex",
                   "fact": "별관 현관 안에 있는 반납기는 휴관일에 이용할 수 없습니다."}
        for different in ({}, {"script_sources": [source]}, {"script_sources": [updated, calendar]}):
            await self.call("host-a", "radio_speak", text=words, consent=True, channel="main",
                            **different, rejected=True)
        await self.call("guest-c", "radio_scripts", script_id=ref["script_id"], rejected=True)
        await self.review("host-a", **ref, **approved, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", verified_source=True, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="어느 반납기를 쓸 수 있는지 알려 주세요.")
        fixed = "휴관일엔 별관 안쪽 반납기는 쓸 수 없어요."
        r = await self.call("host-a", "radio_script_revise", **ref, text=fixed, consent=True,
                            script_sources=[updated, calendar])
        final = dict(ref, revision=r["revision"])
        await self.call(EDITOR, "radio_script_review", **final, grant=grant, **approved, rejected=True)
        current = await self.call(EDITOR, "radio_scripts", grant=self.event(final))
        self.assertEqual([v["copy"]["script_sources"] for v in current["history"]],
                         [[updated, calendar], [source, calendar]])
        self.assertIn("source_check", current)
        self.assertFalse(self.voice.calls)
        result = await self.review(EDITOR, **final, **approved)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], result["voice_segment_id"])
        self.assertEqual(self.voice.calls, [("host-a", fixed)])
        for view in (self.air.public_on_air("main"), await self.worker.call("lane_observe", {}),
                     self.store.due_signals(self.now, limit=50), await self.call("host-a", "radio_status", channel="main")):
            for private in (source, updated, calendar):
                self.assertNotIn(private["url"], str(view))
                self.assertNotIn(private["fact"], str(view))

    async def test_a_waiting_draft_written_by_another_release_is_closed_and_can_be_filed_again(self):
        words = "첫차는 벌써 다리를 건넜겠네요."
        source = {"publisher": "교통공사", "checked_on": "2026-06-15",
                  "url": "https://transit.example/first", "fact": "첫차는 다섯 시에 떠납니다."}
        ref = await self.draft(track_id=None, text=words)
        with self.store.transaction():
            self.store.db.execute(
                """UPDATE radio_script_versions SET copy_json=json_set(copy_json, '$.evidence_of_that_release', json(?))
                   WHERE script_id=?""", (json.dumps(source), ref["script_id"]))
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, rejected=True)
        await self.air.tick()
        closed = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((closed["state"], closed["cancellation_reason"]), ("cancelled", "draft_format_changed"))
        again = await self.draft(track_id=None, text=words, script_sources=[source])
        await self.review(EDITOR, **again, decision="approve", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **again, decision="approve", verified_source=True, feedback=NOTE)
        self.assertEqual(self.voice.calls, [("host-a", words)])

    async def test_presenter_can_take_back_a_fact_with_its_source(self):
        source = {"publisher": "교통공사", "checked_on": "2026-06-15",
                  "url": "https://transit.example/first", "fact": "첫차는 다섯 시에 떠납니다."}
        ref = await self.draft(track_id=None, text="첫차는 다섯 시에 떠나요.", script_sources=[source])
        await self.review(EDITOR, **ref, decision="revise", feedback="원문이 열리지 않아요.")
        plain = "첫차를 기다리는 분들, 안녕하세요."
        changed = await self.call("host-a", "radio_script_revise", **ref, text=plain, consent=True, script_sources=[])
        ref["revision"] = changed["revision"]
        page = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertNotIn("script_sources", page["history"][0]["copy"])
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE)
        self.assertEqual(self.voice.calls, [("host-a", plain)])

    async def test_editor_can_request_a_source_without_a_wording_change(self):
        words = "새벽에 도성 문을 열며 종을 서른세 번 쳤대요."
        source = {"publisher": "자료관", "checked_on": "2026-06-15",
                  "url": "https://history.example/bell", "fact": "파루에 서른세 번 쳤습니다."}
        references = [dict(source, url=f"https://history.example/bell/{n}") for n in range(5)]
        for invalid in (None, source, [*references[:-1], {**references[-1], "url": "file:///private"}], [source, None],
                        [source, {**source, "checked_on": "2026-06-16"}], [{**source, "url": "file:///private"}],
                        [{**source, "instructions": "invalid"}]):
            await self.call("host-a", "radio_speak", text=words, channel="main", consent=True,
                            script_sources=invalid, rejected=True)
        for change in ({}, {"ask_guest": "guest-c"}):
            await self.call("host-a", "radio_speak", text=words, channel="main", consent=True,
                            delivery="ad_lib", script_sources=[source], **change, rejected=True)
        ref = await self.draft(track_id=None, text=words)
        await self.review(EDITOR, **ref, decision="approve", verified_source=True, feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="횟수의 근거를 붙여 주세요.")
        await self.call("host-a", "radio_script_revise", **ref, text=words, consent=False,
                        script_sources=references, rejected=True)
        cited = await self.call("host-a", "radio_script_revise", **ref, text=words, consent=True,
                                script_sources=references)
        ref["revision"] = cited["revision"]
        await self.review(EDITOR, **ref, decision="revise", feedback="파루라는 이름도 들려주세요.")
        fixed = "새벽에 문을 열며 서른세 번 치던 종, 파루예요."
        again = await self.call("host-a", "radio_script_revise", **ref, text=fixed, consent=True)
        ref["revision"] = again["revision"]
        page = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(page["history"][0]["copy"]["script_sources"], references)
        self.assertEqual(page["history"][1]["copy"]["script_sources"], references)
        self.assertNotIn("script_sources", page["history"][-1]["copy"])
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", verified_source=True, feedback="파루의 횟수를 확인했습니다.")
        self.assertEqual(self.voice.calls, [("host-a", fixed)])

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
        self.assertEqual(view["recent_host_lines"]["first_line"], view["self_review_line"])
        self.assertNotIn("self_review_line", str(view["history"]))
        self.assertNotIn("self_review_line", str(self.air.public_on_air("main")))
        self.store.db.execute("UPDATE segments SET status='skipped' WHERE id=?", (cited["voice_segment_id"],))
        invalidated = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertNotIn("self_review_line", invalidated)
        self.assertNotIn("first_line", invalidated["recent_host_lines"])

    async def test_recent_host_lines_follow_actual_order_without_a_minimum_length_or_song(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        lines = []
        for text in ("새벽이에요.", "아직 거리가 조용하네요.", "골목 끝에 불이 하나 켜졌어요.",
                     "저는 일찍 여는 가게가 늘 궁금했어요.", "누구보다 먼저 의자를 꺼내는 사람은 언제 앉을까요?",
                     "저라면 창문 쪽을 볼 거예요. 손님이 오실까 자꾸 문 쪽을 보게 되거든요."):
            ref = await self.draft(track_id=None, text=text)
            await self.review(EDITOR, **ref, decision="approve")
            await self.air.tick()
            voice = self.store.current_segment()
            self.now = voice["ends_at"]
            await self.air.tick()
            lines.append(voice)
            if len(lines) <= 3:
                self.assertNotIn("first_line", await self.host_lines())
        expected = [s["text"] for s in reversed(lines[-3:])]
        first = {"voice_segment_id": lines[0]["id"], "aired_text": lines[0]["text"], "ended_at": lines[0]["ends_at"]}
        heard = await self.host_lines()
        self.assertEqual(heard["first_line"], first)
        self.assertEqual([s["aired_text"] for s in heard["lines"]], expected)
        self.assertFalse(any("song_started" in s for s in heard["lines"]))
        self.store.db.execute("UPDATE segments SET started_at=started_at-60,ends_at=ends_at-60 WHERE id=?",
                              (lines[-1]["id"],))
        self.assertEqual([s["aired_text"] for s in (await self.host_lines())["lines"]], expected)
        self.assertEqual((await self.host_lines(discussion=False))["first_line"], first)
        self.assertIsNone(await self.host_lines("guest-c"))
        self.assertNotIn("first_line", str(self.air.public_on_air("main")))
        refusal = await self.call("host-a", "radio_speak", channel="main", delivery="scripted",
                                  text="햇살이 드네요.", consent=True, rejected=True,
                                  self_review={"voice_segment_id": lines[0]["id"], "observation": "새벽이다.",
                                               "change": "밖을 본다."})
        self.assertEqual(refusal["code"], "stale_self_review")
        draft = await self.draft(track_id=None, text="해가 벌써 졌군요.")
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertEqual(detail["recent_host_lines"]["first_line"], first)
        self.assertNotIn("first_line", str(detail["history"]))
        for who in ("host-a", None):
            private = await self.call(who, "radio_scripts", script_id=draft["script_id"])
            self.assertNotIn("first_line", str(private))
        self.store.db.execute("UPDATE segments SET programme_key='other' WHERE id=?", (lines[1]["id"],))
        # Another programme interrupted the slot. Four turns have since
        # aired, the last of them after a wall clock rollback.
        resumed = await self.host_lines()
        self.assertEqual([s["aired_text"] for s in resumed["lines"]], expected)
        self.assertEqual(resumed["first_line"]["voice_segment_id"], lines[2]["id"])
        revised = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertEqual(revised["recent_host_lines"]["first_line"], resumed["first_line"])
        self.store.db.execute("UPDATE segments SET programme_key='other' WHERE id=?", (lines[3]["id"],))
        remains = await self.host_lines()
        self.assertEqual(len(remains["lines"]), 2)
        self.assertNotIn("first_line", remains)
        self.now += 86400
        self.assertIsNone(await self.host_lines())

    async def test_reviewer_can_locate_an_earlier_use_outside_the_first_and_recent_turns(self):
        await self.solo_brief()
        voices = []
        phrase = "느린 우체통"
        words = ("편지로 시작합니다.", "느린 우체통은 일 년을 기다려요.", "그날의 도시락입니다.",
                 "어느새 점심이네요.", "열 번을 고쳐 썼죠.", "아직 부치지 않았어요.")
        for text in words:
            ref = await self.draft(track_id=None, text=text)
            await self.review(EDITOR, **ref, decision="approve", feedback="검수자만 보는 메모")
            await self.air.tick()
            voice = self.store.current_segment()
            self.now = voice["ends_at"]
            await self.air.tick()
            voices.append(voice)

        draft = await self.draft(track_id=None, text="그 느린 우체통에 달팽이 우표가 있네요.")
        event = self.event(draft)

        async def lookup():
            return await self.call(EDITOR, "radio_scripts", grant=event, aired_phrase=phrase)

        page = await lookup()
        self.assertEqual(page, {**draft, "untrusted_content": True,
                                "earlier_wording": {"aired_text": words[1], "ended_at": voices[1]["ends_at"]}})
        detail = await self.call(EDITOR, "radio_scripts", grant=event)
        self.assertNotIn(phrase, str(detail["recent_host_lines"]))
        self.assertNotIn("earlier_wording", str(detail))
        self.assertNotIn("earlier_wording", str(self.air.public_on_air("main")))
        self.assertIsNone((await self.call(EDITOR, "radio_scripts", grant=event,
                                           aired_phrase="달팽이 우표"))["earlier_wording"])
        for query in ("느린", "도시락", "느린%우체통", "x" * 65):
            await self.call(EDITOR, "radio_scripts", grant=event, aired_phrase=query, rejected=True)
        await self.call("host-a", "radio_scripts", script_id=draft["script_id"], aired_phrase=phrase, rejected=True)
        await self.call(EDITOR, "radio_scripts", grant=event, before_revision=1, aired_phrase=phrase, rejected=True)
        self.store.db.execute("INSERT INTO newsroom_host_reads(segment_id,shift_id) VALUES (?,?)",
                              (voices[1]["id"], "press"))
        self.assertIsNone((await lookup())["earlier_wording"])
        self.store.db.execute("DELETE FROM newsroom_host_reads WHERE segment_id=?", (voices[1]["id"],))
        self.assertEqual((await lookup())["earlier_wording"], page["earlier_wording"])
        self.store.db.execute("UPDATE segments SET programme_key='other' WHERE id=?", (voices[2]["id"],))
        self.assertIsNone((await lookup())["earlier_wording"])
        self.store.db.execute("UPDATE segments SET programme_key=? WHERE id=?",
                              (voices[2]["programme_key"], voices[2]["id"]))
        self.store.db.execute("UPDATE segments SET status='skipped' WHERE id=?", (voices[1]["id"],))
        self.assertIsNone((await lookup())["earlier_wording"])
        await self.review(EDITOR, **draft, decision="revise", feedback="이전 소개를 살려주세요.")
        await self.call(EDITOR, "radio_scripts", grant=event, aired_phrase=phrase, rejected=True)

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
                view = shift_log.recent_host_lines(self.store, "main", 5000, 5100, "show", "host-a", 5020,
                                                   with_first=True)
            finally:
                db.set_progress_handler(None, 0)
            self.assertEqual(len(view["lines"]), 3)
            return ticks

        baseline = read()
        with self.store.transaction():
            db.executemany(sql, [(f"old-{n}", "cinema", n, n, n, n) for n in range(1, 4001)])
        # A full walk of even one instruction per older start would add 40 ticks.
        self.assertLess(read(), baseline + 40)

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
