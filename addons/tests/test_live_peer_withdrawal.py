"""Offline recovery of consent changes and late playout receipts."""

from contextlib import closing
from pathlib import Path
import sqlite3
import unittest
from unittest.mock import patch

from addons.tests.test_live_peers import GUEST, HOST, QUESTION, START, WORDS, Harness, Stage, Worker
from exchange import packet, publish
from panel_link import appearance_id, current_panel, leased, panel_path, placed, result_path


class WithdrawalTests(Harness, unittest.TestCase):
    def setUp(self):
        super().setUp()
        self.config = ("radio.example.org", {GUEST: {"credit": "손님", "indexes": [0]}})
        self.peers = Worker(self.office, clock=lambda: self.now, peers=self.config).peers
        self.stage = Stage(self.share, self.office.plan, "live", clock=lambda: self.now)
        call = self.open()
        form = {"kind": "play", "track": self.track.video, "story": QUESTION + " {song} 들어봐요.",
                "listen_for": "기타 리프가 끝나는 순간을 들어보세요.", "consent": True}
        self.mic.answer(HOST, call["ticket"], form, self.now)
        with self.office.writing():
            self.ask = self.peers.propose(HOST, call["ticket"], GUEST, QUESTION, self.now)
        self.advance(3)
        placed(self.share, self.stage.response(call), self.now)
        self.sync()
        self.advance(1)
        self.key = self.peers.answer(GUEST, self.ask, "accept", self.now, words=WORDS, consent=True)["agreement"]
        self.path = panel_path(self.share, START)
        self.result = result_path(self.share, self.key)
        self.veto = self.result.with_suffix(".veto")
        self.sync()
        self.grant = current_panel(self.share, self.office.plan, self.now)
        self.assertEqual(self.grant["ticket"], self.key)

    def sync(self):
        list(self.peers.pages(self.now))

    def status(self):
        return self.peers.status(None, self.ask)

    def test_veto_failure_durably_withdraws_before_io_and_retries_after_restart(self):
        def unavailable(path, body):
            self.assertEqual(path, self.veto)
            with closing(sqlite3.connect(self.root / "office.sqlite")) as reader:
                row = reader.execute("""SELECT state FROM peer_asks JOIN peer_vetoes ON id=ask
                                      WHERE id=?""", (self.ask,)).fetchone()
                self.assertEqual(row, ("withdrawn",))
            raise OSError("full")

        with patch("peer.publish", side_effect=unavailable):
            self.peers.withdraw(GUEST, self.ask, self.now)
            self.assertFalse(self.path.exists())
            self.assertEqual(self.status()["state"], "withdrawn")
            self.assertTrue(self.status()["veto_pending"])
            self.sync()
            self.peers.withdraw(HOST, self.ask, self.now)
        self.peers = Worker(self.office, clock=lambda: self.now, peers=self.config).peers
        self.sync()
        self.assertEqual(packet(self.veto), {"actor": GUEST})
        self.assertFalse(self.status()["veto_pending"])
        self.assertEqual([e["event"] for e in self.status()["history"]].count("withdrawn"), 1)
        publish(self.path, leased(self.grant, self.now))
        self.assertIsNone(current_panel(self.share, self.office.plan, self.now))

    def test_failed_unlink_and_veto_are_retried_without_erasing_a_newer_grant(self):
        grant = packet(self.path)
        with patch("peer.publish", side_effect=OSError("full")), patch.object(Path, "unlink", side_effect=OSError()):
            self.peers.withdraw(HOST, self.ask, self.now)
            self.assertTrue(self.status()["veto_pending"])
            self.assertEqual(packet(self.path), grant)
        replacement = dict(self.grant, words="새로 합의한 문장입니다.")
        replacement["ticket"] = appearance_id(replacement)
        publish(self.path, leased(replacement, self.now))
        self.sync()
        self.assertEqual(current_panel(self.share, self.office.plan, self.now), replacement)
        self.assertEqual(packet(self.veto), {"actor": HOST})
        self.assertFalse(self.status()["veto_pending"])

    def test_legacy_or_unbound_freshness_cannot_authorize_an_appearance(self):
        lease = packet(self.path)["lease"]
        for body in (self.grant, dict(self.grant, lease=dict(lease, ticket="a" * 64)),
                     dict(self.grant, lease=dict(lease, issued=self.now + 1)),
                     dict(self.grant, lease=dict(lease, mono=10**400))):
            publish(self.path, body)
            self.assertIsNone(current_panel(self.share, self.office.plan, self.now))
        self.sync()
        self.assertEqual(current_panel(self.share, self.office.plan, self.now), self.grant)

    def test_restoring_peer_configuration_does_not_restore_retired_agreement(self):
        with patch("peer.publish", side_effect=OSError("full")):
            Worker(self.office, clock=lambda: self.now, peers=("other.example.org", self.config[1]))
            self.assertEqual(self.status()["state"], "cancelled")
            self.assertFalse(self.path.exists())
        self.sync()
        self.assertEqual(packet(self.veto), {"actor": "station"})
        self.assertFalse(self.path.exists())

    def test_replaced_host_booking_cannot_authorize_the_old_guest(self):
        self.office.revoke(HOST, self.invite, self.now)
        replacement = self.office.invite(None, HOST, [0], START, "again", self.now)["ticket"]
        self.office.respond(HOST, replacement, "accept", "다시 진행합니다.", self.now)
        with patch("peer.publish", side_effect=OSError("full")):
            self.sync()
        self.assertEqual(self.status()["state"], "cancelled")
        self.assertFalse(self.path.exists())
        self.sync()
        self.assertEqual(packet(self.veto), {"actor": "station"})

    def test_performed_grant_cannot_be_republished_after_receipt_disappears(self):
        publish(self.result, {"ticket": self.key, "started": self.now, "ended": self.now + 1, "completed": True})
        self.advance(1)
        self.sync()
        self.result.unlink()
        self.advance(-1)
        self.sync()
        self.assertEqual(self.status()["state"], "performed")
        self.assertFalse(self.path.exists())
        self.assertEqual(packet(self.veto), {"actor": "station"})

    def test_rollback_before_acceptance_retires_grant_even_if_veto_write_fails(self):
        self.advance(-1)
        with patch("peer.publish", side_effect=OSError("full")):
            self.sync()
            self.assertFalse(self.path.exists())
        self.advance(1)
        self.sync()
        self.assertEqual(self.status()["state"], "cancelled")
        self.assertEqual(packet(self.veto), {"actor": "station"})
        self.assertFalse(self.path.exists())

    def test_late_interruption_is_evidence_for_withdrawal_only_once(self):
        started = self.now
        self.advance(1)
        self.peers.withdraw(GUEST, self.ask, self.now)
        self.sync()
        publish(self.result, {"ticket": self.key, "started": started, "ended": self.now, "completed": False})
        self.advance(7200)
        self.sync()
        self.assertEqual(self.status()["finished"], started + 1)
        self.sync()
        info = self.status()
        self.assertEqual((info["state"], info["finished"]), ("withdrawn", started + 1))
        self.assertEqual([e["event"] for e in info["history"]][3:], ["withdrawn", "interrupted"])
        self.assertEqual(info["history"][-1]["evidence"], self.key)
        self.assertNotIn(WORDS, str(info))
        self.assertFalse(self.path.exists())

    def test_malformed_receipt_cannot_block_revocation_or_claim_performance(self):
        publish(self.result, {"ticket": self.key, "started": self.now, "ended": self.now, "completed": True})
        self.peers.withdraw(HOST, self.ask, self.now)
        self.sync()
        info = self.status()
        self.assertEqual((info["state"], info["finished"]), ("withdrawn", None))
        self.assertIsNone(current_panel(self.share, self.office.plan, self.now))

    def test_untrusted_veto_never_becomes_a_status_field(self):
        publish(self.veto, {"actor": WORDS})
        self.sync()
        self.assertNotIn(WORDS, str(self.status()))
        self.assertIsNone(current_panel(self.share, self.office.plan, self.now))
        with self.assertRaises(ValueError):
            self.peers.status("fm-chief", self.ask)
