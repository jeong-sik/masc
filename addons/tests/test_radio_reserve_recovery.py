"""An explicit operator handoff after the curator's Patchbay delivery."""
import json
from unittest.mock import patch

from test_radio_reserve_desk import DeskStation
from models import PlaybackMode, RequestStatus
from worker import deliver_signal


class RequestRecovery(DeskStation):
    async def operator(self, tool, *, refused=False, **args):
        reply = await self.worker.call("lane_operator", {"tool": tool, "arguments": args})
        data = reply["structuredContent"]
        self.assertEqual(data["status"], "failed_before_effect" if refused else "confirmed", data)
        return data["result"]

    async def request(self):
        result = await self.operator("radio_status", channel="main")
        reserve = result["channel"].get("music_reserve", {})
        return reserve.get("curation", {}).get("retained_request")

    async def reissue(self, delivery, *, refused=False, channel="main", **extra):
        return await self.operator("radio_configure", action="redispatch_reserve", refused=refused,
                                   channel_id=channel, delivery_id=delivery, **extra)

    async def test_same_edition_one_new_delivery_no_extra_wake_or_booked_music(self):
        args = await self.ask()
        first, = self.signals()
        prior = first["id"]
        ref = await self.request()
        self.assertEqual(ref["delivery_id"], prior)
        self.assertEqual(ref["retained_at"], first["delivered_at"])
        for caller in ("host-a", "curator"):
            self.assertNotIn("retained_request", (await self.reserve_status(caller))["curation"])
            await self.call(caller, "radio_configure", action="redispatch_reserve", channel_id="main",
                            delivery_id=prior, rejected=True)
        self.assertIsNone(await self.reserve_status("guest-c"))
        await self.reissue(prior, refused=True, channel="cinema")
        await self.reissue(prior, refused=True, host="host-a")
        self.assertEqual(self.signals(), [first])
        result = await self.reissue(prior)
        self.assertEqual(result["edition"], args["edition"])
        self.assertTrue(result["queued"])
        self.assertIsNone(await self.request())
        await self.reissue(prior, refused=True)
        await self.reissue(result["delivery_id"], refused=True)
        await self.restart()
        await self.prepare()
        original, retry = self.signals()
        self.assertEqual(original, first)
        self.assertEqual(retry["id"], result["delivery_id"])
        self.assertNotEqual(retry["id"], prior)
        payload = json.loads(retry["payload_json"])
        self.assertEqual(payload.pop("replaces"), prior)
        self.assertEqual(payload, json.loads(first["payload_json"]))
        await self.deliver(retry, "desk-curator", "reserve_needed")
        await self.reissue(prior, refused=True)
        self.assertEqual((await self.request())["delivery_id"], retry["id"])
        self.assertIsNone(self.store.next_queued())
        await self.call("curator", "radio_newsroom", **args)
        self.assertIsNone(await self.request())
        await self.reissue(retry["id"], refused=True)
        await self.prepare()
        _, _, mic = self.signals()
        await self.deliver(mic, "mic-host-a", "reserve_offer")
        self.assertIsNone(self.store.next_queued())

    async def test_pending_and_obsolete_requests_cannot_be_reissued(self):
        await self.air.tick()
        await self.prepare()
        first, = self.signals()
        prior = first["id"]
        self.assertIsNone(await self.request())
        await self.reissue(prior, refused=True)
        await self.deliver(first, "desk-curator", "reserve_needed")
        self.configure(curator="editor")
        self.air.wired_outputs.add("desk-editor")
        self.assertIsNone(await self.request())
        await self.reissue(prior, refused=True)
        self.configure(curator="curator")
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.now)
        await self.reissue(prior, refused=True)
        self.store.set_mode(PlaybackMode.LIVE, now=self.now)
        self.now += 86400
        await self.air.tick()
        await self.reissue(prior, refused=True)
        self.assertEqual(len(self.signals()), 1)

    async def test_offer_arriving_before_dispatch_supersedes_reissue(self):
        args = await self.ask()
        old = self.signals()[0]["id"]
        await self.reissue(old)
        retry = self.signals()[-1]
        await self.call("curator", "radio_newsroom", **args)
        with patch("worker.deliver") as send:
            await deliver_signal(self.air, self.home, 0, "radio", retry)
            send.assert_not_awaited()
        self.assertFalse(self.store.signal_pending(retry["id"]))
        await self.reissue(self.signals()[-1]["id"], refused=True)
        self.assertIsNone(self.store.next_queued())

    async def test_transport_retry_keeps_its_identity_without_another_operator_request(self):
        await self.ask()
        old = self.signals()[0]["id"]
        await self.reissue(old)
        fresh = self.signals()[-1]
        with patch("worker.deliver", return_value=(None, False)) as send:
            await deliver_signal(self.air, self.home, 0, "radio", fresh)
            send.assert_awaited_once()
        self.assertIsNone(await self.request())
        await self.reissue(old, refused=True)
        await self.prepare()
        pending = self.signals()[-1]
        self.assertEqual(pending["id"], fresh["id"])
        self.assertTrue(self.store.signal_pending(fresh["id"]))
        self.now = pending["next_attempt_at"]
        await self.deliver(pending, "desk-curator", "reserve_needed")
        self.assertEqual((await self.request())["delivery_id"], fresh["id"])

    async def test_listener_pause_resumes_only_the_current_reissue_after_restart(self):
        await self.ask()
        original = self.signals()[0]["id"]
        replacement = await self.reissue(original)
        msg = self.store.add_listener_request(listener_name="listener", query_text="신청", now=self.now)
        paused = self.signals()[-1]
        with patch("worker.deliver") as send:
            await deliver_signal(self.air, self.home, 0, "radio", paused)
            send.assert_not_awaited()
        self.assertFalse(self.store.signal_pending(paused["id"]))
        self.store.update_listener_request(msg["id"], status=RequestStatus.DISMISSED, now=self.now)
        await self.restart()
        await self.prepare()
        prior, resumed = self.signals()
        self.assertEqual(prior["id"], original)
        self.assertEqual(resumed["id"], replacement["delivery_id"])
        self.assertTrue(self.store.signal_pending(resumed["id"]))
        await self.deliver(resumed, "desk-curator", "reserve_needed")
        await self.reissue(original, refused=True)
        self.assertEqual((await self.request())["delivery_id"], resumed["id"])

    async def test_reinstated_curator_reads_the_restored_request_for_their_edition(self):
        await self.air.tick()
        await self.prepare()
        first, = self.signals()
        self.air.wired_outputs.add("desk-editor")
        self.configure(curator="editor")
        await self.prepare()
        self.assertFalse(self.store.signal_pending(first["id"]))
        self.configure(curator="curator")
        await self.prepare()
        restored, displaced = self.signals()
        self.assertEqual(first["id"], restored["id"])
        self.assertFalse(self.store.signal_pending(displaced["id"]))
        await self.deliver(restored, "desk-curator", "reserve_needed")
        self.assertEqual((await self.request())["delivery_id"], first["id"])
        await self.reissue(displaced["id"], refused=True)
        await self.reissue(first["id"])
        self.assertEqual(self.signals()[-1]["binding"], "desk-curator")

    async def test_waiting_listener_holds_the_floor_even_after_a_receipt(self):
        await self.ask()
        self.store.add_listener_request(listener_name="listener", query_text="신청", now=self.now)
        self.assertIsNone(await self.request())
        await self.reissue(self.signals()[0]["id"], refused=True)
        self.assertEqual(self.store.count_pending_requests("main"), 1)
        self.assertEqual(len(self.signals()), 1)

    async def displaced_reissue(self, outcome):
        await self.ask()
        prior = self.signals()[0]["id"]
        current = (await self.reissue(prior))["delivery_id"]
        self.air.wired_outputs.add("desk-editor")

        async def switch_desk(*args, **kwargs):
            self.configure(curator="editor")
            await self.prepare()
            return outcome

        with patch("worker.deliver", side_effect=switch_desk) as send:
            await deliver_signal(self.air, self.home, 0, "radio", self.signals()[-1])
            send.assert_awaited_once()
        self.assertIsNone(await self.request())
        self.configure(curator="curator")
        await self.restart()
        await self.prepare()
        await self.reissue(prior, refused=True)
        _, restored, _ = self.signals()
        self.assertEqual(restored["id"], current)
        return restored

    async def test_late_receipt_stays_with_the_reinstated_curator(self):
        row = await self.displaced_reissue(("accepted-original", False))
        self.assertEqual(row["receipt_id"], "accepted-original")
        self.assertFalse(self.store.signal_pending(row["id"]))
        self.assertEqual((await self.request())["delivery_id"], row["id"])

    async def test_late_terminal_refusal_does_not_reopen_a_reissue(self):
        row = await self.displaced_reissue((None, True))
        self.assertEqual(row["terminal_error"], "rejected_or_unconfigured")
        self.assertFalse(self.store.signal_pending(row["id"]))
        self.assertIsNone(await self.request())

    async def test_displaced_timeout_resumes_the_same_reissue(self):
        row = await self.displaced_reissue((None, False))
        self.assertTrue(self.store.signal_pending(row["id"]))
        self.assertIsNone(await self.request())
        await self.deliver(row, "desk-curator", "reserve_needed")
        self.assertEqual((await self.request())["delivery_id"], row["id"])
