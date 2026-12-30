"""Play one presenter story with and without a private citation on the two revisions."""
import json
from pathlib import Path
import sys
import unittest
out, tag=Path(sys.argv[1]),sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from radio_script_desk_case import ScriptDeskCase,EDITOR
class Reading(ScriptDeskCase):
    async def runTest(self):
        initial="휴관일에도 책을 돌려주실 수 있어요."
        final="쉬는 날에는 바깥 반납기로 책을 돌려주세요."
        message=dict(channel="main",text=initial,delivery="scripted",consent=True)
        source={"publisher":"누리도서관","url":"https://library.example/hours",
                "checked_on":"2026-06-15","fact":"휴관일에는 실외 반납기만 엽니다."}
        revised={**source,"url":"https://library.example/returns","fact":"본관 바깥 반납기만 휴관일에도 엽니다."}
        base=dict(input=message,proposed_reference=source,mode="simulated clock and TTS, real lane handlers and SQLite desk",stage=tag)
        if tag=="previous":
            refusal=await self.call("host-a","radio_speak",**message,script_source=source,rejected=True)
            self.assertFalse(self.voice.calls)
            ref=await self.draft(track_id=None,**message)
            current=await self.call(EDITOR,"radio_scripts",grant=self.event(ref))
            self.assertNotIn("source_check",current)
            self.assertNotIn("script_source",current["history"][0]["copy"])
            result=await self.review(EDITOR,**ref,decision="approve",feedback="휴관일에 반납할 수 있습니다.")
            self.assertEqual(self.voice.calls,[("host-a",initial)])
            base.update(cited_submission_refused=refusal,source_reached_editor=False,uncited_submission_approved=True,
                        review_id=result["script_id"],history=current["history"],speech=self.voice.calls)
        else:
            ref=await self.draft(track_id=None,**message,script_source=source)
            grant=self.event(ref)
            current=await self.call(EDITOR,"radio_scripts",grant=grant)
            self.assertEqual(current["history"][0]["copy"]["script_source"],source)
            self.assertEqual(await self.draft(track_id=None,**message,script_source=source),ref)
            opinions=dict(decision="approve",verified_source=True,feedback="이용 가능한 곳이 실외라고 밝혔습니다.")
            failures={}
            failures['no_attestation']=await self.review(EDITOR,**ref,decision="approve",feedback="다시 확인해요.",rejected=True)
            failures['no_feedback']=await self.review(EDITOR,**ref,decision="approve",verified_source=True,rejected=True)
            failures['author']=await self.review("host-a",**ref,**opinions,rejected=True)
            failures['changed_retry']=await self.call("host-a","radio_speak",**message,script_source=revised,rejected=True)
            failures['unassigned']=await self.call("guest-c","radio_scripts",script_id=ref["script_id"],rejected=True)
            failures['ad_lib']=await self.call("host-a","radio_speak",**{**message,"delivery":"ad_lib"},script_source=source,rejected=True)
            await self.review(EDITOR,**ref,decision="revise",feedback="실외 반납기만 가능함을 들려주세요.")
            failures['no_consent']=await self.call("host-a","radio_script_revise",**ref,consent=False,text=final,script_source=revised,rejected=True)
            r=await self.call("host-a","radio_script_revise",**ref,consent=True,text=final,script_source=revised)
            now=dict(ref,revision=r["revision"])
            failures['previous_grant']=await self.call(EDITOR,"radio_script_review",**now,grant=grant,**opinions,rejected=True)
            self.assertFalse(self.voice.calls)
            view=await self.call(EDITOR,"radio_scripts",grant=self.event(now))
            self.assertIn("source_check",view)
            self.assertEqual([o["copy"]["script_source"] for o in view["history"]],[revised,source])
            result=await self.review(EDITOR,**now,**opinions)
            self.assertEqual(self.voice.calls,[("host-a",final)])
            await self.air.tick()
            current=self.store.current_segment("main")
            self.assertEqual(result["voice_segment_id"],current["id"])
            self.assertEqual(current["text"],final)
            public=self.air.public_on_air("main")
            visible=dict(on_air=public,signals=self.store.due_signals(self.now,limit=50),observer=await self.worker.call("lane_observe",{}),
                         host=await self.call("host-a","radio_status",channel="main"),guest=await self.call("guest-c","radio_inbox"))
            for value in visible.values():
                for each in (source,revised):
                    self.assertNotIn(each["url"],str(value))
                    self.assertNotIn(each["fact"],str(value))
            self.now=current["ends_at"]
            await self.air.tick()
            status=self.store.get_segment(current["id"])["status"]
            self.assertEqual(status,"finished")
            base.update(source_reached_editor=True,retry_same=True,refusals=failures,history=view["history"],review_id=now["script_id"],
                        public_checks=list(visible),speech=self.voice.calls,segment=current["id"],status=status)
        print(json.dumps(base,ensure_ascii=False))
        (out/(tag+".json")).write_text(json.dumps(base,ensure_ascii=False,indent=2))
if not unittest.TextTestRunner(verbosity=2).run(Reading()).wasSuccessful():
    sys.exit(1)
