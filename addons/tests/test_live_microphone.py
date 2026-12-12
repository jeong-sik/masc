"""Use the real Lane frames, roles, offline state, timed prompts and confirmations."""

from contextlib import closing
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[2]
LIVE = ROOT / "addons/radio-live"
sys.path[:0] = [str(LIVE), str(ROOT / "addons"), str(ROOT / "addons/radio-dj")]
from booking import Office, connect
from exchange import packet, publish, response_path
from microphone import as_heard
from radio_plan import identity, SLOT
from worker import Worker

START = 1797087600
ACTOR = "radio-dj"


class LiveTests(unittest.TestCase):
    def setUp(self):
        self.now = START + 12
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.folder = self.base / "rendezvous"
        self.db = self.enterContext(closing(connect(self.base / "office.db")))
        self.office = Office(self.db, self.folder, {ACTOR: "디제이"})
        self.worker = Worker(self.office, lambda: self.now)
        self.ticket = self.office.invite(None, ACTOR, [0], START, "request", START)["ticket"]
        self.story = {"story": "영화관의 불이 켜져도 자리에서 못 일어나는 밤이 있죠. {song} 함께 들어요.",
                      "track": "A1", "listen_for": "처음에 왼쪽에서만 들리는 피아노를 따라가 봐요.",
                      "kind": "play", "consent": True}
        self.request = {"host": ACTOR, "start": START, "format": self.office.plan.revision,
                        "invitation": self.ticket, "mode": "rehearsal", "issued": START + 10,
                        "deadline": START + 100, "context": {"allow": ["play", "talk"],
                                                              "songs": [{"id": "A1", "title": "엔딩", "artist": "봄"}]}}
        self.request["ticket"] = identity("live-mic-v1", self.request)

    def invoke(self, actor, name, **params):
        call = {"tool": "live_radio_" + name, "arguments": params}
        if actor is not None:
            call["caller"] = {"kind": "keeper", "name": actor}
        return self.worker.call("lane_operator" if actor is None else "lane_call", call)

    def open(self):
        self.now = START + 1
        result = self.invoke(ACTOR, "rsvp", ticket=self.ticket, decision="accept", reason="참여하겠습니다")
        self.assertFalse(result["isError"])
        self.now = START + 12
        publish(self.folder / "microphone.json", self.request)

    def test_only_rsvp_appears_on_an_invite(self):
        pages = list(self.worker.mic.pages(self.now))
        self.assertEqual([(r["host"], r["kind"]) for r in pages], [(ACTOR, "invitation")])
        intro = self.invoke(ACTOR, "desk")["structuredContent"]
        self.assertEqual(intro["invitations"][0]["ticket"], self.ticket)
        self.assertIsNone(intro["microphone"])
        self.assertEqual(self.invoke(None, "rsvp", ticket=self.ticket, decision="accept",
                                     reason="yes")["structuredContent"]["status"], "failed_before_effect")
        self.assertTrue(self.invoke("fm-chief", "desk")["isError"])
        self.assertTrue(self.worker.call("live_radio_grid", {})["isError"])
        self.open()
        self.assertEqual([row["kind"] for row in self.worker.mic.pages(self.now)], ["microphone"])

    def test_exactly_one_new_voice_in_the_current_shift(self):
        self.open()
        key = self.request["ticket"]
        self.assertTrue(self.invoke("fm-chief", "speak", ticket=key, **self.story)["isError"])
        self.assertEqual(self.invoke(None, "speak", ticket=key, **self.story)["structuredContent"]["status"],
                         "failed_before_effect")
        for mode in ("live", "rehearsal"):
            self.now = START + 9
            publish(self.folder / "microphone.json", dict(self.request, mode=mode))
            self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        self.now = START + 15
        publish(self.folder / "microphone.json", dict(self.request, mode="live"))
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        publish(self.folder / "microphone.json", self.request)
        for bad in ({"track": "B2"}, {"consent": 1}, {"story": "곡입니다."},
                    {"story": "https://internal.invalid {song}"}, {"listen_for": "듣죠."}):
            self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **{**self.story, **bad})["isError"])
        self.assertIsNone(packet(response_path(self.folder, key)))
        self.assertEqual(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"]["ticket"], key)
        result = self.invoke(ACTOR, "speak", ticket=key, **self.story)
        self.assertFalse(result["isError"])
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.assertIsNone(self.invoke(ACTOR, "desk")["structuredContent"]["microphone"])
        path = response_path(self.folder, key)
        saved = packet(path)
        self.assertEqual(saved["host"], ACTOR)
        line, song = as_heard(self.request, saved["content"])
        self.assertIn("봄의 엔딩", line)
        self.assertIn(self.story["listen_for"], line)
        self.assertEqual(song["id"], "A1")
        path.unlink()
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.assertEqual(packet(path), saved)
        self.now += 1
        self.assertEqual(self.invoke(ACTOR, "speak", ticket=key, **self.story), result)
        other = {"story": "바꿉시다.", "consent": True, "kind": "talk"}
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **other)["isError"])
        self.now = START + SLOT
        path.unlink()
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.assertFalse(path.exists())

    def test_no_old_shift_or_rehearsal_replay(self):
        self.open()
        key = self.request["ticket"]
        self.now = self.request["deadline"]
        self.assertTrue(self.invoke(ACTOR, "speak", ticket=key, **self.story)["isError"])
        self.assertFalse(list(self.worker.mic.pages(self.now)))
        self.office.revoke(None, self.ticket, self.now)
        self.assertIsNone(self.worker.mic.active(self.now))

    def test_install_without_importing_the_parent_repo(self):
        (self.base / ".masc/config").mkdir(parents=True)
        install = runpy.run_path(str(ROOT / "scripts/install-live-radio.py"))
        result = install["prepare"](self.base, 8935, self.folder)
        self.assertEqual(result, install["prepare"](self.base, 8935, self.folder))
        guests, declaration, patch = result
        self.assertEqual(list(guests), [ACTOR])
        self.assertEqual([c["to"] for c in tomllib.loads(patch)["cables"]], ["keeper:radio-dj.in.inbox"])
        manifest = Path(tomllib.loads(declaration)["manifest_path"])
        config = tomllib.loads(manifest.read_text())
        exposed = set(config["world"]["tools"]["export"])
        self.assertEqual(exposed, {t["name"] for t in Worker.tools if not t["name"].startswith("lane_")})
        state = self.base / "fresh"
        state.mkdir()
        argv = [a.replace("{state_dir}", str(state)).replace("{max_reply_bytes}", "524288")
                for a in config["command"]]
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
            "name": "lane_operator", "arguments": {"tool": "live_radio_grid", "arguments": {}}}}
        result = subprocess.run(argv, cwd=manifest.parent, input=json.dumps(request)+"\n",
                                capture_output=True, text=True, timeout=8, check=True)
        body = json.loads(result.stdout)["result"]["structuredContent"]
        self.assertEqual(body["status"], "confirmed")
        self.assertEqual(len(body["result"]["rows"]), 12)


if __name__ == "__main__":
    unittest.main()
