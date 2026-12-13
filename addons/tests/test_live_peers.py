"""Two authenticated Keeper callers, a real exchange and an isolated station."""

import asyncio
from contextlib import closing
from pathlib import Path
import runpy
import sqlite3
import tomllib
import unittest
from unittest.mock import patch


from addons.tests.test_live_microphone import ROOT, Worker
from addons.tests.test_live_selection import Harness, HOST, START
from air_link import Link
from air_link import Link
from exchange import packet, publish
from journal import Journal
from handover import request, resume
from panel_link import (PANEL_LEASE, PANEL_REFRESH, START_REPLY, START_REQUEST, START_WINDOW,
                        appearance_id, confirmation, current_panel, panel_path, result_path)
from radio_plan import SLOT, identity
from stage import Stage
from studio import Studio
from voice_output import Recording
from worker import page, refresh_panels

GUEST = "guest"
QUESTION = "동네 극장 지원에 세금을 쓰면 어떨까요?"
WORDS = "표 한 장 살 여유부터가 문제죠. 디제이는 마지막으로 언제 표를 샀어요?"


class PeerTests(Harness, unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        super().setUp()
        self.config = ("radio.example.org", {GUEST: {"credit": "손님", "indexes": [0]}})
        self.worker = Worker(self.office, clock=lambda: self.now, peers=self.config)
        self.live = self.enterContext(closing(Journal(self.root, "live")))
        self.stage = Stage(self.share, self.office.plan, "live", clock=lambda: self.now, monotonic=lambda: self.elapsed)
        self.voiced = []
        self.provider = "test"
        self.studio = Studio(self.stage, self.live, self.library, self)
        self.studio.begin(self.now)
        self.addCleanup(self.studio.cut, "exit")
        self.studio.tick()
        self.offer = self.call(HOST, "live_radio_desk")["microphone"]
        self.key = self.offer["ticket"]
        self.track_id = self.offer["context"]["songs"][0]["id"]
        self.form = {"kind": "play", "ticket": self.key, "track": self.track_id, "story": QUESTION + " {song} 들어봐요.",
                     "listen_for": "기타 리프가 끝나는 순간을 들어보세요.", "consent": True}

    async def produce(self, actor, words, *, panel=False, live=None):
        self.assertTrue(live())
        self.voiced.append((actor, words, panel))
        return Recording(b"x" * 24000, 3)

    def call(self, actor, tool, *, denied=False, **args):
        payload = {"tool": tool, "arguments": args}
        if actor:
            payload.update(caller={"kind": "keeper", "name": actor})
        frame = self.worker.call("lane_call" if actor else "lane_operator", payload)
        body = frame["structuredContent"]
        self.assertEqual(frame["isError"] if actor else body["status"] != "confirmed", denied, body)
        return body if actor else body["result"]

    def sync(self):
        pages = list(self.worker.peers.pages(int(self.now)))
        with self.office.db:
            for page in pages:
                if page["kind"].startswith("agreement_"):
                    self.office.db.execute("UPDATE notifications SET receipt=? WHERE id=?", ("retained", page["id"]))
        return [p for p in pages if p["kind"] == "peer"]

    def submit(self):
        self.assertEqual(self.offer["panel_offer"]["to"], GUEST)
        ask = self.call(HOST, "live_radio_speak", **self.form, guest=GUEST, question=QUESTION)["ask"]
        self.assertEqual(ask, self.call(HOST, "live_radio_speak", **self.form, guest=GUEST, question=QUESTION)["ask"])
        self.assertEqual(self.sync(), [])
        self.assertEqual(self.call(GUEST, "keeper_peer_inbox")["questions"], [])
        return ask

    def mixed_format_desk(self):
        self.studio.cut("new_turn")
        call = self.stage.open({"allow": ["play", "talk"], "songs": [self.track.candidate(0)]},
                               seconds=300, expected_start=START)
        desk = self.call(HOST, "live_radio_desk")["microphone"]
        self.assertEqual(desk["ticket"], call["ticket"])
        return desk

    def test_panel_offer_displays_only_play(self):
        desk = self.mixed_format_desk()
        self.assertEqual(desk["panel_offer"]["to"], GUEST)
        self.assertEqual(desk["context"]["allow"], ["play"])

    def test_panel_offer_rejects_talk_even_without_guest_fields(self):
        desk = self.mixed_format_desk()
        self.assertEqual(desk["panel_offer"]["to"], GUEST)
        self.call(HOST, "live_radio_speak", ticket=desk["ticket"], kind="talk",
                  story="저는 동네 극장이 오래 남았으면 좋겠어요.", consent=True, denied=True)
        self.assertIsNone(self.worker.mic.answered(desk["ticket"]))
        self.assertIsNone(self.stage.receive())

    def test_offered_question_stays_bound_to_a_song_after_the_booking_window_closes(self):
        self.advance(START + SLOT - 361 - self.now)
        desk = self.mixed_format_desk()
        self.assertIn("panel_offer", desk)
        self.advance(3)
        self.worker = Worker(self.office, clock=lambda: self.now, peers=self.config)
        same = self.call(HOST, "live_radio_desk")["microphone"]
        self.assertNotIn("panel_offer", same)
        self.assertEqual(same["ticket"], desk["ticket"])
        self.assertEqual(same["context"]["allow"], ["play"])
        self.call(HOST, "live_radio_speak", ticket=desk["ticket"], kind="talk",
                  story=QUESTION, consent=True, denied=True)
        self.assertIsNone(self.stage.receive())

    def test_mixed_format_without_a_panel_offer_still_accepts_talk(self):
        self.advance(START + SLOT - 350 - self.now)  # Outside the panel invitation window.
        desk = self.mixed_format_desk()
        self.assertNotIn("panel_offer", desk)
        self.assertEqual(desk["context"]["allow"], ["play", "talk"])
        result = self.call(HOST, "live_radio_speak", ticket=desk["ticket"], kind="talk",
                           story="저는 동네 극장이 오래 남았으면 좋겠어요.", consent=True)
        self.assertEqual(result["state"], "submitted")
        self.assertEqual(self.stage.receive()["kind"], "talk")

    async def invite_panel(self):
        ask = self.submit()
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.assertEqual(self.sync(), [])
        self.advance(3)
        self.studio.tick()
        self.assertEqual(self.studio.on["kind"], "song")
        notices = self.sync()
        self.assertEqual([(n["host"], n["ticket"]) for n in notices], [(GUEST, ask)])
        detail, = self.call(GUEST, "keeper_peer_inbox")["questions"]
        self.assertEqual(detail["question"], QUESTION)
        return ask

    def answer(self, ask):
        result = self.call(GUEST, "keeper_peer_answer", id=ask, decision="accept", words=WORDS, consent=True)
        self.assertEqual(result["state"], "accepted")
        self.assertIsNone(result["finished"])
        self.assertEqual(self.sync(), [])
        return result["agreement"]

    async def prepare_panel(self):
        ask = await self.invite_panel()
        key = self.answer(ask)
        self.advance(self.studio.on["until"] - self.now - 70)
        self.sync()
        self.studio.tick()
        mic = self.call(HOST, "live_radio_desk")["microphone"]
        self.assertNotIn("panel_offer", mic)
        self.assertEqual(mic["context"]["panel_reply"]["words"], WORDS)
        reply = dict(self.form, ticket=mic["ticket"], track=mic["context"]["songs"][0]["id"],
                     story="전 어제 봤어요. 역시 동네에서 마지막 회차가 최고예요. {song} 들어볼까요?")
        self.call(HOST, "live_radio_speak", **reply)
        self.advance(55)
        self.sync()
        self.studio.tick()
        await asyncio.sleep(0)
        return ask, key

    async def guest_live(self):
        ask, key = await self.prepare_panel()
        self.advance(15)
        self.sync()
        self.studio.tick()
        self.sync()
        self.studio.tick()
        public = self.studio.link.public(self.now)
        self.assertEqual((public["host"], public["words"], public["panel"]), (GUEST, WORDS, True))
        self.assertTrue(self.studio.link.speech(public["id"], self.now))
        self.assertNotIn("ticket", public)
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["state"], "accepted")
        return ask, key

    async def test_impossible_dj_song_does_not_cut_or_replay_a_speaking_panel(self):
        self.studio.cut("new_turn")
        self.advance(START + SLOT - 245 - 3 - self.track.seconds - self.now)
        self.live.request(self.now, identity("listener"), self.track.video)
        self.studio.tick()
        self.offer = self.call(HOST, "live_radio_desk")["microphone"]
        self.form.update(ticket=self.offer["ticket"], track=self.track.video)
        ask = await self.invite_panel()
        agreement = self.answer(ask)
        self.advance(self.studio.on["until"] - self.now - 70)
        self.sync()
        self.studio.tick()
        mic = self.call(HOST, "live_radio_desk")["microphone"]
        selected = max(mic["context"]["songs"], key=lambda s: s["seconds"])
        self.assertGreater(selected["seconds"], 173)

        async def panel_voice(actor, words, *, panel=False, live=None):
            self.assertTrue(panel and live())
            self.voiced.append((actor, words, panel))
            return Recording(b"g" * (72 * 8000), 72)

        with patch.object(self, "produce", panel_voice):
            self.advance(55)
            self.sync()
            self.studio.tick()
            await asyncio.sleep(0)
            self.advance(15)
            self.sync()
            self.studio.tick()
            self.sync()
            self.studio.tick()
        self.assertEqual(self.studio.on["ticket"], agreement)
        self.call(HOST, "live_radio_speak", **dict(self.form, ticket=mic["ticket"], track=selected["id"],
                  story="말씀 잘 들었습니다. 신청하신 {song} 함께 듣죠."))
        self.studio.tick()
        self.assertIsNone(self.studio.pending)
        self.assertEqual(self.studio.on["ticket"], agreement)
        for _ in range(18):
            self.advance(4)
            self.sync()
            self.studio.tick()
        self.sync()
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["state"], "performed")
        self.assertEqual(self.stage.call["context"]["allow"], ["close"])
        self.assertNotIn("panel_reply", self.stage.call["context"])
        self.assertEqual([actor for actor, _, _ in self.voiced], [HOST, GUEST])
        self.assertEqual(len(self.live.archive(START)["panels"]), 1)

    async def test_live_question_consent_voice_host_and_history(self):
        ask, key = await self.guest_live()
        self.advance(3)
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.sync()
        self.assertEqual(self.studio.link.public(self.now)["host"], HOST)
        self.assertEqual([(s, panel) for s, line, panel in self.voiced], [(HOST, False), (GUEST, True), (HOST, False)])
        receipt = self.call(HOST, "keeper_peer_status", id=ask)
        self.assertEqual([r["event"] for r in receipt["history"]], ["proposed", "asked", "accepted", "performed"])
        self.assertEqual(receipt["agreement"], key)
        self.assertEqual([r["kind"] for r in receipt["patchbay"]], ["agreement_accepted", "agreement_performed"])
        self.assertEqual(self.live.archive(START)["panels"][0]["status"], "finished")
        self.assertIsNone(self.studio.panel.available(self.now, self.now))
        self.assertNotIn("words", self.call(None, "keeper_peer_status", id=ask))
        self.call(GUEST, "live_radio_guests", denied=True)
        summary = self.call("fm-calendar", "live_radio_guests")
        self.assertEqual(summary, self.call(None, "live_radio_guests", start=START))
        self.assertEqual(summary["appearances"][0]["state"], "performed")
        self.assertNotIn("words", summary["appearances"][0])
        self.call(GUEST, "keeper_peer_withdraw", id=ask, denied=True)

    async def test_host_ready_before_short_guest_and_no_dead_air_or_spurious_ident(self):
        await self.prepare_panel()
        self.studio.tick()
        await asyncio.sleep(0)
        self.assertTrue(self.studio.render.done())
        self.assertEqual(self.studio.link.public(self.now)["kind"], "song")
        self.advance(15)
        self.sync()
        self.studio.tick()
        self.assertIsNone(self.studio.link.gap(self.now))
        self.sync()
        self.advance(.25)
        self.studio.tick()
        guest = self.studio.link.public(self.now)
        self.assertEqual(guest["host"], GUEST)
        self.advance(3)
        self.sync()
        self.studio.tick()
        host = self.studio.link.public(self.now)
        self.assertEqual(host["host"], HOST)
        self.assertEqual(host["started"], guest["until"])

    async def test_answer_belongs_to_the_invitee_only_and_does_not_imply_delivery(self):
        ask = await self.invite_panel()
        for actor in (HOST, "fm-chief", None):
            self.call(actor, "keeper_peer_answer", id=ask, decision="accept", words=WORDS, consent=True, denied=True)
            self.call(actor, "keeper_peer_inbox", denied=True)
        self.call(GUEST, "keeper_peer_answer", id=ask, decision="accept", words=WORDS, denied=True)
        self.call(GUEST, "keeper_peer_answer", id=ask, decision="accept", words="https://secret", consent=True, denied=True)
        self.call(GUEST, "keeper_peer_answer", id=ask, decision="decline", words=WORDS, denied=True)
        for _ in range(2):
            self.assertEqual(self.call(GUEST, "keeper_peer_answer", id=ask, decision="decline")["state"], "declined")
        self.assertEqual(self.sync(), [])
        self.assertIsNone(current_panel(self.share, self.office.plan, self.now))
        self.call(GUEST, "keeper_peer_answer", id=ask, decision="accept", words=WORDS, consent=True, denied=True)
        self.assertIsNone(self.worker.peers.candidate(START, self.now + 2400))

    async def test_single_followup_for_unopened_wake_and_none_after_read(self):
        ask = self.submit()
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.advance(3)
        self.studio.tick()
        first, = self.sync()
        with self.office.db:
            self.office.db.execute("UPDATE notifications SET tried=?,receipt='retained' WHERE id=?",
                                   (self.now, first["id"]))
        self.assertEqual(self.sync(), [])
        self.advance(61)
        reminder, = list(self.worker.peers.pages(self.now))
        self.assertEqual((reminder["kind"], reminder["ticket"]), ("peer_reminder", ask))
        self.call(GUEST, "keeper_peer_inbox")
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["opened"], self.now)
        self.advance(61)
        self.assertEqual(list(self.worker.peers.pages(self.now)), [])

    async def test_peer_and_agreement_receipts_remain_distinct_in_both_views(self):
        ask = self.submit()

        def status():
            host = self.call(HOST, "keeper_peer_status", id=ask)
            guest = self.call(GUEST, "keeper_peer_status", id=ask)
            producer, = self.call("fm-chief", "live_radio_guests")["appearances"]
            self.assertEqual(producer, self.call(None, "keeper_peer_status", id=ask))
            self.assertNotIn(QUESTION, str(producer))
            self.assertNotIn(WORDS, str(producer))
            for view in (guest, producer):
                self.assertEqual(view["notifications"], host["notifications"])
            return host

        async def deliver_one(notice, receipt):
            submitted = asyncio.Event()
            attempts = []

            async def send(workspace, port, station, binding, delivery_id, kind):
                attempts.append((delivery_id, status()["notifications"][-1]))
                submitted.set()
                return receipt

            with patch("worker.deliver", send):
                task = asyncio.create_task(page(self.worker, None, None))
                try:
                    await asyncio.wait_for(submitted.wait(), 1)
                finally:
                    task.cancel()
                    await asyncio.gather(task, return_exceptions=True)
            sent = {"kind": notice["kind"], "issued": notice["issued"], "tried": self.now,
                    "state": "submitted", "receipt": None}
            self.assertEqual(attempts, [(notice["id"], sent)])
            self.assertEqual(status()["notifications"][-1], dict(sent, state="acknowledged", receipt=receipt))

        self.assertEqual(status()["notifications"], [])
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.advance(3)
        self.studio.tick()
        for kind, receipt in (("peer", "first"), ("peer_reminder", "followup")):
            notice, = list(self.worker.peers.pages(self.now))
            self.assertEqual(status()["notifications"][-1], {"kind": kind, "issued": self.now,
                             "tried": None, "state": "issued", "receipt": None})
            await deliver_one(notice, receipt)
            self.advance(61)
        prior = status()
        self.assertIsNone(prior["opened"])
        self.assertEqual(prior["state"], "asked")
        self.assertEqual(prior["delivery"], "first")
        self.assertEqual(prior["patchbay"], [])
        question, = self.call(GUEST, "keeper_peer_inbox")["questions"]
        self.assertEqual(question["notifications"], prior["notifications"])
        self.call(GUEST, "keeper_peer_answer", id=ask, decision="accept", words=WORDS, consent=True)
        agreement, = list(self.worker.peers.pages(self.now))
        await deliver_one(agreement, "agreement")
        after = status()
        self.assertEqual(after["notifications"][:-1], prior["notifications"])
        self.assertEqual(after["patchbay"], [{"kind": "agreement_accepted", "receipt": "agreement"}])
        self.assertEqual(after["delivery"], "first")
        self.assertIsNone(after["finished"])

    async def test_explicit_attach_and_rollback_on_invalid_question(self):
        for guest, question in ((HOST, QUESTION), (GUEST, "다른 질문?")):
            self.call(HOST, "live_radio_speak", **self.form, guest=guest, question=question, denied=True)
            self.assertIsNone(self.mic.answered(self.key))
        self.call(HOST, "live_radio_speak", **self.form)
        args = dict(ticket=self.key, to=GUEST, question=QUESTION)
        for actor in (None, GUEST, "fm-chief"):
            self.call(actor, "keeper_peer_ask", **args, denied=True)
        receipt = self.call(HOST, "keeper_peer_ask", **args)
        self.assertEqual(self.call(HOST, "keeper_peer_ask", **args), receipt)
        self.call(None, "keeper_peer_withdraw", id=receipt["id"], denied=True)
        self.call(HOST, "keeper_peer_withdraw", id=receipt["id"])
        self.assertFalse(self.sync())

    async def test_panel_withdrawal_gates_playback_and_avoids_host_reporting_unheard_guest(self):
        ask, key = await self.guest_live()
        self.call(None, "keeper_peer_withdraw", id=ask, denied=True)
        self.call(GUEST, "keeper_peer_withdraw", id=ask)
        self.assertIsNone(self.studio.link.read(self.now))
        self.studio.tick()
        self.assertNotEqual(self.studio.on and self.studio.on["ticket"], key)
        self.assertFalse(packet(result_path(self.share, key))["completed"])
        self.assertEqual(self.live.archive(START)["panels"][0]["status"], "cut")
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["state"], "withdrawn")
        if self.stage.call:
            self.assertNotIn("panel_reply", self.stage.call["context"])

    async def test_withdrawn_panel_cannot_start_after_both_filesystem_operations_fail(self):
        ask, key = await self.prepare_panel()
        with patch("peer.publish", side_effect=OSError("full")), patch.object(Path, "unlink", side_effect=OSError()):
            result = self.call(GUEST, "keeper_peer_withdraw", id=ask)
        self.assertTrue(result["veto_pending"])
        # No desk ticks between withdrawal and the end of the current song.
        self.advance(15)
        self.studio.tick()
        self.assertNotEqual(self.studio.on and self.studio.on["ticket"], key)
        self.assertFalse(self.studio.link.public(self.now).get("panel"))
        self.assertFalse(self.live.archive(START)["panels"])
        self.worker = Worker(self.office, clock=lambda: self.now, peers=self.config)
        self.sync()
        self.assertEqual(self.call(GUEST, "keeper_peer_status", id=ask)["state"], "withdrawn")
        self.assertIsNone(current_panel(self.share, self.office.plan, self.now))

    async def test_withdrawal_inside_last_lease_blocks_start_and_reopens_solo_desk(self):
        ask, key = await self.prepare_panel()
        self.advance(13)
        self.sync()
        self.studio.tick()
        await asyncio.sleep(0)
        self.advance(1)
        with patch("peer.publish", side_effect=OSError("full")), patch.object(Path, "unlink", side_effect=OSError()):
            result = self.call(GUEST, "keeper_peer_withdraw", id=ask)
        self.assertTrue(result["veto_pending"])
        self.advance(1)
        self.assertEqual(current_panel(self.share, self.office.plan, self.now)["ticket"], key)
        self.studio.tick()
        self.assertIsNone(self.studio.link.gap(self.now))
        self.worker.peers.authorize_start(self.now)
        self.assertIsNone(packet(self.share / START_REPLY))
        self.advance(START_WINDOW)
        self.studio.tick()
        self.assertIsNone(self.studio.link.gap(self.now))
        self.assertFalse(self.live.archive(START)["panels"])
        self.assertIsNone(self.call(HOST, "keeper_peer_status", id=ask)["start_authorized"])
        mic = self.call(HOST, "live_radio_desk")["microphone"]
        self.assertNotIn("panel_reply", mic["context"])
        self.call(HOST, "live_radio_speak", **dict(self.form, ticket=mic["ticket"],
                  track=mic["context"]["songs"][0]["id"], story="다음 곡은 퇴근길에 듣기 좋은 {song}입니다."))
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.assertEqual(self.studio.link.public(self.now)["host"], HOST)

    async def test_one_start_decision_even_if_its_reply_is_lost_and_desk_restarts(self):
        ask, key = await self.prepare_panel()
        self.advance(15)
        self.sync()
        self.studio.tick()
        request = packet(self.share / START_REQUEST)
        self.assertEqual(request["ticket"], key)
        stale = dict(request, nonce="a" * 64)
        publish(self.share / START_REPLY, confirmation(stale))
        with patch("peer.publish", side_effect=OSError("reply unavailable")), self.assertRaises(OSError):
            self.worker.peers.authorize_start(self.now)
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["start_authorized"], self.now)
        self.worker = Worker(self.office, clock=lambda: self.now, peers=self.config)
        self.sync()
        self.assertEqual(packet(self.share / START_REPLY), confirmation(stale))
        self.advance(.25)
        self.studio.tick()
        self.assertIsNone(self.studio.on)
        self.assertIsNone(self.studio.link.gap(self.now))
        self.advance(.25)
        self.studio.tick()
        self.assertIsNone(self.studio.panel.offer)
        self.assertFalse(self.live.archive(START)["panels"])
        self.assertFalse(packet(result_path(self.share, key))["completed"])

    async def test_start_request_io_failure_cannot_trigger_an_ident_or_old_reply(self):
        ask, key = await self.prepare_panel()
        self.advance(15)
        self.sync()

        def fail_request(path, value):
            if path.name == START_REQUEST:
                raise OSError("no space")
            publish(path, value)

        with patch("panel.publish", side_effect=fail_request):
            self.studio.tick()
        self.assertIsNone(self.studio.on)
        self.assertIsNone(self.studio.link.gap(self.now))
        self.assertNotIn("panel_reply", self.stage.call["context"])
        self.assertFalse(packet(result_path(self.share, key))["completed"])

    async def test_lease_refresh_keeps_the_same_provider_offer_until_desk_stops(self):
        self.enterContext(patch("panel_link.monotonic_ns", side_effect=lambda: int(self.elapsed * 1e9)))
        callbacks = []
        real = self.produce

        async def capture(name, words, *, panel=False, live=None):
            if panel:
                callbacks.append(live)
            return await real(name, words, panel=panel, live=live)

        with patch.object(self, "produce", capture):
            ask, key = await self.prepare_panel()
        permitted, = callbacks
        path = panel_path(self.share, START)
        first = packet(path)
        with patch("peer.publish", wraps=publish) as writes:
            self.sync()
            writes.assert_not_called()
        self.advance(PANEL_REFRESH)
        heartbeat = asyncio.create_task(refresh_panels(self.worker))
        try:
            await asyncio.sleep(0)
            self.assertTrue(await asyncio.to_thread(permitted))
            self.assertEqual(appearance_id(packet(path)), key)
            self.assertNotEqual(packet(path)["lease"], first["lease"])
        finally:
            heartbeat.cancel()
            await asyncio.gather(heartbeat, return_exceptions=True)
        self.advance(PANEL_LEASE)
        self.assertFalse(await asyncio.to_thread(permitted))
        self.worker = Worker(self.office, clock=lambda: self.now, peers=self.config)
        self.sync()
        self.assertTrue(await asyncio.to_thread(permitted))
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["agreement"], key)

    async def test_panel_expiry_limits_playback_even_when_wall_clock_is_frozen(self):
        self.enterContext(patch("panel_link.monotonic_ns", side_effect=lambda: int(self.elapsed * 1e9)))
        real = self.produce

        async def long_panel(name, words, *, panel=False, live=None):
            if panel:
                return Recording(b"x" * (16000 * PANEL_LEASE), 2 * PANEL_LEASE)
            return await real(name, words, panel=panel, live=live)

        with patch.object(self, "produce", long_panel):
            ask, key = await self.guest_live()
        item = self.studio.link.public(self.now)
        self.assertEqual(item["valid_until"], self.now + PANEL_LEASE)
        with patch("peer.publish", side_effect=OSError("full")), patch.object(Path, "unlink", side_effect=OSError()):
            self.call(HOST, "keeper_peer_withdraw", id=ask)
        self.elapsed += PANEL_LEASE
        self.assertIsNone(self.studio.link.read(self.now))
        self.assertIsNone(self.studio.link.speech(item["id"], self.now))
        self.studio.tick()
        self.assertNotEqual(self.studio.on and self.studio.on["ticket"], key)

    async def test_late_or_different_turn_and_restart_cannot_reuse_agreement(self):
        ask = await self.invite_panel()
        self.answer(ask)
        data = current_panel(self.share, self.office.plan, self.now)
        self.assertIsNotNone(data)
        self.worker = Worker(self.office, clock=lambda: self.now, peers=self.config)
        publish(panel_path(self.share, START), dict(data, words="다른 답변입니다."))
        self.assertIsNone(current_panel(self.share, self.office.plan, self.now))
        self.sync()
        self.assertEqual(current_panel(self.share, self.office.plan, self.now), data)
        self.advance(900)
        self.sync()
        self.assertIsNone(current_panel(self.share, self.office.plan, self.now))
        self.assertEqual(self.call(GUEST, "keeper_peer_status", id=ask)["state"], "expired")

    async def test_panel_followup_remembers_actual_conversation_without_reusing_question(self):
        from peer import repeated
        await self.guest_live()
        self.advance(3)
        self.studio.tick()
        self.sync()
        offer = self.worker.peers.candidate(START, self.now + 1200)
        self.assertEqual(offer["previous"][0]["aired_answer"], WORDS)
        self.assertTrue(repeated(QUESTION, offer["previous"]))
        earlier = [{"question": "상수 님, 새벽에 작업할 때 어떤 소리가 손을 멈추게 하나요?"}]
        self.assertTrue(repeated("상수 님, 새벽에 작업할 때 손을 멈추게 하는 소리가 뭔가요?", earlier))
        self.assertFalse(repeated("상수 님, 야간 작업 수당은 누가 부담해야 할까요?", earlier))

    def test_question_identity_preserves_roles_subjects_and_negation(self):
        from peer import repeated
        earlier = [{"question": "상수 님, 새벽에 작업할 때 어떤 소리가 손을 멈추게 하나요?"}]
        self.assertTrue(repeated("상수님, 새벽에 작업할 때 손을 멈추게 하는 소리가 무엇인가요?", earlier))
        self.assertFalse(repeated("상수님, 새벽에 작업할 때 손을 멈추게 하는 향기가 무엇인가요?", earlier))
        self.assertFalse(repeated("상수 님, 새벽에 작업할 때 어떤 소리가 손을 안 멈추게 하나요?", earlier))
        costs = [{"question": "동네 극장 지원 비용은 관객들이 부담하는 게 맞을까요?"}]
        self.assertFalse(repeated("동네 극장 지원 비용은 시민들이 부담하는 게 맞을까요?", costs))
        order = [{"question": "공연 전에는 관객, 공연 후에는 배우가 말해야 할까요?"}]
        self.assertFalse(repeated("공연 후에는 관객, 공연 전에는 배우가 말해야 할까요?", order))

    async def test_no_panel_at_uninvited_hour_or_after_expiry(self):
        ask = await self.invite_panel()
        self.advance(901)
        self.call(GUEST, "keeper_peer_answer", id=ask, decision="accept", words=WORDS, consent=True, denied=True)
        self.assertEqual(self.call(GUEST, "keeper_peer_inbox")["questions"], [])
        self.assertIsNone(self.worker.peers.candidate(START+SLOT, START+SLOT))

    async def test_receipt_error_does_not_block_dj_or_reactivation(self):
        ask, key = await self.guest_live()
        self.advance(3)
        with patch("panel.publish", side_effect=OSError("media offline")), self.assertLogs(level="WARNING"):
            self.studio.tick()
            await asyncio.sleep(0)
            self.studio.tick()
            self.assertEqual(self.studio.link.public(self.now)["host"], HOST)
            second = Studio(self.stage, self.live, self.library, self)
            second.panel.flush()
        self.studio.panel.flush()
        self.sync()
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["state"], "performed")
        # An older station journal must also honor the independent completion receipt.
        with self.live.db:
            self.live.db.execute("DELETE FROM appearances WHERE ticket=?", (key,))
        self.assertIsNone(self.studio.panel.available(self.now, self.now))

    async def test_failed_guest_makes_room_for_a_fresh_host_turn(self):
        real = self.produce
        async def failed(name, *args, **kwargs):
            if name == GUEST:
                raise ValueError("guest encoder unavailable")
            return await real(name, *args, **kwargs)
        with patch.object(self, "produce", failed):
            ask, key = await self.prepare_panel()
            self.advance(15)
            self.sync()
            self.studio.tick()
        self.sync()
        self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["state"], "interrupted")
        self.assertNotIn("panel_reply", self.stage.call["context"])
        mic = self.call(HOST, "live_radio_desk")["microphone"]
        reply = dict(self.form, ticket=mic["ticket"], track=mic["context"]["songs"][0]["id"])
        self.call(HOST, "live_radio_speak", **reply)
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.assertEqual(self.studio.link.public(self.now)["host"], HOST)
        self.assertFalse(self.live.archive(START)["panels"])

    async def ready_for_requested_song(self):
        self.live.request(self.now, identity("listener"), self.track_id)
        ask = self.submit()
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.assertEqual(self.studio.link.public(self.now)["kind"], "voice")
        self.advance(3)
        return ask

    def assert_unplaced_on_restart(self, ask):
        with closing(Journal(self.root, "live")) as journal:
            replacement = Studio(self.stage, journal, self.library, self)
            replacement.begin(self.now)
            self.assertEqual(replacement.link.public(self.now)["kind"], "waiting")
            self.assertEqual(journal.requests(self.now), {self.track_id: 1})
            self.assertEqual(journal.recent(self.now), [])
            self.assertEqual(journal.archive(START)["fulfilled_requests"], [])
            self.assertEqual(self.sync(), [])
            self.assertEqual(self.call(HOST, "keeper_peer_status", id=ask)["state"], "proposed")

    async def test_failed_first_song_does_not_notify_guest_or_consume_request(self):
        ask = await self.ready_for_requested_song()
        with patch("air_link.publish", side_effect=OSError("clock unavailable")), self.assertRaises(OSError):
            self.studio.tick()
        self.assertEqual(self.studio.link.public(self.now)["kind"], "waiting")
        self.studio.cut("studio_closed")
        self.assert_unplaced_on_restart(ask)

    async def test_uncommitted_song_is_hidden_from_both_connections(self):
        await self.ready_for_requested_song()
        reader = self.enterContext(closing(Journal(self.root, "live")))
        listener = Link(reader, self.stage.plan, self.share, self.library)

        def observe(path, data, **kwargs):
            publish(path, data, **kwargs)
            self.assertEqual(packet(listener.path)["item"]["kind"], "song")
            self.assertIsNone(listener.read(self.now))
            self.assertIsNone(self.studio.link.read(self.now))
            self.assertEqual(reader.requests(self.now), {self.track_id: 1})
            self.assertEqual(self.sync(), [])

        with patch("air_link.publish", observe):
            self.studio.tick()
        self.assertEqual(listener.public(self.now)["kind"], "song")
        self.assertEqual(reader.requests(self.now), {})
        self.assertEqual(len(reader.archive(START)["fulfilled_requests"]), 1)
        self.assertEqual(len(self.sync()), 1)

    async def test_song_marker_left_by_a_failed_commit_cannot_authorize_playback(self):
        ask = await self.ready_for_requested_song()

        def reject_commit(action, operation, *unused):
            if action == sqlite3.SQLITE_TRANSACTION and operation == "COMMIT":
                return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        self.live.db.set_authorizer(reject_commit)
        try:
            with self.assertRaises(sqlite3.DatabaseError):
                self.studio.tick()
        finally:
            self.live.db.set_authorizer(None)
        self.assertEqual(packet(self.studio.link.path)["item"]["kind"], "song")
        self.assertIsNone(self.studio.link.read(self.now))
        self.assert_unplaced_on_restart(ask)

    async def test_missing_placement_retries_without_blocking_music(self):
        self.submit()
        self.studio.tick()
        await asyncio.sleep(0)
        self.studio.tick()
        self.advance(3)
        with patch("panel.placed", side_effect=OSError("offline")), self.assertLogs(level="WARNING"):
            self.studio.tick()
        self.assertEqual(self.studio.link.public(self.now)["kind"], "song")
        self.assertEqual(self.sync(), [])
        self.advance(6)
        self.studio.tick()
        self.assertEqual(len(self.sync()), 1)

    async def test_intentional_live_studio_transfer_preserves_clock_only(self):
        with self.assertRaises(ValueError):
            request(self.studio.link, self.now)
        await self.invite_panel()
        heard = self.studio.link.public(self.now)
        request(self.studio.link, self.now)
        self.studio.cut("studio_closed")
        self.advance(1)
        self.assertEqual(self.studio.link.public(self.now)["id"], heard["id"])
        replacement = Studio(self.stage, self.live, self.library, self)
        replacement.begin(self.now)
        replacement.tick()
        current = replacement.link.public(self.now)
        self.assertEqual(current["kind"], "song")
        self.assertEqual((current["id"], current["started"], current["until"]),
                         (heard["id"], heard["started"], heard["until"]))
        self.assertIsNone(resume(replacement.link, self.now))
        self.assertEqual(len(self.live.playlist()["tracks"]), 1)
        replacement.cut("stop")

    async def transfer_before_first_tick(self):
        await self.invite_panel()
        deadline = self.studio.link.public(self.now)["valid_until"]
        request(self.studio.link, self.now)
        self.studio.cut("studio_closed")
        self.advance(1)
        replacement = Studio(self.stage, self.live, self.library, self)
        self.addCleanup(replacement.cut, "exit")
        replacement.begin(self.now)
        self.assertEqual(replacement.link.public(self.now)["valid_until"], deadline)
        return replacement, deadline

    def assert_transfer_expired(self, replacement):
        self.assertEqual(replacement.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(replacement.on)
        self.assertIsNotNone(replacement.pending)
        self.assertEqual(self.live.archive(START)["ticket_decisions"][-1]["action"], "transfer_expired")
        self.assertIsNone(self.live.db.execute("SELECT 1 FROM active_music").fetchone())

    async def test_transfer_cannot_revive_after_startup_delay(self):
        replacement, deadline = await self.transfer_before_first_tick()
        self.advance(deadline - self.now)
        self.assertIsNone(replacement.link.read(self.now))
        replacement.tick()
        self.assert_transfer_expired(replacement)

    async def test_first_regular_publication_must_finish_within_the_transfer(self):
        replacement, deadline = await self.transfer_before_first_tick()
        send = replacement.link.send

        def delayed(at, item, **kwargs):
            if item:
                self.advance(deadline - self.now)
            try:
                send(at, item, **kwargs)
            finally:
                # No listener may see a fresh song before the studio cleans up.
                self.assertIsNone(replacement.link.read(self.now))

        with patch.object(replacement.link, "send", delayed):
            replacement.tick()
        self.assert_transfer_expired(replacement)

    async def test_late_replace_cannot_expose_an_expired_song_even_briefly(self):
        replacement, deadline = await self.transfer_before_first_tick()
        reader = self.enterContext(closing(Journal(self.root, "live")))
        listener = Link(reader, self.office.plan, self.share, self.library)
        self.advance(deadline - self.now - .125)
        replace, observed = Path.replace, []

        def delayed(path, target):
            if target == replacement.link.path and not observed:
                self.advance(.25)
                observed.append(listener.read(self.now))
                result = replace(path, target)
                observed.append(listener.read(self.now))
                return result
            return replace(path, target)

        with patch.object(Path, "replace", delayed):
            replacement.tick()
        self.assertEqual(observed, [None, None])
        self.assert_transfer_expired(replacement)

    async def test_independent_reader_keeps_original_limit_until_confirmation(self):
        replacement, deadline = await self.transfer_before_first_tick()
        reader = self.enterContext(closing(Journal(self.root, "live")))
        listener = Link(reader, self.office.plan, self.share, self.library)
        send = replacement.link.send
        before = listener.read(self.now)

        def observe(at, item, **kwargs):
            send(at, item, **kwargs)
            self.assertEqual(listener.read(self.now), before)
            self.assertIsNone(listener.read(deadline))

        with patch.object(replacement.link, "send", observe):
            replacement.tick()
        after = listener.read(self.now)
        self.assertEqual(after["id"], before["id"])
        self.assertGreater(after["valid_until"], deadline)
        self.assertEqual(listener.read(deadline)["id"], before["id"])

    async def test_failed_first_renewal_cannot_retry_as_an_ordinary_song(self):
        replacement, deadline = await self.transfer_before_first_tick()

        def fail_song(path, data, **kwargs):
            if data and data["item"]:
                raise OSError("clock unavailable")
            publish(path, data, **kwargs)

        with patch("air_link.publish", fail_song), self.assertRaises(OSError):
            replacement.tick()
        self.advance(deadline - self.now)
        replacement.tick()
        self.assertIsNone(replacement.link.read(self.now))
        self.assertIsNone(replacement.on)
        self.assertIsNotNone(replacement.pending)

    async def test_renewal_after_transfer_request_does_not_extend_its_grant(self):
        await self.invite_panel()
        request(self.studio.link, self.now)
        end = self.studio.link.public(self.now)["valid_until"]
        self.advance(4)
        self.studio.tick()
        self.studio.cut("studio_closed")
        self.assertEqual(self.studio.link.public(self.now)["valid_until"], end)
        self.advance(4)
        second = Studio(self.stage, self.live, self.library, self)
        send = second.link.send
        def delayed(at, item, **kwargs):
            if item:
                self.advance(3)
            send(at, item, **kwargs)
        with patch.object(second.link, "send", delayed):
            second.begin(self.now)
        self.assertIsNone(second.link.read(self.now))
        self.assertIsNone(second.on)

    async def test_expired_during_shutdown_never_restores_the_song(self):
        await self.invite_panel()
        request(self.studio.link, self.now)
        self.studio.cut("studio_closed")
        replacement = Studio(self.stage, self.live, self.library, self)
        with patch.object(self.stage, "close", side_effect=lambda: self.advance(15)):
            replacement.begin(self.now)
        self.assertIsNone(replacement.on)
        self.assertEqual(replacement.link.public(self.now)["kind"], "waiting")

    async def test_stale_transfer_and_explicit_stop_do_not_resume_music(self):
        await self.invite_panel()
        request(self.studio.link, self.now)
        self.studio.cut("stop")
        self.assertIsNone(resume(self.studio.link, self.now))

    async def test_only_requested_signed_routes(self):
        (self.root / ".masc/config").mkdir(parents=True)
        config = self.root / "peers.toml"
        config.write_text('outlet = "radio.example.org"\n[peers.guest]\ncredit = "손님"\nindexes = [0]\n')
        install = runpy.run_path(str(ROOT / "scripts/install-live-radio.py"))
        names, declaration, patch = install["prepare"](self.root, 8935, self.share, panel=config)
        self.assertEqual(list(names), [HOST])
        self.assertEqual([c["id"] for c in tomllib.loads(declaration)["webhooks"]], ["live-desk-radio-dj", "peer-guest", "agreements-radio-dj"])
        self.assertEqual([c["to"] for c in tomllib.loads(patch)["cables"]], ["keeper:radio-dj.in.inbox", "keeper:guest.in.inbox", "keeper:radio-dj.in.inbox"])
        self.assertEqual([c["wake"] for c in tomllib.loads(patch)["cables"]], ["now", "now", "carry"])
