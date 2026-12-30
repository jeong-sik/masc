"""Compare the grouped presenter interval with the programme's uninterrupted gaps."""
import json
from datetime import datetime
from pathlib import Path
import random
import sys
import unittest
from zipfile import ZipFile
out,tag=Path(sys.argv[1]),sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_daily_studio import DailyTests, SegmentKind
from models import SegmentStatus
class Example(DailyTests):
    async def runTest(self):
        self.enable()
        self.station.write_text(self.schedule.replace("Evening Talk","연습용 저녁 대담").replace("Lounge Hour","저녁 라운지"))
        self.cfg.reload_strict()
        self.clock.advance(-600)
        start=self.clock()
        self.finish(self.start(text="여기서 잠깐 알려 드립니다.",seconds=65),65)
        self.clock.advance(124.025)
        notice=self.start(kind=SegmentKind.SPOT,seconds=17.67,speaker="station",title="책을 나눠 주세요")
        self.store.record_station_play(self.store.get_segment(notice),"campaign",None,None)
        self.finish(notice,17.67)
        self.clock.advance(29.19)
        self.finish(self.start(text="이어서 손님에게 차례를 돌립니다.",seconds=14),14)
        self.clock.advance(.125)
        self.finish(self.start(text="자료를 확인했습니다."))
        self.clock.advance(4)
        self.store.enqueue_segment(channel="main",kind=SegmentKind.VOICE,duration=62,speaker="host-a",text="UNAIRED:DO-NOT-SHARE",now=self.clock())
        changes=self.store.db.total_changes
        await self.refresh()
        self.assertEqual(changes,self.store.db.total_changes)
        self.assert_private("UNAIRED:DO-NOT-SHARE")
        legacy=list(filter(lambda r:r[0]=="main",self.csv("intervals")))
        grouped=next(row for row in legacy if float(row[5])>0)
        self.assertAlmostEqual(float(grouped[6]),153.215,places=3)
        ready=self.output/(self.day+".zip")
        saved=out/(tag+".zip")
        saved.write_bytes(ready.read_bytes())
        current=(self.output/"index.html").read_bytes()
        (out/(tag+".html")).write_bytes(current)
        with ZipFile(saved) as bundle:
            assert bundle.testzip() is None
            archive=bundle.read("index.html")
            (out/(tag+"-archived.html")).write_bytes(archive)
            extra="unlogged.csv" in bundle.namelist()
            if extra:(out/"unlogged.csv").write_bytes(bundle.read("unlogged.csv"))
        evidence=dict(version=tag,ordinary=grouped,extra=extra,queued_private=True,write_delta=self.store.db.total_changes-changes,
                      span=round(self.clock()-start,6),simulated=True)
        self.assertEqual(extra,tag=="after")
        if extra:
            records=self.csv("unlogged")[1:]
            self.assertEqual([float(r[4]) for r in records if r[0]=='main'],[124.025,29.19,4.0,.125])
            self.assertEqual([float(r[4]) for r in records if r[0]=='lounge'],[262.01])
            evidence.update(main=[r for r in records if r[0]=="main"],second=[r for r in records if r[0]=="lounge"])
        (out/(tag+".json")).write_text(json.dumps(evidence,ensure_ascii=False,indent=2))
        print(evidence)
        if not extra:return
        # Sample every 1/8 s of the day on a discrete reference timeline.
        # Starts include simultaneous, overlapping, and interrupted parts.
        rng=random.Random(12073)
        cells=7200*8
        history=[]
        for trial in range(8):
            self.clock.now=start+(1+trial)*86400
            origin=self.clock()
            used=bytearray(cells)
            starts=0
            for i in range(640):
                at=rng.randrange(0,cells)
                width=rng.randrange(8,328)
                self.clock.now=origin+at/8
                key=self.start(kind=SegmentKind.SPOT,seconds=width/8,speaker="station")
                length=rng.randrange(width) if i%7==0 else width
                if length<width:
                    self.clock.advance(length/8)
                    self.store.finish_segment(key,SegmentStatus.SKIPPED,self.clock())
                else:self.finish(key,length/8)
                for j in range(at,min(cells,at+length)):used[j]=1
                starts+=1
            self.clock.now=origin+7200
            current=await self.refresh()
            reported=bytearray(cells)
            gaps=self.unlogged("main",origin,current.day)
            for left,right,seconds in gaps:
                assert 0<=left<right<=7200 and abs(seconds-(right-left))<1e-6
                for j in range(round(left*8),round(right*8)):reported[j]+=1
            bad=sum(x+y!=1 for x,y in zip(used,reported))
            record=dict(day=current.day,events=starts,checked=cells,errors=bad,gaps=len(gaps),gap_seconds=sum(reported)/8,covered=sum(used)/8)
            history.append(record)
            print(record)
            (out/"probe.json").write_text(json.dumps(history,indent=2))
            assert not bad
        self.station.write_text(self.schedule.replace("Asia/Seoul","America/New_York")
              .replace("start_hour = 18","start_hour = 0"))
        self.cfg.reload_strict()
        first=datetime(2027,11,7,1,18,tzinfo=self.cfg.station.tz())
        second=first.replace(fold=1)
        self.clock.now=first.timestamp()
        self.finish(self.start(text="먼저 지난 시각입니다.",seconds=11),11)
        self.clock.now=second.timestamp()
        self.finish(self.start(text="한 시간 뒤입니다.",seconds=6),6)
        fall=await self.refresh()
        (out/"repeat.html").write_bytes((self.output/"index.html").read_bytes())
        pairs=self.unlogged("main",fall.start,fall.day)
        assert pairs==[(0,4680,4680),(4691,8280,3589)],pairs
        (out/"time.json").write_text(json.dumps(dict(first=first.timestamp(),last=second.timestamp(),csv=pairs)))
result=unittest.TextTestRunner(verbosity=2).run(Example())
if not result.wasSuccessful():sys.exit(1)
