"""Check exactly what the authorized editor can see near a music cut."""
from pathlib import Path
import sys,json,unittest
sys.path.insert(0, str(Path("addons/tests").resolve()))
from radio_script_desk_case import EDITOR, ScriptDeskCase
from models import FillSource, TrackSource, SegmentKind
import airplay

version,folder=sys.argv[1:]
observed=[]
class Run(ScriptDeskCase):
    async def runTest(self):
        await self.air.play_track(actor="host-a",track_id=self.track["id"])
        first=self.store.current_segment()
        cut=first["ends_at"]
        self.now=cut-5.957339
        sent=self.now
        ref=await self.draft(track_id=self._second_cinema_song(),text="같은 사람이 부른 노래예요.")
        grant=self.event(ref)
        async def view(label):
            editor=await self.call(EDITOR,"radio_scripts",grant=grant)
            music=editor.get("music_at_review")
            self.assertEqual(music is not None,version=="change")
            self.assertNotIn("music_at_review",str(editor["history"]))
            self.assertNotIn("music_at_review",str(self.air.public_on_air("main")))
            record=dict(phase=label,version=version,since_cut=round(self.now-cut,6),
                        starts=editor["slot_progress"]["tracks_started"],newer=music["latest"]["started_after_submission"] if music else None,
                        remaining=music["latest"].get("remaining_seconds")if music else None,
                        latest=music["latest"]["aired_title"]if music else None,
                        previous=music.get("previous",{}).get("aired_title")if music else None)
            observed.append(record);print("Observed",record,flush=True)
            return editor
        self.now=cut-2.414146
        early=await view("review")
        self.assertEqual(early["slot_progress"]["tracks_started"],1)
        if version=="change":
            self.assertEqual(early["music_at_review"]["latest"]["remaining_seconds"],2)
            self.assertFalse(early["music_at_review"]["latest"]["started_after_submission"])
        self.store.finish_segment(first["id"],now=cut)
        self.now=cut+1
        between=await view("after-cut")
        if version=="change":self.assertNotIn("remaining_seconds",between["music_at_review"]["latest"])
        self.now=cut+8.3
        other=self.store.upsert_track(track_id="AAAAAABBBBB",source=TrackSource.YOUTUBE,
                                       artist="다른 사람",title="저녁",seconds=258)
        line=self.store.enqueue_segment(kind=SegmentKind.TRACK,speaker="station",track_id=other["id"],
                                        title="다른 사람 - 저녁",duration=258,now=self.now)
        self.store.start_segment(line["id"],self.now,fill=FillSource.STANDBY)
        self.now=cut+14.430312
        late=await view("reread")
        self.assertEqual(late["slot_progress"]["tracks_started"],2)
        if version=="change":
            info=late["music_at_review"]
            self.assertEqual(info["latest"]["remaining_seconds"],251)
            self.assertEqual(info["previous"]["aired_title"],first["title"])
            self.assertTrue(info["latest"]["started_after_submission"])
            db=self.store.db
            def steps():
                calls=[]
                db.set_progress_handler(lambda: calls.append(1) or 0,10)
                try:
                    actual=airplay.music_at_review(self.store,"main",late["slot_progress"],sent)
                    self.assertEqual(actual,info)
                finally:
                    db.set_progress_handler(None,0)
                return len(calls)*10
            steps()
            before=steps()
            with self.store.transaction():
                db.executemany("INSERT INTO segments(id,channel,kind,status,duration,created_at,track_id,started_at,ends_at,start_seq) VALUES(?,'main','track','finished',90,?,?,?,?,?)",(
                    (str(i),cut-86400-i*100,other["id"],cut-86400-i*100,cut-86400-i*100+90,30010-i) for i in range(30000)))
            steps()
            after=steps()
            perf=dict(phase="sqlite",old_tracks=30000,before=before,after=after)
            print("Observed",perf,flush=True);observed.append(perf)
            self.assertLess(after,2*before)
        self.assertFalse(self.store.queued_segments())
result=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Run("runTest")]))
Path(folder,version+"-read.json").write_text(json.dumps(observed,ensure_ascii=False,indent=2))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
