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
        self.air.prepare_panel = True
        self.air.wired_outputs.update({"mic-host-a", "mic-host-b"})
        await self.air.play_track(actor=None,channel="main",track_id=self._second_cinema_song())
        lines=["비 오는 날은 제가 창가에 앉을게요.", "저는 여기서 우산 말리는 소리를 들을게요.",
               "아, 그쪽도 비가 오네요. 우산 끝에서요.", "여긴 곧 그치겠는데요.", "그럼 제가 그쪽으로 갈게요."]
        first=await self.draft(track_id=None,text=lines[0],ask_guest="guest-c")
        await self.review(EDITOR,**first,decision="approve",feedback="창가에 앉고 싶은 마음이 들려요.")
        invite,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(invite["host_text"],lines[0])
        await self.call("guest-c","radio_panel_reply",ask_id=invite["ask_id"],decision="accept",
                        text=lines[1],consent=True)
        choices=await self.panel_choices()
        prep=choices["panel_followup"]
        self.assertNotIn("panel_comment",choices)
        self.assertEqual(prep["basis"],"prepared")
        call=prep["suggested_call"]
        draft=await self.call("host-a",**call,consent=True,text=lines[2])
        await self.review(EDITOR,script_id=draft["script_id"],revision=draft["revision"],
                          decision="approve",feedback="창가에서 우산으로 빗소리가 옮겨 갑니다.")
        second,=(await self.call("guest-c","radio_inbox"))["questions"]
        self.assertEqual(second["host_text"],lines[2])
        self.assertNotEqual(invite["ask_id"],second["ask_id"])
        self.assertEqual(invite["thread_id"],second["thread_id"])
        await self.call("guest-c","radio_panel_reply",ask_id=second["ask_id"],decision="accept",
                        text=lines[3],consent=True)
        played=[await self.next_daily_item() for _ in range(4)]
        self.assertEqual([item["text"] for item in played],lines[:4])
        self.assertNotIn("panel_comment",await self.panel_choices())
        self.now=played[-1]["ends_at"]
        await self.air.tick()
        options=await self.panel_choices()
        solo=options["panel_comment"]["suggested_call"]
        self.assertEqual(solo["panel_reply_id"],played[-1]["id"])
        await self.call("host-a",**solo,text=lines[4],consent=False,rejected=True)
        last=await self.call("host-a",**solo,text=lines[4],consent=True)
        self.assertEqual(len(voices),4)
        await self.review(EDITOR,script_id=last["script_id"],revision=last["revision"],decision="approve")
        await self.air.tick()
        played.append(self.store.current_segment("main"))
        self.now=played[-1]["ends_at"]
        await self.air.tick()
        states=[self.store.get_segment(p["id"])["status"] for p in played]
        self.assertTrue(all(s=="finished" for s in states))
        self.assertTrue(all(p["thread_id"]==invite["thread_id"] for p in played))
        self.assertEqual([p["speaker"] for p in played],["host-a","guest-c","host-a","guest-c","host-a"])
        self.assertFalse(any(p["track_id"] for p in played))
        self.assertEqual([i["text"] for i in voices],lines)
        self.assertEqual(self.store.count_open_panel_asks(),0)
        self.assertFalse(self.store.queued_segments())
        result={"version":tag,"prepared":prep.get("guidance"),"offers":sorted(k for k in options if k.startswith("panel_")),
                "invited":2,"open":self.store.count_open_panel_asks(),"playing":[p["text"] for p in played],"status":states,
                "recordings":voices,"same_thread":True,"song_paired":False,"human_written":True}
        if tag=="candidate":
            old=json.loads((out/"previous.json").read_text())
            self.assertEqual(old["recordings"],voices)
        print(json.dumps(result, ensure_ascii=False))
        (out / (tag + ".json")).write_text(json.dumps(result, ensure_ascii=False, indent=2))


if not unittest.TextTestRunner(verbosity=2).run(Demonstration()).wasSuccessful():
    sys.exit(1)
