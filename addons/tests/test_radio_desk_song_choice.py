"""Finding a song, comparing it, dropping it from a script and which recording is offered first."""

import hashlib
from http.client import IncompleteRead
import json
import os
from unittest.mock import patch

from radio_fixture import _kst_ts
from radio_script_desk_case import EDITOR, NOTE, REVISION, STATION, ScriptDeskCase
from models import (FillSource, RequestStatus, SegmentKind, SegmentStatus, TrackSource)
from search import TrackSearcher, Videos


class SongChoice(ScriptDeskCase):
    async def test_reviewer_can_place_an_earlier_singer_across_a_station_song_and_a_revision(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        first = self.store.current_segment()
        self.now = first["ends_at"] - 5.957339
        sent = self.now
        draft = await self.draft(track_id=self._second_cinema_song(), text="같은 목소리로 한 곡 더 들을게요.")
        grant = self.event(draft)
        self.now = first["ends_at"] - 2.414146
        read = await self.call(EDITOR, "radio_scripts", grant=grant)
        moment = read["music_at_review"]
        self.assertTrue(moment["untrusted_content"])
        self.assertEqual((moment["submitted_at"], moment["as_of"]), (sent, self.now))
        self.assertEqual(moment["latest"], {
            "aired_title": first["title"], "started_at": first["started_at"],
            "started_after_submission": False, "remaining_seconds": 2,
        })
        self.assertNotIn("previous", moment)
        self.assertNotIn("music_at_review", str(read["history"]))
        for actor in ("host-a", None):
            self.assertNotIn("music_at_review", await self.call(actor, "radio_scripts", script_id=draft["script_id"]))
        self.assertNotIn("music_at_review", str(self.air.public_on_air("main")))
        self.store.finish_segment(first["id"], now=first["ends_at"])
        self.now = first["ends_at"] + 8.3
        reserve = self.store.upsert_track(track_id="AAAAAABBBBB", source=TrackSource.YOUTUBE,
                                          artist="역", title="저녁", seconds=258)
        other = self.store.enqueue_segment(channel="main", speaker="station", kind=SegmentKind.TRACK,
                                           duration=258, title="역 - 저녁", track_id=reserve["id"], now=self.now)
        self.store.start_segment(other["id"], self.now, fill=FillSource.STANDBY)
        self.store.upsert_track(track_id=reserve["id"], source=TrackSource.YOUTUBE,
                                artist="수정된 이름", title="바뀐 제목", seconds=258)
        self.now = first["ends_at"] + 14.430312
        changed = (await self.call(EDITOR, "radio_scripts", grant=grant))["music_at_review"]
        self.assertTrue(changed["latest"]["started_after_submission"])
        self.assertEqual(changed["latest"]["aired_title"], "역 - 저녁")
        self.assertEqual(changed["latest"]["remaining_seconds"], 251)
        self.assertEqual(changed["previous"]["aired_title"], first["title"])
        self.assertNotIn("remaining_seconds", changed["previous"])
        self.assertFalse(self.store.queued_segments())
        await self.review(EDITOR, **draft, decision="revise", feedback="그 사이 노래가 바뀌었어요. 가수 이름을 밝혀 주세요.")
        self.now += 3
        await self.call("host-a", "radio_script_revise", **draft, consent=True, text="아까 먼 바다를 부른 하늘 씨예요.")
        next_grant = self.event({**draft, "revision": 2})
        new = await self.call(EDITOR, "radio_scripts", grant=next_grant)
        self.assertEqual(new["music_at_review"]["submitted_at"], self.now)
        self.assertFalse(new["music_at_review"]["latest"]["started_after_submission"])
        older = await self.call(EDITOR, "radio_scripts", grant=next_grant, before_revision=2)
        self.assertNotIn("music_at_review", older)
        self.assertFalse(self.store.queued_segments())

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
        for track_id in (self.track["id"], "unknown"):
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
        self.assertIsNone(self.store.listener_music_choice(queued["track_segment_id"]))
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
        draft = await self.draft(track_id=None, text="목소리가 잦아들기를 기다렸어요.")
        grant = self.event(draft)

        async def observed(expected):
            host = await self.call("host-a", "radio_status", channel="main", discussion=True)
            editor = await self.call(EDITOR, "radio_scripts", grant=grant)
            report = await self.call("host-a", "radio_status", channel="main", airplay_offset=0)
            if expected:
                latest = editor["music_at_review"]["latest"]
                self.assertEqual(latest["started_at"], self.now)
                self.assertTrue(latest["started_after_submission"])
                self.assertEqual(latest["aired_title"], playing["title"])
            else:
                self.assertNotIn("music_at_review", editor)
            self.assertEqual(sum(song["starts"] for song in report["songs"]), expected)
            self.assertEqual(host["channel"]["slot_progress"]["tracks_started"], expected)
            self.assertEqual(editor["slot_progress"], host["channel"]["slot_progress"])
            return report["songs"]

        self.assertEqual(await observed(0), [])
        self.now += 6
        song, = await observed(1)
        self.assertEqual(song["last_at"], self.now)
        hit = await self.call("host-a", "radio_search", channel="main", query=self.track["id"])
        self.assertEqual(hit["tracks"][0]["airplay"]["starts"], 1)

    async def test_slot_counts_a_gap_song_by_its_music_start_and_only_if_it_played(self):
        start = _kst_ts(0, 0)
        self.now = start + 90

        def gap(at, cut):
            line = self.store.enqueue_segment(channel="main", kind=SegmentKind.SPOT, speaker="station",
                                              title="Reprise", duration=40, now=at)
            self.store.record_station_play(line, "gap", None, None, original_sha256="b" * 64)
            self.store.start_segment(line["id"], at)
            self.store.record_interlude(line["id"], at + 5)
            self.store.finish_segment(line["id"], SegmentStatus.SKIPPED, now=cut)

        gap(start - 20, start - 6)  # Music in the previous slot.
        gap(start - 5, start + 2)   # Introduction before midnight, music at midnight.
        gap(start + 20, start + 24)  # Cut during the introduction.
        gap(start + 30, start + 35)  # Cut at the first note.
        gap(start + 40, start + 46)  # One second of music.
        view = await self.call("host-a", "radio_status", channel="main")
        self.assertEqual(view["channel"]["slot_progress"]["tracks_started"], 2)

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
                      {"listen_for": "첫 소리"}, {"drop_invitation": True}):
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

    async def test_a_rewrite_can_bring_another_recording_but_speech_has_none_to_replace(self):
        self.next_song_policy(daily=True)
        single = self.store.upsert_track(track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
                                         artist=self.track["artist"], title=self.track["title"], seconds=158)
        ref = await self.draft(text=REVISION)
        await self.review(EDITOR, **ref, decision="revise", feedback="말은 좋습니다. 싱글 녹음으로 바꿔 주세요.")
        await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION,
                        replacement_track_id=single["id"], break_note="싱글 녹음으로 바꿨습니다.")
        revised = {**ref, "revision": 2}
        seen = await self.call(EDITOR, "radio_scripts", grant=self.event(revised))
        self.assertEqual(seen["history"][0]["copy"]["recording"]["id"], single["id"])
        await self.call("host-a", "radio_script_cancel", **revised)
        spoken = await self.draft(track_id=None, text="어제의 이야기를 마칩니다.")
        await self.review(EDITOR, **spoken, decision="reselect", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **spoken, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", replacement_track_id=self.track["id"], break_note=NOTE,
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
