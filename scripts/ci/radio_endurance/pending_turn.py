"""Replay measured offsets with fictional presenters and stations. No network or media."""
import json,sys,unittest
from pathlib import Path
from dataclasses import replace
from unittest.mock import patch

version, folder=sys.argv[1:]
out=Path(folder)
sys.path.insert(0,str(Path("addons/tests").resolve()))
import test_radio_show_songs as base

class Queue(base.ShowSongTests):
    async def runTest(self):
        booked,_=await self.before_campaign(-35.2284)
        air=self.air
        reel=air.breaks
        spot=next(c for c in reel.short if c.filename=="spot-1630.mp3")
        paid=replace(spot,duration=14.999,rotation=replace(spot.rotation,end=booked+480))
        air.breaks=base.StationBreaks(self.store.audio_dir,[q for q in [*reel.short,*reel.music]if q!=spot]+[paid])
        air.prepare_panel=True
        record=self.store.upsert_track(track_id="HIJKLmnopqr",source=base.TrackSource.YOUTUBE,artist="시험 가수",title="오후",seconds=185)
        play=self.store.current_segment()
        observed=await self.call('host-a','radio_status',channel='main',discussion=True)
        cue=observed["channel"]["next_break"].get("timed_notice")
        self.assertEqual(cue,{"opens_at":booked,"seconds_after_track":0})
        normal=self.voice.synthesize
        async def duration(actor,words,**kwargs):
            file,seconds=await normal(actor,words,**kwargs)
            return file,(38.68 if actor=="guest-c" else 25.58 if "도착" in words else 44.88 if actor=="host-a" else seconds)
        with patch.object(self.voice,"synthesize",duration):
            self.now=booked-51.1341
            intro=await air.speak(actor="host-a",channel="main",text="이어서 듣습니다. {song}.",
                                    consent=True,track_id=record["id"])
            self.now=booked-16.7936
            offer=await air.speak(actor="host-a",channel="main",text="저는 도착하는 순간이 좋아요.",
                                   consent=True,ask_guest="guest-c")
            if self.hold:
                self.store.add_listener_request(channel="main",listener_name="L",query_text="신청",
                                                now=play["ends_at"]-1)
            self.assertEqual(self.store.count_open_panel_asks("main"),1)
            line=await self.boundary()
            response=None
            data=[]
            for _ in range(7):
                if line is None:break
                data.append(dict(actor=line["speaker"],kind=line["kind"],offset=round(line["started_at"]-booked,4),
                                 duration=round(line["duration"],4),spot=line["audio_file"]=="spot-1630.mp3"))
                if not response and line["started_at"]<=booked+54.0011<line["ends_at"]:
                    self.now=booked+54.0011
                    response=await air.panel_reply(actor="guest-c",ask_id=offer["panel_ask"]["ask_id"],
                        consent=True,decision="accept",text="저는 그 바로 전이요.")
                if line["is_panel"]:break
                line=await self.boundary()
            delay=next((q["offset"]for q in data if q["spot"]),None)
            info=dict(rev=version,listener=self.hold,events=data,delay=delay,notice=cue,
                      inbox=self.store.count_pending_requests("main"))
            (out/(version+("-request.json"if self.hold else "-scheduled.json"))).write_text(json.dumps(info,indent=2))
            print("Observed",json.dumps(info),flush=True)
            self.assertEqual(data[0]["spot"],not self.hold and version=="change")
            self.assertEqual(info["inbox"],int(self.hold))
            self.assertEqual([q["duration"]for q in data if q["actor"]!="station"],[44.88,185.0,25.58,38.68])
            if not self.hold:self.assertAlmostEqual(delay,35.2284 if version=="change" else 265.1084,places=3)

cases=unittest.TestSuite()
for listener in [False,True]:
    scenario=Queue("runTest")
    scenario.hold=listener
    cases.addTest(scenario)
result=unittest.TextTestRunner(verbosity=2).run(cases)
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
