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
import tomllib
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

    def lose_answers_to_saves(self, how="process.exit(1)"):
        """A new worker whose saves are made, and then this happens."""
        self.intercept_editor(after=f"if (request.op === 'save') {how}")

    def intercept_editor(self, before="", after=""):
        self.shutdown()
        shim = Path(tempfile.mkdtemp(dir=self.scratch.name))
        for entry in COMPANION.iterdir():
            if entry.name != "studio-command.mjs":
                (shim / entry.name).symlink_to(entry)
        module = json.dumps((COMPANION / "studio-command.mjs").as_uri())
        (shim / "studio-command.mjs").write_text(
            f"export {{ savedArrangementRevision }} from {module}\nimport {{ studioCommand as run }} from {module}\n"
            f"export async function studioCommand(root, request) {{ {before}; const value = await run(root, request); "
            f"{after}; return value }}\n")
        self.worker = self.start_worker(shim)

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

    def music(self, tool, *, keeper="arranger", **arguments):
        return self.rpc("tools/call", name="lane_call", arguments={
            "tool": tool, "caller": {"kind": "keeper", "name": keeper}, "arguments": arguments})

    def editor(self, op, **params):
        command = [NODE, str(COMPANION / "studio-command.mjs"), "--project-root", str(self.root)]
        proc = subprocess.run(command, input=json.dumps({"op": op, **params}), text=True, capture_output=True, check=True)
        reply = json.loads(proc.stdout)
        self.assertTrue(reply["ok"], reply)
        return reply["value"]

    def test_library_creation_note_revision_and_reopen(self):
        self.rpc("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "test", "version": "1"})
        tools = self.rpc("tools/list")["tools"]
        self.assertEqual({tool["name"] for tool in tools}, {
            "lane_observe", "lane_operator", "lane_call", "music_projects", "music_inspect", "music_read_events",
            "music_read_waveform", "music_read_notes", "music_add_phrase", "music_edit_notes", "music_edit_track", "music_remove_part",
            "music_edit_audio", "music_get_arrangement", "music_propose_arrangement"})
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

    def test_keeper_project_grant_is_scoped_to_the_host_caller_and_revocable(self):
        shared = self.editor("new", title="Shared session")
        private = self.editor("new", title="Unshared session")
        target = {"project_id": shared["id"]}
        self.assertEqual(self.music("music_projects")["structuredContent"]["result"]["items"], [])
        self.assertTrue(self.music("music_inspect", **target)["isError"])
        self.assertEqual(self.act("set_keeper_access", **target, keeper="arranger", enabled=True)["status"], "confirmed")
        self.assertEqual(self.act("project_keepers", **target)["result"]["items"], ["arranger"])
        self.assertEqual(self.music("music_projects")["structuredContent"]["result"]["items"], [shared["id"]])
        self.assertEqual(self.music("music_inspect", **target)["structuredContent"]["result"]["title"], shared["title"])
        self.assertEqual(self.observe()["rows"][0]["fields"], {"total": 2})

        for args in ({"project_id": private["id"]}, {"project_id": "unknown"}):
            denied = self.music("music_inspect", **args)
            self.assertTrue(denied["isError"])
            self.assertEqual(denied["structuredContent"]["result"]["code"], "forbidden")
            self.assertNotIn(private["title"], json.dumps(denied))
        self.assertTrue(self.music("music_inspect", **target, keeper="other",
                                   caller={"kind": "keeper", "name": "arranger"})["isError"])
        agent = self.rpc("tools/call", name="lane_call", arguments={
            "tool": "music_inspect", "caller": {"kind": "agent", "name": "arranger"}, "arguments": target})
        self.assertTrue(agent["isError"])
        self.assertTrue(self.rpc("tools/call", name="music_inspect", arguments=target)["isError"])
        self.assertTrue(self.music("music_inspect", **target, kind="list")["isError"])
        self.assertTrue(self.music("set_keeper_access", **target, enabled=True)["isError"])
        self.assertEqual(self.music("music_projects", keeper="other")["structuredContent"]["result"]["items"], [])
        self.assertEqual(self.act("set_keeper_access", **target, keeper="arranger", enabled=False)["status"], "confirmed")
        self.assertEqual(self.music("music_projects")["structuredContent"]["result"]["items"], [])
        denied = self.music("music_add_phrase", **target, revision=shared["revision"],
                            new_part={"name": "Bass", "program": 33},
                            notes=[{"tick": 0, "duration": 360, "pitch": 40, "velocity": 85}])
        self.assertTrue(denied["isError"])
        self.assertEqual(self.editor("open", id=shared["id"])["revision"], shared["revision"])

    def test_keeper_reads_a_cubase_audio_track_as_levels(self):
        # One take that is loud for 23 summary blocks of 1024 frames, just
        # under half a second, then silent, a second event whose file is not
        # on the host, and after them an empty part whose layer cannot be
        # read. At 120 BPM 480 ticks last half a second.
        audio = Path(self.scratch.name) / "audio"
        audio.mkdir()
        make = r'''
import { writeFileSync } from 'node:fs'
import { cubaseProject, string, uint, wave } from './test/cubase-fixture.mjs'
const [folder] = process.argv.slice(1)
const take = wave([...Array(23 * 1024).fill(0.5), ...Array(48000 - 23 * 1024).fill(0)].flatMap(v => [v, v]), { channels: 2, bits: 16 })
writeFileSync(folder + '/take.wav', Buffer.from(await take.arrayBuffer()))
const bytes = cubaseProject(4, {}, w => {
  w.a.put(uint(1))
  w.track('MAudioTrackEvent', 'Vox', [
    () => w.audio(0, 48000, 0, () => w.clip('Take', 'take.wav', { folder: folder + '/' })),
    () => w.audio(1440, 24000, 0, () => w.clip('Gone', 'gone.wav', { folder: folder + '/' })),
    () => w.a.object('MAudioPartEvent', () => {
      w.place(1920, 960)
      w.a.object('MAudioPart', () => { w.a.put(string('Takes'), uint(0)); w.a.ref(w.conductor.tempo); w.a.ref(w.conductor.signatures); w.a.put(uint(0)) })
      w.partTail({ layer: null })
    }),
  ])
})
process.stdout.write(bytes.toString('base64'))
'''
        cpr = subprocess.run([NODE, "--input-type=module", "-e", make, str(audio)], cwd=COMPANION,
                             capture_output=True, text=True, check=True).stdout
        song = self.editor("import", name="session.cpr", data=cpr)
        target = {"project_id": song["id"]}
        self.assertEqual(self.act("set_keeper_access", **target, keeper="arranger", enabled=True)["status"], "confirmed")
        revision = self.music("music_inspect", **target)["structuredContent"]["result"]["revision"]
        read = self.music("music_read_waveform", **target, revision=revision, track_index=0, start_tick=0,
                          end_tick=1920, columns=4)["structuredContent"]["result"]
        self.assertEqual([(c["tick"], c.get("peak_db"), c.get("unread")) for c in read["columns"]],
                         [(0, -6.0, None), (480, None, None), (960, None, None), (1440, None, True)])
        self.assertEqual((read["track"]["name"], read["unread"]["items"]), ("Vox", [{"file": "gone.wav", "status": "missing"}]))
        later = self.music("music_read_waveform", **target, revision=revision, track_index=0, start_tick=0,
                           end_tick=1920, columns=4, unread_offset=1)["structuredContent"]["result"]
        self.assertEqual((later["unread"]["total"], later["unread"]["items"]), (1, []))
        part = self.music("music_read_waveform", **target, revision=revision, track_index=0, start_tick=1920,
                          end_tick=2880, columns=1)["structuredContent"]["result"]
        self.assertEqual(([c.get("unread") for c in part["columns"]], part["unread"]["items"]),
                         ([True], [{"part": "Takes", "status": "details"}]))
        for wrong in ({"columns": 0}, {"columns": 257}, {"track_index": 5}, {"revision": "stale"}):
            call = {**target, "revision": revision, "track_index": 0, "start_tick": 0, "end_tick": 1920, "columns": 4, **wrong}
            self.assertTrue(self.music("music_read_waveform", **call)["isError"])
        self.assertTrue(self.music("music_read_waveform", **target, revision=revision, track_index=0, start_tick=0,
                                   end_tick=1920, columns=4, keeper="other")["isError"])

    def test_keeper_arranges_drums_against_a_cubase_audio_track(self):
        # A Cubase project with a keys part, a drum kit and a vocal take; the
        # take's file is on the host. At 120 BPM 480 ticks last half a second.
        audio = Path(self.scratch.name) / "audio"
        audio.mkdir()
        make = r'''
import { writeFileSync } from 'node:fs'
import { cubaseProject, uint, wave } from './test/cubase-fixture.mjs'
const [folder] = process.argv.slice(1)
const take = wave(Array(2 * 96000).fill(0.5), { channels: 2, bits: 16 })
writeFileSync(folder + '/take.wav', Buffer.from(await take.arrayBuffer()))
const bytes = cubaseProject(4, {}, w => {
  w.a.put(uint(3))
  w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 1920); w.midiPart('Riff', [() => w.note(0, 60, 100, 480)]) })])
  w.track('MAudioTrackEvent', 'Vox', [() => w.audio(0, 96000, 0, () => w.clip('Take', 'take.wav', { folder: folder + '/' }))])
  w.track('MDrumTrackEvent', 'Kit', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 1920); w.midiPart('Beat', [() => w.note(0, 36, 100, 240)]) })])
})
process.stdout.write(bytes.toString('base64'))
'''
        cpr = subprocess.run([NODE, "--input-type=module", "-e", make, str(audio)], cwd=COMPANION,
                             capture_output=True, text=True, check=True).stdout
        song = self.editor("import", name="session.cpr", data=cpr)
        target = {"project_id": song["id"]}
        self.assertEqual(self.act("set_keeper_access", **target, keeper="arranger", enabled=True)["status"], "confirmed")
        selected = {**target, "request_id": "vox-drums"}
        selection = {**selected, "expected_revision": song["revision"], "track_index": 1, "keeper": "arranger",
                     "instruction": "Drums under the vocal", "start_tick": 0, "end_tick": 1920}
        for wrong in ({"part_id": song["tracks"][0]["id"]}, {"track_index": None}):
            call = {k: v for k, v in {**selection, **wrong}.items() if v is not None}
            self.assertEqual(self.act("request_arrangement", **{**call, "request_id": "wrong"})["result"]["code"], "invalid")
        keys = self.act("request_arrangement", **{**selection, "request_id": "keys-index", "track_index": 0})
        self.assertEqual(keys["status"], "failed_before_effect")
        self.assertEqual(self.act("request_arrangement", **selection)["result"]["state"], "requested")
        sourceless = {k: v for k, v in selection.items() if k != "track_index"}
        self.assertEqual(self.act("request_arrangement", **sourceless)["result"]["code"], "invalid")
        view = self.music("music_get_arrangement", **selected)["structuredContent"]["result"]
        source = view["source"]
        self.assertEqual((source["track"]["name"], [(e["type"], e["start_tick"], e["end_tick"]) for e in source["events"]["items"]]),
                         ("Vox", [("audio", 0, 1920)]))
        self.assertEqual([(t["tick"], t["tempo_bpm"]) for t in source["timing"]["items"]], [(0, 120)])
        heard = self.music("music_read_waveform", **target, revision=song["revision"], track_index=source["track"]["index"],
                           start_tick=0, end_tick=1920, columns=2)["structuredContent"]["result"]
        self.assertEqual([c["peak_db"] for c in heard["columns"]], [-6.0, -6.0])
        # The kick lands with the kit's own kick: the kit plays on MIDI port 1.
        kick = {"tick": 0, "duration": 240, "pitch": 36, "velocity": 100}
        both = self.music("music_propose_arrangement", **selected, new_part={"name": "Drums", "program": 0, "percussion": True}, notes=[kick])
        self.assertTrue(both["isError"])
        proposed = self.music("music_propose_arrangement", **selected, new_part={"name": "Drums", "percussion": True},
                              notes=[kick, {**kick, "tick": 960, "pitch": 38}])
        self.assertFalse(proposed["isError"], proposed)
        self.assertEqual(proposed["structuredContent"]["result"]["channel"], 9)
        settled = self.act("apply_arrangement", **selected)["result"]
        self.assertEqual(settled["state"], "applied")
        applied = self.editor("open", id=song["id"])
        drums = applied["parts"][-1]
        self.assertEqual((drums["name"], drums["channel"], [n["pitch"] for n in drums["notes"]]), ("Drums", 9, [36, 38]))
        self.assertEqual(applied["source"]["data"], cpr)
        again = self.editor("reimport", id=song["id"], revision=applied["revision"], name="session.cpr", data=cpr)
        self.assertEqual([p["name"] for p in again["parts"]], ["Drums"])

    def test_keeper_reads_an_imported_cubase_project_and_adds_a_part(self):
        # A synthetic CPR from the reader's test writer: one instrument track
        # with a MIDI part, and an audio track MIDI cannot hold.
        make_cpr = r'''
import { cubaseProject, uint } from './test/cubase-fixture.mjs'
const bytes = cubaseProject(4, {}, w => {
  w.a.put(uint(2))
  w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(1920, 1920); w.midiPart('Riff', [() => w.note(0, 60, 100, 480)]) })])
  w.track('MAudioTrackEvent', 'Vox', [
    () => w.audio(0, 48000, 0, () => w.clip('Take', 'take.wav'), { name: 'Lead', volume: 0.5, muted: true, fadeIn: [[0, 0], [12000, 1]] }),
    () => w.audio(3840, 48000, 0, () => w.clip('Take 2', 'take2.wav')),
  ])
})
process.stdout.write(bytes.toString('base64'))
'''
        cpr = subprocess.run([NODE, "--input-type=module", "-e", make_cpr], cwd=COMPANION,
                             capture_output=True, text=True, check=True).stdout
        song = self.editor("import", name="session.cpr", data=cpr)
        self.assertEqual(song["kind"], "cubase")
        target = {"project_id": song["id"]}
        self.assertEqual(self.act("set_keeper_access", **target, keeper="arranger", enabled=True)["status"], "confirmed")
        inspected = self.music("music_inspect", **target)["structuredContent"]["result"]
        self.assertEqual(inspected["kind"], "cubase")
        cubase_tracks = inspected["cubase"]["tracks"]["items"]
        self.assertEqual([(t["index"], t["name"], t["kind"], t["event_count"]) for t in cubase_tracks],
                         [(0, "Keys", "Instrument", 1), (1, "Vox", "Audio", 2)])
        events = self.music("music_read_events", project_id=song["id"], revision=inspected["revision"],
                            track_index=1)["structuredContent"]["result"]
        first = events["events"]["items"][0]
        self.assertEqual((first["type"], first["start_tick"], first["end_tick"], first["name"], first["clip"], first["muted"],
                          first["volume_db"], first["fade_in_s"]), ("audio", 0, 960, "Lead", "Take", True, -6.02, 0.25))
        later = self.music("music_read_events", project_id=song["id"], revision=inspected["revision"], track_index=1,
                           start_tick=1920, end_tick=7680)["structuredContent"]["result"]
        self.assertEqual([e["start_tick"] for e in later["events"]["items"]], [3840])
        missing = self.music("music_read_events", project_id=song["id"], revision=inspected["revision"], track_index=9)
        self.assertTrue(missing["isError"])
        keys = inspected["tracks"]["items"][0]
        self.assertEqual((keys["name"], keys["editable"], keys["note_count"]), ("Keys", False, 1))
        pinned = {**target, "revision": inspected["revision"]}
        read = self.music("music_read_notes", **pinned, part_id=keys["id"])["structuredContent"]["result"]
        self.assertEqual([(n["pitch"], n["tick"]) for n in read["notes"]["items"]], [(60, 1920)])
        self.assertNotIn(cpr, json.dumps(read))
        phrase = {**pinned, "new_part": {"name": "Bass", "program": 33},
                  "notes": [{"tick": 1920, "duration": 480, "pitch": 36, "velocity": 90}]}
        saved = self.music("music_add_phrase", **phrase)
        self.assertFalse(saved["isError"], saved)
        reopened = self.editor("open", id=song["id"])
        self.assertEqual([part["name"] for part in reopened["parts"]], ["Bass"])
        exported = self.editor("export", id=song["id"], format="original")
        self.assertEqual(exported["data"], cpr)

    def test_keeper_arranges_gp_score_and_editor_reopens_the_revision(self):
        # The GP reader renders the score to MIDI. Exercise real track/channel
        # projection and prove the added part is independent of the source.
        make_score = r'''
import * as alphaTab from '@coderline/alphatab'
import { readScore } from './score-reader.mjs'
const { score } = readScore(String.raw`\tempo 80 \track "Rhythm guitar" \ro :4 0.6 r r r | \tempo 120 \ts 3 4 \rc 2 2.6 r r`)
process.stdout.write(Buffer.from(new alphaTab.exporter.Gp7Exporter().export(score)).toString('base64'))
'''
        gp = subprocess.run([NODE, "--input-type=module", "-e", make_score], cwd=COMPANION,
                            capture_output=True, text=True, check=True).stdout
        song = self.editor("import", name="rehearsal.gp", data=gp)
        target = {"project_id": song["id"]}
        self.assertEqual(self.act("set_keeper_access", **target, keeper="arranger", enabled=True)["status"], "confirmed")
        inspected = self.music("music_inspect", **target)["structuredContent"]["result"]
        backing = inspected["tracks"]["items"][0]
        pinned = {**target, "revision": inspected["revision"]}
        self.assertFalse(backing["editable"])
        read = self.music("music_read_notes", **pinned, part_id=backing["id"])["structuredContent"]["result"]
        first, ppq = read["notes"]["items"][0], read["ppq"]
        self.assertEqual((first["pitch"], first["tick"]), (40, 0))
        self.assertEqual([(t["tick"], t["tempo_bpm"], t["meter"]["numerator"]) for t in read["timing"]["items"]][:2], [(0, 80, 4), (4 * ppq, 120, 3)])
        # Bar 2 is played twice, and is bar 2 each time.
        self.assertEqual([(n["bar"], n["beat"], n["tick"]) for n in read["notes"]["items"]],
                         [(1, 1, 0), (2, 1, 4 * ppq), (1, 1, 7 * ppq), (2, 1, 11 * ppq)])
        self.assertNotIn(gp, json.dumps(read))

        notes = [{"tick": 0, "duration": 3 * ppq // 4, "pitch": 40, "velocity": 85},
                 {"tick": ppq, "duration": ppq // 3, "pitch": 43, "velocity": 80}]
        self.assertTrue(self.music("music_add_phrase", **pinned, part_id=backing["id"], notes=notes)["isError"])
        self.assertTrue(self.music("music_edit_notes", **pinned, part_id=backing["id"], start_tick=0, end_tick=ppq, notes=[])["isError"])
        phrase = {**pinned, "new_part": {"name": "Bass", "program": 33}, "notes": notes}
        saved = self.music("music_add_phrase", **phrase)
        self.assertFalse(saved["isError"], saved)
        receipt = saved["structuredContent"]["result"]
        self.assertEqual(receipt["added_notes"], len(notes))
        stale = self.music("music_add_phrase", **phrase)
        self.assertTrue(stale["isError"])
        self.assertEqual(stale["_meta"]["io.github.jeong-sik/masc.lane.failure"],
                         {"class": "workflow_rejection", "effect": "proven_pre_effect"})
        self.assertEqual(stale["structuredContent"]["result"]["code"], "conflict")

        current = {**target, "revision": receipt["revision"], "part_id": receipt["part_id"]}
        # The first note in this batch fits. Its sibling overlaps the existing
        # bass note, so neither may become visible to the editor.
        rejected = self.music("music_add_phrase", **current, notes=[{**notes[0], "tick": 4 * ppq}, notes[0]])
        self.assertTrue(rejected["isError"])
        roll = self.music("music_read_notes", **current, offset=1)["structuredContent"]["result"]["notes"]
        self.assertEqual((roll["total"], [note["pitch"] for note in roll["items"]]), (2, [43]))
        opened = self.editor("open", id=song["id"])
        self.assertEqual(opened["revision"], receipt["revision"])
        self.assertEqual(opened["parts"][0]["notes"], notes)
        self.assertEqual(opened["parts"][0]["program"], 33)
        self.assertNotIn(opened["parts"][0]["channel"], opened["tracks"][0]["channels"])
        drums = self.music("music_add_phrase", **target, revision=opened["revision"],
                           new_part={"name": "Drums", "percussion": True}, notes=[{**notes[0], "pitch": 36}])
        self.assertFalse(drums["isError"], drums)
        drum_id = drums["structuredContent"]["result"]["part_id"]
        saved = self.editor("open", id=song["id"])
        kit = next(p for p in saved["parts"] if p["id"] == drum_id)
        # The score has no drums, whose kit these could share.
        self.assertEqual((kit["channel"], kit["program"], kit["notes"][0]["pitch"]), (9, 0, 36))
        self.assertEqual(self.editor("export", id=song["id"], format="original")["data"], gp)

        selected = {**target, "request_id": "gp-bars-1-2"}
        selection = {**selected, "expected_revision": saved["revision"], "part_id": backing["id"], "keeper": "arranger",
                     "instruction": "Answer the guitar in bar two", "start_tick": ppq * 4, "end_tick": ppq * 14}
        self.assertEqual(self.act("request_arrangement", **selection)["result"]["state"], "requested")
        source = self.music("music_get_arrangement", **selected)["structuredContent"]["result"]["source"]
        self.assertEqual([(n["pitch"], n["tick"]) for n in source["notes"]["items"]],
                         [(42, ppq * 4), (40, ppq * 7), (42, ppq * 11)])
        self.assertEqual([(b["number"], b["start_tick"], b["end_tick"]) for b in source["bars"]["items"]],
                         [(2, ppq * 4, ppq * 7), (1, ppq * 7, ppq * 11), (2, ppq * 11, ppq * 14)])
        timing = source["timing"]["items"]
        self.assertEqual([(t["tick"], t["meter"]["numerator"], t["tempo_bpm"]) for t in timing],
                         [(4 * ppq, 3, 120), (7 * ppq, 4, 80), (11 * ppq, 3, 120)])
        page = self.music("music_get_arrangement", **selected, timing_offset=1, bars_offset=2)["structuredContent"]["result"]["source"]
        self.assertEqual(page["timing"]["items"], timing[1:])
        self.assertEqual(page["bars"]["items"], source["bars"]["items"][2:])
        self.assertEqual(page["notes"], source["notes"])
        response = self.music("music_propose_arrangement", **selected, new_part={"name": "Answer", "program": 33},
                              notes=[{**notes[0], "tick": ppq * 4}])
        self.assertFalse(response["isError"], response)
        self.assertEqual(self.editor("open", id=song["id"])["revision"], saved["revision"])
        settled = self.act("apply_arrangement", **selected)["result"]
        self.assertEqual(settled["state"], "applied")
        applied = self.editor("open", id=song["id"])
        self.assertEqual(applied["revision"], settled["applied_revision"])
        self.assertEqual(applied["parts"][-1]["notes"], [{**notes[0], "tick": ppq * 4}])
        self.assertEqual(self.editor("export", id=song["id"], format="original")["data"], gp)

    def shared_riff(self):
        """A bass with a program of its own, drums, and a lead of nothing but notes."""
        make_song = r'''
import { exportMidiSource, midiSourceFromTracks } from './midi-source.mjs'
const channel = (tick, ...bytes) => ({ tick, kind: 'channel', bytes }), end = { tick: 5760, kind: 'meta', type: 0x2f, data: [] }
const played = (number, notes) => notes.flatMap(([tick, key, length]) => [channel(tick, 0x90 | number, key, 90), channel(tick + length, 0x80 | number, key, 40)])
  .sort((a, b) => a.tick - b.tick)
const riff = [[0, 40], [480, 40], [960, 43], [1440, 45], [1920, 40], [2880, 38], [3840, 40]].map(([tick, key]) => [tick, key, 240])
const song = midiSourceFromTracks([[channel(0, 0xc1, 33), ...played(1, riff), end], [channel(0, 0xc9, 25), ...played(9, [[0, 38, 120]]), end],
  [...played(2, [[0, 64, 960], [1680, 67, 480], [1920, 72, 240]]), end]], { ppq: 480 })
process.stdout.write(Buffer.from(exportMidiSource(song)).toString('base64'))
'''
        midi = subprocess.run([NODE, "--input-type=module", "-e", make_song], cwd=COMPANION, capture_output=True, text=True, check=True).stdout
        song = self.editor("import", name="riff.mid", data=midi)
        self.act("set_keeper_access", project_id=song["id"], keeper="arranger", enabled=True)

        def music(tool, revision, **arguments):
            reply = self.music(tool, project_id=song["id"], revision=revision, **arguments)
            self.assertFalse(reply["isError"], reply)
            return reply["structuredContent"]["result"]

        def refusal(tool, revision, **arguments):
            reply = self.music(tool, project_id=song["id"], revision=revision, **arguments)["structuredContent"]
            self.assertEqual(reply["status"], "failed_before_effect", reply)
            return reply["result"]

        def tracks():
            items = self.music("music_inspect", project_id=song["id"])["structuredContent"]["result"]["tracks"]["items"]
            return {track["name"]: track for track in items}
        return song, music, refusal, tracks

    def test_keeper_corrects_a_song_and_leaves_the_rest_as_it_was(self):
        song, music, refusal, tracks = self.shared_riff()
        bass = next(iter(tracks().values()))
        self.assertEqual((bass["editable"], bass["instrument"], bass["level"], bass["pan"]), (True, "Electric Bass (finger)", 100, 64))
        bar_two = {"part_id": bass["id"], "start_tick": 1920, "end_tick": 3840}
        read = music("music_read_notes", song["revision"], **bar_two)
        self.assertEqual([(n["bar"], n["beat"], n["pitch"]) for n in read["notes"]["items"]], [(2, 1, 40), (2, 3, 38)])
        first, second = [{k: n[k] for k in ("tick", "duration", "pitch", "velocity")} for n in read["notes"]["items"]]
        fixed = {**bar_two, "notes": [{**first, "velocity": 110}, {**second, "duration": 480}, {**first, "tick": 3360, "pitch": 45}], "remove_count": 0}
        edit = "music_edit_notes"
        self.assertIn("in the range", refusal(edit, song["revision"], **bar_two, notes=[{**first, "tick": 0}], remove_count=2)["message"])
        clash = refusal(edit, song["revision"], **bar_two, notes=[first, {**first, "tick": 2000}], remove_count=1)["message"]
        self.assertTrue(all(word in clash for word in ("2000", "1920", bass["name"])), clash)
        self.assertTrue(self.music(edit, keeper="other", project_id=song["id"], revision=song["revision"], **fixed)["isError"])
        self.assertEqual(self.editor("open", id=song["id"])["revision"], song["revision"])

        saved = music(edit, song["revision"], **fixed)
        self.assertEqual((saved["added"], saved["changed"], saved["removed"]), (1, 2, 0))
        before = {note["id"]: note for note in song["tracks"][0]["notes"]}
        after = {note["id"]: note for note in self.editor("open", id=song["id"])["tracks"][0]["notes"]}
        changed = [after[id] for id, note in before.items() if after[id] != note]
        self.assertEqual([(n["tick"], n["velocity"], n["duration"]) for n in changed], [(1920, 110, 240), (2880, 90, 480)])
        self.assertEqual([(after[id]["tick"], after[id]["pitch"]) for id in after.keys() - before.keys()], [(3360, 45)])
        self.assertEqual(refusal(edit, song["revision"], **bar_two, notes=[], remove_count=3)["code"], "conflict")
        # Giving a range back as it is saves nothing.
        self.assertEqual(music(edit, saved["revision"], **fixed)["revision"], saved["revision"])
        # A note can come where one sounded that is not given back.
        later = music(edit, saved["revision"], **bar_two, notes=[{**first, "tick": first["tick"] + 60}], remove_count=3)
        self.assertEqual((later["added"], later["removed"]), (1, 3))

    def test_keeper_takes_away_only_what_it_says_and_an_empty_track_stays(self):
        song, music, refusal, tracks = self.shared_riff()
        lead = list(tracks().values())[2]
        bar_two = {"part_id": lead["id"], "start_tick": 1920, "end_tick": 3840}
        # As after reading one page of a range that has more, and with notes in mind that are not there.
        for count in (0, 2):
            self.assertIn("remove_count to 1", refusal("music_edit_notes", song["revision"], **bar_two, notes=[], remove_count=count)["message"])
        self.assertEqual(self.editor("open", id=song["id"])["revision"], song["revision"])
        # The note that sounds on into the range started before it.
        cleared = music("music_edit_notes", song["revision"], **bar_two, notes=[], remove_count=1)
        held = music("music_read_notes", cleared["revision"], **bar_two)["notes"]["items"]
        self.assertEqual([(n["tick"], n["pitch"]) for n in held], [(1680, 67)])

        sounding = music("music_edit_track", cleared["revision"], part_id=lead["id"], program=30, level=80)
        emptied = music("music_edit_notes", sounding["revision"], part_id=lead["id"], start_tick=0, end_tick=5760, notes=[], remove_count=2)
        empty = tracks()[lead["name"]]
        self.assertEqual((empty["id"], empty["note_count"], empty["program"], empty["level"]), (lead["id"], 0, 30, 80))
        again = music("music_add_phrase", emptied["revision"], part_id=lead["id"], notes=[{"tick": 480, "duration": 240, "pitch": 71, "velocity": 70}])
        self.assertEqual([(n["tick"], n["pitch"]) for n in music("music_read_notes", again["revision"], part_id=lead["id"])["notes"]["items"]], [(480, 71)])

        # The notes of an added part change the same way, and the part beside it stays.
        three = [{"tick": tick, "duration": 240, "pitch": 64, "velocity": 70} for tick in (0, 480, 960)]
        for name in ("Pad", "Bells"):
            again = music("music_add_phrase", again["revision"], new_part={"name": name, "program": 89}, notes=three)
        music("music_edit_notes", again["revision"], part_id=tracks()["Pad"]["id"], start_tick=0, end_tick=960,
              notes=[{**three[0], "velocity": 99}], remove_count=1)
        parts = self.editor("open", id=song["id"])["parts"]
        self.assertEqual([[(n["tick"], n["velocity"]) for n in part["notes"]] for part in parts],
                         [[(0, 99), (960, 70)], [(0, 70), (480, 70), (960, 70)]])

    def test_keeper_sets_how_tracks_and_parts_sound(self):
        song, music, refusal, tracks = self.shared_riff()
        bass, _, lead = tracks().values()
        track = lambda revision, id, **sound: music("music_edit_track", revision, part_id=id, **sound)["revision"]
        saved = track(track(song["revision"], lead["id"], pan=90), bass["id"], program=35, level=80)
        for name, notes in (("Pad", [(0, 64)]), ("Bells", [(960, 76)])):
            saved = music("music_add_phrase", saved, new_part={"name": name, "program": 89},
                          notes=[{"tick": tick, "duration": 480, "pitch": pitch, "velocity": 70} for tick, pitch in notes])["revision"]
        saved = track(saved, tracks()["Pad"]["id"], name="Strings", program=48, pan=20)
        now = tracks()
        self.assertEqual([(t["name"], t["instrument"], t["level"], t["pan"]) for t in now.values() if t["id"] != song["tracks"][1]["id"]],
                         [("Strings", "String Ensemble 1", 100, 20), ("Bells", "Pad 2 (warm)", 100, 64),
                          (bass["name"], "Fretless Bass", 80, 64), (lead["name"], "Acoustic Grand Piano", 100, 90)])
        self.assertEqual(now[bass["name"]]["file_program"], 33)
        refusal("music_edit_track", saved, part_id=bass["id"], name="Other")
        refusal("music_remove_part", saved, part_id=bass["id"])
        # What is set already is no new version for others to catch up with.
        self.assertEqual(track(saved, now["Strings"]["id"], program=48, level=100), saved)
        self.assertEqual(track(saved, bass["id"], program=35, pan=64), saved)
        # As the file has it, a track has no setting of its own, and the file plays all of its instruments.
        saved = track(saved, bass["id"], program=33, level=100)
        saved = music("music_remove_part", saved, part_id=now["Strings"]["id"])["revision"]
        opened = self.editor("open", id=song["id"])
        self.assertEqual([part["name"] for part in opened["parts"]], ["Bells"])
        self.assertEqual({t["name"]: t["sound"] for t in opened["tracks"] if "sound" in t}, {lead["name"]: {"pan": 90}})
        # An instrument the musician chose for all of a track is not the file's own, also where they are the same.
        chosen = self.editor("save", id=song["id"], revision=saved, sounds={bass["id"]: {"program": 33}})["revision"]
        saved = track(chosen, bass["id"], program=33, level=70)
        self.assertEqual(self.editor("open", id=song["id"])["tracks"][0]["sound"], {"program": 33, "level": 70})

        # Added drums play the kit of the file until they are given one.
        drums = music("music_add_phrase", saved, new_part={"name": "Fill", "percussion": True},
                      notes=[{"tick": 480, "duration": 120, "pitch": 38, "velocity": 80}])
        self.assertNotIn("instrument", tracks()["Fill"])
        track(drums["revision"], drums["part_id"], program=0)
        self.assertEqual((tracks()["Fill"]["percussion"], tracks()["Fill"]["program"]), (True, 0))

    def test_large_track_pages_fit_each_actual_port(self):
        song = self.editor("new", title="Big tracks")
        limit = tomllib.loads((WORKER.parent / "lane.toml").read_text())["resources"]["max_reply_bytes"]
        # Individual rows fit even when an entire editor page cannot.
        ids = ["x" * (limit // 4) + str(i) for i in range(4)]
        parts = [{**song["parts"][0], "id": identifier, "channel": i} for i, identifier in enumerate(ids)]
        self.editor("save", id=song["id"], revision=song["revision"], parts=parts)
        target = {"project_id": song["id"]}
        self.assertEqual(self.act("set_keeper_access", keeper="arranger", enabled=True, **target)["status"],
                         "confirmed")
        for keeper in (False, True):
            offset, seen = 0, []
            while offset is not None:
                if keeper:
                    out = self.music("music_inspect", offset=offset, **target)
                    self.assertFalse(out["isError"])
                    view = out["structuredContent"]
                else:
                    view = self.act("inspect", offset=offset, **target)
                tracks = view["result"]["tracks"]
                self.assertEqual(tracks["offset"], len(seen))
                self.assertTrue(tracks["items"])
                seen.extend(row["id"] for row in tracks["items"])
                offset = tracks["next_offset"]
            self.assertEqual(seen, ids)

    def test_an_unreturnable_later_track_does_not_consume_the_prefix(self):
        song = self.editor("new", title="Readable prefix")
        limit = tomllib.loads((WORKER.parent / "lane.toml").read_text())["resources"]["max_reply_bytes"]
        ids = ["a" * 35000, "b" * 35000, "c" * limit]
        parts = [{**song["parts"][0], "id": identifier, "channel": i} for i, identifier in enumerate(ids)]
        self.editor("save", id=song["id"], revision=song["revision"], parts=parts)
        target = {"project_id": song["id"]}
        first = self.act("inspect", offset=0, **target)
        self.assertEqual(first["status"], "confirmed")
        tracks = first["result"]["tracks"]
        self.assertEqual([row["id"] for row in tracks["items"]], ids[:2])
        self.assertEqual(tracks["next_offset"], 2)
        self.assertEqual(self.act("set_keeper_access", keeper="arranger", enabled=True, **target)["status"],
                         "confirmed")
        stopped = self.act("inspect", offset=tracks["next_offset"], **target)
        self.assertEqual(stopped["status"], "failed_before_effect")
        self.assertEqual(self.act("list")["result"]["items"][0]["id"], song["id"])

    def test_a_window_scan_uses_one_open_and_keeps_the_next_reply_aligned(self):
        policy = tomllib.loads((WORKER.parent / "projection.toml").read_text())
        count = policy["notes_per_page"] * 2 + 1
        song = self.editor("new", title="Window scan")
        notes = [{"pitch": 40, "tick": i * 12, "duration": 10, "velocity": 111} for i in range(count)]
        part = {**song["parts"][0], "notes": notes}
        saved = self.editor("save", id=song["id"], revision=song["revision"], parts=[part])
        target = {"project_id": song["id"], "request_id": "long-source"}
        self.act("set_keeper_access", project_id=song["id"], keeper="arranger", enabled=True)
        log = Path(self.scratch.name) / "opens"
        self.intercept_editor(before="if (request.op === 'open') (await import('node:fs')).appendFileSync("
                              + json.dumps(str(log)) + ", 'open\\n')")
        selected = self.act("request_arrangement", **target, expected_revision=saved["revision"], part_id=part["id"],
                            start_tick=0, end_tick=count * 12, keeper="arranger", instruction="베이스")
        self.assertEqual(selected["status"], "confirmed")
        self.assertEqual(log.read_text().splitlines(), ["open"])
        offset, ticks = 0, []
        while offset is not None:
            result = self.music("music_get_arrangement", **target, offset=offset)
            window = result["structuredContent"]["result"]["source"]["notes"]
            ticks.extend(row["tick"] for row in window["items"])
            offset = window["next_offset"]
        self.assertEqual(ticks, [row["tick"] for row in notes])
        self.assertEqual(self.act("inspect", project_id=song["id"])["result"]["revision"], saved["revision"])

    def test_a_window_scan_finds_each_tempo_without_rereading_the_map(self):
        song, *_ = self.shared_riff()
        part = self.editor("open", id=song["id"])["tracks"][0]["id"]
        # The last two events share a tick, where the later one is in force.
        events, last = 512, 510
        log = Path(self.scratch.name) / "reads"
        self.intercept_editor(
            before="if (globalThis.reads !== undefined) (await import('node:fs')).writeFileSync("
                   + json.dumps(str(log)) + ", String(globalThis.reads))",
            after="if (request.op === 'open') { globalThis.reads = 0; value.tempos = Array.from({ length: " + str(events)
                  + " }, (_, i) => ({ get tick() { globalThis.reads++; return Math.min(i, " + str(last)
                  + ") }, bpm: 60 + i })) }")
        target = {"project_id": song["id"], "request_id": "many-tempos"}
        selected = self.act("request_arrangement", **target, expected_revision=song["revision"], part_id=part,
                            start_tick=0, end_tick=events, keeper="arranger", instruction="베이스")
        self.assertEqual(selected["status"], "confirmed")
        # The next open publishes how often the scan read an event's tick.
        self.act("inspect", project_id=song["id"])
        # One pass finds the changes. Each is then found by halving the map.
        self.assertLessEqual(int(log.read_text()), events * (events.bit_length() + 2))
        offset, tempos = 0, {}
        while offset is not None:
            view = self.music("music_get_arrangement", **target, timing_offset=offset)
            window = view["structuredContent"]["result"]["source"]["timing"]
            tempos.update((row["tick"], row["tempo_bpm"]) for row in window["items"])
            offset = window["next_offset"]
        self.assertEqual(tempos, {tick: 60 + tick for tick in range(last)} | {last: 60 + events - 1})

    def test_saved_note_with_unrenderable_receipt_is_not_a_pre_effect_rejection(self):
        song = self.editor("new", title="Long part ID")
        # Legal in the editor. One such track is larger than the Lane frame.
        limit = tomllib.loads((WORKER.parent / "lane.toml").read_text())["resources"]["max_reply_bytes"]
        part = {**song["parts"][0], "id": "x" * limit}
        before = self.editor("save", id=song["id"], revision=song["revision"], parts=[part])
        receipt = self.act("add_note", project_id=song["id"], revision=before["revision"],
                           part_id=part["id"], pitch=40, tick=120, duration=240, velocity=100)
        stored = self.editor("open", id=song["id"])
        self.assertNotEqual(stored["revision"], before["revision"])
        self.assertEqual(len(stored["parts"][0]["notes"]), 1)
        self.assertEqual(receipt["status"], "outcome_unknown")
        self.assertEqual(receipt["result"]["code"], "unavailable")
        # Reopen the companion on a clean stream after it broke on a row.
        self.assertEqual(self.act("list")["result"]["items"][0]["id"], song["id"])

    def test_keeper_hears_that_a_save_may_have_been_made(self):
        song, _, _, tracks = self.shared_riff()
        bass = next(iter(tracks().values()))["id"]
        disk = "throw Object.assign(new Error('Disk'), { code: 'EIO', studioSaveDisposition: 'unconfirmed' })"
        unreadable = "Object.defineProperty(value, 'revision', { get() { throw new Error('Lost receipt') } })"
        unreadable_error = "throw { get studioSaveDisposition() { throw new Error('Lost disposition') } }"
        for tick, how in ((0, "process.exit(1)"), (480, disk), (960, unreadable),
                          (1440, "throw null"), (1920, unreadable_error)):
            self.lose_answers_to_saves(how)
            lost = self.music("music_edit_notes", project_id=song["id"], revision=self.editor("open", id=song["id"])["revision"],
                              part_id=bass, start_tick=tick, end_tick=tick + 1, notes=[], remove_count=1)
            self.assertEqual(lost["structuredContent"]["status"], "outcome_unknown")
            self.assertEqual(lost["_meta"]["io.github.jeong-sik/masc.lane.failure"],
                             {"class": "runtime_failure", "effect": "effect_outcome_unknown"})
        self.assertEqual([note["tick"] for note in self.editor("open", id=song["id"])["tracks"][0]["notes"]], [2880, 3840])
        # A MIDI file that the TUI keeps has no place for a setting: that save was surely not made.
        (self.root / "song.json").write_text(json.dumps(self.editor("open", id=song["id"])["midi"]))
        native = next(p["id"] for p in self.editor("list")["projects"] if p["id"].startswith("native-"))
        self.act("set_keeper_access", project_id=native, keeper="arranger", enabled=True)
        refused = self.music("music_edit_track", project_id=native, revision=self.editor("open", id=native)["revision"], part_id=bass, level=80)
        self.assertEqual(refused["structuredContent"]["status"], "failed_before_effect", refused)

    def arrangement(self):
        song = self.editor("new", title="Practice")
        target = {"project_id": song["id"], "request_id": "studio-request"}
        part = song["parts"][0]["id"]
        source = self.act("add_note", project_id=song["id"], part_id=part, revision=song["revision"],
                          pitch=40, tick=120, duration=240, velocity=100)["result"]
        selection = {**target, "expected_revision": source["revision"], "part_id": part, "keeper": "arranger",
                     "start_tick": 240, "end_tick": 960, "instruction": "민감한 리프에 베이스"}
        notes = [{"tick": 240, "duration": 360, "pitch": 40, "velocity": 88},
                 {"tick": 800, "duration": 160, "pitch": 43, "velocity": 75}]
        proposal = {**target, "notes": notes, "new_part": {"name": "Bass", "program": 33}}
        self.assertEqual(self.act("request_arrangement", **selection)["result"]["code"], "forbidden")
        self.act("set_keeper_access", project_id=song["id"], keeper="arranger", enabled=True)
        request = self.act("request_arrangement", **selection)
        self.assertEqual(request["result"]["state"], "requested", request)
        return target, selection, proposal

    def test_assigned_range_audition_accept_and_recovery_from_lost_save_receipt(self):
        target, selection, proposal = self.arrangement()
        # A source note already sounding at the left edge belongs to the selection.
        view = self.music("music_get_arrangement", **target)["structuredContent"]["result"]
        self.assertEqual([n["tick"] for n in view["source"]["notes"]["items"]], [120])
        self.assertEqual(self.act("request_arrangement", **selection)["result"]["state"], "requested")
        self.assertEqual(self.act("request_arrangement", **{**selection, "start_tick": 0})["result"]["code"], "conflict")
        self.act("set_keeper_access", project_id=target["project_id"], keeper="other", enabled=True)
        self.assertEqual(self.music("music_get_arrangement", **target, keeper="other")["structuredContent"]["result"]["code"], "forbidden")
        self.assertTrue(self.music("music_propose_arrangement", **proposal, keeper="other")["isError"])
        invalid = {**proposal, "notes": [{**proposal["notes"][1], "duration": 161}]}
        self.assertTrue(self.music("music_propose_arrangement", **invalid)["isError"])
        proposed = self.music("music_propose_arrangement", **proposal)["structuredContent"]["result"]
        self.assertEqual(proposed["state"], "proposed")
        self.assertEqual(proposed, self.music("music_propose_arrangement", **proposal)["structuredContent"]["result"])
        self.assertEqual(self.editor("open", id=target["project_id"])["revision"], selection["expected_revision"])
        page = self.act("list_arrangements", project_id=target["project_id"])["result"]
        self.assertEqual([item["request_id"] for item in page["items"]], [target["request_id"]])
        self.assertNotIn("notes", page["items"][0])
        self.assertNotIn(selection["instruction"], json.dumps(self.observe(), ensure_ascii=False))
        self.act("set_keeper_access", project_id=target["project_id"], keeper="arranger", enabled=False)
        self.assertTrue(self.music("music_get_arrangement", **target)["isError"])

        # The writer commits but exits without handing the receipt to the worker.
        self.lose_answers_to_saves()
        self.assertEqual(self.act("apply_arrangement", **target)["status"], "outcome_unknown")
        self.assertEqual(self.act("get_arrangement", **target)["result"]["state"], "applying")
        # A refusal during recovery cannot disprove the earlier publication.
        project = self.root / ("studio-" + target["project_id"])
        moved = project.rename(project.with_name("moved-project"))
        self.assertEqual(self.act("apply_arrangement", **target)["status"], "outcome_unknown")
        self.assertEqual(self.act("get_arrangement", **target)["result"]["state"], "applying")
        self.assertEqual(self.act("discard_arrangement", **target)["result"]["code"], "conflict")
        moved.rename(project)
        song = self.editor("open", id=target["project_id"])
        self.assertEqual(song["parts"][-1]["notes"], proposal["notes"])
        self.assertEqual(song["parts"][-1]["channel"], proposed["channel"])
        # The current head moved but without the permanent CAS successor
        # its owner is unknown. Never turn that into a verified rejection.
        successor = project / ("next-" + selection["expected_revision"])
        stored = successor.rename(project / "lost-successor")
        self.assertEqual(self.act("apply_arrangement", **target)["status"], "outcome_unknown")
        self.assertEqual(self.act("get_arrangement", **target)["result"]["state"], "applying")
        self.assertEqual(self.act("discard_arrangement", **target)["result"]["code"], "conflict")
        stored.rename(successor)
        # Even after an unrelated save removes the new part, recovery consults
        # the original CAS successor and cannot publish the same part twice.
        changed = self.editor("save", id=song["id"], revision=song["revision"], parts=song["parts"][:-1])
        settled = self.act("apply_arrangement", **target)["result"]
        self.assertEqual((settled["state"], settled["applied_revision"]), ("applied", song["revision"]))
        self.assertEqual(self.act("apply_arrangement", **target)["result"], settled)
        self.assertEqual(self.editor("open", id=song["id"])["revision"], changed["revision"])

    def test_rejected_first_save_leaves_the_proposal_discardable(self):
        target, _, proposal = self.arrangement()
        self.assertFalse(self.music("music_propose_arrangement", **proposal)["isError"])
        project = self.root / ("studio-" + target["project_id"])
        project.rename(project.with_name("moved-project"))
        response = self.act("apply_arrangement", **target)
        self.assertEqual(response["status"], "failed_before_effect")
        self.assertEqual(self.act("get_arrangement", **target)["result"]["state"], "proposed")
        self.assertEqual(self.act("discard_arrangement", **target)["result"]["state"], "discarded")

    def test_conflicting_edit_preserves_proposal_and_discard_never_changes_song(self):
        target, selection, proposal = self.arrangement()
        self.assertFalse(self.music("music_propose_arrangement", **proposal)["isError"])
        song = self.editor("open", id=target["project_id"])
        changed = self.editor("save", id=song["id"], revision=song["revision"],
                              parts=[{**song["parts"][0], "name": "Guitar take two"}])
        self.assertEqual(self.act("apply_arrangement", **target)["result"]["code"], "conflict")
        self.assertEqual(self.act("get_arrangement", **target)["result"]["state"], "proposed")
        self.assertEqual(self.act("discard_arrangement", **target)["result"]["state"], "discarded")
        self.assertEqual(self.act("discard_arrangement", **target)["result"]["state"], "discarded")
        self.assertTrue(self.music("music_propose_arrangement", **proposal)["isError"])
        self.assertEqual(self.act("apply_arrangement", **target)["result"]["code"], "conflict")
        self.assertEqual(self.editor("open", id=song["id"])["revision"], changed["revision"])
        fresh = {**selection, "expected_revision": changed["revision"], "request_id": "fresh-range"}
        self.assertEqual(self.act("request_arrangement", **fresh)["result"]["state"], "requested")
        self.assertFalse(self.music("music_propose_arrangement", **{**proposal, "request_id": fresh["request_id"]})["isError"])
        self.assertEqual(self.act("apply_arrangement", project_id=song["id"], request_id=fresh["request_id"])["result"]["state"], "applied")

    def test_operator_records_dashboard_event_and_refuses_private_fields(self):
        fields = {"event": "note_drag", "outcome": "ignored", "reason": "read_only"}
        for invalid in ({**fields, "surface": "tui"}, {**fields, "project_id": "Private"},
                        {**fields, "reason": "Private"}, {**fields, "outcome": "ok"}):
            self.assertEqual(self.act("record_diagnostic", **invalid)["status"], "failed_before_effect")
        self.assertEqual(self.act("list_diagnostics")["result"]["rows"], [])
        self.assertTrue(self.music("record_diagnostic", **fields)["isError"])
        result = self.act("record_diagnostic", **fields)
        self.assertEqual(result, {"status": "confirmed", "result": {"recorded": True}})
        event, = self.act("list_diagnostics")["result"]["rows"]
        self.assertEqual(event["fields"], {"surface": "dashboard", **fields})
        self.assertEqual(self.observe()["rows"][1], event)

    def test_companion_diagnostic_appears_on_lane_when_project_library_is_unreadable(self):
        fields = {"surface": "dashboard", "event": "cpr_open", "outcome": "error", "reason": "invalid_container"}
        run = subprocess.run([sys.executable, "-B", str(COMPANION / "studio_diagnostics.py"), str(self.root)],
                             input=json.dumps(fields), text=True, capture_output=True, check=True)
        self.assertEqual(json.loads(run.stdout), {"ok": True})
        library, event = self.observe()["rows"]
        self.assertEqual(library["fields"], {"total": 0})
        self.assertEqual((event["kind"], event["lane_id"], event["fields"]), ("event", "music/diagnostics", fields))
        self.assertEqual(self.act("list_diagnostics")["result"]["rows"], [event])

        song = self.editor("new", title="Private title")
        (self.root / ("studio-" + song["id"]) / "info.json").write_text("Broken private metadata")
        self.shutdown()
        self.worker = self.start_worker(COMPANION)
        library, observed = self.observe()["rows"]
        self.assertEqual(library["fields"], {"status": "unavailable"})
        self.assertEqual(observed, event)
        self.assertEqual(self.act("list_diagnostics")["result"]["rows"], [event])

    def test_damaged_diagnostics_do_not_hide_library_or_expose_raw_contents(self):
        song = self.editor("new", title="Private title")
        store = self.root / ".studio-diagnostics"
        store.mkdir()
        (store / "events.sqlite3").write_bytes(b"Private diagnostic corruption")
        library, status = self.observe()["rows"]
        self.assertEqual(library["fields"], {"total": 1})
        self.assertEqual((status["lane_id"], status["fields"]), ("music/diagnostics", {"status": "unavailable"}))
        self.assertEqual(self.observe()["rows"][1], status)
        result = self.act("list_diagnostics")
        self.assertEqual(result["result"]["code"], "unavailable")
        self.assertNotIn("Private", json.dumps(result))
        (self.root / ("studio-" + song["id"]) / "info.json").write_text("Broken private metadata")
        response = self.rpc("tools/call", name="lane_observe", arguments={"binding": {"sources": []}, "sources": []})
        self.assertTrue(response["isError"])
        self.assertEqual(response["content"][0]["text"], "Music Studio library count is unavailable")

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

    def import_wav(self):
        source = io.BytesIO()
        with wave.open(source, "wb") as wav:
            wav.setparams((1, 2, 48000, 0, "NONE", ""))
            wav.writeframes(bytes(range(64)))
        encoded = base64.b64encode(source.getvalue()).decode()
        return encoded, self.editor("import", name="take.wav", data=encoded)

    def test_keeper_wav_edit_is_visible_in_studio_and_preserves_the_recording(self):
        encoded, song = self.import_wav()
        target = {"project_id": song["id"]}
        edit = dict(**target, revision=song["revision"], start_frame=4, end_frame=20,
                    gain_db=-2.5, fade_in_frames=2, fade_out_frames=3)
        self.assertTrue(self.music("music_edit_audio", **edit)["isError"])
        self.assertEqual(self.act("set_keeper_access", **target, keeper="arranger", enabled=True)["status"], "confirmed")
        applied = self.music("music_edit_audio", **edit)
        self.assertFalse(applied["isError"])
        audio = applied["structuredContent"]["result"]["audio"]
        self.assertEqual((audio["edit"]["startFrame"], audio["edit"]["endFrame"]), (4, 20))
        self.assertEqual(self.editor("open", id=song["id"])["audio"]["edit"], audio["edit"])
        self.assertEqual(self.music("music_edit_audio", **edit)["structuredContent"]["result"]["code"], "conflict")
        self.assertNotIn(encoded, json.dumps(applied))
        self.assertEqual(self.editor("export", id=song["id"], format="original")["data"], encoded)

    def test_private_audio_edit_shares_revision_and_omits_sample_data(self):
        encoded, song = self.import_wav()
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
        self.lose_answers_to_saves()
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
