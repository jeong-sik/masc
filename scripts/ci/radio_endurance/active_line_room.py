"""Recreate a notice-minute crossing with only measured lengths and a private test clock."""
import json,sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_show_songs import DiscussionTiming,desk,TrackSource
version,dest=sys.argv[1:]
reports=[]
class Cut(DiscussionTiming):
    async def runTest(self):
        voice=self.voice.synthesize
        async def measured(*args,**kwargs):
            audio,seconds=await voice(*args,**kwargs)
            if "Bridge copy" in str(args):seconds=46.420658
            return audio,seconds
        self.voice.synthesize=measured
        room=145.24795
        at=await self.song_before_notice(room)
        ref=await self.draft(track_id=None,text="Bridge copy from a private test station.")
        queued=await self.review(desk.EDITOR,**ref,decision="approve",feedback="solo")
        first=await self.next_daily_item()
        self.assertEqual(first["id"],queued["voice_segment_id"])
        self.assertAlmostEqual(first["duration"],46.420658,places=4)
        self.now+=6.715
        post=await self.next_discussion()
        self.assertNotIn("timed_notice",post)
        self.assertNotIn("after_solo",str(self.air.public_on_air("main")))
        lengths=(283,219,173,545,159,201,218)
        for i,seconds in enumerate(lengths):
            self.store.upsert_track(track_id="trackname%02d"%i,source=TrackSource.YOUTUBE,
                                    title="Candidate%02d"%i,artist="Act%02d"%i,seconds=seconds)
        schedule=[(14.071,[0]),(21.905,[1]),(31.596,[2,3]),(35.341,[4,5,6])]
        ask=dict(channel="main",source="catalog")
        checks=[]
        for offset,indices in schedule:
            self.now=first["started_at"]+offset
            for i in indices:
                q=await self.call("host-a","radio_search",**ask,query="Candidate%02d"%i)
                self.assertEqual(q["tracks"][0]["seconds"],lengths[i])
                checks.append(q["tracks"][0].get("notice_margin_seconds"))
        paired=await self.call("host-a","radio_search",**ask,query="Candidate05",compare_with="Candidate02")
        row=dict(phase=post["state"],room=round(at-first["ends_at"],5),before=(post.get("after_solo")or{}).get("seconds_before_notice"),
                 durations=lengths,margins=checks,paired=[paired["tracks"][0].get("notice_margin_seconds"),
                 paired["comparison"]["tracks"][0].get("notice_margin_seconds")])
        reports.append(row)
        print("Observed "+json.dumps(row),flush=True)
        self.assertEqual(row["before"],98 if version=="change" else None)
        self.assertEqual(checks,[98-x if version=="change" else None for x in lengths])
        self.assertEqual(row["paired"],[checks[5],checks[2]])
        self.store.add_listener_request(channel="main",listener_name="sample",query_text="request",now=self.now)
        masked=await self.call("host-a","radio_search",**ask,query="Candidate05")
        self.assertNotIn("notice_margin_seconds",masked["tracks"][0])
        self.assertNotIn("after_solo",await self.next_discussion())
        self.assertIsNone(self.store.next_queued("main"))
        self.assertEqual(self.store.count_pending_requests("main"),1)
        row.update(held=True)
suite=unittest.TestSuite([Cut("runTest")])
result=unittest.TextTestRunner(verbosity=2).run(suite)
Path(dest,version+"-room.json").write_text(json.dumps(reports))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
