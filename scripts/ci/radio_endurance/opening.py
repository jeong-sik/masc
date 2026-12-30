"""Use the real station clock and compare count/visibility with monthly airplay."""
import json
from pathlib import Path
import sqlite3
import sys
import unittest
out,tag=Path(sys.argv[1]),sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_desk_song_choice import SongChoice,EDITOR,SegmentKind,SegmentStatus,_kst_ts
import airplay

class Probe(SongChoice):
    async def runTest(self):
        self.daily_request_reel()
        await self.air.tick()
        playing=await self.next_daily_item()
        self.assertEqual(playing["title"],"Theme")
        tick=self.now
        start=_kst_ts(0,0)
        song,=self.store.db.execute("SELECT music_at FROM interludes WHERE segment_id=?",(playing["id"],)).fetchone()
        self.assertEqual(song-tick,6)
        ref=await self.draft(track_id=None,text="창가까지 멜로디가 닿을 때까지 기다릴래요.")
        grant=self.event(ref)
        self.assertTrue(grant)
        obs=[]
        async def snapshot(at,expected):
            self.now=at
            host=(await self.call("host-a","radio_status",channel="main",discussion=True))["channel"]
            reviewer=await self.call(EDITOR,"radio_scripts",grant=grant)
            progress=host["slot_progress"]
            self.assertEqual(progress,reviewer["slot_progress"])
            self.assertNotIn("slot_progress",str(self.air.public_on_air("main")))
            log=await self.call("host-a","radio_status",channel="main",airplay_offset=0)
            n=sum(s["starts"] for s in log["songs"])
            self.assertEqual(n,expected)
            self.assertEqual(progress["tracks_started"],expected if tag=="candidate" else 0)
            obs.append(dict(since_intro=round(at-tick,3),airplay=n,host=progress["tracks_started"],
                            editor=reviewer["slot_progress"]["tracks_started"]))
        await snapshot(tick,0)
        await snapshot(song-.001,0)
        await snapshot(song,1)
        self.store.finish_segment(playing["id"],SegmentStatus.SKIPPED,now=song+1)
        await snapshot(song+1,1)
        def gap(at,length,kind="gap"):
            item=self.store.enqueue_segment(channel="main",kind=SegmentKind.SPOT,speaker="station",duration=32,
                                            title="Slot test",now=at)
            self.store.record_station_play(item,kind,None,None,original_sha256="b"*64)
            self.assertTrue(self.store.start_segment(item["id"],at))
            self.store.record_interlude(item["id"],at+5)
            self.store.finish_segment(item["id"],SegmentStatus.SKIPPED,now=at+length)
        for t,length,expect in ((20,4,1),(30,5,1),(40,6,2)):
            gap(tick+t,length)
            await snapshot(tick+t+length,expect)
        # A station notice without music is not a song.
        notice=self.store.enqueue_segment(channel="main",kind=SegmentKind.SPOT,speaker="station",duration=5,
                                          title="Station notice",now=tick+51)
        self.store.record_station_play(notice,"promo",None,None)
        self.store.start_segment(notice["id"],tick+51)
        self.store.finish_segment(notice["id"],now=tick+56)
        await snapshot(tick+56,2)
        # The same counting CTE can be profiled separately on both revisions.
        # The previous desk does not use this monthly query.
        sql=f"WITH {airplay.PLAYS} SELECT count(*) FROM played"
        db=self.store.db
        args=dict(channel="main",since=start,now=self.now)
        def instructions(read):
            ticks=0
            def step():
                nonlocal ticks
                ticks+=1
                return 0
            db.set_progress_handler(step,1)
            try:value=read()
            finally:db.set_progress_handler(None,0)
            return [value,ticks]
        def snap(n):
            monthly=instructions(lambda:db.execute(sql,args).fetchone()[0])
            desk=instructions(lambda:self.air.scripts._slot_progress("main",start,self.now)["tracks_started"])
            self.assertEqual(monthly[0],2)
            self.assertEqual(desk[0],2 if tag=="candidate" else 0)
            plan=[row[3] for row in db.execute("EXPLAIN QUERY PLAN "+sql,args)]
            return dict(archived=n,airplay=monthly,slot=desk,plan=plan)
        size=4000
        before=snap(0)
        with self.store.transaction():
            db.executemany("""INSERT INTO segments(id,channel,kind,status,speaker,duration,created_at,started_at,ends_at)
                         VALUES(?,'main','spot','finished','station',8,?,?,?)""",
                         [(f"old-{i}",s,s,s+8) for i in range(size) for s in [start-9*(i+1)]])
            db.executemany("""INSERT INTO station_plays(segment_id,channel,category) VALUES(?,'main','original')""",[(f"old-{i}",) for i in range(size)])
            db.executemany("""INSERT INTO interludes(segment_id,music_at) VALUES(?,?)""",[(f"old-{i}",start-9*(i+1)+2) for i in range(size)])
        after=snap(size)
        res=dict(tag=tag,sqlite=sqlite3.sqlite_version,observed=obs,profile=[before,after],
                 measure="SQLite callback each VM instruction for one slot count. Monthly report includes the previous days and is not used as a slot count in the synthetic archive.")
        if tag=="candidate":
            previous=json.loads((out/"previous.json").read_text())
            self.assertEqual([x["airplay"] for x in previous["observed"]],[x["airplay"] for x in obs])
            self.assertLess(after["slot"][1],before["slot"][1]+250)
        print(json.dumps(res))
        (out/(tag+".json")).write_text(json.dumps(res,indent=2))
if not unittest.TextTestRunner(verbosity=2).run(Probe()).wasSuccessful():
    raise SystemExit(1)
