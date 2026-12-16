"""Editorial attribution follows the recording, even when an invitation expires."""
from test_radio_reserve_desk import DeskStation
from models import SegmentKind, SegmentStatus, SignalKind, TrackSource
from patchbay_signal import event_id


class OfferOrigin(DeskStation):
    def setUp(self):
        super().setUp()
        self.original = self.station.read_text().replace('["curator", "editor"]', '["curator", "second", "editor"]')
        self.station.write_text(self.original)
        self.config.reload_strict()
        self.air.wired_outputs.add("desk-second")

    def other(self, name="ZBCDEFGHIJK", *, seconds=221):
        return self.store.upsert_track(track_id=name, source=TrackSource.YOUTUBE,
                                       artist=self.track["artist"], title=self.track["title"], seconds=seconds)

    def link(self, track):
        self.station.write_text(self.original + '\n[[recordings]]\ntracks = ["ABCDEFGHIJK", "' + track["id"] + '"]\n')
        self.config.reload_strict()

    async def propose(self):
        args = await self.ask()
        await self.call("curator", "radio_newsroom", **args)
        return args

    async def verify_independence(self, track, *authors):
        intro = {"channel": "main", "consent": True, "text": "오늘 들어볼 곡입니다. {song}", "track_id": track["id"]}
        await self.call("host-a", "radio_speak", delivery="ad_lib", rejected=True, **intro)
        draft = await self.call("host-a", "radio_speak", delivery="scripted", **intro)
        signal, = (s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW)
        review = {"grant": event_id("radio", signal["binding"], signal["id"]), "decision": "approve",
                  "script_id": draft["script_id"], "revision": 1}
        for actor in authors:
            await self.call(actor, "radio_script_review", rejected=True, **review)
        self.assertIsNone(self.store.next_queued())
        await self.call("editor", "radio_script_review", **review)
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.assertEqual((await self.boundary())["track_id"], track["id"])

    async def test_new_minimum_cannot_erase_the_proposer(self):
        await self.propose()
        self.configure(curator="curator", min_seconds=181)
        await self.verify_independence(self.track, "curator")

    async def test_a_new_curator_cannot_erase_the_previous_proposer(self):
        await self.propose()
        self.configure(curator="second")
        await self.verify_independence(self.track, "curator")

    async def test_a_newly_declared_recording_alias_requires_independent_review(self):
        alias = self.other()
        await self.propose()
        self.link(alias)
        await self.verify_independence(alias, "curator")

    async def test_both_proposers_are_excluded_after_removing_the_desk_and_restarting(self):
        alias = self.other()
        self.link(alias)
        await self.propose()
        self.configure(curator="second")
        await self.prepare()
        edition = (await self.reserve_status("second"))["curation"]["edition"]
        await self.call("second", "radio_newsroom", channel="main", action="offer_music",
                        track_id=alias["id"], body="다른 경로의 같은 녹음", edition=edition)
        self.path.unlink()
        self.station.write_text(self.original)
        self.config.reload_strict()
        await self.restart()
        await self.verify_independence(alias, "curator", "second")

    async def test_equal_credits_do_not_make_a_different_take_an_offer(self):
        different = self.other(seconds=222)
        self.link(different)
        await self.propose()
        await self.call("host-a", "radio_speak", delivery="ad_lib", channel="main", consent=True,
                        text="다른 녹음입니다. {song}", track_id=different["id"])
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], different["id"])

    async def test_a_new_song_releases_the_prior_private_offer(self):
        await self.propose()
        other = self.store.upsert_track(track_id="MBCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="바다", title="모래", seconds=221)
        await self.air.speak(actor="host-a", consent=True, delivery="ad_lib", text="먼저 {song}", track_id=other["id"])
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], other["id"])
        await self.air.speak(actor="host-a", consent=True, delivery="ad_lib", text="이어서 {song}",
                             track_id=self.track["id"])
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

    async def test_clock_correction_does_not_restore_a_previous_offer(self):
        def start(name):
            track = self.store.upsert_track(track_id=name, source=TrackSource.YOUTUBE,
                                            artist="공연", title=name, seconds=240)
            item = self.store.enqueue_segment(
                kind=SegmentKind.TRACK, speaker="host-a", track_id=track["id"], duration=track["seconds"],
                programme_key=self.air._programme_key(self.member, self.now), now=self.now,
            )
            self.store.start_segment(item["id"], self.now)
            return item

        await self.air.tick()
        self.store.finish_segment(self.store.current_segment()["id"], now=self.now)
        first = start("MBCDEFGHIJK")
        first_edition = (await self.propose())["edition"]
        self.store.finish_segment(first["id"], SegmentStatus.SKIPPED, now=self.now)
        self.now -= 3
        second = start("NBCDEFGHIJK")
        new = (await self.reserve_status())["curation"]
        self.assertNotEqual(new["edition"], first_edition)
        self.assertIsNone(new["offer"])
        self.now += 5
        self.assertEqual(self.store.current_segment()["id"], second["id"])
        self.assertEqual((await self.reserve_status())["curation"], new)
        self.assertFalse(self.air.receipt_current(self.signals()[-1]))

    async def test_text_revisions_add_new_links_without_losing_an_earlier_proposer(self):
        alias = self.other()
        await self.propose()
        draft = await self.call("host-a", "radio_speak", delivery="scripted", channel="main", consent=True,
                                text="다음은 {song}", track_id=alias["id"])

        def ref(revision):
            script_id = draft["script_id"]
            grant = self.store.db.execute(
                "SELECT review_event_id FROM radio_script_versions WHERE script_id=? AND revision=?",
                (script_id, revision),
            ).fetchone()[0]
            return {"script_id": script_id, "revision": revision, "grant": grant}

        await self.call("editor", "radio_script_review", **ref(1), decision="revise", feedback="곡의 이유를 들려주세요.")
        self.link(alias)
        await self.call("host-a", "radio_script_revise", script_id=draft["script_id"], revision=1,
                        text="파도 소리가 들리는 하늘의 먼 바다입니다.", consent=True)
        await self.call("curator", "radio_script_review", **ref(2), decision="approve", rejected=True)
        await self.call("editor", "radio_script_review", **ref(2), decision="revise", feedback="도입부를 짚어주세요.")
        self.station.write_text(self.original)
        self.config.reload_strict()
        await self.call("host-a", "radio_script_revise", script_id=draft["script_id"], revision=2,
                        text="도입부의 파도 소리부터 들어 보세요. 하늘의 먼 바다입니다.", consent=True)
        await self.call("curator", "radio_script_review", **ref(3), decision="approve", rejected=True)
        await self.call("editor", "radio_script_review", **ref(3), decision="approve")
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], alias["id"])

    async def test_alias_declared_during_voice_render_cannot_enable_self_approval(self):
        alias = self.other()
        await self.propose()
        draft = await self.call("host-a", "radio_speak", delivery="scripted", channel="main", consent=True,
                                text="첫 소절입니다. {song}", track_id=alias["id"])
        signal, = (s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW)
        review = {"grant": event_id("radio", signal["binding"], signal["id"]), "decision": "approve",
                  "script_id": draft["script_id"], "revision": 1}
        self.voice.on_before_finish = lambda: self.link(alias)
        await self.call("curator", "radio_script_review", rejected=True, **review)
        self.assertTrue(self.voice.calls)
        self.assertIsNone(self.store.next_queued())
        self.voice.on_before_finish = None
        await self.call("curator", "radio_script_review", rejected=True, **review)
        await self.call("editor", "radio_script_review", **review)
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], alias["id"])

    async def test_repeating_the_same_submission_after_an_alias_edit_returns_the_same_receipt(self):
        alias = self.other()
        await self.propose()
        await self.air.speak(actor="host-a", consent=True, delivery="ad_lib", text="기차가 들어오네요.")
        line = await self.boundary()
        await self.boundary()
        note = {"voice_segment_id": line["id"], "observation": "어디로 갈지 빠졌네요.", "change": "목적지를 담았어요."}
        args = {"channel": "main", "consent": True, "text": "바다로 갑니다. {song}", "track_id": alias["id"],
                "delivery": "scripted", "self_review": note}
        draft = await self.call("host-a", "radio_speak", **args)
        self.link(alias)
        retry = await self.call("host-a", "radio_speak", **args)
        self.assertEqual(retry["script_id"], draft["script_id"])
        self.assertEqual(retry["revision"], draft["revision"])

    async def test_alias_during_ad_lib_render_requires_a_script_before_admission(self):
        alias = self.other()
        await self.propose()
        self.voice.on_before_finish = lambda: self.link(alias)
        await self.call("host-a", "radio_speak", delivery="ad_lib", channel="main", consent=True,
                        text="도입부를 들어 보세요. {song}", track_id=alias["id"], rejected=True)
        self.assertTrue(self.voice.calls)
        self.assertIsNone(self.store.next_queued())

    async def test_independent_approval_keeps_the_render_time_link_through_playout(self):
        alias = self.other()
        await self.propose()
        draft = await self.call("host-a", "radio_speak", delivery="scripted", channel="main", consent=True,
                                text="도입부를 들어 보세요. {song}", track_id=alias["id"])
        signal, = (s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW)
        self.voice.on_before_finish = lambda: self.link(alias)
        await self.call("editor", "radio_script_review", grant=event_id("radio", signal["binding"], signal["id"]),
                        decision="approve", script_id=draft["script_id"], revision=1)
        intro, song = self.store.queued_segments()
        self.station.write_text(self.original.replace(
            "[station]", f'[station]\nunavailable_youtube_embeds = ["{alias["id"]}"]', 1))
        self.config.reload_strict()
        await self.boundary()
        for item in (intro, song):
            self.assertEqual(self.store.get_segment(item["id"])["status"], SegmentStatus.CANCELLED)
