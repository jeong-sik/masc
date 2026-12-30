"""Only the timings are from an on-air incident. The two actors, speech and tracks are fixtures."""
import json
import sys
import unittest
from pathlib import Path
out,tag=Path(sys.argv[1]),sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_desk_newsroom import Newsroom,STATION,EDITOR,SegmentKind,FillSource,_kst_ts

class Desk(Newsroom):
    async def runTest(self):
        self.cfg.write_text(STATION.replace("start_hour = 0","start_hour = 2",1))
        self.cfg_live.reload_strict()
        zero=_kst_ts(2,0)
        self.now=zero
        data=[]
        def station_pick(at,seconds):
            part=self.store.enqueue_segment(channel="main",kind=SegmentKind.TRACK,duration=seconds,
                                              speaker="station",track_id=self.track["id"],now=zero+at)
            self.assertTrue(self.store.start_segment(part["id"],zero+at,fill=FillSource.STANDBY))
            return part["id"]
        async def observe(elapsed,total,grant=None):
            self.now=zero+elapsed
            full=await self.call("host-a","radio_status",channel="main")
            quick=await self.call("host-a","radio_status",channel="main",discussion=True)
            guest=await self.call("guest-c","radio_status",channel="main",discussion=True)
            self.assertNotIn("slot_progress",guest["channel"])
            self.assertNotIn("slot_progress",str(self.air.public_on_air("main")))
            actual=full["channel"].get("slot_progress")
            self.assertEqual(quick["channel"].get("slot_progress"),actual)
            item={"read_seconds":elapsed,"tracks_in_playout":total,"host":actual}
            if grant:
                review=await self.call(EDITOR,"radio_scripts",grant=grant)
                self.assertNotIn("slot_progress",str(review["history"]))
                item["editor"]=review.get("slot_progress")
                self.assertEqual(item["editor"],actual)
            if tag=="candidate":
                self.assertEqual(actual["elapsed_seconds"],elapsed)
                self.assertEqual(actual["as_of"],zero+elapsed)
                self.assertEqual(actual["slot_start"],zero)
                self.assertEqual(actual["tracks_started"],total)
            else:self.assertIsNone(actual)
            data.append(item)

        await observe(0,0)
        a=station_pick(29,281)
        self.now=zero+71
        ref=await self.draft(track_id=None,text="두 시입니다. 오늘 첫 곡이에요.")
        grant=self.event(ref)
        self.assertTrue(grant)
        await observe(71,1,grant)
        self.store.finish_segment(a,now=zero+310)
        await observe(310,1,grant)
        b=station_pick(348,436)
        await observe(386,2,grant)
        await self.review(EDITOR,**ref,decision="revise",feedback="방송에 다른 곡이 먼저 나갔어요. 녹음 시보와 순번을 빼 주세요.")
        self.assertFalse(self.voice.calls)
        revised="어제까지 고친 원고를 오늘 열어 봤더니, 첫 줄만 그대로 남았네요."
        result=await self.call("host-a","radio_script_revise",**ref,text=revised,consent=True)
        again=dict(ref,revision=result["revision"])
        await observe(390,2,self.event(again))
        await self.review(EDITOR,**again,decision="approve")
        self.assertEqual(self.voice.calls,[("host-a",revised)])
        self.store.finish_segment(b,now=zero+784)
        self.now=zero+784
        await self.air.tick()
        spoken=self.store.current_segment()
        self.assertEqual(spoken["text"],revised)
        self.now=spoken["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(spoken["id"])["status"],"finished")
        trace=dict(version=tag,samples=data,decision="explicit fixture revise, approve",revision=again["revision"],
                   voice=spoken["text"],on_air=spoken["started_at"]-zero)
        print(trace)
        (out/(tag+".json")).write_text(json.dumps(trace,ensure_ascii=False,indent=2)+"\n")
if not unittest.TextTestRunner(verbosity=2).run(Desk()).wasSuccessful():
    raise SystemExit(1)
