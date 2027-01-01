"""Two ephemeral, local stations. Spoken time checks only. No external media."""
import asyncio,hashlib,json,math,os,shutil,socket,subprocess,sys,time,unittest
from pathlib import Path
from aiohttp import ClientSession,ClientTimeout,ClientError
sys.path.insert(0,str(Path('addons/tests').resolve()))
import test_radio_station_service as harness
from store import RadioStore
from models import TrackSource
from search import TrackSearcher
dst=Path(sys.argv[1])
downtime=59.202

class Aircheck(harness.StationServiceTests):
 def pieces(self):
  root=self.root/"material"
  root.mkdir(mode=0o700)
  for i,duration in enumerate([7,90]):
   text=" ".join(f"Test transmission number {i+1}. Record {j}. The studio clock is running." for j in range(1,42))
   source=self.root/f"read-{i}.wav"
   subprocess.run(["espeak-ng","-s","148","-w",str(source),text],check=True)
   target=root/f"Clock - Check{i}.mp3"
   subprocess.run(["ffmpeg","-nostdin","-loglevel","error","-i",str(source),"-t",str(duration),
                  "-codec:a","libmp3lame","-b:a","96k","-ar","48000",str(target)],check=True)
   target.chmod(0o600)
  return root

 async def runTest(self):
  root=await asyncio.to_thread(self.pieces)
  db=RadioStore(self.state)
  self.addCleanup(db.close)
  lookup=TrackSearcher(db,music_dir=root,allow_live_network=False,allow_youtube=False,ffprobe=shutil.which('ffprobe'))
  self.assertEqual(await lookup.scan_local_music_async(),2)
  tracks=sorted(db.list_tracks(source=TrackSource.LOCAL),key=lambda q:q["title"])
  first,next_=tracks
  original=Path(next_['local_path']).read_bytes()
  with socket.socket() as listener:
   listener.bind(("127.0.0.1",0))
   port=listener.getsockname()[1]
  self.args+=["--web-port",str(port),"--music-dir",str(root),"--ffmpeg",shutil.which("ffmpeg")]
  detached=self.scene=="independent"
  service=await self.launch() if detached else None
  ctrl=await self.start(embedded=not detached)
  old_pid=service.pid if detached else ctrl.pid
  hello=await self.call(ctrl,"initialize",{})
  self.assertEqual(hello["serverInfo"]["name"],"radio")
  origin=f"http://127.0.0.1:{port}"
  steps=[]
  times=[]
  async with ClientSession(timeout=ClientTimeout(total=1)) as web:
   async def request(endpoint,begin=None):
    try:
     headers={"Range":"bytes=2048-4095"} if begin else {}
     async with web.get(origin+endpoint,headers=headers) as r:
      value=await r.read() if endpoint.startswith("/track/") else await r.json() if r.status==200 else None
      return r.status,value
    except (TimeoutError,OSError,ClientError):
     return 0,None
   async def frame():
    a,_=await request("/station")
    b,j=await request("/on-air?ch=main")
    return a,b,(j or {}).get("playing") or {}
   for tr in tracks:
    receipt=await self.radio(ctrl,"radio_play",track_id=tr["id"])
    self.assertFalse(receipt['isError'],receipt)
   before=await self.radio(ctrl,"radio_status")
   before=before["structuredContent"]
   a,b,j=await frame()
   self.assertEqual((a,b),(200,200))
   row=db.current_segment()
   self.assertEqual((j["id"],row["track_id"]),(row["id"],first["id"]))
   queued=db.next_queued("main")
   self.assertEqual(queued["track_id"],next_["id"])
   expected=row["ends_at"]
   path="/track/"+next_["id"]
   await asyncio.sleep(max(0,expected-time.time()-0.12))
   at=time.time()
   ctrl.stdin.close()
   await asyncio.wait_for(ctrl.wait(),10)
   stopped=time.time()
   for step in range(59):
    await asyncio.sleep(max(0,at+step+0.85-time.time()))
    now=time.time()
    a,b,j=await frame()
    matched=j.get("id")==queued["id"]
    status,piece=await request(path,True) if matched else (None,None)
    steps.append(dict(after=round(now-at,4),station=a,air=b,queued=matched,part=status,
                  equal=status==206 and piece==original[2048:4096]))
   await asyncio.sleep(max(0,at+downtime-time.time()))
   rejoining=time.time()
   replacement=await self.start(embedded=not detached)
   init=await self.call(replacement,"initialize",{})
   self.assertEqual(init["serverInfo"]["name"],"radio")
   after=(await self.radio(replacement,"radio_status"))["structuredContent"]
   effective=time.time()
   a,b,j=await frame()
   full,blob=await request(path)
   rows=db.db.execute("SELECT start_seq,track_id,started_at,ends_at,duration,status FROM segments WHERE started_at IS NOT NULL ORDER BY start_seq").fetchall()
   starts=[dict(seq=r['start_seq'],began=round(r['started_at']-expected,6),length=r['duration'],status=r['status'])
           for r in rows]
   info=dict(scene=self.scene,preexisting_queue=1,first_duration=first['seconds'],next_duration=next_['seconds'],
        different_controllers=ctrl.pid!=replacement.pid,same_producer=(service is not None and service.returncode is None and service.pid==old_pid),
        disconnected=round(at-expected,6),stop_s=round(stopped-at,6),start_requested_s=round(rejoining-at,6),
        back_s=round(effective-at,6),starts=starts,observations=len(steps),http_200=sum(x['station']==x['air']==200 for x in steps),
        intended=sum(x['queued'] for x in steps),byte_matches=sum(x['equal'] for x in steps),
        after_id=j.get("id")==queued["id"],after_200=a==b==200,remaining=after["channel"]["queued_count"],
        previous_expired=before["queue_revision"]!=after["queue_revision"],
        mp3=len(blob or b""),full=full==200 and blob==original,sha256=hashlib.sha256(original).hexdigest())
   (dst/(self.scene+".json")).write_text(json.dumps(dict(info=info,samples=steps),indent=2))
   print("Observed "+json.dumps(info),flush=True)
   self.assertTrue(info["different_controllers"])
   self.assertEqual([x["track_id"] for x in rows],[first["id"],next_["id"]])
   self.assertEqual(after["channel"]["now_playing"]["id"],queued["id"])
   self.assertTrue(info['after_id'] and info['after_200'] and info['full'] and info['previous_expired'])
   self.assertEqual(info["remaining"],0)
   if detached:
    self.assertTrue(info["same_producer"])
    self.assertLess(abs(starts[1]["began"]),0.7)
    self.assertEqual((info['http_200'],info['intended'],info['byte_matches']),(59,59,59))
   else:
    self.assertEqual(info['http_200'],0)
    self.assertGreater(starts[1]["began"],58.0)
   replacement.stdin.close()
   self.assertEqual(await asyncio.wait_for(replacement.wait(),10),0)
  if service:await self.stop(service)
cases=unittest.TestSuite()
for scene in ("independent","embedded"):
 case=Aircheck("runTest");case.scene=scene;cases.addTest(case)
result=unittest.TextTestRunner(verbosity=2).run(cases)
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
