"""Two authorized readers of the same private running order. No public output or external media."""
import sys, unittest, json
from pathlib import Path
sys.path[:0]=[str(Path.cwd()/"addons"/"tests"),str(Path.cwd()/"addons"/"radio"),str(Path.cwd()/"addons")]
from test_radio_show_songs import ShowSongTests
report=[]
version=Path(sys.argv[1]).stem
async def race(t,case):
    slot={"channel":"main","slot_start":t.show_at(t.now)}
    one=dict(track_id=t.sea["id"],reason="기타를 먼저")
    two=dict(track_id=t.train["id"],reason="다음은 호흡")
    first=[one,two]
    async def look():
        return await t.call("host-a","radio_newsroom",action="brief",**slot)
    async def change(who,brief,songs,stale=False):
        return await t.call(who,"radio_newsroom",action="choose_songs",**slot,
                            brief_revision=brief["brief_revision"],songs=songs,refused=stale)
    if case!="first":
        await change("editor",await look(),first)
    a=await look()
    latest={"first":first,"order":[two,one],"reason":[dict(one,reason="목소리가 들어올 때"),two],
            "owner":first,"clear":[],"identical":first}
    b=await change("host-a" if case=="owner" else "editor",await look(),latest[case])
    stale=version=="after" and case!="identical"
    request=[one] if case=="clear" else []
    response=await change("host-a",a,request,stale=stale)
    actual=(await look()).get("song_list",[])
    if stale:
        t.assertEqual(response["code"],"stale_brief")
        t.assertEqual(actual,b["song_list"])
    else:
        t.assertEqual([s["track_id"] for s in actual],[s["track_id"] for s in request])
    acted=dict(case=case,reply=response.get("code","ok"),changed=b["song_list"]!=a.get("song_list",[]),
               retained=actual==b["song_list"],visible_order=[s["track_id"] for s in actual])
    report.append(acted)
for which in ["first","order","reason","owner","clear","identical"]:
    class Schedule(ShowSongTests):
        async def runTest(self):
            await race(self,which)
    status=unittest.TextTestRunner().run(Schedule())
    if not status.wasSuccessful(): raise SystemExit(1)
print("choices",version,json.dumps(report))
Path(sys.argv[1]).write_text(json.dumps(report,indent=2))
