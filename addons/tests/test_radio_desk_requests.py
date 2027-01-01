"""Listener requests, the recording a script names and its substitute."""

import json
import tomllib

from radio_fixture import _kst_ts
from radio_script_desk_case import EDITOR, NOTE, REVISION, STATION, WORDS, ScriptDeskCase
from test_radio_web import _load_script
from models import (PlaybackMode,
                    RequestStatus, SegmentKind, TrackSource)


class Requests(ScriptDeskCase):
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
        self.now = _kst_ts(23, 59) + 54  # The six-second recording ends exactly at midnight.
        ref = await self.draft(ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        await self.call("host-a", "radio_script_cancel", **ref)
        close = await self.draft(track_id=None, text="오늘은 여기까지예요. 편안한 밤 보내세요.")
        await self.review(EDITOR, **close, decision="approve")
        line = self.store.current_segment()
        self.assertEqual(line["kind"], SegmentKind.VOICE)
        self.assertEqual(line["ends_at"], line["started_at"] + line["duration"])
        self.now = line["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(line["id"])["status"], "finished")

    async def test_a_shortened_goodbye_cannot_start_or_claim_a_listener_reply(self):
        self.now = _kst_ts(23, 59) + 58
        message = self.store.add_listener_request(listener_name="L", query_text="인사", now=self.now)
        ref = await self.draft(track_id=None, request_id=message["id"], text="새해에도 이 시간에 만나요.")
        refused = await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertEqual(refused["code"], "no_airtime")
        self.assertIsNone(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertEqual(self.store.get_listener_request(message["id"])["status"], "pending")

    async def test_a_late_song_exit_withdraws_a_reviewed_goodbye_after_restart(self):
        end = _kst_ts(23, 59) + 60
        self.now = end - self.track["seconds"] - 6
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        song = self.store.current_segment()
        ref = await self.draft(track_id=None, text="세탁소 불이 꺼지면 우리 동네의 한 해도 저물어요.")
        queued = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(queued["voice_status"], "queued")
        self.assertEqual(self.air.public_on_air("main")["up_next"][0]["id"], queued["voice_segment_id"])
        await self.air.shutdown()
        self.open_worker()
        self.now = song["ends_at"] + 0.125
        await self.air.tick()
        result = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((result["state"], result["cancellation_reason"]), ("cancelled", "no_airtime"))
        self.assertIsNone(self.store.get_segment(queued["voice_segment_id"])["started_at"])
        self.assertEqual(self.store.get_segment(song["id"])["status"], "finished")
        self.assertFalse(self.air.public_on_air("main")["up_next"])

    async def test_listener_reply_that_cannot_follow_the_current_song_stays_private(self):
        end = _kst_ts(23, 59) + 60
        self.now = end - self.track["seconds"] - 5
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        song = self.store.current_segment()
        message = self.store.add_listener_request(listener_name="L", query_text="해넘이", now=self.now)
        ref = await self.draft(track_id=None, request_id=message["id"], text="그 시간에 저도 창밖을 봤어요.")
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], song["id"])
        self.assertFalse(self.air.public_on_air("main")["up_next"])
        self.now = song["ends_at"]
        await self.air.tick()
        result = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(result["voice_status"], "cancelled")
        self.assertEqual(self.store.get_listener_request(message["id"])["status"], "pending")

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
        wiring = installer._render_outputs_and_cables(
            "radio", self.cfg_live.station, ("group:evening-desk.in.dispatch_one",))
        cables = tomllib.loads(wiring.patch)["cables"]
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
