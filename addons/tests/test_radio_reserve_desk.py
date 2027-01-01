"""Exercise the real radio clock, outbox, lane calls and private script desk."""
import json
from unittest.mock import patch

from test_radio_reserve import ReserveStation
from radio_fixture import _kst_ts
from air import AirEngine
from models import PlaybackMode, SignalKind, TrackSource
from patchbay_signal import event_id
from search import TrackSearcher
from store import RadioStore
from signal_delivery import deliver_signal
from worker import RadioWorker


class DeskStation(ReserveStation):
    def setUp(self):
        super().setUp()
        self.station = self.home / "station.toml"
        self.station.write_text(self.station.read_text().replace(
            "[participants]", '[participants]\nnewsroom = ["curator", "editor"]',
        ).replace("[station]", "[station]\nprefer_auto_sources = true\nsong_cooldown_hours = 30"))
        self.config.reload_strict()
        self.air.wired_outputs = {*self.air.wired_outputs, "desk-curator"}
        self.configure(curator="curator")
        self.reel()
        self.connect()

    def connect(self):
        search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.worker = RadioWorker(self.store, self.config, search, self.air)

    async def call(self, actor, tool, *, rejected=False, grant=None, **args):
        envelope = {"tool": tool, "arguments": args, "caller": {"kind": "keeper", "name": actor}}
        if grant:
            envelope["webhook_event_id"] = args["webhook_event_id"] = grant
        reply = await self.worker.call("lane_call", envelope)
        self.assertEqual(reply["isError"], rejected, reply)
        return reply["structuredContent"]

    def signals(self):
        return [dict(row) for row in self.store.db.execute(
            "SELECT * FROM signals WHERE json_extract(payload_json,'$.source')='music' ORDER BY rowid"
        )]

    async def deliver(self, signal, binding, reason):
        receipt = event_id("radio", binding, signal["id"])
        with patch("signal_delivery.deliver", return_value=(receipt, False)) as send:
            await deliver_signal(self.air, self.home, 0, "radio", signal)
            send.assert_awaited_once()
        args = send.await_args
        self.assertEqual(args.args[3:6], (binding, signal["id"], SignalKind.NEWSROOM_BRIEF))
        context = args.kwargs["context"]
        self.assertEqual(context, json.loads(signal["payload_json"]))
        self.assertEqual((context["channel"], context["source"], context["reason"]), ("main", "music", reason))
        self.assertFalse(self.store.signal_pending(signal["id"]))

    async def ask(self):
        await self.air.tick()
        await self.prepare()
        need, = self.signals()
        await self.deliver(need, "desk-curator", "reserve_needed")
        status = await self.reserve_status("curator")
        self.assertEqual(status["available"], 0)
        return {"action": "offer_music", "channel": "main", "edition": status["curation"]["edition"],
                "track_id": self.track["id"], "body": "편성실 전용 기록"}

    async def restart(self):
        outputs = self.air.wired_outputs
        await self.air.shutdown()
        self.store.close()
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now, wired_outputs=outputs)
        self.addAsyncCleanup(self.air.shutdown)
        self.connect()
        self.reel()
        self.air.reconcile_on_boot()
        await self.air.tick()


class Curation(DeskStation):
    async def test_only_the_presenter_gets_the_current_offer_with_the_song_comparison(self):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        search = dict(channel="main", query="먼 바다", compare_with="계단", source="catalog")
        found = await self.call("host-a", "radio_search", **search)
        self.assertEqual(found["music_context"]["music_offer"], (await self.reserve_status())["curation"]["offer"])
        self.assertNotIn("music_context", await self.call("curator", "radio_search", **search))
        self.assertIsNone(self.store.next_queued())
        await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="scripted",
                        track_id=args["track_id"], text="이어서 듣습니다. {song}")
        self.assertNotIn("music_offer", (await self.call("host-a", "radio_search", **search))["music_context"])

    async def test_comparison_on_panel_return_obeys_the_same_offer_visibility_as_status(self):
        args = await self.ask()
        self.air.prepare_panel = True
        question = await self.air.speak(actor="host-a", text="어떤 소리가 들렸죠?", consent=True, ask_guest="guest-c")
        await self.call("curator", "radio_newsroom", **args)
        reply = await self.air.panel_reply(actor="guest-c", ask_id=question["panel_ask"]["ask_id"],
                                           decision="accept", text="파도 소리예요.", consent=True)
        for part in [question["voice_segment"], reply["segment"], None]:
            playing = await self.boundary()
            self.assertEqual(playing["id"] if part else playing["kind"], part["id"] if part else "spot")
            offer = (await self.reserve_status()).get("curation", {}).get("offer")
            result = await self.call("host-a", "radio_search", channel="main", query="파도",
                                     compare_with="먼 바다", source="catalog")
            self.assertEqual(result["music_context"].get("music_offer"), offer)
        self.assertIsNone(self.store.next_queued())
        self.assertEqual(len(self.signals()), 1)

    async def test_suggestion_review_first_play_and_later_reserve(self):
        args = await self.ask()
        results = await self.call("curator", "radio_search", channel="main", query="먼 바다", source="catalog")
        choice, = results["tracks"]
        self.assertIn("youtube", choice["auto_sources"])
        self.assertEqual(choice["id"], args["track_id"])
        await self.call("curator", "radio_newsroom", **args)
        _, offer = self.signals()
        await self.deliver(offer, "mic-host-a", "reserve_offer")
        decision = (await self.reserve_status(discussion=True))["curation"]
        self.assertEqual(decision["offer"]["note"], args["body"])
        self.assertNotIn("curation", await self.reserve_status("editor"))
        self.assertNotIn(args["body"], json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        self.assertIsNone(self.store.next_queued())
        intro = {"channel": "main", "consent": True, "text": "파도 소리에 귀 기울여 보세요. {song}",
                 "track_id": decision["offer"]["recording"]["id"]}
        await self.call("host-a", "radio_speak", delivery="ad_lib", rejected=True, **intro)
        draft = await self.call("host-a", "radio_speak", delivery="scripted", **intro)
        signal, = (s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW)
        grant = event_id("radio", signal["binding"], signal["id"])
        self.assertIsNone(self.store.next_queued())
        self.assertNotIn("curation", await self.reserve_status())
        review = {"grant": grant, "decision": "approve", "script_id": draft["script_id"], "revision": 1}
        for actor in ("curator", "host-a"):
            await self.call(actor, "radio_script_review", rejected=True, **review)
        await self.call("editor", "radio_script_review", **review)
        first = await self.boundary()
        self.assertEqual(first["speaker"], "host-a")
        self.assertNotIn(args["body"], first["text"])
        song = await self.boundary()
        self.assertEqual(song["track_id"], args["track_id"])
        await self.prepare()
        # A new assignment while the song is still playing, before any bumper.
        self.assertEqual(len(self.signals()), 3)
        renewal = (await self.reserve_status("curator"))["curation"]["edition"]
        self.assertNotEqual(renewal, args["edition"])
        await self.call("curator", "radio_newsroom", rejected=True, **{**args, "edition": renewal})
        await self.boundary()
        self.assertEqual((await self.reserve_status())["reviewed_and_aired"], 0)
        self.now += 86400
        await self.air.tick()
        self.assertEqual((await self.reserve_status())["held"], 1)
        self.now += 86400
        await self.air.tick()
        self.assertEqual((await self.reserve_status())["available"], 1)
        total = len(self.signals())
        for _ in range(2):
            await self.boundary()
        await self.prepare()
        self.assertEqual(len(self.signals()), total)
        self.assertEqual((await self.boundary())["speaker"], "station")
        self.assertEqual((await self.boundary())["track_id"], args["track_id"])

    async def queue_suggestion(self, *, with_message=False, rejected=False):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        intro = {"channel": "main", "consent": True, "text": "함께 들어요. {song}", "track_id": args["track_id"]}
        if with_message:
            message = self.store.add_listener_request(listener_name="L", query_text="안녕하세요", now=self.now)
            intro["request_id"] = message["id"]
            await self.call("host-a", "radio_speak", delivery="ad_lib", rejected=True, **intro)
        draft = await self.call("host-a", "radio_speak", delivery="scripted", **intro)
        signal, = (s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW)
        review = {"grant": event_id("radio", signal["binding"], signal["id"]),
                  "decision": "approve", "script_id": draft["script_id"], "revision": 1}
        if with_message:
            await self.call("curator", "radio_script_review", rejected=True, **review)
        await self.call("editor", "radio_script_review", rejected=rejected, **review)
        return self.store.queued_segments()

    def block_upload(self):
        self.station.write_text(self.station.read_text().replace(
            "[station]", '[station]\nunavailable_youtube_embeds = ["ABCDEFGHIJK"]', 1))
        self.config.reload_strict()

    async def test_adding_a_listener_message_keeps_independent_review_and_the_pending_request(self):
        intro, song = await self.queue_suggestion(with_message=True)
        self.block_upload()
        await self.boundary()
        for item in (intro, song):
            self.assertEqual(self.store.get_segment(item["id"])["status"], "cancelled")
        self.assertEqual(self.store.count_pending_requests("main"), 1)

    async def test_source_withdrawal_after_approval_cancels_the_pair_before_the_intro(self):
        intro, song = await self.queue_suggestion()
        other = await self.air.speak(actor="host-a", text="다음 소식도 들어 보세요.", consent=True)
        self.block_upload()
        self.assertEqual((await self.boundary())["id"], other["voice_segment"]["id"])
        for item in (intro, song):
            self.assertEqual(self.store.get_segment(item["id"])["status"], "cancelled")

    async def test_source_withdrawal_during_intro_cancels_only_the_unheard_song(self):
        intro, song = await self.queue_suggestion()
        self.assertEqual((await self.boundary())["id"], intro["id"])
        self.block_upload()
        await self.boundary()
        self.assertEqual(self.store.get_segment(intro["id"])["status"], "finished")
        self.assertEqual(self.store.get_segment(song["id"])["status"], "cancelled")

    async def test_approval_checks_rendered_intro_and_song_against_next_cut(self):
        self.now = _kst_ts(23, 56) + 6
        self.assertFalse(await self.queue_suggestion(rejected=True))

    async def test_approved_pair_holds_its_whole_interval_for_following_speech(self):
        self.now = _kst_ts(23, 56)
        intro, song = await self.queue_suggestion()
        await self.call("host-a", "radio_speak", channel="main", text="다음 소식입니다.",
                        consent=True, delivery="ad_lib", rejected=True)
        self.assertEqual((await self.boundary())["id"], intro["id"])
        self.assertEqual((await self.boundary())["id"], song["id"])

    async def test_late_cut_never_announces_an_offer_that_cannot_finish(self):
        self.station.write_text(self.station.read_text().replace("end_hour = 24", "end_hour = 18", 1))
        self.config.reload_strict()
        self.now = _kst_ts(17, 56)
        intro, song = await self.queue_suggestion()
        self.now += 15
        await self.air.tick()
        for item in (intro, song):
            self.assertEqual(self.store.get_segment(item["id"])["status"], "cancelled")

    async def test_late_tick_after_intro_does_not_truncate_an_offered_song(self):
        self.now = _kst_ts(23, 56)
        intro, song = await self.queue_suggestion()
        self.assertEqual((await self.boundary())["id"], intro["id"])
        self.now += 10
        await self.air.tick()
        self.assertEqual(self.store.get_segment(intro["id"])["status"], "finished")
        self.assertEqual(self.store.get_segment(song["id"])["status"], "cancelled")

    def continuous(self):
        self.station.write_text(self.station.read_text().split("[[channels.shows]]", 1)[0])
        self.config.reload_strict()

    async def test_continuous_station_keeps_an_offered_song_across_the_hour(self):
        self.continuous()
        self.now = _kst_ts(17, 56)
        intro, song = await self.queue_suggestion()
        self.now += 15
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], intro["id"])
        self.assertEqual((await self.boundary())["id"], song["id"])

    async def test_continuous_station_protects_the_end_of_the_broadcast_day(self):
        self.continuous()
        self.now = _kst_ts(23, 56)
        intro, song = await self.queue_suggestion()
        self.now += 15
        await self.air.tick()
        for item in (intro, song):
            self.assertEqual(self.store.get_segment(item["id"])["status"], "cancelled")

    async def test_yesterdays_offer_cannot_keep_the_continuous_channel_in_review(self):
        self.continuous()
        self.now = _kst_ts(23, 56) + 6
        self.assertFalse(await self.queue_suggestion(rejected=True))
        self.now += 240
        await self.air.tick()
        self.assertIsNone(self.air.scripts.pending_host_script("main", "host-a", self.now))
        self.assertFalse(self.air.scripts.next_song_reserved("main"))

    async def test_one_delivery_per_role_survives_bumpers_and_restart(self):
        args = await self.ask()
        for _ in range(3):
            await self.boundary()
            await self.prepare()
        self.assertEqual(len(self.signals()), 1)
        first = await self.call("curator", "radio_newsroom", **args)
        self.assertEqual(first, await self.call("curator", "radio_newsroom", **args))
        await self.call("curator", "radio_newsroom", rejected=True, **{**args, "body": "바뀐 제안"})
        _, offer = self.signals()
        await self.deliver(offer, "mic-host-a", "reserve_offer")
        await self.restart()
        await self.prepare()
        self.assertEqual(len(self.signals()), 2)
        self.assertFalse(any(self.store.signal_pending(s["id"]) for s in self.signals()))
        self.assertEqual((await self.reserve_status())["curation"]["offer"]["note"], args["body"])
        self.assertIsNone(self.store.next_queued())

    async def test_only_named_curator_can_offer_a_current_eligible_external_recording(self):
        args = await self.ask()
        for actor in ("host-a", "editor", "guest-c"):
            await self.call(actor, "radio_newsroom", rejected=True, **args)
        for change in ({"edition": "stale"}, {"channel": "cinema"}, {"track_id": "missing"},
                       {"air_now": True}, {"body": ""}, {"body": "한 줄\n두 줄"}):
            await self.call("curator", "radio_newsroom", rejected=True, **{**args, **change})
        for source, track_id, seconds in ((TrackSource.YOUTUBE, "ABCDEFGHIJL", 179),
                                          (TrackSource.APPLE_MUSIC, "apple:123456789", 210)):
            self.store.upsert_track(track_id=track_id, source=source, artist="강", title="물", seconds=seconds)
            await self.call("curator", "radio_newsroom", rejected=True, **{**args, "track_id": track_id})
        self.assertEqual(len(self.signals()), 1)
        self.assertIsNone((await self.reserve_status())["curation"]["offer"])
        self.assertIsNone(self.store.next_queued())

    async def test_no_offer_across_midnight_and_no_request_without_room_for_the_minimum(self):
        self.now = _kst_ts(23, 56)
        args = await self.ask()
        self.store.upsert_track(track_id="ABCDEFGHIJM", source=TrackSource.YOUTUBE,
                                artist="강", title="물", seconds=240)
        await self.call("curator", "radio_newsroom", rejected=True, **{**args, "track_id": "ABCDEFGHIJM"})
        self.now += 86400 + 60
        await self.air.tick()
        await self.prepare()
        self.assertEqual(len(self.signals()), 1)
        self.assertNotIn("curation", await self.reserve_status())

    async def test_no_automatic_fallback_route_for_the_curator_or_presenter(self):
        await self.air.tick()
        self.configure()
        await self.prepare()
        for curator in (None, "", "not-on-roster", "guest-c", "host-a"):
            self.configure(curator=curator)
            await self.prepare()
        self.configure(curator="curator")
        outputs = self.air.wired_outputs
        for missing in ("desk-curator", "mic-host-a", "script_review", "script-host-a"):
            self.air.wired_outputs = (outputs | {"cue"}) - {missing}
            await self.prepare()
        self.assertFalse(self.signals())
        self.air.wired_outputs = outputs
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.now)
        await self.prepare()
        self.assertFalse(self.signals())

    async def test_received_assignment_expires_when_another_keeper_takes_the_desk(self):
        args = await self.ask()
        self.configure(curator="editor")
        self.air.wired_outputs.add("desk-editor")
        await self.call("curator", "radio_newsroom", rejected=True, **args)
        await self.call("editor", "radio_newsroom", rejected=True, **args)
        await self.prepare()
        self.assertNotIn("curation", await self.reserve_status("curator"))
        self.assertNotEqual(args["edition"], (await self.reserve_status("editor"))["curation"]["edition"])
        await self.deliver(self.signals()[-1], "desk-editor", "reserve_needed")

    async def test_mic_rechecks_the_exact_recording_and_an_unavailable_upload(self):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        _, offer = self.signals()
        self.store.upsert_track(track_id=args["track_id"], source=TrackSource.YOUTUBE,
                                artist="하늘", title="바뀐 제목", seconds=self.track["seconds"])
        self.assertFalse(self.air.receipt_current(offer))
        self.assertNotIn("curation", await self.reserve_status())
        await self.call("host-a", "radio_speak", rejected=True, channel="main", consent=True, delivery="scripted",
                        text="이어서 {song}", track_id=args["track_id"])
        self.store.upsert_track(track_id=args["track_id"], source=TrackSource.YOUTUBE,
                                artist="하늘", title=self.track["title"], seconds=self.track["seconds"])
        self.assertTrue(self.air.receipt_current(offer))
        self.block_upload()
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.home, 0, "radio", offer)
            send.assert_not_awaited()
        self.assertFalse(self.store.signal_pending(offer["id"]))
        self.assertNotIn("curation", await self.reserve_status())

    async def test_listener_request_withdraws_unsent_offer_and_keeps_the_floor(self):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        offer = self.signals()[-1]
        self.store.add_listener_request(listener_name="listener", query_text="신청", now=self.now)
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.home, 0, "radio", offer)
            send.assert_not_awaited()
        self.assertNotIn("curation", await self.reserve_status())
        self.assertEqual(self.store.count_pending_requests("main"), 1)
        await self.prepare()
        self.assertFalse(self.store.signal_pending(offer["id"]))

    async def test_signal_does_not_interrupt_a_panel_or_cross_a_programme_boundary(self):
        await self.air.tick()
        await self.prepare()
        need, = self.signals()
        await self.air.speak(actor="host-a", text="어떤 소리가 들렸죠?", consent=True, ask_guest="guest-c")
        self.assertTrue(self.air.receipt_current(need))
        self.assertFalse((await self.reserve_status("curator"))["curation"]["mic_ready"])
        await self.prepare()
        self.assertNotIn("curation", await self.reserve_status())
        self.assertEqual(len(self.signals()), 1)
        self.now += 86400
        await self.air.tick()
        self.assertFalse(self.air.receipt_current(need))

    async def test_editor_cannot_queue_an_offer_whose_only_source_was_withdrawn(self):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        draft = await self.call("host-a", "radio_speak", delivery="scripted", channel="main", consent=True,
                                text="이어서 {song}", track_id=args["track_id"])
        signal, = (s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW)
        self.block_upload()
        await self.call("editor", "radio_script_review", rejected=True, decision="approve", revision=1,
                        grant=event_id("radio", signal["binding"], signal["id"]), script_id=draft["script_id"])
        self.assertIsNone(self.store.next_queued())

    async def test_host_can_ignore_an_offer_and_the_next_track_starts_a_fresh_edition(self):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        other = self.store.upsert_track(track_id="ZBCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="바다", title="먼 하늘", seconds=231)
        await self.call("host-a", "radio_speak", channel="main", text="다른 곡도 들어 볼까요? {song}",
                        delivery="ad_lib", consent=True, track_id=other["id"])
        self.assertNotIn("curation", await self.reserve_status())
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], other["id"])
        self.assertFalse(self.air.receipt_current(self.signals()[-1]))
        await self.prepare()
        self.assertNotEqual((await self.reserve_status())["curation"]["edition"], args["edition"])
        await self.call("curator", "radio_newsroom", rejected=True, **args)

    async def test_removing_the_curator_withdraws_unsent_cues_but_keeps_the_reserve(self):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        offer = self.signals()[-1]
        self.configure()
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.home, 0, "radio", offer)
            send.assert_not_awaited()
        self.assertFalse(self.store.signal_pending(offer["id"]))
        self.assertNotIn("curation", await self.reserve_status())
        self.assertEqual((await self.reserve_status())["available"], 0)

    async def test_desk_failure_does_not_prevent_a_previously_reviewed_reserve(self):
        self.air.breaks = None
        await self.history()
        self.now += 86400
        await self.air.tick()
        self.configure(curator="curator")
        for _ in range(2):
            await self.boundary()
        with patch("reserve_desk.request", side_effect=OSError), self.assertLogs("radio.reserve", "WARNING"):
            await self.prepare()
        self.assertEqual((await self.boundary())["speaker"], "station")
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

    async def panel_return(self, *, callout=None, offer=None):
        self.air.prepare_panel = True
        q = await self.air.speak(actor="host-a", text="어떤 소리가 들렸죠?", consent=True, ask_guest="guest-c")
        if offer:
            await self.call("curator", "radio_newsroom", **offer)
        reply = await self.air.panel_reply(actor="guest-c", ask_id=q["panel_ask"]["ask_id"],
                                           decision="accept", text="파도 소리예요.", consent=True,
                                           callout_guest=callout)
        for part in (q["voice_segment"], reply["segment"]):
            self.assertEqual((await self.boundary())["id"], part["id"])
            self.assertNotIn("curation", await self.reserve_status())
        self.assertEqual((await self.boundary())["kind"], "spot")
        return q["panel_ask"]["thread_id"]

    async def test_returning_presenter_can_read_the_offer_without_another_mic_cue(self):
        args = await self.ask()
        thread = await self.panel_return(offer=args)
        self.assertNotIn("curation", await self.reserve_status("editor"))
        self.assertIsNone(await self.reserve_status("guest-c"))
        self.assertNotIn(args["body"], json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        for discussion in (True, False):
            await self.prepare()
            view = (await self.reserve_status(discussion=discussion))["curation"]
            self.assertFalse(view["mic_ready"])
            self.assertEqual(view["edition"], args["edition"])
            self.assertEqual(view["offer"]["note"], args["body"])
            self.assertEqual(view["offer"]["recording"]["id"], args["track_id"])
            self.assertEqual(len(self.signals()), 1)
            self.assertIsNone(self.store.next_queued())
        draft = await self.call("host-a", "radio_speak", channel="main", thread_id=thread, no_reply=True,
                                text="다음 곡에서도 파도 소리를 들어 보세요. {song}", consent=True,
                                track_id=args["track_id"], delivery="scripted")
        self.assertNotIn("curation", await self.reserve_status())
        self.assertIsNone(self.store.next_queued())
        signal, = (s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW)
        review = dict(grant=event_id("radio", signal["binding"], signal["id"]),
                      decision="approve", script_id=draft["script_id"], revision=1)
        await self.call("curator", "radio_script_review", rejected=True, **review)
        await self.call("editor", "radio_script_review", **review)
        self.assertEqual((await self.boundary())["thread_id"], thread)
        self.assertEqual((await self.boundary())["track_id"], args["track_id"])

    async def test_return_requires_an_existing_offer_and_the_completed_answer(self):
        args = await self.ask()
        await self.panel_return()
        self.assertNotIn("curation", await self.reserve_status())
        await self.call("curator", "radio_newsroom", **args)
        self.now -= 1
        self.assertNotIn("curation", await self.reserve_status())
        self.now += 1
        self.assertIn("curation", await self.reserve_status())
        with patch.object(self.air, "story_due", return_value=True):
            self.assertNotIn("curation", await self.reserve_status())
        self.store.add_listener_request(listener_name="listener", query_text="신청", now=self.now)
        self.assertNotIn("curation", await self.reserve_status())
        self.assertEqual(len(self.signals()), 1)

    async def test_short_reserve_report_projects_only_the_callers_authorized_status(self):
        args = await self.ask()
        args["body"] = "제안 배경 " * 199 + "선곡 메모"
        await self.panel_return(offer=args)
        before = self.signals()
        writes = self.store.db.total_changes
        for who in ("host-a", "curator", "guest-c", "editor"):
            full = await self.call(who, "radio_status", channel="main")
            short = await self.call(who, "radio_status", channel="main", music_reserve_only=True)
            channel = full["channel"]
            self.assertEqual(short["now"], full["now"])
            self.assertEqual(short["queue_revision"], full["queue_revision"])
            self.assertNotIn("panel_thread", short["channel"])
            self.assertNotIn("my_active_shift", short)
            for field in ("id", "active_host", "next_break"):
                self.assertEqual(short["channel"][field], channel[field])
            self.assertEqual(short["channel"].get("music_reserve"), channel.get("music_reserve"))
            self.assertEqual("music_reserve" in short["channel"], who != "guest-c")
            reserve = short["channel"].get("music_reserve", {})
            if who in ("host-a", "curator"):
                self.assertEqual(reserve["curation"]["offer"]["note"], args["body"])
            else:
                self.assertNotIn("curation", reserve)
        self.assertEqual(self.signals(), before)
        self.assertEqual(self.store.db.total_changes, writes)
        self.configure()
        plain = await self.call("host-a", "radio_status", channel="main", music_reserve_only=True)
        self.assertNotIn("curation", plain["channel"]["music_reserve"])

    async def test_short_reserve_report_is_separate_from_other_reports(self):
        for options in ({"discussion": True}, {"queue_offset": 0}, {"airplay_offset": 0},
                        {"chart": "apple_music"}, {"airplay_at": self.now}):
            await self.call("host-a", "radio_status", channel="main", music_reserve_only=True,
                            rejected=True, **options)
        await self.call("host-a", "radio_status", channel="main", music_reserve_only="true", rejected=True)

    async def test_panel_callout_still_has_the_floor_on_return(self):
        self.now = _kst_ts(14)
        self.air.wired_outputs.add("panel-host-b")
        await self.panel_return(callout="host-b", offer=await self.ask())
        channel = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual(channel["pending_panel_callout"]["callout_guest"], "host-b")
        self.assertNotIn("curation", channel["music_reserve"])

    async def test_a_readable_offer_does_not_revive_an_in_flight_cue(self):
        self.station.write_text(self.station.read_text().replace(
            'title = "All-Day Main"', 'title = "All-Day Main"\n  review_music_breaks = true'))
        self.config.reload_strict()
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        _, cue = self.signals()
        self.assertTrue(self.air.receipt_current(cue))
        thread = await self.panel_return()
        channel = (await self.call("host-a", "radio_status", channel="main", discussion=True))["channel"]
        self.assertEqual(channel["next_break"]["panel_song_intro"]["suggested_call"]["thread_id"], thread)
        self.assertEqual(channel["music_reserve"]["curation"]["edition"], args["edition"])
        self.assertFalse(self.air.receipt_current(cue))
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.home, 0, "radio", cue)
            send.assert_not_awaited()
        self.assertFalse(self.store.signal_pending(cue["id"]))
        await self.restart()
        await self.prepare()
        self.assertEqual((await self.reserve_status())["curation"]["edition"], args["edition"])
        self.assertFalse(self.store.signal_pending(cue["id"]))
        self.block_upload()
        self.assertNotIn("curation", await self.reserve_status())

    async def test_offer_stays_private_when_the_answer_ends_at_handover(self):
        self.now = _kst_ts(23, 56) - 20
        await self.panel_return(offer=await self.ask())
        self.assertIsNotNone((await self.reserve_status("curator"))["curation"]["offer"])
        self.assertNotIn("curation", await self.reserve_status())

    async def test_continuous_presenter_keeps_the_offer_across_the_hour_on_return(self):
        self.continuous()
        self.now = _kst_ts(17, 56)
        args = await self.ask()
        await self.panel_return(offer=args)
        self.assertEqual((await self.reserve_status())["curation"]["edition"], args["edition"])
        self.now = _kst_ts(18, 1)
        await self.air.tick()
        self.assertEqual((await self.reserve_status())["curation"]["edition"], args["edition"])

    async def test_manual_pickup_keeps_the_existing_offer_after_both_hourly_recaps(self):
        self.continuous()
        self.now = _kst_ts(17, 59) + 33
        args = await self.ask()
        thread = await self.panel_return(offer=args)
        for now in (_kst_ts(18, 0) + 1, _kst_ts(18, 59) + 59, _kst_ts(19, 0) + 1):
            self.now = now
            await self.air.tick()
            self.assertEqual((await self.reserve_status("curator"))["curation"]["edition"], args["edition"])
            view = await self.reserve_status()
            self.assertIn("curation", view)
            self.assertEqual(view["curation"]["offer"]["recording"]["id"], args["track_id"])
            self.assertFalse(view["curation"]["mic_ready"])
        channel = (await self.call("host-a", "radio_status", channel="main", discussion=True))["channel"]
        self.assertEqual(channel["panel_thread"][-1]["thread_id"], thread)
        self.assertIsNone(channel["panel_recap"])
        self.assertEqual(len(self.signals()), 1)
        self.assertIsNone(self.store.next_queued())
        self.store.add_listener_request(listener_name="listener", query_text="신청", now=self.now)
        self.assertNotIn("curation", await self.reserve_status())

    async def test_a_continuous_question_and_answer_can_straddle_the_hour(self):
        self.continuous()
        self.now = _kst_ts(17, 59) + 46
        args = await self.ask()
        thread = await self.panel_return(offer=args)
        channel = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        exchange = channel["panel_recap"]["last_exchange"]
        self.assertLess(exchange["asked_at"], _kst_ts(18, 0))
        self.assertGreaterEqual(exchange["replied_at"], _kst_ts(18, 0))
        self.assertEqual(exchange["thread_id"], thread)
        self.assertEqual(channel["music_reserve"]["curation"]["edition"], args["edition"])
        self.now = _kst_ts(19, 1)
        await self.air.tick()
        self.assertEqual((await self.reserve_status())["curation"]["edition"], args["edition"])

    async def test_continuous_panel_callout_beats_the_offer_after_the_hour(self):
        self.continuous()
        self.now = _kst_ts(17, 56)
        self.air.wired_outputs.add("panel-host-b")
        await self.panel_return(offer=await self.ask(), callout="host-b")
        self.now = _kst_ts(18, 1)
        await self.air.tick()
        channel = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual(channel["pending_panel_callout"]["callout_guest"], "host-b")
        self.assertNotIn("curation", channel["music_reserve"])
        original = self.station.read_text()
        for host in ("host-b", "host-a"):
            self.station.write_text(original.replace('default_host = "host-a"', f'default_host = "{host}"'))
            self.config.reload_strict()
            await self.air.tick()
            channel = (await self.call(host, "radio_status", channel="main"))["channel"]
            self.assertEqual(channel["active_host"], host)
            self.assertIsNone(channel["pending_panel_callout"])

    async def test_prepare_in_private_while_a_song_and_panel_are_already_in_progress(self):
        self.air.prepare_panel = True
        other = self.store.upsert_track(track_id="ZBCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="바다", title="먼 하늘", seconds=231)
        await self.air.speak(actor="host-a", consent=True, text="먼저 {song}", track_id=other["id"])
        await self.air.tick()
        self.assertEqual((await self.boundary())["track_id"], other["id"])
        q = await self.air.speak(actor="host-a", text="어떤 소리가 들렸죠?", consent=True, ask_guest="guest-c")
        await self.prepare()
        need, = self.signals()
        await self.deliver(need, "desk-curator", "reserve_needed")
        edition = (await self.reserve_status("curator"))["curation"]["edition"]
        await self.call("curator", "radio_newsroom", channel="main", action="offer_music",
                        track_id=self.track["id"], edition=edition, body="패널의 대화 뒤에 검토할 곡")
        reply = await self.air.panel_reply(actor="guest-c", ask_id=q["panel_ask"]["ask_id"],
                                           decision="accept", text="파도 소리예요.", consent=True)
        close = await self.air.speak(actor="host-a", text="첫 소절이군요.", consent=True,
                                     thread_id=q["panel_ask"]["thread_id"], no_reply=True)
        for part in (q["voice_segment"], reply["segment"], close["voice_segment"]):
            await self.prepare()
            self.assertNotIn("curation", await self.reserve_status())
            self.assertEqual(len(self.signals()), 1)
            self.assertEqual((await self.boundary())["id"], part["id"])
        await self.prepare()
        self.assertEqual(len(self.signals()), 1)
        await self.boundary()
        await self.prepare()
        _, offer = self.signals()
        await self.deliver(offer, "mic-host-a", "reserve_offer")
        self.assertEqual((await self.reserve_status())["curation"]["edition"], edition)
        self.assertIsNone(self.store.next_queued())
