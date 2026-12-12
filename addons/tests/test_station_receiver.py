"""Listen through a station replacement without changing airtime evidence."""

from collections import deque
from contextlib import closing, redirect_stderr
from http.client import HTTPConnection
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from threading import Event, Thread
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent))
from test_radio_station import STATION
from test_station_playout import tone
from dial import Dial
from receiver import Endpoint, IncompatibleStation, ListenerNotice, Receiver, reserve
from reel import FRAME_BYTES, RATE
from transmitter import Packet, Source


class TestStationPlayer(unittest.TestCase):
    @unittest.skipUnless(shutil.which("node"), "browser player tests use Node")
    def test_rejoin_the_audible_frame_after_a_stall(self):
        subprocess.run(["node", str(Path(__file__).with_name("station_player.mjs"))], check=True)


class TestReceiver(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        music = self.root / "music"
        music.mkdir()
        shutil.copyfile(STATION / "station.toml", self.root / "station.toml")
        self.clip = tone(music, 200, "spare")
        (music / "index.json").write_text(json.dumps([{"track_id": "orbit", "clip": vars(self.clip)}]))
        self.receiver = Receiver(None, self.root)
        self.addCleanup(self.receiver.dial.close)

    def test_a_missing_spare_has_a_safe_startup_notice(self):
        (self.root / "music/index.json").write_text("[]")
        with self.assertRaisesRegex(ListenerNotice, "no verified spare track"):
            Receiver(None, self.root)

    def test_no_redirect_or_nonlocal_target(self):
        for url in ("https://127.0.0.1:3021/#pass", "http://user@127.0.0.1:3021/#pass",
                    "http://127.0.0.1:3021/", "http://127.0.0.1:3021/other#pass", "http://example.org/#pass"):
            with self.assertRaises(ValueError):
                Endpoint.local(url)

    def test_raw_stream_and_timestamped_frames_across_handover(self):
        dial = Dial(0)
        self.addCleanup(dial.close)
        dial.thread.start()
        endpoint = Endpoint.local(dial.url)
        boundary = self.receiver.lineup.epoch
        packets = [Packet(boundary - 1, Source.SHOW, "마지막 멘트", b"\1" * (RATE * FRAME_BYTES)),
                   Packet(boundary, Source.RESERVE, "예비곡\n새 회차", b"\2" * (RATE * FRAME_BYTES)),
                   Packet(boundary + 1, Source.RESERVE, "다음 곡", b"\3" * (RATE * FRAME_BYTES))]
        states = [{"second": p.second, "source": p.source, "label": p.label, "rate": RATE,
                   "edition": self.receiver.lineup.brief(self.receiver.lineup.start(p.second))} for p in packets]
        with closing(HTTPConnection("127.0.0.1", endpoint.port, timeout=2)) as conn:
            conn.request("GET", "/frames")
            with conn.getresponse() as response:
                self.assertEqual(response.status, 403)
        dial.publish(packets[0])
        with closing(HTTPConnection("127.0.0.1", endpoint.port, timeout=2)) as conn:
            conn.request("GET", "/stream", headers={"Authorization": "Bearer " + endpoint.token})
            with conn.getresponse() as raw:
                self.assertEqual(raw.read(RATE * FRAME_BYTES), packets[0].pcm)
                dial.describe(packets[0], states[0])
                dial.publish(packets[1])
                # The Browser can listen before the new receipt is committed.
                self.assertEqual(raw.read(RATE * FRAME_BYTES), packets[1].pcm)
                with closing(endpoint.frames()) as stream:
                    self.assertEqual(next(stream), (packets[0], states[0]))
                    dial.describe(packets[1], states[1])
                    dial.publish(packets[2])
                    dial.describe(packets[2], states[2])
                    # The live clock has moved ahead of the slow reader.
                    self.assertEqual(next(stream), (packets[1], states[1]))
                    self.assertEqual(next(stream), (packets[2], states[2]))

    def test_rollback_cannot_replace_the_display_of_an_emitted_second(self):
        packet = Packet(211, Source.SHOW, "DJ", b"\1" * (RATE * FRAME_BYTES))
        state = {"second": 211, "source": "show", "label": "DJ", "rate": RATE}
        self.receiver.frames.append((packet, state))
        self.assertEqual(self.receiver.output(211), packet)
        with redirect_stderr(io.StringIO()) as notices:
            self.assertIsNone(self.receiver.output(211))
            self.assertFalse(notices.getvalue())
            for second in (209, 210, 211):
                self.assertIsNone(self.receiver.output(second))
                self.assertEqual(self.receiver.dial.now, state)
            self.assertEqual(len(notices.getvalue().splitlines()), 1)
            self.assertIn("212", notices.getvalue())
            self.assertEqual(self.receiver.output(212).source, Source.MEMORY)
            self.assertIsNone(self.receiver.output(210))
            self.assertEqual(len(notices.getvalue().splitlines()), 2)

    def test_new_listener_waits_for_fresh_audio_during_a_clock_pause(self):
        receiver = self.receiver
        dial = receiver.dial
        receiver.output(211)
        receiver.output(209)
        dial.thread.start()
        endpoint = Endpoint.local(dial.url)
        with closing(HTTPConnection("127.0.0.1", endpoint.port, timeout=2)) as client:
            client.request("GET", "/now", headers={"Authorization": "Bearer " + endpoint.token})
            with client.getresponse() as response:
                self.assertEqual(json.load(response)["resume_at"], 212)
        waiting = Event()
        wait = dial.condition.wait

        def wait_for_packet(*args, **kwargs):
            waiting.set()
            return wait(*args, **kwargs)

        received = []

        def first():
            with closing(endpoint.frames()) as frames:
                received.append(next(frames)[0].second)

        with patch.object(dial.condition, "wait", side_effect=wait_for_packet):
            reader = Thread(target=first, daemon=True)
            reader.start()
            self.assertTrue(waiting.wait(2))
            receiver.output(212)
            reader.join(3)
        self.assertEqual(received, [212])

    def test_old_worker_is_rejected_before_launch(self):
        dial = Dial(0)
        self.addCleanup(dial.close)
        with patch.object(dial.http.RequestHandlerClass, "do_GET", lambda req: req.send_error(404)):
            dial.thread.start()
            with self.assertRaises(IncompatibleStation):
                self.receiver.play(Endpoint.local(dial.url), lambda _: self.fail("opened player"))

    def test_real_reconnect_does_not_wait_for_replacement_spare(self):
        boundary = self.receiver.lineup.epoch
        old, new = Dial(0), Dial(0)
        for index, dial in enumerate((old, new)):
            self.addCleanup(dial.close)
            dial.thread.start()
            packet = Packet(boundary + index, Source.SHOW, "Live", b"\1" * (RATE * FRAME_BYTES))
            dial.publish(packet)
            dial.describe(packet, {"second": packet.second, "source": "show", "label": "Live", "rate": RATE})
        first, second, loading, release, returned = (Event() for _ in range(5))

        class Tapped(deque):
            def append(self, item):
                super().append(item)
                (first if item[0].second == boundary else second).set()

        missing = self.root / "replacement"
        missing.mkdir()
        shutil.copyfile(STATION / "station.toml", missing / "station.toml")

        def slow_spare(directory):
            loading.set()
            release.wait(5)
            try:
                return reserve(directory)  # This replacement lacks music/index.json.
            finally:
                returned.set()

        self.receiver.frames = Tapped(maxlen=2)
        self.receiver.connect = lambda: (Endpoint.local(new.url), missing)
        reader = Thread(target=self.receiver.receive, args=(Endpoint.local(old.url),), daemon=True)
        with patch("receiver.reserve", slow_spare):
            try:
                reader.start()
                self.assertTrue(first.wait(3))
                old.close()
                self.assertTrue(loading.wait(4))
                self.assertTrue(second.wait(2))
                self.assertEqual(self.receiver.output(boundary + 1), packet)
                release.set()
                self.assertTrue(returned.wait(2))
                self.assertEqual(self.receiver.output(boundary + 2).label, "spare")
            finally:
                release.set()
                self.receiver.stop.set()
                new.close()
                reader.join(3)
            self.assertFalse(reader.is_alive())

    def test_stream_leaves_and_returns_on_the_live_second(self):
        start = self.receiver.lineup.epoch
        pcm = b"\1\0" * 2 * RATE
        for second in (start - 1, start + 2):
            dial = Dial(0)
            try:
                packet = Packet(second, Source.SHOW, "DJ", pcm)
                dial.publish(packet)
                dial.describe(packet, {"second": second, "source": "show", "label": "DJ", "rate": RATE})
                dial.thread.start()
                stream = Endpoint.local(dial.url).frames()
                try:
                    self.receiver.frames.append(next(stream))
                finally:
                    stream.close()
                self.assertEqual(self.receiver.output(second), packet)
                self.assertFalse(self.receiver.dial.now.get("listener_backup", False))
            finally:
                dial.close()
            if second < start:
                shutil.rmtree(self.root / "music")
                for missing in (start, start + 1):
                    local = self.receiver.output(missing)
                    self.assertTrue(self.receiver.dial.now["listener_backup"])
                    self.assertEqual(self.receiver.dial.now["edition"]["start"], start)
                    self.assertEqual(local.source, Source.MEMORY)
                    self.assertEqual(len(local.pcm), FRAME_BYTES * RATE)
                    self.assertTrue(local.pcm.strip(b"\0"))
                    self.assertNotEqual(local.pcm, pcm)
