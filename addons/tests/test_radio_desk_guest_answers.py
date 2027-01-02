"""Prepared answers, their review window and the turn they wait for."""

import json
from unittest.mock import patch

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_script_desk_case import EDITOR, REVISION, STATION, ScriptDeskCase
from models import (AskState, PlaybackMode, PresenterReview,
                    RequestStatus, SegmentKind, SegmentStatus, SignalKind, TrackSource)
from patchbay_signal import event_id
from station_breaks import Rotation, StationBreaks, StationClip


class GuestAnswers(ScriptDeskCase):
    async def recorded_behind_song(self, *, heard=True):
        second = self.next_song_policy()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.steer_presenter()
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        intro = await self.draft(track_id=second)
        song = await self.review(EDITOR, **intro, decision="approve")
        question = await self.draft(track_id=None, text="아까 문이 닫히고도 소리가 남았어요.", ask_guest="guest-c")
        await self.review(EDITOR, **question, decision="approve", feedback="문 뒤에 남은 소리를 같이 떠올리게 합니다.")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        answer = await self.answer_draft(ask, text="그때 객석에서 누가 혼자 박수를 치더라고요.")
        await self.review(EDITOR, **answer, decision="approve", feedback="어디에서 어떤 소리가 났는지 들려줍니다.")
        sig, = [s for s in self.store.due_signals(self.now, limit=50, prepare_panel=True)
                if s["kind"] == SignalKind.PANEL_REPLY]
        if heard:
            self.confirm_on_return(sig)
        first = await self.story_break(discussion=True)
        self.assertTrue(first["song_reserved"])
        self.assertNotIn("panel_comment", first)
        self.assertEqual((await self.next_daily_item())["id"], song["voice_segment_id"])
        self.assertEqual(self.comment_cues(), [])
        self.assertEqual((await self.next_daily_item())["id"], song["track_segment_id"])
        return self.store.get_panel_ask(ask["ask_id"]), sig

    def confirm_on_return(self, sig):
        self.assertEqual(sig["return_binding"], "return-host-a")
        self.assertTrue(self.store.begin_signal_delivery(sig))
        self.store.mark_signal_delivered(sig["id"], event_id("radio", sig["return_binding"], sig["id"]), self.now)

    def comment_cues(self):
        return [s for s in self.store.due_signals(self.now, limit=50, prepare_panel=True)
                if s["kind"] == SignalKind.BREAK_DUE and s["binding"] == "mic-host-a"
                and "prepared_reply_id" in json.loads(s["payload_json"])]

    async def test_started_song_restores_the_presenters_choice_once_and_keeps_the_exchange_in_order(self):
        pair, _ = await self.recorded_behind_song()
        sig, = self.comment_cues()
        payload = json.loads(sig["payload_json"])
        self.assertEqual(payload["prepared_reply_id"], pair["reply_segment_id"])
        self.assertTrue(self.air.return_ready(sig, payload, self.now))
        self.assertTrue(self.air.signal_current(sig, payload, self.now))
        self.assertTrue(self.air.receipt_current(sig))
        self.assertNotIn("guest-c", sig["payload_json"])
        self.assertNotIn(self.store.get_segment(pair["reply_segment_id"])["text"], sig["payload_json"])
        self.assertNotIn("main", self.air._host_silent_since)
        self.confirm_on_return(sig)
        self.now += 2
        await self.air.shutdown()
        self.open_worker()
        self.air.prepare_panel = True
        self.steer_presenter()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertFalse(self.comment_cues())
        view = await self.story_break(discussion=True)
        self.assertTrue(view["script_ready"])
        self.assertEqual(view["panel_comment"]["basis"], "prepared")
        call = view["panel_comment"]["suggested_call"]
        self.assertEqual(call["panel_reply_id"], pair["reply_segment_id"])
        words = "저 같아도 그 한 사람 옆에 앉고 싶어요."
        draft = await self.call("host-a", **call, consent=True, text=words)
        self.assertEqual(draft["state"], "in_review")
        self.assertFalse(self.air.signal_current(sig, payload, self.now))
        comment = await self.review(EDITOR, script_id=draft["script_id"], revision=1, decision="approve")
        lines = [await self.next_daily_item() for _ in range(3)]
        self.assertEqual([line["id"] for line in lines],
                         [pair["ask_segment_id"], pair["reply_segment_id"], comment["voice_segment_id"]])
        self.assertEqual([line["ends_at"] for line in lines[:2]], [line["started_at"] for line in lines[1:]])

    async def test_unread_answer_needs_only_its_original_notice_even_when_the_song_starts(self):
        _, original = await self.recorded_behind_song(heard=False)
        self.assertTrue(self.air.return_ready(original, json.loads(original["payload_json"]), self.now))
        self.assertFalse(self.comment_cues())
        self.now += 2
        self.confirm_on_return(original)
        await self.air.tick()
        self.assertFalse(self.comment_cues())
        self.assertIn("panel_comment", await self.story_break(discussion=True))

    async def test_listener_and_withdrawal_supersede_an_unsent_comment_cue(self):
        pair, _ = await self.recorded_behind_song()
        sig, = self.comment_cues()
        payload = json.loads(sig["payload_json"])
        self.air.wired_outputs.remove("return-host-a")
        self.assertIsNone(self.air.return_ready(sig, payload, self.now))
        self.air.wired_outputs.add("return-host-a")
        self.assertTrue(self.air.return_ready(sig, payload, self.now))
        self.store.add_listener_request(channel="main", listener_name="anonymous", query_text="바다", now=self.now)
        self.assertFalse(self.air.return_ready(sig, payload, self.now))
        self.assertFalse(self.air.signal_current(sig, payload, self.now))
        self.assertTrue((await self.story_break(discussion=True))["request_holds_fill"])
        await self.call("guest-c", "radio_panel_withdraw", ask_id=pair["id"])
        self.assertNotIn("panel_comment", await self.story_break(discussion=True))
        self.assertFalse(self.air.receipt_current(sig))

    async def test_unanswered_prepare_cue_expires_at_the_song_cut_without_holding_playout(self):
        pair, _ = await self.recorded_behind_song()
        sig, = self.comment_cues()
        payload = json.loads(sig["payload_json"])
        self.assertEqual((await self.next_daily_item())["id"], pair["ask_segment_id"])
        self.assertFalse(self.air.signal_current(sig, payload, self.now))
        self.assertEqual((await self.next_daily_item())["id"], pair["reply_segment_id"])
        self.assertFalse(self.store.queued_segments("main"))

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

    async def guest_search(self, actor="guest-c", channel="main", **options):
        return await self.call(actor, "radio_search", channel=channel, source="catalog",
                               query=self.track["title"], **options)

    async def test_only_the_invited_guest_sees_the_first_reply_clock_on_this_channel(self):
        ask = await self.review_invitation()
        self.review_window(opening=180, review=900)
        limit = self.now + 180
        self.now += 17.626
        page = await self.guest_search()
        self.assertEqual(page["first_reply_window"], {"hold_limit_at": limit, "remaining_seconds": 162})
        for private in ("ask_id", "thread_id", "question", "host_text"):
            self.assertNotIn(ask[private], str(page))
        for other in ("host-a", "host-b"):
            self.assertNotIn("first_reply_window", await self.guest_search(actor=other))
        self.assertNotIn("first_reply_window", await self.guest_search(channel="cinema"))
        self.assertNotIn("first_reply_window", self.air.public_on_air("main"))
        self.air.wired_outputs.remove("panel-guest-c")
        self.assertNotIn("first_reply_window", await self.guest_search())
        self.air.wired_outputs.add("panel-guest-c")
        self.now += 103.2
        pair = await self.guest_search(compare_with="하늘")
        self.assertIn("comparison", pair)
        clock = pair["first_reply_window"]
        self.assertEqual(clock, {"hold_limit_at": limit, "remaining_seconds": 59})
        invitation, = (await self.call("guest-c", "radio_inbox", include_history=False))["questions"]
        self.assertEqual(invitation["first_reply_window"], clock)
        await self.answer_draft(ask)
        self.assertNotIn("first_reply_window", await self.guest_search())
        submitted, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotIn("first_reply_window", submitted)
        self.assertEqual(submitted["reply_script"]["state"], "in_review")
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")

    async def test_search_finishes_after_the_hold_without_creating_more_time(self):
        ask = await self.review_invitation()
        self.review_window(opening=180, review=900)
        _, grant = self.reserve_invitation(ask)
        before = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertNotIn("first_reply_window", before["question"])
        self.now += 144.765
        current, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(current["first_reply_window"]["remaining_seconds"], 35)
        second = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertEqual(second["question_revision"], before["question_revision"])
        lookup = self.worker.search.search

        async def finish_late(*args, **kwargs):
            rows = await lookup(*args, **kwargs)
            self.now += 36
            return rows

        with patch.object(self.worker.search, "search", new=finish_late):
            page = await self.guest_search()
        self.assertNotIn("first_reply_window", page)
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

    async def test_search_does_not_call_an_unreviewed_invitation_a_first_draft(self):
        await self.review_invitation(ad_lib=True)
        self.review_window(opening=180)
        self.assertNotIn("first_reply_window", await self.guest_search())
        question, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertNotIn("first_reply_window", question)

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
        deadline = self.store.get_panel_ask(ask["ask_id"])["created_at"] + 190
        notice = await self.next_daily_item()
        self.assertEqual(notice["audio_file"], "station-notice.mp3")
        await self.review(EDITOR, **answer, decision="revise", feedback="왜 그랬어요?")
        await self.call("guest-c", "radio_script_revise", **answer, text="야근한 날이었어요.", consent=True)
        view = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertEqual(view["channel"]["panel_preparation"],
                         {"thread_id": ask["thread_id"], "hold_limit_at": deadline})
        # The song and notice spent 189 seconds. Another notice cannot fit.
        self.assertEqual(deadline - notice["ends_at"], 1)
        theme = await self.next_daily_item()
        self.assertEqual((theme["audio_file"], theme["started_at"], theme["ends_at"]),
                         ("station-theme.mp3", notice["ends_at"], notice["ends_at"] + 37))
        closed = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(closed["state"], AskState.WITHDRAWN)
        self.assertEqual(self.store.get_segment(closed["ask_segment_id"])["status"], SegmentStatus.CANCELLED)
        self.assertIsNone(self.store.next_queued("main"))

    async def test_review_window_waits_while_a_patch_judges_the_answer_and_no_longer(self):
        ask = await self.review_invitation()
        self.review_window(review=190)
        self.air.scripts.presenter_review = PresenterReview.PATCH
        answer = await self.answer_draft(ask)
        self.assertIsNone(self.event(answer))
        self.assertEqual((await self.next_daily_item())["audio_file"], "station-notice.mp3")
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        await self.next_daily_item()
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "withdrawn")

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

    async def test_retiring_the_old_programme_preserves_the_followup_review_deadline(self):
        speech, _, _ = await self.aired_panel_pair()
        self.review_window(opening=0, followup=10, review=60)
        follow = await self.draft(track_id=None, ask_guest="guest-c", thread_id=speech["thread_id"],
                                  text="계단에서 누가 올라오길 기다렸을까요?")
        await self.review(EDITOR, **follow, decision="approve", feedback="누구를 기다리는지 묻습니다.")
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        answer = await self.answer_draft(ask, text="저녁마다 우유를 배달하던 친구요.")
        stale = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-b", duration=5,
                                           programme_key="prior", now=self.now)
        notice = await self.next_daily_item()
        self.assertEqual(notice["audio_file"], "station-notice.mp3")
        self.assertEqual(self.store.get_segment(stale["id"])["status"], SegmentStatus.CANCELLED)
        pending = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(pending["state"], AskState.OPEN)
        self.assertEqual(self.store.next_queued("main")["id"], pending["ask_segment_id"])
        view = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertEqual(view["channel"]["panel_preparation"],
                         {"thread_id": ask["thread_id"], "hold_limit_at": pending["created_at"] + 60})
        # Accept the answer after the ordinary invitation would have ended.
        self.now = notice["ends_at"] - 1
        self.assertGreater(self.now, pending["created_at"] + 10)
        approved = await self.review(EDITOR, **answer, decision="approve", feedback="친구를 기다리는 장면입니다.")
        self.assertEqual((await self.next_daily_item())["id"], pending["ask_segment_id"])
        self.assertEqual((await self.next_daily_item())["id"], approved["voice_segment_id"])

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
