"""No programme can play from the schedule and no host is assigned by a wake."""

from dataclasses import replace
from datetime import datetime
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "addons/radio-live"))
from booking import CALENDAR, DIRECTOR, EDITOR, Office, connect
from exchange import APPROVAL, BOOKINGS, assignment, current_call, packet, publish, roster
from radio_plan import COUNT, KST, Plan, SLOT, identity, number, slot

START = int(datetime(2026, 12, 13, tzinfo=KST).timestamp())
GUESTS = {"radio-dj": "디제이", "outside": "객원"}


class BookingTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.folder = self.root / "console"
        self.db = connect(self.root / "work.db")
        self.addCleanup(self.db.close)
        self.office = Office(self.db, self.folder, GUESTS)
        self.plan = self.office.plan

    def offer(self, host="radio-dj", indexes=None):
        result = self.office.invite(CALENDAR, host, indexes if indexes is not None else list(range(COUNT)),
                                    START, "offer-" + host, START)
        return result["ticket"]

    def test_day_rolls_at_seoul_midnight_and_has_no_programmed_tracks(self):
        self.assertEqual(number(START), 0)
        self.assertEqual(number(START + 11 * SLOT), 11)
        for at in (START - .001, START, START + 17, START + 86400 * 7 - 3):
            day = self.office.grid(at)["rows"]
            self.assertEqual(day[0]["start"], slot(at))
            self.assertEqual(day[-1]["end"] - day[0]["start"], 86400)
            self.assertEqual([r["end"] for r in day[:-1]], [r["start"] for r in day[1:]])
            self.assertEqual({r["index"] for r in day}, set(range(COUNT)))
            self.assertTrue(all(r["host"] is None for r in day))
            self.assertFalse(any("track" in r or "script" in r for r in day))

    def test_malformed_plan_cannot_displace_a_complete_day(self):
        source = ROOT / "addons/radio-live/formats.toml"
        for change in (source.read_text().replace("Asia/Seoul", "UTC"),
                       source.read_text().rsplit("[[shows]]", 1)[0],
                       source.read_text() + '\ntracks = ["same"]\n'):
            target = self.root / "bad.toml"
            target.write_text(change)
            with self.assertRaises(ValueError):
                Plan.load(target)

    def test_only_the_invited_guest_can_confirm_and_cannot_be_doubled(self):
        ticket = self.offer()
        self.assertEqual(self.office.pending("radio-dj")[0]["status"], "invited")
        self.assertFalse(roster(self.folder, self.plan))
        for other in (None, DIRECTOR, "outside"):
            with self.assertRaises(ValueError):
                self.office.respond(other, ticket, "accept", "impersonation", START + 1)
        overlap = self.offer("outside", [1, 2])
        self.office.respond("radio-dj", ticket, "accept", "yes", START + 2)
        self.assertEqual(self.office.respond("radio-dj", ticket, "accept", "yes", START + 3)["answered"], START + 2)
        self.assertEqual(self.offer(), ticket)
        with self.assertRaises(ValueError):
            self.office.respond("outside", overlap, "accept", "yes", START + 4)
        self.assertTrue(all(r["host"] == "radio-dj" for r in self.office.grid(START)["rows"]))
        self.assertEqual(len(roster(self.folder, self.plan)), 12)
        self.assertFalse(self.office.pending("radio-dj"))
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM notifications").fetchone()[0], 2)
        self.office.revoke("radio-dj", ticket, START + 5)
        self.assertFalse(assignment(roster(self.folder, self.plan), START))
        self.office.respond("outside", overlap, "accept", "yes", START + 6)
        self.assertEqual(self.office.grid(START)["rows"][1]["host"], "outside")

    def test_decline_and_revoke_survive_restart(self):
        one, two = self.offer(), self.offer("outside", [3])
        self.office.respond("radio-dj", one, "decline", "busy", START + 1)
        self.office.revoke(None, two, START + 1)
        new = Office(self.db, self.folder, GUESTS)
        for actor, ticket in (("radio-dj", one), ("outside", two)):
            self.assertFalse(new.pending(actor))
            with self.assertRaises(ValueError):
                new.respond(actor, ticket, "accept", "late", START + 2)
        self.assertFalse(roster(self.folder, self.plan))

    def test_changed_mission_does_not_inherit_consent(self):
        ticket = self.offer()
        self.office.respond("radio-dj", ticket, "accept", "yes", START)
        changed = replace(self.plan, motto="새로운 목적")
        with self.assertRaises(ValueError):
            roster(self.folder, changed)
        new = Office(self.db, self.folder, GUESTS, changed)
        self.assertFalse(new.bookings())
        self.assertFalse(roster(self.folder, changed))
        with self.assertRaises(ValueError):
            new.respond("radio-dj", ticket, "accept", "yes", START + 1)

    def test_managers_do_not_get_a_microphone_or_an_automatic_page(self):
        self.office.note(EDITOR, START, "오늘의 질문", START + 1)
        self.assertEqual(self.office.grid(START)["rows"][0]["focus"], "오늘의 질문")
        self.assertFalse(self.db.execute("SELECT * FROM notifications").fetchall())
        for name in (DIRECTOR, EDITOR, "other"):
            with self.assertRaises(ValueError):
                self.offer(name)
        for indexes in ([1, True], [], [12], [0, 0]):
            with self.assertRaises(ValueError):
                self.offer(indexes=indexes)
        with self.assertRaises(ValueError):
            self.office.invite(EDITOR, "radio-dj", [0], START, "wrong-role", START)
        with self.assertRaises(ValueError):
            self.office.note("radio-dj", START, "No", START + 1)

    def test_future_invitation_and_reused_id(self):
        actor = "radio-dj"
        args = (None, actor, [0], START + 86400, "next-day", START)
        ticket = self.office.invite(*args)["ticket"]
        with self.assertRaises(ValueError):
            self.office.invite(None, actor, [1], START, "next-day", START)
        self.office.respond(actor, ticket, "accept", "yes", START + 1)
        assignments = roster(self.folder, self.plan)
        self.assertIsNone(assignment(assignments, START))
        self.assertEqual(assignment(assignments, START + 86400)["host"], actor)

    def test_revoke_blocks_air_before_publication_and_retries_after_restart(self):
        ticket = self.offer()
        self.office.respond("radio-dj", ticket, "accept", "yes", START + 1)
        previous = packet(self.folder / BOOKINGS)

        def unavailable(path, value):
            self.assertFalse(roster(self.folder, self.plan))
            raise OSError("disk full")

        with patch("booking.publish", unavailable), self.assertRaises(OSError):
            self.office.revoke("radio-dj", ticket, START + 2)
        self.assertEqual(self.office.receipt(ticket)["status"], "revoking")
        self.assertFalse(roster(self.folder, self.plan))
        self.assertFalse(self.office.bookings())
        with self.assertRaises(ValueError):
            self.office.respond("radio-dj", ticket, "accept", "yes", START + 3)
        self.db.close()
        self.db = connect(self.root / "work.db")
        self.addCleanup(self.db.close)
        recovered = Office(self.db, self.folder, GUESTS)
        self.assertEqual(recovered.receipt(ticket)["status"], "revoked")
        self.assertFalse(self.db.execute("SELECT * FROM shifts").fetchall())
        publish(self.folder / BOOKINGS, previous)
        self.assertFalse(roster(self.folder, self.plan))
        recovered.export()
        self.assertEqual(packet(self.folder / BOOKINGS)["assignments"], [])

    def test_unavailable_exchange_keeps_a_retryable_withdrawal_request(self):
        ticket = self.offer()
        self.office.respond("radio-dj", ticket, "accept", "yes", START)
        with patch("booking.suspend", side_effect=OSError("offline")), self.assertRaises(OSError):
            self.office.revoke(None, ticket, START + 1)
        self.assertEqual(self.office.receipt(ticket)["status"], "revoking")
        self.office.export()
        self.assertEqual(self.office.receipt(ticket)["status"], "revoked")
        self.assertFalse(roster(self.folder, self.plan))

    def test_failure_between_files_never_restores_withdrawn_consent(self):
        ticket = self.offer()
        self.office.respond("radio-dj", ticket, "accept", "yes", START)

        def fail_approval(path, value):
            if path.name == APPROVAL:
                raise OSError("approval unavailable")
            publish(path, value)

        with patch("booking.publish", fail_approval), self.assertRaises(OSError):
            self.office.revoke(DIRECTOR, ticket, START + 1)
        self.assertFalse(roster(self.folder, self.plan))
        self.assertEqual(self.office.receipt(ticket)["status"], "revoking")
        self.office.export()
        self.assertEqual(self.office.receipt(ticket)["status"], "revoked")

    def test_concurrent_revocation_cannot_interleave_lookup_and_shift_insertion(self):
        ticket = self.offer()
        second = connect(self.root / "work.db")
        self.addCleanup(second.close)
        other = Office(second, self.folder, GUESTS)
        second.execute("PRAGMA busy_timeout=0")
        lookup = self.office.lookup
        attempted = False

        def interleave(key):
            nonlocal attempted
            row = lookup(key)
            if not attempted:
                attempted = True
                with self.assertRaises(sqlite3.OperationalError):
                    other.revoke(DIRECTOR, ticket, START + 2)
            return row

        with patch.object(self.office, "lookup", interleave):
            self.office.respond("radio-dj", ticket, "accept", "yes", START + 1)
        self.assertTrue(attempted)
        other.revoke(DIRECTOR, ticket, START + 2)
        self.assertFalse(self.db.execute("SELECT * FROM shifts").fetchall())
        self.assertFalse(roster(self.folder, self.plan))

    def test_unrelated_candidates_keep_all_shifts_and_retired_invitation_never_reactivates(self):
        ticket = self.offer()
        self.office.respond("radio-dj", ticket, "accept", "yes", START)
        added = Office(self.db, self.folder, {**GUESTS, "another": "새 후보"})
        self.assertEqual(len(roster(self.folder, self.plan)), COUNT)
        self.assertEqual(added.receipt(ticket)["status"], "accept")
        changed = Office(self.db, self.folder, {"outside": "객원"})
        self.assertFalse(changed.bookings())
        self.assertEqual(changed.receipt(ticket)["status"], "revoked")
        restored = Office(self.db, self.folder, GUESTS)
        self.assertFalse(restored.bookings())
        self.assertEqual(restored.receipt(ticket)["status"], "revoked")
        with self.assertRaises(ValueError):
            restored.respond("radio-dj", ticket, "accept", "yes", START + 1)
        fresh = restored.invite(CALENDAR, "radio-dj", list(range(COUNT)), START, "new-offer", START + 2)
        self.assertNotEqual(fresh["ticket"], ticket)
        self.assertEqual(fresh["status"], "invited")

    def test_only_the_offered_programmes_affect_consent_but_focus_belongs_to_the_plan(self):
        ticket = self.offer(indexes=[0])
        removed = self.offer("outside", [1])
        self.office.respond("radio-dj", ticket, "accept", "yes", START)
        self.office.note(EDITOR, START, "기존 편성의 주제", START)
        shows = list(self.plan.shows)
        shows[1] = replace(shows[1], aim="다른 목표")
        changed = replace(self.plan, shows=tuple(shows))
        new = Office(self.db, self.folder, GUESTS, changed)
        self.assertIsNone(new.focus(START))
        self.assertEqual(new.receipt(removed)["status"], "revoked")
        self.assertFalse(new.pending("outside"))
        self.assertEqual(assignment(roster(self.folder, changed), START)["invitation"], ticket)
        with self.assertRaises(ValueError):
            self.office.export()
        self.assertTrue(roster(self.folder, changed))
        renamed = Office(self.db, self.folder, {**GUESTS, "radio-dj": "새 이름"}, changed)
        self.assertEqual(renamed.receipt(ticket)["status"], "revoked")

    def test_earlier_clock_and_preconsent_microphones_cannot_authorize_speech(self):
        ticket = self.offer()
        with self.assertRaises(ValueError):
            self.office.respond("radio-dj", ticket, "accept", "yes", START - 900)
        self.office.respond("radio-dj", ticket, "accept", "yes", START + 100)
        with self.assertRaises(ValueError):
            self.office.revoke(None, ticket, START + 99)
        bookings = self.office.bookings()
        now = START + 110
        call = {"start": START, "host": "radio-dj", "format": self.plan.revision, "invitation": ticket,
                "mode": "live", "issued": START + 5, "deadline": START + 120, "context": {"cue": "첫 곡"}}
        path = self.folder / "microphone.json"
        publish(path, dict(call, ticket=identity("live-mic-v1", call)))
        self.assertIsNone(current_call(self.folder, self.plan, now, bookings))
        call["issued"] = START + 100
        signed = dict(call, ticket=identity("live-mic-v1", call))
        publish(path, dict(signed, context={"cue": "변경"}))
        self.assertIsNone(current_call(self.folder, self.plan, now, bookings))
        publish(path, signed)
        self.assertEqual(current_call(self.folder, self.plan, now, bookings), signed)
        self.office.revoke(None, ticket, now)
        self.assertIsNone(current_call(self.folder, self.plan, now, bookings))

    def test_one_pending_offer_per_presenter_and_slot(self):
        for n in range(COUNT):
            self.office.invite(CALENDAR, "radio-dj", [n], START, f"offer-{n}", START)
        with self.assertRaises(ValueError):
            self.office.invite(CALENDAR, "radio-dj", [0, 1], START, "overlap", START)
        self.assertEqual(len(self.office.pending("radio-dj")), COUNT)
        self.assertEqual(len(self.db.execute("SELECT * FROM notifications").fetchall()), COUNT)

    def test_exchange_rejects_unknown_fields_wrong_versions_and_links(self):
        path = self.folder / "bookings.json"
        original = packet(path)
        publish(path, {**original, "private_notes": "never"})
        with self.assertRaises(ValueError):
            roster(self.folder, self.plan)
        path.write_text('{"version":true,"value":{}}')
        with self.assertRaises(ValueError):
            packet(path)
        other = self.root / "another"
        path.rename(other)
        path.symlink_to(other)
        with self.assertRaises(OSError):
            packet(path)
        other.chmod(0o644)
        with self.assertRaises(ValueError):
            packet(other)


if __name__ == "__main__":
    unittest.main()
