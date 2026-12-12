"""Keep station audio live while the MCP host is slow to consume a reply."""

from contextlib import closing
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import unittest
from urllib.parse import urldefrag
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).parent))
import test_station_worker as packaged
from reel import FRAME_BYTES, RATE


def ping(identity):
    value = {"jsonrpc": "2.0", "method": "ping", "id": identity}
    return json.dumps(value, ensure_ascii=False).encode() + b"\n"


@unittest.skipUnless(os.name == "posix", "The native radio host uses POSIX pipes")
class TestRadioOutput(unittest.TestCase):
    def setUp(self):
        # Use the installed worker, private listening link and isolated loopback
        # receiver from the station tests. No provider or actual speaker is used.
        package = packaged.TestPackage()
        self.addCleanup(lambda: self.assertTrue(package.doCleanups()))
        package.setUp()
        package.launch()
        self.worker = package.worker
        self.url, self.token = urldefrag(package.operate("station_listen")["listener_url"])
        # A valid frame well above pipe capacity with a multi-byte reply ID.
        self.identity = "라" * (package.manifest["resources"]["max_reply_bytes"] // 6)
        self.worker.stdin.write(ping(self.identity))
        self.worker.stdin.flush()
        self.assertTrue(select.select([self.worker.stdout], [], [], 10)[0])

    def test_clock_continues_during_backpressure_then_replies_drain_in_order(self):
        self.worker.stdin.write(ping("next"))
        self.worker.stdin.flush()
        request = Request(self.url + "stream", headers={"Authorization": "Bearer " + self.token})
        with closing(urlopen(request, timeout=5)) as stream:
            # The stream starts at the latest packet, then waits for the next
            # second. No MCP stdout has been consumed at this point.
            size = RATE * FRAME_BYTES
            self.assertEqual(len(stream.read(size)), size)
            self.assertEqual(len(stream.read(size)), size)
        output, error = self.worker.communicate(timeout=10)
        self.assertEqual(self.worker.returncode, 0, error)
        replies = [json.loads(line) for line in output.splitlines()]
        self.assertEqual([r["id"] for r in replies], [self.identity, "next"])
        self.assertEqual([r["result"] for r in replies], [{}, {}])

    def test_lost_reader_stops_the_worker(self):
        self.worker.stdout.close()
        self.assertEqual(self.worker.wait(timeout=10), 0)

    def test_detach_does_not_wait_for_the_reader(self):
        self.worker.terminate()
        self.assertEqual(self.worker.wait(timeout=10), 0)


class TestRedirectedOutput(unittest.TestCase):
    def test_radio_dj_stdout_can_still_be_a_regular_file(self):
        script = """
import asyncio
import sys
sys.path[:0] = [sys.argv[1], sys.argv[2]]
from radio_mcp import requests

asyncio.run(requests(None, 65536, "radio-dj", "test"))
"""
        with tempfile.TemporaryFile() as output:
            subprocess.run([sys.executable, "-B", "-c", script, packaged.ADDONS / "radio-dj", packaged.ADDONS],
                           input=ping("음악"), stdout=output, check=True, timeout=5)
            output.seek(0)
            self.assertEqual(json.loads(output.read()), {"jsonrpc": "2.0", "id": "음악", "result": {}})


if __name__ == "__main__":
    unittest.main()
