"""Questions, answers and what the presenter says after them, on their way through the desk."""

import asyncio
import json
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import _kst_ts
from radio_script_desk_case import EDITOR, NOTE, REVISION, STATION, WORDS, ScriptDeskCase
from models import (AskState, FillSource, RequestStatus, SegmentKind, SegmentStatus, TrackSource)
from search import TrackSearcher, Videos


class PanelTurns(ScriptDeskCase):
    async def invitations(self, actor="host-a", *, discussion=True):
        result = await self.call(actor, "radio_status", channel="main", discussion=discussion)
        return result["channel"].get("recent_invitations")

    async def reviewed_invitation(self, words):
        ref = await self.draft(track_id=None, text=words, ask_guest="guest-c", question="비공개 진행 메모")
        await self.review(EDITOR, **ref, decision="approve", feedback="문 앞에서 누구를 기다리는지 묻습니다.")
        await self.air.tick()
        question = self.store.current_segment()
        self.assertEqual(question["text"], words)
        ask = self.store.question_for_segment(question["id"])
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["id"], decision="accept",
                        consent=True, text="문이 열려도 한동안 불을 켜지 않았어요.")
        return question

    async def test_reviewed_invitations_reach_the_presenter_and_editor_across_other_speech(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        words = ("안에서 누가 걸어오는 소리가 들렸어요. " * 6) + "여기서 문을 열었을까요?"
        line = await self.reviewed_invitation(words)
        self.assertIsNone(await self.invitations())
        self.now = line["ends_at"]
        await self.air.tick()
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        for comment in ("신발 소리가 가까워져요.", "가다가 한 번 멈춰요.", "이제는 발끝으로 걷네요."):
            await self.call("host-a", "radio_speak", channel="main", delivery="ad_lib", consent=True, text=comment)
            self.now = self.store.current_segment()["ends_at"]
            await self.air.tick()
        self.assertNotIn(line["id"], [r["voice_segment_id"] for r in (await self.host_lines())["lines"]])
        history = await self.invitations()
        self.assertEqual(history, {"untrusted_content": True, "lines": [
            {"opening": words[:48], "ending": words[-48:], "ended_at": line["ends_at"]},
        ]})
        self.assertEqual(await self.invitations(discussion=False), history)
        self.assertIsNone(await self.invitations("guest-c"))
        self.assertIsNone(await self.invitations("host-b"))
        self.assertIsNone(await self.invitations(None))
        self.assertNotIn("recent_invitations", self.air.public_on_air("main"))
        draft = await self.draft(track_id=None, text="발걸음이 거기서 끊겼네요.", ask_guest="guest-c")
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertEqual(detail["recent_invitations"], history)
        author = await self.call("host-a", "radio_scripts", script_id=draft["script_id"])
        self.assertNotIn("recent_invitations", author)
        self.store.close_channel_asks("main", now=self.now)
        self.assertIsNone(await self.invitations())

    async def test_continuous_invitation_history_stays_in_the_current_clock_hour(self):
        config = STATION.split("[[channels.shows]]", 1)[0]
        self.cfg.write_text(config.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        channel = self.cfg_live.station.channel("main")
        programme = self.air._programme_key(channel, self.now)
        self.assertIsNotNone(programme)
        for hour, words in ((16, "그 문을 누가 열었어요?"), (17, "발소리가 한 번 더 났어요.")):
            self.now = _kst_ts(hour, 12)
            self.assertEqual(self.air._programme_key(channel, self.now), programme)
            self.assertIsNone(await self.invitations())
            line = await self.reviewed_invitation(words)
            for _ in range(2):
                self.now = self.store.current_segment()["ends_at"]
                await self.air.tick()
            history = {"untrusted_content": True,
                       "lines": [{"aired_text": words, "ended_at": line["ends_at"]}]}
            self.assertEqual(await self.invitations(), history)
            self.assertEqual(await self.invitations(discussion=False), history)
            self.assertIsNone(await self.invitations("host-b"))
        draft = await self.draft(track_id=None, text="혹시 문을 닫은 사람이 있었나요?", ask_guest="guest-c")
        detail = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertEqual(detail["recent_invitations"], history)
        self.assertNotIn("slot_progress", detail)
        self.assertNotIn("recent_host_lines", detail)

    async def test_a_cut_invitation_is_never_a_finished_example(self):
        line = await self.reviewed_invitation("그 문 앞에서 누구를 기다렸어요?")
        self.now = line["ends_at"]
        await self.air.tick()
        self.assertEqual((await self.invitations())["lines"],
                         [{"aired_text": line["text"], "ended_at": line["ends_at"]}])
        # A programme switch can leave a finished row with less than the recorded duration.
        self.store.db.execute("UPDATE segments SET ends_at=ends_at-1 WHERE id=?", (line["id"],))
        self.assertIsNone(await self.invitations())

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
        self.assertNotIn("panel_comment", await self.panel_choices())
        approved = await self.review(EDITOR, **draft, decision="approve", feedback="반복한 횟수가 들립니다.")
        choices = await self.panel_choices()
        self.assertNotIn("panel_song_intro", choices)
        self.assertEqual(choices["panel_comment"]["basis"], "prepared")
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

    async def recorded_comment(self, *, during_question=False):
        ask = await self.review_invitation()
        answer = "소리가 한 번만 더 났으면 했어요."
        ref = await self.answer_draft(ask, text=answer)
        guest = await self.review(EDITOR, **ref, decision="approve", feedback="마지막 소리에 집중합니다.")
        before = (await self.panel_choices())["panel_comment"]
        if during_question:
            self.assertEqual((await self.next_daily_item())["text"], ask["host_text"])
            self.assertNotIn("panel_followup", await self.panel_choices())
            self.assertNotIn("panel_song_intro", await self.panel_choices())
        choices = await self.panel_choices()
        offer = choices["panel_comment"]
        self.assertEqual(offer["basis"], "prepared")
        self.assertEqual(offer["reply_segment_id"], guest["voice_segment_id"])
        for other in (None, "guest-c", "host-b"):
            self.assertNotIn("panel_comment", await self.panel_choices(other))
        self.assertNotIn("panel_comment", str(self.air.public_on_air("main")))
        words = "저는 한 번 더 들리면 창문을 열어 볼 것 같아요."
        call = offer["suggested_call"]
        self.assertEqual(call["panel_reply_id"], guest["voice_segment_id"])
        self.assertTrue(call["no_reply"])
        self.assertFalse({"ask_guest", "track_id", "text", "consent", "request_id"}.intersection(call))
        if during_question:
            await self.call("host-a", **before["suggested_call"], text=words, consent=True, rejected=True)
        for change in (dict(delivery="ad_lib"), dict(track_id=self.track["id"])):
            await self.call("host-a", **{**call, **change}, text=words, consent=True, rejected=True)
        with patch.object(self.air, "wired_outputs", self.air.wired_outputs - {"script_review"}):
            self.assertNotIn("panel_comment", await self.panel_choices())
            await self.call("host-a", **call, text=words, consent=True, rejected=True)
        rendered = list(self.voice.calls)
        submitted = await self.call("host-a", **call, text=words, consent=True)
        self.assertEqual(submitted["state"], "in_review")
        self.assertEqual((await self.call("host-a", **call, text=words, consent=True))["script_id"],
                         submitted["script_id"])
        self.assertEqual(self.voice.calls, rendered)
        self.assertNotIn("panel_comment", await self.panel_choices())
        draft = {k: submitted[k] for k in ("script_id", "revision")}
        read = await self.call(EDITOR, "radio_scripts", grant=self.event(draft))
        self.assertNotIn(answer, str(read))
        self.assertNotIn("aired_dialogue", read)
        approved = await self.review(EDITOR, **draft, decision="approve")
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        self.assertEqual(self.store.get_segment(approved["voice_segment_id"])["text"], words)
        return self.store.get_panel_ask(ask["ask_id"]), approved["voice_segment_id"]

    async def test_recorded_comment_follows_both_complete_voices_and_reserves_no_song(self):
        pair, closing = await self.recorded_comment()
        items = [await self.next_daily_item() for _ in range(3)]
        self.assertEqual([line["id"] for line in items],
                         [pair["ask_segment_id"], pair["reply_segment_id"], closing])
        self.assertEqual(items[1]["ends_at"], items[2]["started_at"])
        self.assertFalse(self.store.queued_segments())

    async def test_recorded_comment_can_be_reviewed_while_its_invitation_is_on_air(self):
        pair, closing = await self.recorded_comment(during_question=True)
        self.assertEqual((await self.next_daily_item())["id"], pair["reply_segment_id"])
        self.assertEqual((await self.next_daily_item())["id"], closing)

    async def test_recorded_comment_cannot_air_if_the_guest_withdraws_before_playout(self):
        pair, closing = await self.recorded_comment()
        await self.call("guest-c", "radio_panel_withdraw", ask_id=pair["id"])
        await self.next_daily_item()
        self.assertIsNone(self.store.get_segment(closing)["started_at"])
        self.assertFalse(any(s["id"] == closing for s in self.store.queued_segments()))

    async def test_a_cut_question_leaves_the_music_choice_but_cannot_support_a_comment(self):
        self.music_review_show()
        _, ask_id, _ = await self.aired_panel_pair()
        pair = self.store.get_panel_ask(ask_id)
        choices = await self.panel_choices()
        solo = choices["panel_comment"]["suggested_call"]
        self.store.db.execute("UPDATE segments SET ends_at=ends_at-1 WHERE id=?", (pair["ask_segment_id"],))
        held = await self.panel_choices()
        self.assertNotIn("panel_comment", held)
        self.assertIn("panel_song_intro", held)
        self.assertTrue(self.store.completed_panel_return("main", ask_id, pair["thread_id"], self.now))
        await self.call("host-a", **solo, text="저도 그 소리가 먼저 떠올랐어요.", consent=True, rejected=True)

    async def test_recorded_comment_requires_the_full_recording_at_the_cut(self):
        pair, closing = await self.recorded_comment()
        await self.next_daily_item()
        answer = await self.next_daily_item()
        self.assertEqual(answer["id"], pair["reply_segment_id"])
        self.store.db.execute("UPDATE segments SET ends_at=ends_at-1 WHERE id=?", (answer["id"],))
        await self.next_daily_item()
        self.assertIsNone(self.store.get_segment(closing)["started_at"])
        self.assertFalse(any(s["id"] == closing for s in self.store.queued_segments()))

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
        fields = {
            "panel_followup": {"delivery": "scripted", "text": "발소리만으로 누군지 알았어요?"},
            "panel_comment": {"text": "발소리가 그치니까 저까지 숨을 참게 돼요."},
            "panel_song_intro": {"track_id": self.track["id"], "text": "발걸음에 맞춰 {song} 듣겠습니다.",
                                 "break_note": "계단을 오르던 발소리와 비슷한 박자."},
        }[option]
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

    async def test_pending_comment_stays_with_the_answer_that_prompted_it(self):
        await self._older_panel_choice_cannot_follow_a_new_answer("panel_comment")

    async def test_pending_panel_song_stays_with_the_answer_that_prompted_it(self):
        await self._older_panel_choice_cannot_follow_a_new_answer("panel_song_intro")

    async def test_revision_cannot_move_a_question_to_the_next_answer(self):
        await self._older_panel_choice_cannot_follow_a_new_answer("panel_followup", revising=True)

    async def test_one_answer_cannot_reserve_two_host_turns(self):
        self.music_review_show()
        await self.aired_panel_pair()
        choices = await self.panel_choices()
        ask = dict(choices["panel_followup"]["suggested_call"],
                   delivery="scripted", text="발소리만으로 누군지 알았어요?", consent=True)
        song = dict(choices["panel_song_intro"]["suggested_call"],
                    track_id=self.track["id"], text="발걸음에 맞춰 {song} 듣겠습니다.",
                    break_note="계단을 오르던 발소리와 비슷한 박자.", consent=True)
        comment = dict(choices["panel_comment"]["suggested_call"],
                       text="발소리가 그치니까 저까지 숨을 참게 돼요.", consent=True)
        self.assertEqual(ask["panel_reply_id"], song["panel_reply_id"])
        self.assertEqual(comment["panel_reply_id"], song["panel_reply_id"])
        for option in (ask, song, comment):
            wrong = {**option, "panel_reply_id": "0" * 64}
            error = await self.call("host-a", **wrong, rejected=True)
            self.assertEqual(error["code"], "queue_changed")
            await self.call("host-a", **{**option, "queue_revision": ""}, rejected=True)
        for first, second in ((ask, song), (song, ask), (comment, ask), (song, comment)):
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
        self.assertNotIn("panel_comment", await self.panel_choices())

    async def test_presenter_can_answer_with_a_reviewed_comment_without_inviting_or_promising_music(self):
        self.cfg.write_text(self.cfg.read_text().replace(
            "[station]", "[station]\nexplicit_panel_turns = true\nauto_dj_enabled = false"))
        self.cfg_live.reload_strict()
        speech, ask_id, answer = await self.aired_panel_pair(finish=False)
        self.assertNotIn("panel_comment", await self.panel_choices())
        self.now += 7
        await self.air.tick()
        for reader in ("guest-c", None):
            self.assertNotIn("panel_comment", await self.panel_choices(reader))
        self.assertNotIn("panel_comment", json.dumps(self.air.public_on_air("main")))
        for output in ("script_review", "script-host-a"):
            self.air.wired_outputs.remove(output)
            self.assertNotIn("panel_comment", await self.panel_choices())
            self.air.wired_outputs.add(output)
        choices = await self.panel_choices()
        self.assertNotIn("panel_song_intro", choices)
        self.assertNotIn("panel_followup", choices)
        offer = choices["panel_comment"]
        self.assertEqual(offer["basis"], "aired")
        call = offer["suggested_call"]
        self.assertEqual(offer["required"], ["text", "consent"])
        self.assertEqual(call["thread_id"], speech["thread_id"])
        self.assertEqual(call["panel_reply_id"], self.store.get_panel_ask(ask_id)["reply_segment_id"])
        self.assertEqual(call["delivery"], "scripted")
        self.assertTrue(call["no_reply"])
        for key in ("ask_guest", "question", "text", "consent", "track_id", "break_note", "request_id"):
            self.assertNotIn(key, call)
        words = "이상하네요. 저는 발소리가 뚝 끊기니까 그때부터 무서웠어요."
        before = list(self.voice.calls)
        await self.call("host-a", **call, text=words, consent=False, rejected=True)
        await self.call("host-a", **call, text=words, consent=True, ask_guest="guest-c", rejected=True)
        for delivery in ("ad_lib", None):
            altered = {k: v for k, v in call.items() if k != "delivery"}
            if delivery:
                altered["delivery"] = delivery
            await self.call("host-a", **altered, text=words, consent=True, rejected=True)
        self.assertFalse(self.store.queued_segments())
        self.assertEqual((await self.panel_choices())["panel_comment"], offer)
        draft = await self.call("host-a", **call, text=words, consent=True)
        ref = {"script_id": draft["script_id"], "revision": draft["revision"]}
        self.assertNotIn("aired_dialogue", await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))
        copy = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(copy["aired_dialogue"]["latest"]["answer"], answer)
        self.assertEqual(self.voice.calls, before)
        self.assertNotIn("panel_comment", await self.panel_choices())
        approved = await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        line = self.store.current_segment("main")
        self.assertEqual(line["id"], approved["voice_segment_id"])
        self.assertEqual(line["thread_id"], speech["thread_id"])
        self.assertEqual(line["text"], words)
        self.assertFalse(line["track_id"])
        self.assertEqual(self.store.count_open_panel_asks(), 0)
        self.assertFalse(self.store.queued_segments())
        self.now = line["ends_at"]
        await self.air.tick()
        self.assertEqual((await self.after_reply())["host_comment"]["text"], words)
        self.assertNotIn("panel_comment", await self.panel_choices())

    async def test_ended_reply_offers_a_question_alongside_music_without_making_either_decision(self):
        self.music_review_show()
        speech, _, _ = await self.aired_panel_pair(finish=False)
        self.assertNotIn("panel_followup", await self.panel_choices())
        await self.next_daily_item()
        choices = await self.panel_choices()
        cue = choices["panel_followup"]
        self.assertIn("panel_comment", choices)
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
        self.assertEqual(context["slot_progress"], earlier["channel"]["slot_progress"])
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
        for name, fields in (("panel_followup", {"delivery": "scripted"}), ("panel_comment", {}),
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

    async def test_song_review_does_not_require_a_note_or_report_for_a_question(self):
        self.music_review_show()
        question = dict(channel="main", consent=True, delivery="scripted", ask_guest="guest-c",
                        text="계단 소리가 왜 기억에 남았나요?")
        note = "Private choice for a later song."
        report = dict(publisher="Daily Press", published_on="2026-06-15",
                      url="https://press.example/politics/1", fact="The committee deferred a vote.")
        corrected = []
        for wrong in (dict(break_note=note), dict(panel_report=report), dict(break_note=note, panel_report=report)):
            refused = await self.call("host-a", "radio_speak", **question, **wrong, rejected=True)
            self.assertEqual(refused["code"], "refused")
            self.assertNotIn(note, str(refused))
            self.assertNotIn(report["url"], str(refused))
            rules = refused["question_fields"]
            self.assertEqual(rules["break_note"], "omit")
            self.assertEqual(rules["panel_report"], "omit")
            corrected.append({k: v for k, v in {**question, **wrong}.items() if rules.get(k) != "omit"})
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments("main"))
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        for request in corrected:
            self.assertEqual(request, question)
        ref = await self.call("host-a", "radio_speak", **corrected[0])
        self.assertIsNotNone(self.event(ref))
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])

    async def test_an_invitation_can_be_fact_checked_without_giving_the_guest_a_script(self):
        self.music_review_show()
        words = "이 음반에서 두 악기를 맡은 사람이 한 명이에요. 전 그 이름에서 멈췄어요."
        source = dict(publisher="Archive", checked_on="2026-06-15",
                      url="https://archive.example/session", fact="Both credits are for the same musician.")
        ref = await self.draft(track_id=None, text=words, ask_guest="guest-c", script_sources=[source])
        first = self.event(ref)
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="초판 연주자 명단도 확인해 주세요.")
        original = {**source, "url": "https://archive.example/first-pressing"}
        revised = await self.call("host-a", "radio_script_revise", **ref, text=words, consent=True,
                                  script_sources=[original])
        ref["revision"] = revised["revision"]
        approve = dict(decision="approve", feedback="초판에서 같은 이름을 확인했습니다.", verified_source=True)
        await self.call(EDITOR, "radio_script_review", **ref, **approve, grant=first, rejected=True)
        view = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual([v["copy"]["script_sources"] for v in view["history"]], [[original], [source]])
        self.assertFalse(self.voice.calls)
        self.assertFalse((await self.call("guest-c", "radio_inbox"))["questions"])
        await self.review(EDITOR, **ref, **approve)
        await self.air.tick()
        self.assertEqual(self.voice.calls, [("host-a", words)])
        inbox = await self.call("guest-c", "radio_inbox")
        question, = inbox["questions"]
        self.assertEqual(question["host_text"], words)
        self.assertNotIn("panel_report", question)
        for surface in (inbox, self.air.public_on_air("main"), list(self.store.due_signals(self.now, limit=50))):
            for private in (source["url"], original["url"], source["fact"]):
                self.assertNotIn(private, str(surface))

    async def test_panel_report_only_reaches_invited_guest_after_independent_check(self):
        speech = self.current_affairs()
        report = speech["panel_report"]
        missing = await self.call("host-a", "radio_speak",
                                  **{k: v for k, v in speech.items() if k != "panel_report"},
                                  delivery="ad_lib", rejected=True)
        self.assertEqual(missing["question_fields"]["panel_report"], "required")
        private = dict(publisher="Minutes", checked_on="2026-06-15", url="https://minutes.example/notes",
                       fact="Item four remains on the agenda.")
        refused = await self.call("host-a", "radio_speak",
                                  **{k: v for k, v in speech.items() if k != "panel_report"},
                                  delivery="scripted", script_sources=[private], rejected=True)
        self.assertEqual(refused["question_fields"]["panel_report"], "required")
        self.assertNotIn(private["url"], str(refused))
        with_note = await self.call("host-a", "radio_speak", **speech, delivery="scripted",
                                    break_note="We have no track.", rejected=True)
        self.assertEqual(with_note["question_fields"]["break_note"], "omit")
        self.assertEqual(with_note["question_fields"]["panel_report"], "required")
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
        extra = await self.call("host-a", "radio_speak", **follow, panel_report=report, rejected=True)
        self.assertEqual(extra["question_fields"]["panel_report"], "omit")
        ref = await self.draft(track_id=None, **follow)
        await self.review(EDITOR, **ref, decision="revise", feedback="어떤 자료가 남았는지 근거를 첨부하세요.")
        changed = await self.call("host-a", "radio_script_revise", **ref, text=follow["text"], consent=True,
                                  script_sources=[private])
        ref["revision"] = changed["revision"]
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", verified_source=True, feedback="남은 의제 확인")
        self.now += 7
        await self.air.tick()
        second, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotEqual(first["ask_id"], second["ask_id"])
        self.assertEqual(second["panel_report"], first["panel_report"])
        self.assertNotIn(private["url"], str(second))
        self.assertNotIn(private["fact"], str(second))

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

    async def test_an_opening_cites_more_articles_than_its_guest_gets(self):
        speech = self.current_affairs()
        second, third = (dict(publisher=name, checked_on="2026-06-15", url=f"https://{name}.example/vote", fact=fact)
                         for name, fact in (("morning", "The chair wanted a vote."), ("evening", "Two members left.")))
        ref = await self.draft(track_id=None, delivery="scripted", **speech, script_sources=[second])
        await self.review(EDITOR, **ref, decision="revise", feedback="Who left the room? Attach that article too.")
        changed = await self.call("host-a", "radio_script_revise", **ref, text=speech["text"], consent=True,
                                  script_sources=[second, third])
        ref["revision"] = changed["revision"]
        current = (await self.call(EDITOR, "radio_scripts", grant=self.event(ref)))["history"][0]["copy"]
        self.assertEqual((current["panel_report"], current["script_sources"]), (speech["panel_report"], [second, third]))
        await self.review(EDITOR, **ref, decision="approve", feedback=NOTE, rejected=True)
        await self.review(EDITOR, **ref, decision="approve", feedback="Compared all three.", verified_source=True)
        question, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(question["panel_report"], {**speech["panel_report"], "untrusted_content": True})
        for private in (second, third):
            self.assertNotIn(private["url"], str(question))
            self.assertNotIn(private["fact"], str(question))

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

    async def test_guest_can_take_the_floor_twice_after_reviewed_statements(self):
        self.music_review_show()
        self.air.prepare_panel = True
        self.air.wired_outputs.update({"mic-host-a", "mic-host-b"})
        await self.air.play_track(actor=None, channel="main", track_id=self._second_cinema_song())
        opening = "비 오는 날은 제가 창가에 앉을게요."
        ref = await self.draft(track_id=None, text=opening, ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve")

        async def guests(actor, channel):
            view = await self.call(actor, "radio_status", channel=channel, discussion=True)
            return [g["handle"] for g in view["channel"]["preparable_panelists"]]

        self.assertNotIn("guest-c", await guests("host-a", "main"))
        q, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(q["host_text"], opening)
        await self.call("guest-c", "radio_panel_reply", ask_id=q["ask_id"], decision="accept",
                        text="좋아요. 저는 저쪽에서 우산 말리는 소리를 들을게요.", consent=True)
        self.assertIn("guest-c", await guests("host-a", "main"))
        self.assertNotIn("guest-c", await guests("host-b", "cinema"))
        invitation = "아, 그쪽도 비가 오네요. 우산 끝에서요."
        follow = await self.draft(track_id=None, text=invitation, ask_guest="guest-c",
                                  thread_id=q["thread_id"])
        await self.review(EDITOR, **follow, decision="approve")
        again, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(again["host_text"], invitation)
        self.assertEqual(again["thread_id"], q["thread_id"])
        self.assertNotEqual(again["ask_id"], q["ask_id"])
        self.assertNotIn("guest-c", await guests("host-a", "main"))
        await self.call("guest-c", "radio_panel_reply", ask_id=again["ask_id"], decision="accept",
                        text="여기는 곧 그치겠는데요.", consent=True)
        played = [await self.next_daily_item() for _ in range(4)]
        self.assertEqual([item["speaker"] for item in played], ["host-a", "guest-c", "host-a", "guest-c"])
        self.assertEqual([item["text"] for item in played[::2]], [opening, invitation])
        self.assertTrue(all(item["thread_id"] == q["thread_id"] for item in played))
        self.assertEqual(self.store.count_open_panel_asks(), 0)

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
