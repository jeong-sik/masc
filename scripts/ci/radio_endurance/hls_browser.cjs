const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const fs=require("node:fs/promises"),path=require("node:path"),readline=require("node:readline"),assert=require("node:assert/strict");
const [origin,out]=process.argv.slice(2);
const state={history:[],receivers:[],errors:[],network:[]};
const media=[["tv","video"],["radio","audio"],["steady-tv","video"],["steady-radio","audio"]];
const moment=()=>performance.timeOrigin+performance.now();
async function run(){
  const browser=await chromium.launch(),contexts=[],screens=[];
  state.version=browser.version();
  const steps=readline.createInterface({input:process.stdin});
  const save=async ()=>fs.writeFile(path.join(out,"players.json"),JSON.stringify(state,null,2));
  async function view(name){
    const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:1400,height:940},serviceWorkers:"block"});
    contexts.push(ctx);
    await ctx.route("**/*",r=>{
      const req=r.request(),u=new URL(req.url());
      if(u.origin!==origin||!["GET","HEAD"].includes(req.method()))return r.abort();
      if(u.pathname==="/listen-test")return r.fulfill({contentType:"text/html",body:'<!doctype html><meta charset="utf-8"><title>HLS probe</title><style>body{background:#111;color:white;margin:35px}video{width:1280px}h2{font:22px sans-serif}</style><h2>MASC Radio / HLS</h2><button>재생</button><script src="/read-hls.js"></script>'});
      if(u.pathname==="/read-hls.js")return r.fulfill({path:process.env.HLS_READER,contentType:"application/javascript"});
      return r.continue();
    });
    const p=await ctx.newPage();
    p.on("pageerror",err=>state.errors.push({name,what:err.message}));
    p.on("response",res=>{
      const url=new URL(res.url());
      if(!url.pathname.startsWith("/studio/output/"))return;
      const mime=res.headers()["content-type"];
      state.network.push({name,at:moment(),status:res.status(),file:path.basename(url.pathname),mime});
    });
    p.on("console",c=>{if(c.type()==="error")console.error(name,c.text().slice(0,180))});
    p.setDefaultTimeout(24000);
    return p;
  }
  try{
    if(process.env.PUBLIC_RECEIVER)await require('./observe_public.cjs')(browser,out,process.env.PUBLIC_RECEIVER);
    // Let all four receiver audio clocks demonstrably advance before any
    // publication. These graphs carry only zero and never feed the detector.
    const prepared=new Map();
    state.clocks=[];
    for(const [name] of media){
      const p=await view(name);
      await p.goto(origin+"/listen-test");
      await p.evaluate(()=>{
        document.querySelector("button").onclick=async()=>{
          const ctx=window.prior=new AudioContext({sampleRate:48000});
          window.epoch=performance.now();
          const source=window.prime=ctx.createConstantSource();
          source.offset.value=0;
          source.connect(ctx.destination);
          source.start();
          await ctx.resume();
        };
      });
      prepared.set(name,p);
    }
    await Promise.all([...prepared.values()].map(p=>p.click("button")));
    for(const [name,p] of prepared){
      await p.waitForFunction(()=>window.prior?.state==="running"&&prior.currentTime>.65);
      const elapsed=await p.evaluate(()=>({seconds:prior.currentTime,elapsed_ms:performance.now()-epoch}));
      state.clocks.push({name,...elapsed});
    }
    console.error("clocks before start",JSON.stringify(state.clocks));
    const desk=await view("sender");
    await desk.goto(origin+"/studio?ch=main");
    await desk.click("#auto-toggle");await desk.check("#hls-enable");await desk.click("#toggle");
    await desk.waitForSelector("body[data-sending]");await desk.waitForSelector("#hls-tv[href]");
    console.log("sender");
    for await(const command of steps){
      if(command==="end")break;
      if(command==="start"){
        for(const [name,tag] of media){
          const href=await desk.locator("#hls-"+name.replace("steady-","")).getAttribute("href");
          const p=prepared.get(name);
          screens.push({name,tag,p,href});
          const info=await p.evaluate(({name,tag,href,meter})=>{
            window.trace={name,tag,samples:[],errors:[],events:[],frames:[],frags:[]};
            const m=document.createElement(tag);
            window.player=m;
            m.controls=true;document.body.appendChild(m);
            const when=()=>performance.timeOrigin+performance.now();
            document.querySelector("h2").textContent="MASC Radio · "+name+" · HLS.js "+Hls.version;
            for (const kind of ["loadedmetadata","waiting","seeking","seeked","playing","stalled","ended","pause","error"])m.addEventListener(kind,()=>trace.events.push({kind,time:m.currentTime,at:when(),audio:window.ctx?.currentTime??0}));
            document.querySelector("button").onclick=async ()=>{
              const ctx=window.ctx=window.prior;
              trace.active=ctx.currentTime;
              window.prime.stop();window.prime.disconnect();
              trace.opened=when();
              try{
                await ctx.resume();
                const worklet=URL.createObjectURL(new Blob([meter],{type:"application/javascript"}));
                try{await ctx.audioWorklet.addModule(worklet)}finally{URL.revokeObjectURL(worklet)}
                const node=window.toneNode=new AudioWorkletNode(ctx,"tones",{numberOfOutputs:1,outputChannelCount:[1]});
                node.port.onmessage=e=>{trace.samples.push({...e.data,at:when(),playhead:m.currentTime,audio:ctx.currentTime})};
                window.reader=ctx.createMediaElementSource(m);
                reader.connect(node);node.connect(ctx.destination);
                const h=window.feed=new Hls();
                trace.sync=h.config.liveSyncDurationCount;
                h.on(Hls.Events.ERROR,(_,d)=>trace.errors.push({reason:d.details,fatal:d.fatal,at:when()}));
                h.on(Hls.Events.FRAG_BUFFERED,(_,d)=>trace.frags.push({seq:d.frag.sn,at:when(),end:d.frag.end}));
                h.on(Hls.Events.MANIFEST_PARSED,()=>m.play().catch(e=>trace.errors.push({reason:String(e),fatal:true})));
                if(tag==="video"){
                  function frame(t,q){
                    trace.frames.push({at:when(),mediaTime:q.mediaTime,seen:q.presentedFrames});
                    m.requestVideoFrameCallback(frame);
                  }
                  m.requestVideoFrameCallback(frame);
                }
                h.loadSource(new URL(href,location.href).href);h.attachMedia(m);
              }catch(e){trace.errors.push({reason:String(e),fatal:true})}
            };
            return {version:Hls.version,supported:Hls.isSupported(),native:m.canPlayType("application/vnd.apple.mpegurl")};
          },{name,tag,href,meter:await fs.readFile(path.join(__dirname,"tones.js"),"utf8")});
          state.hls=info;
          assert(info.supported&&info.version==="1.7.5");
        }
        state.entries=[];
        async function play(pair,count){
          const until=moment()+18500;
          while(moment()<until){
            const observed=await Promise.all(pair.map(async s=>{
              const answer=await fetch(new URL(s.href,origin));
              assert.equal(answer.status,200);
              const text=await answer.text();
              const segments=text.split("\n").filter(l=>l.endsWith(".m4s"));
              return {name:s.name,available:segments.length,segments};
            }));
            if(observed.every(k=>k.available>=count)){
              const output=await (await fetch(origin+"/studio/status?ch=main")).json();
              const row={target:count,at:moment(),frames:output.transmission.output.frames,lists:observed};
              state.entries.push(row);
              console.error("start",JSON.stringify(row));
              await Promise.all(pair.map(s=>s.p.click("button")));
              return;
            }
            await desk.waitForTimeout(200);
          }
          throw new Error("Not enough segments");
        }
        await play(screens.slice(0,2),1);
        await play(screens.slice(2),4);
      }
      const hz=command==="start"?500:Number(command);
      const index=state.history.length;
      const pages=await Promise.all(screens.map(async({name,p,tag})=>{
        const j=state.history.at(-1)?.pages.find(row=>row.name===name).j||0;
        const w=await p.waitForFunction(({hz,j})=>{
          if(trace.errors.some(e=>e.fatal))return {failure:trace.errors};
          let n=0;
          for(let i=j;i<trace.samples.length;i++){
            n=trace.samples[i].hz===hz?n+1:0;
            if(n===10)return {j:i+1,...trace.samples[i-9],audioSampleRate:ctx.sampleRate};
          }
          return null;
        },{hz,j},{polling:80});
        const signal=await w.jsonValue();await w.dispose();
        assert(!signal.failure,JSON.stringify(signal.failure));
        if(tag==="video")await p.waitForFunction(()=>trace.frames.length>4);
        return {name,...signal};
      }));
      state.history.push({index,hz,pages});
      await desk.waitForTimeout(1300);
      await screens[0].p.screenshot({path:path.join(out,"received-"+index+".png")});
      await screens[2].p.screenshot({path:path.join(out,"steady-"+index+".png")});
      await save();
      console.log("heard");
    }
    for(const {p,name,tag} of screens){
      const info=await p.evaluate(()=>{
        const {samples,events,frames,frags,errors,opened,sync}=trace;
        const first=samples.find(s=>s.hz);
        const tv=player.getVideoPlaybackQuality?.();
        return {name:trace.name,active:trace.active,width:player.videoWidth||0,height:player.videoHeight||0,seconds:player.currentTime,playRate:player.playbackRate,
          ready:player.readyState,frameCallbacks:frames.length,quality:tv&&{total:tv.totalVideoFrames,dropped:tv.droppedVideoFrames},
          loaded:frags.length,opened,sync,events,errors,firstAudio_ms:first?.at-opened,firstVideo_ms:frames[0]?frames[0].at-opened:null,
          waitsAfterFirst:events.filter(e=>e.kind==="waiting"&&e.at>first.at).length,
          sampleCount:samples.length,initial:samples.slice(0,4)};
      });
      const full=await p.evaluate(()=>window.trace);
      await fs.writeFile(path.join(out,name+".json"),JSON.stringify(full));
      state.receivers.push(info);
      console.error("decoded",JSON.stringify(info).slice(0,1600));
      assert(info.loaded>4 && info.sampleCount>300 && info.playRate===1 && !info.errors.some(e=>e.fatal));
      if(tag==="video")assert(info.width===1280&&info.height===720&&info.frameCallbacks>120);
      else assert(!info.width&&!info.frameCallbacks);
      await p.evaluate(async()=>{feed.destroy();await ctx.close()});
    }
    assert.deepEqual(state.errors,[]);
    await desk.click("#toggle");await desk.waitForSelector("body:not([data-sending])");
    console.log("closed");
  }finally{
    for(const s of screens){
      const detail=await s.p.evaluate(()=>window.trace).catch(()=>null);
      if(detail)await fs.writeFile(path.join(out,s.name+"-last.json"),JSON.stringify(detail));
    }
    await save();steps.close();
    for(const ctx of contexts)await ctx.close();
    await browser.close();
  }
}
run().catch(e=>{console.error(e);process.exitCode=1});
