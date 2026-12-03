"""The Lane stdio client and the normal Studio editor open the same scratch files."""
import base64
import json
import io
import wave
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ADDONS = Path(__file__).resolve().parents[1]
COMPANION = ADDONS.parent / "tools" / "alphatex"
WORKER = ADDONS / "music-studio" / "server.py"
NODE = shutil.which("node")
CONTEXT = {"instance_id": "music-worker-id", "incarnation": "music-worker-id"}


class StudioLaneTest(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name) / "music" / "projects"
        self.worker = self.start_worker(COMPANION)
        self.addCleanup(self.shutdown)
        self.seq = 0

    def start_worker(self, companion):
        return subprocess.Popen([sys.executable, str(WORKER), "--node", NODE, "--companion", str(companion),
                                 "--project-root", str(self.root)], stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, text=True)

    def shutdown(self):
        self.worker.stdin.close()
        self.worker.wait(timeout=20)
        self.worker.stdout.close()

    def rpc(self, method, **params):
        self.seq += 1
        self.worker.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.seq, "method": method, "params": params}) + "\n")
        self.worker.stdin.flush()
        message = json.loads(self.worker.stdout.readline())
        self.assertEqual(message["id"], self.seq)
        return message["result"]

    def observe(self):
        return self.rpc("tools/call", name="lane_observe", arguments={
            "binding": {"sources": []}, "sources": []})["structuredContent"]

    def act(self, kind, **params):
        result = self.rpc("tools/call", name="lane_operator", arguments={"action": {"kind": kind, **params}})
        self.assertFalse(result["isError"])
        return result["structuredContent"]

    def editor(self, op, **params):
        command = [NODE, str(COMPANION / "studio-command.mjs"), "--project-root", str(self.root)]
        proc = subprocess.run(command, input=json.dumps({"op": op, **params}), text=True, capture_output=True, check=True)
        reply = json.loads(proc.stdout)
        self.assertTrue(reply["ok"], reply)
        return reply["value"]

    def test_library_creation_note_revision_and_reopen(self):
        self.rpc("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "test", "version": "1"})
        tools = self.rpc("tools/list")["tools"]
        self.assertEqual([tool["name"] for tool in tools], ["lane_observe", "lane_operator"])
        self.assertTrue(self.rpc("tools/call", name="lane_act", arguments={"action": {"kind": "create", "title": "hidden"}})["isError"])
        row = self.observe()["rows"][0]
        self.assertEqual(row["fields"]["total"], 0)
        self.assertFalse(self.root.exists())
        self.assertEqual(self.observe()["rows"][0], row)
        for args in ({"title": "x", "path": "/outside"}, {"title": "x", "context": {**CONTEXT, "instance_id": "other"}}):
            self.assertEqual(self.act("create", **args)["status"], "failed_before_effect")
        self.assertFalse(self.root.exists())
        created = self.act("create", title="드럼")
        self.assertEqual(created["status"], "confirmed")
        project = created["result"]
        library = self.observe()["rows"][0]["fields"]
        self.assertEqual(library, {"total": 1})
        self.assertEqual(self.act("list")["result"]["items"], [{"id": project["id"], "kind": "phrase", "title": "드럼"}])
        self.assertEqual(self.act("list", offset=1)["result"]["items"], [])
        view = self.act("inspect", project_id=project["id"])["result"]
        self.assertEqual(view["revision"], project["revision"])
        self.assertEqual(view["tracks"]["items"][0]["note_count"], 0)
        args = {"project_id": project["id"], "revision": project["revision"], "part_id": view["tracks"]["items"][0]["id"],
                "pitch": 38, "tick": 80, "duration": 167, "velocity": 110}
        saved = self.act("add_note", **args)
        self.assertEqual(saved["status"], "confirmed")
        self.assertEqual(saved["result"]["note_count"], 1)
        stale = self.act("add_note", **args)
        self.assertEqual((stale["status"], stale["result"]["code"]), ("failed_before_effect", "conflict"))
        original = self.editor("open", id=project["id"])
        self.assertEqual(original["parts"][0]["notes"], [{"pitch": 38, "tick": 80, "duration": 167, "velocity": 110}])
        self.assertEqual(self.act("inspect", project_id="../outside")["status"], "failed_before_effect")

    def test_public_observation_omits_private_contents_on_failure(self):
        song = self.editor("new", title="Private project title")
        (self.root / ("studio-" + song["id"]) / "info.json").write_text("Private broken metadata")
        result = self.rpc("tools/call", name="lane_observe", arguments={"binding": {"sources": []}, "sources": []})
        self.assertTrue(result["isError"])
        self.assertEqual(result["content"][0]["text"], "Music Studio library count is unavailable")

    def test_title_at_unicode_boundary_is_readable_after_creation(self):
        self.observe()
        title = "a" * 191 + "🎸"
        created = self.act("create", title=title)
        self.assertEqual(created["status"], "confirmed")
        self.assertEqual(created["result"]["title"], title)
        self.assertEqual(self.observe()["rows"][0]["fields"], {"total": 1})
        self.assertEqual(self.act("list")["result"]["items"][0]["title"], title)

    def test_private_audio_edit_shares_revision_and_omits_sample_data(self):
        source = io.BytesIO()
        with wave.open(source, "wb") as wav:
            wav.setparams((1, 2, 48000, 0, "NONE", ""))
            wav.writeframes(bytes(range(64)))
        encoded = base64.b64encode(source.getvalue()).decode()
        song = self.editor("import", name="take.wav", data=encoded)
        before = self.act("inspect", project_id=song["id"])["result"]
        self.assertEqual(before["audio"]["frames"], 32)
        self.assertNotIn("peaks", before["audio"])
        args = dict(project_id=song["id"], revision=before["revision"], start_frame=4, end_frame=20,
                    gain_db=-2.5, fade_in_frames=2, fade_out_frames=3)
        edit = self.act("edit_audio", **args)
        self.assertEqual(edit["status"], "confirmed")
        self.assertEqual(edit["result"]["audio"]["edit"], self.editor("open", id=song["id"])["audio"]["edit"])
        self.assertEqual(self.act("edit_audio", **args)["result"]["code"], "conflict")
        self.assertEqual(self.observe()["rows"][0]["fields"], {"total": 1})
        self.assertNotIn(encoded, json.dumps(edit))
        self.assertEqual(self.editor("export", id=song["id"], format="original")["data"], encoded)

        # Stop the bridge after a real commit, before the Lane can receive its reply.
        self.shutdown()
        shim = Path(self.scratch.name) / "interrupted"
        shim.mkdir()
        module = json.dumps((COMPANION / "studio-command.mjs").as_uri())
        (shim / "studio-command.mjs").write_text(
            f"import {{ studioCommand as run }} from {module}\n"
            "export async function studioCommand(root, request) {\n"
            "  const result = await run(root, request)\n"
            "  if (request.op === 'save') process.exit(1)\n"
            "  return result\n}\n")
        self.worker = self.start_worker(shim)
        lost = self.act("edit_audio", **{**args, "revision": edit["result"]["revision"], "end_frame": 16})
        self.assertEqual(lost["status"], "outcome_unknown")
        self.assertEqual(self.editor("open", id=song["id"])["audio"]["edit"]["endFrame"], 16)

    def test_imported_midi_keeps_original_and_lane_excludes_media(self):
        # SMF0, one quarter-note C, followed by end of track.
        data = base64.b64encode(bytes.fromhex("4d546864000000060000000101e04d54726b0000000d00903c608360803c0000ff2f00")).decode()
        song = self.editor("import", name="take.mid", data=data)
        self.observe()
        target = self.act("inspect", project_id=song["id"])["result"]["tracks"]["items"][0]
        self.assertTrue(target["editable"])
        saved = self.act("add_note", project_id=song["id"], part_id=target["id"], revision=song["revision"],
                         pitch=48, tick=600, duration=240, velocity=72)
        self.assertEqual(saved["status"], "confirmed")
        self.assertNotIn(data, json.dumps(saved))
        self.assertEqual(saved["result"]["note_count"], 2)
        self.assertEqual(self.editor("export", id=song["id"], format="original")["data"], data)


if __name__ == "__main__":
    unittest.main()
