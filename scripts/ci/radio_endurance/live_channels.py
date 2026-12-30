"""Collect real input, compare every published snapshot with signed PCM in NumPy."""
import asyncio,contextlib,hashlib,importlib.util,json,statistics,sys,time
from pathlib import Path
from unittest.mock import patch
import numpy as np
import studio_hls

def load_old():
    def module(name,where):
        spec=importlib.util.spec_from_file_location(name,Path("previous/addons/radio")/where)
        m=importlib.util.module_from_spec(spec)
        sys.modules[name]=m
        spec.loader.exec_module(m)
        return m
    with patch.dict(sys.modules):
        module("studio_sound","studio_sound.py")
        return module("old_hls","studio_hls.py").Simulcast

class Trace:
    def __init__(self,folder):
        self.folder=folder
        self.pcm=[]
        self.cost=[]
        self.saved=[]
        self.snapshots={"ws":[],"http":[]}
        self.old=load_old()

    def start(self):
        self.original=studio_hls.Simulcast._delivered
        def receive(stream,number,previous,block,late,**kw):
            begin=time.perf_counter_ns()
            self.original(stream,number,previous,block,late,**kw)
            self.cost.append(time.perf_counter_ns()-begin)
            self.stream=stream
            self.pcm.append(block)
            assert len(self.pcm)==stream.frames
            self.saved.append((stream.peak_dbfs,stream.stereo.latest if stream.stereo else None))
        studio_hls.Simulcast._delivered=receive

    def observe(self,path,info):
        if info:
            self.snapshots[path].append([info["frames"],info["state"],info.get("stereo_input")])

    async def sample(self,read):
        while True:
            self.observe("http",await read())
            await asyncio.sleep(.122)

    def meter_time(self):
        # Replay only the PCM blocks observed on this run through the
        # two real meters. Exclude import and station setup on each side.
        s=self.stream
        timings=[]
        outputs={}
        for i in range(8):
            trial={}
            for name,cls in ([("base",self.old),("head",studio_hls.Simulcast)][::(-1 if i%2 else 1)]):
                tester=cls(s.output,s.permit,s.channel,"timing",s.latest,s.next_frame,s.clock,s.timeout)
                before=time.process_time_ns()
                for chunk in self.pcm:
                    tester._meter(chunk)
                    tester.frames+=1
                duration=time.process_time_ns()-before
                trial[name]=duration
                outputs[name]=(tester.frames,tester.silent_blocks,tester.max_silent_run,tester.peak_dbfs)
            assert outputs["base"]==outputs["head"]
            timings.append(trial)
        return dict(ns=timings,ids=outputs,us_per_block={k:statistics.median(d[k] for d in timings)/1000/len(self.pcm) for k in ("base","head")})

    def finish(self):
        studio_hls.Simulcast._delivered=self.original
        raw=b"".join(self.pcm)
        (self.folder/"delivered.s16le").write_bytes(raw)
        channels=self.stream.permit.channel.audio_channels
        fps=self.stream.picture.fps
        pcm=np.frombuffer(raw,dtype="<i2").reshape(-1,channels).astype(float)/32768
        assert len(pcm)==len(self.pcm)*(48000//fps)
        def db(peak):
            return round(float(20*np.log10(peak)),1) if peak else None
        p=np.max(np.abs(pcm).reshape(len(self.pcm),-1),axis=1)
        assert all(db(x)==measured[0] for x,measured in zip(p,self.saved,strict=True))
        expected={}
        count=0
        last=None
        reasons={}
        if channels==2:
            for i in range(0,len(pcm)-23999,24000):
                end=(i+24000)*fps//48000
                section=pcm[i:i+24000]
                a,b=np.abs(section).max(axis=0)
                mono=np.abs(np.mean(section,axis=1)).max()
                low=None
                if a<.001<=b:low="left"
                if b<.001<=a:low="right"
                if min(a,b)>=.001 and mono<.001:low="mono"
                if low:
                    count+=1
                    reasons[low]=reasons.get(low,0)+1
                    last=dict(input=low,end_frame=end)
                expected[end]=dict(end_frame=end,peak_dbfs=list(map(db,(a,b,mono))),low=low,low_windows=count,last_low=last)
        for i,(_,snapshot) in enumerate(self.saved,1):
            assert snapshot==expected.get(i-i%(fps//2)), (i,snapshot)
        def stats(path):
            records=self.snapshots[path]
            hits={}
            for frame,state,m in records:
                want=expected.get(frame-frame%(fps//2)) if state=="live" else None
                assert m==want, (path,frame,state,m,want)
                if m:hits[m["end_frame"]]=m
            assert records and bool(hits)==(channels==2)
            if self.folder.name=="mixed":
                assert set(v["low"] for v in hits.values())=={"left","right","mono",None}
            return dict(checked=len(records),live=sum(r[1]=="live" for r in records),windows=len(hits))
        intervals=[]
        for f,r in expected.items():
            if r["low"]:
                if intervals and intervals[-1][0]==r["low"] and intervals[-1][-1]==f/fps-.5:
                    intervals[-1][-1]=f/fps
                else:intervals.append([r["low"],f/fps-.5,f/fps])
        if self.folder.name=="mixed":
            assert set(reasons)=={"left","right","mono"} and last["input"]=="mono" and r["low"] is None
        else:
            assert not reasons
        d=dict(case=self.folder.name,sha=hashlib.sha256(raw).hexdigest(),frames=len(self.pcm),samples=len(pcm),channels=channels,
               fps=fps,peaks=len(p),windows=len(expected),low=reasons,intervals=intervals,
               api=stats("http"),publisher=stats("ws"),actual_delivery_us=[round(x/1e3,2) for x in np.percentile(self.cost,[50,95,99,100])],
               meter=self.meter_time())
        print("stereo input",d,flush=True)
        record=dict(summary=d,observations=self.snapshots,reference=expected,delivery_ns=self.cost)
        (self.folder/"live-meter.json").write_text(json.dumps(record,allow_nan=False,indent=2)+"\n")
