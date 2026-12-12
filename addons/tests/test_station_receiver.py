"""Listen through a station replacement without changing airtime evidence."""

import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent))
from test_radio_station import STATION
from test_station_playout import tone
from dial import Dial
from receiver import Endpoint, Receiver
from reel import FRAME_BYTES, RATE
from transmitter import Packet, Source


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

    def test_no_redirect_or_nonlocal_target(self):
        for url in ("https://127.0.0.1:3021/#pass", "http://user@127.0.0.1:3021/#pass",
                    "http://127.0.0.1:3021/", "http://127.0.0.1:3021/other#pass", "http://example.org/#pass"):
            with self.assertRaises(ValueError):
                Endpoint.local(url)

    def test_metadata_after_audio_uses_the_new_second(self):
        dial = Dial(0)
        self.addCleanup(dial.close)
        dial.thread.start()
        first = {"second": 100, "source": "show", "label": "DJ", "rate": RATE}
        second = {**first, "second": 101, "label": "Panel"}
        with patch.object(Endpoint, "current", side_effect=[first, first, second]), patch("receiver.time.time",
                                                                                      return_value=101.1):
            stream = Endpoint.local(dial.url).frames()
            self.addCleanup(stream.close)
            for info, sample in [(first, b"\1"), (second, b"\2")]:
                packet = Packet(info["second"], Source.SHOW, info["label"], sample * (RATE * FRAME_BYTES))
                dial.publish(packet)
                heard, state = next(stream)
                self.assertEqual((heard, state), (packet, info))

    def test_stream_leaves_and_returns_on_the_live_second(self):
        start = self.receiver.lineup.epoch
        pcm = b"\1\0" * 2 * RATE
        for second in (start - 1, start + 2):
            dial = Dial(0)
            try:
                dial.now = {"second": second, "source": "show", "label": "DJ", "rate": RATE}
                packet = Packet(second, Source.SHOW, "DJ", pcm)
                dial.publish(packet)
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
