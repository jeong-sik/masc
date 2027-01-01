"""Compare the actual reads before a guest draft and during its assigned review."""
import sys
import json
import unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from radio_script_desk_case import ScriptDeskCase, EDITOR, STATION

version,output = sys.argv[1:]

class Invitation(ScriptDeskCase):
    async def now_on_air(self):
        self.now=self.store.current_segment()["ends_at"]
        await self.air.tick()

    async def runTest(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        transmitted=[]
        hidden="개별 연락 메모"
        for n in range(4):
            text = f"편지 {n}장, 창문에 놓인 흔적이 있어요. " + ("유리창 안쪽에서 쓴 글인지 궁금하네요. "*5) + f"{n}번 접은 종이였어요."
            ref=await self.draft(track_id=None,text=text,ask_guest="guest-c",question=hidden+str(n))
            await self.review(EDITOR,**ref,decision="approve",feedback="창문 너머에 있을 사람을 생각했습니다.")
            await self.air.tick()
            q=self.store.current_segment()
            a=self.store.question_for_segment(q['id'])
            self.assertTrue(a)
            transmitted.append((q["text"],q["ends_at"]))
            await self.call("guest-c","radio_panel_reply",ask_id=a["id"],decision="accept", consent=True,text=f"종이가 {n}겹이에요.")
            await self.now_on_air()
            await self.now_on_air()
            for other in range(2):
                await self.call("host-a","radio_speak",channel="main",text=f"창문 안쪽에 종이가 {n+1}장 보여요. {other+1}장이 남았네요.",
                                delivery="ad_lib",consent=True)
                await self.now_on_air()
        async def page(actor="host-a",focus=False):
            p=await self.call(actor,"radio_status",channel="main",discussion=focus)
            return p["channel"]
        presenter=await page()
        focus=await page(focus=True)
        other=await page("host-b",True)
        guest=await page("guest-c",True)
        admin=await page(None,True)
        draft=await self.draft(track_id=None,text="그 글씨는 어느 쪽에서 읽을 수 있었어요?",ask_guest="guest-c")
        editor=await self.call(EDITOR,"radio_scripts",grant=self.event(draft))
        reads=[presenter,focus,editor,guest,other,admin]
        def describe(item):
            lines=(item.get('recent_invitations')or{}).get("lines")or[]
            found=[v for v in lines if any(v.get('opening')==w[:48] and v.get('ending')==w[-48:]and v.get('ended_at')==t for w,t in transmitted)]
            tail=(item.get("recent_host_lines")or{}).get("lines")or[]
            return [len(lines),len(found),sum(v.get('aired_text')in {w for w,t in transmitted}for v in tail), hidden in str(lines)]
        result=[describe(item)for item in reads]
        self.store.close_channel_asks("main",now=self.now)
        cleared=not (await page()).get('recent_invitations')
        info=dict(rev=version,presented=4,interleaved=8,observed=result,cleared=cleared)
        print("Observed "+json.dumps(info),flush=True)
        Path(output,version+"-invites.json").write_text(json.dumps(info))
        self.assertTrue(cleared)
        self.assertEqual(result[:3],[[3,3,1,False] if version=="change" else [0,0,1,False]]*3)
        self.assertEqual(result[3:],[[0,0,0,False]]*3)
        if version=="change":
            self.assertEqual([a["ended_at"]for a in presenter["recent_invitations"]["lines"]],[t for w,t in transmitted[-3:][::-1]])
test=unittest.TextTestRunner(verbosity=2).run(Invitation("runTest"))
if not test.wasSuccessful()or test.skipped:raise SystemExit(1)
