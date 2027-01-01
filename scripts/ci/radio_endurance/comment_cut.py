"""Compare recorded turn choices through the same desk with the same three clock histories."""
import sys
import json
import unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from radio_script_desk_case import ScriptDeskCase, EDITOR

version,output = sys.argv[1:]
samples = [[33.74,47.78,27.72,-75.6994,13.3657,3.7461,50.3233],[33.82,59.14,29.56,18.4818,13.6162,5.0707,35.6889],[34.7,60.16,27,-79.937,6.9591,2.9717,19.1393]]
reports=[]
class Reaction(ScriptDeskCase):
    async def runTest(self):
        q, g, c, offset, read_after, compose, edit = self.durations
        synth = self.voice.synthesize
        lengths=iter([q, g, c])
        async def voice(*a, **kw):
            name, length=await synth(*a, **kw)
            if name and (a[0] if a else kw.get("speaker")) in ('host-a','guest-c'):return name,next(lengths)
            return name,length
        self.voice.synthesize=voice
        ask=await self.review_invitation()
        answer=await self.answer_draft(ask, text="저는 그 창문이 먼저 눈에 들어왔어요.")
        ref=await self.review(EDITOR,**answer,decision="approve",feedback="무엇을 봤는지 잘 들립니다.")
        invitation=self.store.get_panel_ask(ask["ask_id"])["ask_segment_id"]
        guest=ref["voice_segment_id"]
        start=self.store.current_segment()["ends_at"]
        async def advance(when):
            self.assertLessEqual(self.now,when)
            # Tick at the engine cadence, also at exact media ends and control calls.
            # Parent and candidate get the same events until the choice changes.
            step=self.air._air_tick_seconds()
            self.assertGreater(step,0)
            while self.now < when:
                cur=self.store.current_segment()
                nxt=min(when,self.now+step)
                if cur and self.now<cur["ends_at"]<nxt:nxt=cur["ends_at"]
                self.now=nxt
                await self.air.tick()
        await advance(start+offset)
        async def choices():
            page=await self.call("host-a","radio_status",channel="main",discussion=True)
            return page["channel"]["next_break"]
        cue=(await choices()).get("panel_comment")
        self.assertEqual(bool(cue),version=="change")
        if not cue:
            await advance(start+q+g+read_after)
            cue=(await choices())["panel_comment"]
        self.assertEqual(cue["suggested_call"]["panel_reply_id"],guest)
        await advance(self.now+compose)
        copy=await self.call("host-a",**cue["suggested_call"],text="저는 창문 아래에 있던 의자를 봤어요.",consent=True)
        self.assertEqual(copy["state"],"in_review")
        draft=dict(script_id=copy["script_id"],revision=copy["revision"])
        await advance(self.now+edit)
        page=await self.call(EDITOR,"radio_scripts",grant=self.event(draft))
        self.assertNotIn("창문이 먼저",str(page)) if version=="change" else self.assertIn("aired_dialogue",page)
        approved=await self.review(EDITOR,**draft,decision="approve")
        approved_at=self.now
        await self.air.tick()
        await advance(max(self.now,start+q+g+0.25))
        # The idle station ID can already have started when the approval arrives.
        intervening=[]
        for _ in range(6):
            line=self.store.get_segment(approved["voice_segment_id"])
            if line["started_at"]is not None:break
            cur=self.store.current_segment()
            self.assertIsNotNone(cur,(version,offset,line["status"],len(self.store.queued_segments())))
            self.assertEqual(cur["speaker"],"station")
            intervening.append([str(cur["kind"]),round(cur["started_at"]-start,4),round(cur["ends_at"]-start,4)])
            await advance(cur["ends_at"])
        items=[self.store.get_segment(sid)for sid in (invitation,guest,approved["voice_segment_id"])]
        for seg in items:self.assertIsNotNone(seg["started_at"])
        self.assertEqual([i["speaker"] for i in items],["host-a","guest-c","host-a"])
        self.assertEqual([i["status"]for i in items[:2]],["finished","finished"])
        self.assertFalse(self.store.queued_segments())
        self.assertEqual(self.store.count_open_panel_asks("main"),0)
        gap=items[2]["started_at"]-items[1]["ends_at"]
        data=dict(durations=self.durations,revision=version,at=cue.get("basis","aired"),
                  step=self.air._air_tick_seconds(),starts=[round(x["started_at"]-start,4)for x in items],
                  submitted=round(approved_at-edit-start,4),approved=round(approved_at-start,4),
                  guest_end=round(items[1]["ends_at"]-start,4),gap=round(gap,4),intervening=intervening)
        print("Observed "+json.dumps(data),flush=True)
        reports.append(data)
        self.assertLessEqual(approved_at,items[2]["started_at"])
        if version=="change":
            self.assertEqual(intervening,[])
            self.assertAlmostEqual(gap,0,places=3)
        else:
            expected=(start+intervening[-1][2] if intervening else approved_at)
            self.assertAlmostEqual(items[2]["started_at"],expected,places=3)
            self.assertGreaterEqual(gap+1e-4,read_after+compose+edit)

suite=unittest.TestSuite()
for times in samples:
    step=Reaction("runTest")
    step.durations=times
    suite.addTest(step)
res=unittest.TextTestRunner(verbosity=2).run(suite)
Path(output,version+"-response.json").write_text(json.dumps(reports))
if not res.wasSuccessful()or res.skipped:raise SystemExit(1)
