const { chromium }=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const fs=require("node:fs/promises");
const path=require("node:path");
const assert=require("node:assert/strict");
const [origin,out]=process.argv.slice(2);
const pipe=require("node:readline").createInterface({input:process.stdin});
const input=pipe[Symbol.asyncIterator]();
const results={samples:[],errors:[],writes:[],private:[],responses:[],signals:[]};
async function run(){
  const browser=await chromium.launch(), all=[];
  async function listener(name){
    const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:1360,height:940},serviceWorkers:"block"});
    ctx.setDefaultTimeout(22000);
    await ctx.route("**/*",route=>{
      const req=route.request(),url=new URL(req.url());
      if(url.origin!==origin)return route.abort();
      if(url.pathname.startsWith("/studio/"))results.private.push(url.pathname);
      if(req.method()!=="GET"&&req.method()!=="HEAD"){results.writes.push(url.pathname);return route.abort()}
      return route.continue();
    });
    await ctx.addInitScript(()=>{
      const connect=AudioNode.prototype.connect;
      window.probe=[];
      // Observe timing. Neither alter playback nor attach any media.
      window.timings=[];
      const log=(action,fields={})=>window.timings.push({action,at:performance.now(),ctx:window.meter?.context.currentTime,...fields});
      const read=window.fetch;
      window.fetch=async function(url,...args){
        const audio=typeof url==="string"&&url.startsWith("/voice/");
        if(audio)log("get");
        const result=await read.call(this,url,...args);
        if(audio)log("headers");
        return result;
      };
      const bytes=Response.prototype.arrayBuffer;
      Response.prototype.arrayBuffer=async function(){
        const data=await bytes.call(this);
        if(new URL(this.url,location.href).pathname.startsWith("/voice/"))log("bytes",{bytes:data.byteLength});
        return data;
      };
      const decode=BaseAudioContext.prototype.decodeAudioData;
      BaseAudioContext.prototype.decodeAudioData=function(data,...args){
        const size=data.byteLength;
        log("decode",{size});
        const pending=decode.call(this,data,...args);
        pending?.then(x=>log("decoded",{duration:x.duration,size}),()=>log("error"));
        return pending;
      };
      const stop=AudioBufferSourceNode.prototype.stop;
      AudioBufferSourceNode.prototype.stop=function(...args){
        if(this.buffer?.duration>1)log("stop",{scheduled:args[0]??this.context.currentTime,duration:this.buffer.duration});
        return stop.apply(this,args);
      };
      const start=AudioBufferSourceNode.prototype.start;
      AudioBufferSourceNode.prototype.start=function(...args){
        const result=start.apply(this,args);
        if(this.buffer?.duration>1){
          window.currentVoice=this;
          log("start",{scheduled:args[0]??this.context.currentTime,duration:this.buffer.duration,offset:args[1]});
        }
        return result;
      };
      AudioNode.prototype.connect=function(...args){
        const result=connect.apply(this,args);
        if(this instanceof AnalyserNode&&args[0]===this.context.destination&&!window.meter){
          const m=window.meter=this.context.createAnalyser();
          m.fftSize=8192;
          m.smoothingTimeConstant=0;
          connect.call(this,m);
          setInterval(()=>{
            const buf=new Float32Array(m.frequencyBinCount);
            m.getFloatFrequencyData(buf);
            let ix=0;
            for(let i=1;i<buf.length;i++)if(buf[i]>buf[ix])ix=i;
            const db=buf[ix],hz=ix*m.context.sampleRate/m.fftSize;
            const rate=window.currentVoice?.playbackRate.value??1;
            window.probe.push({at:Date.now(),hz,rate,db,ctx:m.context.currentTime});
          },100);
        }
        return result;
      };
    });
    const page=await ctx.newPage();
    all.push({ctx,page,name});
    page.on("pageerror",e=>results.errors.push(e.message));
    page.on("response",r=>{
      const u=new URL(r.url());
      if(u.pathname.startsWith("/voice/")||["/on-air","/station"].includes(u.pathname))
        results.responses.push([name,Date.now(),u.pathname,r.status(),r.headers()["x-radio-receiver"]]);
    });
    await page.goto(origin+"/?ch=main&video=auto");
    await page.click("#tune");
    await page.waitForFunction(()=>window.probe.some(x=>x.db>-60)||!document.getElementById("hear").hidden);
    if(await page.isVisible("#hear"))await page.click("#hear");
    return page;
  }
  async function capture(page,phase,hz,epoch){
    await page.waitForFunction(hz=>window.probe.length>=3&&window.probe.slice(-3).every(x=>x.db>-60&&x.rate>=1&&x.rate<=1.061&&Math.abs(x.hz-hz*x.rate)<9),hz);
    const row=await page.evaluate(({hz,phase,epoch})=>{
      const watched=document.getElementById("studio-screen");
      const p=window.probe.find(x=>x.at>=epoch&&x.db>-60&&x.rate>=1&&x.rate<=1.061&&Math.abs(x.hz-hz*x.rate)<9);
      const badge=document.getElementById("live-state").textContent;
      const credit=document.getElementById("relay-source");
      const source=credit&&!credit.hidden?credit.textContent:"";
      const controls=["studio-link","studio-watch"].some(id=>!document.getElementById(id).hidden);
      const probe=document.createElement("canvas");
      probe.width=80;probe.height=45;
      const c=probe.getContext("2d");
      c.drawImage(watched,0,0,80,45);
      const rgb=c.getImageData(0,0,80,45).data;
      const pixels=rgb.reduce((h,x)=>(h*31+x)>>>0,0);
      return {phase,badge,source,controls,pixels,elapsedMs:p.at-epoch,frequency:p.hz,rate:p.rate,reference:hz,db:p.db,
        width:watched.width,visible:!watched.hidden&&watched.getBoundingClientRect().height>0,
        caption:watched.getAttribute("aria-label"),choice:document.getElementById("air-screen").getAttribute("aria-pressed")};
    },{hz,phase,epoch});
    results.samples.push(row);
    console.error(JSON.stringify(row));
    await page.screenshot({path:path.join(out,phase+".png")});
    assert(row.visible&&row.choice==="true"&&row.width===1920&&row.pixels>0&&!row.controls,phase);
    assert.equal(row.badge,"방송 중");
    assert.equal(row.source.startsWith("예비 방송"),hz===1000);
    assert(row.caption.includes(hz===1000?"임시 안내 신호":hz===600?"원본 첫 신호":"복귀 신호"));
    if(hz!==600)assert(!row.caption.includes("원본 첫 신호"));
  }
  async function step(s,expected){
    console.log(s);
    const data=await input.next();
    assert(!data.done);
    const [reply,at]=data.value.split(" ");
    assert.equal(reply,expected);
    return Number(at);
  }
  try {
    const begin=Date.now(),a=await listener("existing");
    await a.waitForSelector("#studio-screen[aria-label]:visible");
    await capture(a,"live",600,begin);
    const down=await step("on","down");
    await capture(a,"outage",1000,down);
    const join=Date.now(),b=await listener("new");
    await capture(b,"joined",1000,join);
    // Cross the regular 30 s schedule refresh as well as the handover.
    const answer=await a.waitForResponse(r=>new URL(r.url()).pathname==="/station"&&r.headers()["x-radio-receiver"]==="continuity",{timeout:42000});
    await answer.finished();
    await capture(a,"after-refresh",1000,Date.now()-400);
    const up=await step("heard","up");
    await Promise.all([capture(a,"returned",1500,up),capture(b,"returned-new",1500,up)]);
    for(const k of ["errors","writes","private"])assert.deepEqual(results[k],[]);
  } catch(e){
    for(const {page,name} of all)await page.screenshot({path:path.join(out,"error-"+name+".png")});
    throw e;
  } finally {
    for(const {page,ctx,name} of all) {
      const times=await page.evaluate(()=>window.timings);
      const gaps=[];
      for(let i=0;i<times.length;i++)if(times[i].action==="stop"){
        const end=times[i];
        const span=times.slice(i+1);
        const next=span.find(r=>r.action==="start");
        if(!next)continue;
        const bytes=span.find(r=>r.action==="bytes");
        const decode=span.find(r=>r.action==="decode");
        const decoded=span.find(r=>r.action==="decoded");
        const headers=span.find(r=>r.action==="headers");
        const get=span.find(r=>r.action==="get");
        gaps.push({from:end.duration,to:next.duration,scheduledMs:(next.scheduled-end.scheduled)*1000,
          requestMs:headers?.at-get?.at,bytes:bytes?.bytes,bodyMs:bytes?.at-headers?.at,
          decodingMs:decoded?.at-decode?.at,submitMs:next.at-end.at});
      }
      console.error(JSON.stringify({name,gaps}));
      (results.handover??={})[name]={gaps,times};
      results.signals.push([name,await page.evaluate(()=>window.probe)]);
      await ctx.close();
    }
    await fs.writeFile(path.join(out,"listeners.json"),JSON.stringify(results,null,2));
    await browser.close();pipe.close();
  }
}
run().catch(e=>{console.error(e);process.exitCode=1});
