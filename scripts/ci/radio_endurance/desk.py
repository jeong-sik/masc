"""Exercise the reviewer and the presenter against the station with a generated spoken exchange."""
import asyncio
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys
import unittest
from array import array

out, tag = Path(sys.argv[1]), sys.argv[2]
sys.path.insert(0, str(Path("addons/tests").resolve()))
from test_radio_desk_panel_turns import PanelTurns, EDITOR


def render(who, words, dest):
    pitch = "34" if who == "host-a" else "63"
    wav = subprocess.check_output(["espeak-ng", "-v", "ko", "-s", "200", "-p", pitch, "--stdout", words])
    subprocess.run(["ffmpeg", "-loglevel", "error", "-nostdin", "-i", "pipe:0", "-af",
                    "apad=whole_dur=6,atrim=duration=6", "-ar", "48000", "-ac", "1",
                    "-c:a", "libmp3lame", "-b:a", "128k", str(dest)], input=wav, check=True)
    dest.chmod(0o600)
    data = subprocess.check_output(["ffmpeg", "-loglevel", "error", "-nostdin", "-i", str(dest),
                                    "-ar", "48000", "-ac", "1", "-f", "s16le", "-"])
    samples = array("h", data)
    peak = max(map(abs, samples))
    assert len(samples) == 288000 and peak > 256
    return dict(samples=len(samples), peak_dbfs=round(20 * math.log10(peak/32768), 2),
                sha256=hashlib.sha256(data).hexdigest(), voice=who, text=words)


class Demonstration(PanelTurns):
    async def runTest(self):
        self.music_review_show()
        self.cfg.write_text(self.cfg.read_text().replace(
            "[station]", "[station]\nexplicit_panel_turns = true\nauto_dj_enabled = false"))
        self.cfg_live.reload_strict()
        voices = []
        async def record(speaker, words, *, eligible=None, **_):
            if eligible is not None and not eligible():
                return None, 0
            name = "spoken_%02d.mp3" % len(voices)
            dest = self.store.audio_dir / name
            meta = await asyncio.to_thread(render, speaker, words, dest)
            voices.append(meta)
            (out / (tag + "-" + name)).write_bytes(dest.read_bytes())
            return name, meta["samples"] / 48000
        self.voice.synthesize = record
        speech, ask, text = await self.aired_panel_pair(finish=False)
        self.assertNotIn("panel_comment", await self.panel_choices())
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        choices = await self.panel_choices()
        offered = sorted(k for k in choices if k.startswith("panel_"))
        result = dict(offers=offered, recordings=voices)
        self.assertEqual(len(voices), 2)
        words = "전 반대예요. 발소리가 뚝 끊기고 나서야 숨을 참았거든요."
        if tag == "before":
            self.assertNotIn("panel_comment", choices)
            params = dict(choices["panel_song_intro"]["suggested_call"], no_reply=True, delivery="scripted")
            refusal = await self.call("host-a", **params, consent=True, text=words, rejected=True)
            result.update(accepted=False, refused=str(refusal)[:320])
            self.assertIsNone(self.store.current_segment())
            self.assertEqual(len(voices), 2)
        else:
            params = choices["panel_comment"]["suggested_call"]
            self.assertEqual(params["panel_reply_id"], self.store.get_panel_ask(ask)["reply_segment_id"])
            for delivery in ("ad_lib", None):
                args = {k:v for k,v in params.items() if k!="delivery"}
                if delivery:
                    args["delivery"] = delivery
                await self.call("host-a", **args, consent=True, text=words, rejected=True)
            draft = await self.call("host-a", **params, text=words, consent=True)
            ref = {k:draft[k] for k in ("script_id", "revision")}
            at_desk = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
            self.assertEqual(at_desk["aired_dialogue"]["latest"]["answer"], text)
            self.assertEqual(len(voices), 2)
            self.assertIsNone(self.store.current_segment())
            approved = await self.review(EDITOR, **ref, decision="approve")
            await self.air.tick()
            now = self.store.current_segment()
            self.assertEqual(now["id"], approved["voice_segment_id"])
            self.assertEqual(now["thread_id"], speech["thread_id"])
            self.assertEqual(now["text"], words)
            self.assertFalse(now["track_id"])
            self.assertEqual(len(voices), 3)
            self.assertEqual(voices[-1]["text"], words)
            self.assertEqual(self.store.count_open_panel_asks(), 0)
            self.assertFalse(self.store.queued_segments())
            self.now = now["ends_at"]
            await self.air.tick()
            self.assertEqual((await self.after_reply())["host_comment"]["text"], words)
            result.update(accepted=True, state=draft["state"], reviewed=True, playing=now["status"],
                          finished=self.store.get_segment(now["id"])["status"],
                          invited=self.store.count_open_panel_asks(), track=now["track_id"])
            self.assertEqual(result["finished"], "finished")
            baseline = json.loads((out / "before.json").read_text())
            self.assertEqual(voices[:2], baseline["recordings"])
        print(json.dumps(result, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(result, ensure_ascii=False, indent=2))


if not unittest.TextTestRunner(verbosity=2).run(Demonstration()).wasSuccessful():
    sys.exit(1)
