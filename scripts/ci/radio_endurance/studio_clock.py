"""Measure a real shift desk and clock on temporary data. No audio or provider traffic."""
import json
import sys
import unittest
from pathlib import Path

job, build, output = sys.argv[1:]
dest = Path(output)
sys.path.insert(0, str(Path("addons/tests").resolve()))
import test_radio_daily_studio as production
import test_radio_show_songs as songs
from models import SegmentKind


def keep(payload):
    (dest/f"{job}-{build}.json").write_text(json.dumps(payload, indent=2, ensure_ascii=False))
    print(f"{job} {build} {json.dumps(payload, ensure_ascii=False)}", flush=True)


class Edit(production.DailyTests):
    async def runTest(self):
        self.enable()
        self.clock.advance(-601)
        key = self.recording("ABCDEFG1234", "시연 그룹")
        alternate = self.recording("ABCDEFG5566", "시험 연주자")
        choices = [(key, "피아노가 먼저 시작하는 원곡"), (alternate, "같은 제목의 라이브 녹음")]
        tomorrow = {**self.slot, "slot_start": self.slot["slot_start"]+86400}
        await self.choose(*choices)
        await self.choose((alternate, "내일만의 첫 선곡"), slot=tomorrow)
        await self.prepare("〔자료 확인〕 원곡과 실황을 구분해 둡니다.")
        log=[]
        async def output(stage):
            await self.refresh()
            records=self.csv("choices")[1:]
            assert len(records)==2
            archive=self.csv("playlist")[1:]
            log.append(dict(stage=stage,chosen=records[0][8],count=records[0][10],
                            first=records[0][11],other=records[1][10],starts=len(archive)))
            (dest/f"{build}-{stage}.html").write_bytes((self.output/"index.html").read_bytes())
        await output("before-air")
        self.clock.advance(1)
        await output("opened")
        self.clock.advance(7)
        self.finish(self.start(kind=SegmentKind.TRACK, seconds=30, track_id=key, title="같은 제목"),30)
        await output("heard")
        self.clock.advance(90)
        await self.choose(*choices)
        await output("saved")
        (dest/f"{build}-tomorrow.html").write_bytes((self.output/"tomorrow.html").read_bytes())
        (dest/f"{build}-desk.zip").write_bytes((self.output/(self.day+".zip")).read_bytes())
        self.clock.advance(5)
        await self.choose((key,"편성 도중에 바뀐 소개 이유"),choices[1])
        await output("changed")
        self.clock.advance(3)
        await self.choose()
        await self.refresh()
        self.assertFalse(self.csv("choices")[1:])
        self.assertEqual(len(self.csv("playlist")[1:]),1)
        keep(log)
        self.assertEqual([v["count"]for v in log],["","0","1","0" if build=="before" else "1","0"])
        self.assertEqual([v["other"]for v in log],["","0","0","0","0"])
        self.assertEqual([v["starts"]for v in log],[0,0,1,1,1])
        self.assertEqual(log[2]["chosen"]==log[3]["chosen"],build=="after")


class Appointment(songs.ShowSongTests):
    async def runTest(self):
        booked, _ = await self.before_campaign(float(job.split('_')[-1]))
        station=self.store.current_segment()
        cued=[]
        for view in ({}, {"discussion":True},{"music_reserve_only":True}):
            state=await self.call("host-a","radio_status",channel="main",**view)
            cued.append(state["channel"]["next_break"].get("timed_notice"))
        self.assertEqual(station["id"],self.store.current_segment()["id"])
        self.assertFalse(self.store.next_queued("main"))
        self.store.add_listener_request(channel="main", listener_name="L", query_text="신청", now=self.now)
        hold=await self.call("host-a","radio_status",channel="main",discussion=True)
        protected=hold["channel"]["next_break"]
        keep(dict(booked=booked,real_cut=station["ends_at"],shown=cued,listener=protected["request_holds_fill"],
                  suppressed="timed_notice" not in protected,untouched=self.store.next_queued("main")is None))
        self.assertTrue(protected["request_holds_fill"])
        self.assertNotIn("timed_notice",protected)
        wanted=None if build=="before" else dict(opens_at=booked,seconds_after_track=max(0,int(booked-station["ends_at"])))
        self.assertEqual(cued,[wanted]*3)


case=Edit if job=="edit" else Appointment
res=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([case("runTest")]))
if not res.wasSuccessful() or res.skipped:raise SystemExit(1)
