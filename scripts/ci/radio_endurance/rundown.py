"""Compare approved song choices on either side of a real fixed-time booking. No media network."""
import unittest
import json
import sys
from pathlib import Path

sys.path[:0]=[str(Path.cwd()/"addons"/"tests"),str(Path.cwd()/"addons"/"radio"),str(Path.cwd()/"addons")]
from test_radio_show_songs import ShowSongTests

async def measure(t,room,listener):
    booked,short=await t.before_campaign(room)
    prior=t.air.reserve.prepared.get("main")
    if listener:
        req=t.store.add_listener_request(channel="main",listener_name="L",query_text="Request",
                                         track_id=short["id"],now=booked-room)
    intro=await t.boundary()
    at=t.now
    intro_id=intro["id"] if intro and intro["kind"]=="voice" else None
    observed=[intro] if intro else []
    while t.now<booked:
        current=t.store.current_segment()
        if current and current["ends_at"]<=booked:
            assert current["ends_at"]>t.now, current["id"]
            t.now=current["ends_at"]
        elif not current:
            t.now=min(booked,t.now+5)
        else:
            t.now=booked
        await t.prepare()
        await t.air.tick()
        current=t.store.current_segment()
        if current and current["id"] not in {v["id"] for v in observed}:
            observed.append(current)
    actual=[dict(type=v["kind"],start=round(v["started_at"]-at,3),end=round(v["ends_at"]-at,3),
                 heard=v["track_id"],seconds=v["duration"],ad=v["audio_file"]=="spot-1630.mp3") for v in observed]
    songs=[v for v in actual if v["type"]=="track"]
    return dict(room=room,listener=listener,cut=at,requested=(t.store.get_listener_request(req["id"])["status"] if listener else None),
                scheduled_song=t.sea["id"],shorter=short["id"],prepared=prior.recording.track_id if prior else None,
                underway=bool(intro_id),events=actual,
                booked_on_time=any(v['ad'] and v['start']==room for v in actual),
                before_intro_s=actual[0]["start"] if actual else room,
                played_s=songs[0]["seconds"] if songs else 0,
                uncovered_s=round(room-sum(min(room,v["end"])-v["start"] for v in actual),3))
a=[]
for room,listener in [(200,False),(224,False),(230,False),(200,True),(190,False)]:
    class Scenario(ShowSongTests):
        async def exercise(self):
            a.append(await measure(self,room,listener))
    result=unittest.TextTestRunner(verbosity=2).run(Scenario('exercise'))
    if not result.wasSuccessful(): raise SystemExit(1)
print(json.dumps(a))
Path(sys.argv[1]).write_text(json.dumps(a,indent=2)+"\n")
