"""Read one official observation into two disposable radio stores. No station access."""
from pathlib import Path
import asyncio,sys,time,hashlib,unittest,json
from datetime import datetime
from urllib.parse import parse_qs,urlsplit
sys.path.insert(0,str(Path("addons/tests").resolve()))
import test_radio_weather as harness
import weather_kma as weather
stage=sys.argv[1]
dst=Path(sys.argv[2])
source=dst.parent/"observations.html"
fetch_stamp=dst/"source.json"
def log(where,d):
 where.write_text(json.dumps(d,indent=2,ensure_ascii=False))
 print("Observed "+json.dumps(d,ensure_ascii=False),flush=True)
def digest(b):return hashlib.sha256(b).hexdigest()
if stage=="fetch":
 try:
  raw=asyncio.run(weather.fetch_observations())
  source.write_bytes(raw)
  log(fetch_stamp,dict(checked=time.time(),bytes=len(raw),digest=digest(raw)))
 except Exception as exc:
  log(fetch_stamp,dict(checked=time.time(),error=type(exc).__name__))
 sys.exit()
class Weather(harness.WeatherTests):
 async def runTest(self):
  if self.kind=="sample":
   # Factual readings in tenths from the Jan 1 17:00 KST observation.
   values={108:-71,105:-45,133:-44,156:-34,159:-5,184:28}
   top='<div class="cmp-table-topinfo">기상실황표 2027.01.01.17:00</div><table id="weather_table"><tr id="table_header2"><th>이름</th><th>현재기온</th><th>습도%</th><th>현재일기</th></tr>'
   entries=[f'<tr><td><a href="city-obs.do?tm=2027.1.1.17:00&amp;stn={n}">{weather.POINTS[n][0]}</a></td><td>{v/10}</td><td></td><td></td></tr>' for n,v in values.items()]
   raw=(top+''.join(entries)+'</table>').encode()
   self.now=datetime(2027,1,1,17,13,tzinfo=weather.KST).timestamp()
  else:
   capture=json.loads(fetch_stamp.read_text())
   if not source.exists():
    log(dst/f"{stage}-live.json",dict(phase=stage,result='unavailable'))
    return
   raw=source.read_bytes()
   self.assertEqual(digest(raw),capture['digest'])
   self.now=capture["checked"]
  data=dict(stage=stage,kind=self.kind,digest=digest(raw),observed_at=self.now,selected=0)
  t=weather._CityTable()
  t.feed(raw.decode('utf-8-sig'));t.close()
  data['rows']=len(t.rows)
  data['label']=t.stamp
  dates=set()
  for l,_ in t.rows:
   for ts in parse_qs(urlsplit(l).query).get("tm",[]):
    if len(ts)<24 and set(ts)<=set("0123456789.:"):dates.add(ts)
  data['links']=sorted(dates)[:5]
  target=dst/f"{stage}-{self.kind}.json"
  async def fetch():return raw
  try:
   await self.desk.refresh(self.air,self.home,fetch=fetch,render=self.render)
  except ValueError as exc:
   data["result"]=str(exc)[:90];data["calls"]=self.render.await_count
   self.assertEqual(self.render.await_count,0)
   log(target,data)
   if self.kind=="sample":
    self.assertEqual(stage,"parent")
    self.assertEqual(str(exc),"Insufficient regional coverage")
   return
  report=self.desk.latest.report
  self.assertTrue(report.observed<=self.now<report.expires)
  self.assertEqual(self.render.await_count,1)
  if self.kind=="sample":self.assertEqual({n:r.tenths for n,r in report.readings.items()},values)
  regions=[next(q for q in a if q in report.readings) for a in weather.AREAS]
  self.assertEqual(len(set(regions)),6)
  data.update(observed=report.observed,regions=regions,selected=len(report.readings),speech=report.national(),
    expires=report.expires,issued_to_checked_s=round(self.now-report.observed,3))
  self.assertIsNone(self.desk.fill(self.db,'main',report.expires,100))
  self.assertIsNone(self.desk.fill(self.db,'main',self.now,10))
  if self.now+20<=report.expires:
   await self.air.tick()
   self.assertIn("weather",self.air.public_on_air("main")["playing"])
   self.assertIsNone(self.desk.fill(self.db,"main",self.now,100))
   data.update(result="selected",repeated=False,expired=False)
  else:data["result"]="not enough time"
  log(target,data)
cases=unittest.TestSuite()
for task in ("sample","live"):
 c=Weather("runTest")
 c.kind=task
 cases.addTest(c)
done=unittest.TextTestRunner().run(cases)
if not done.wasSuccessful()or done.skipped:raise SystemExit(1)
