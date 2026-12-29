const { chromium } = require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const assert=require("node:assert/strict");
const fs=require("node:fs/promises");
const path=require("node:path");
const [local,publicOrigin,out,second]=process.argv.slice(2);
const observations={failures:[],errors:[],devices:[],private:[],writes:[],responses:[]};
async function monitor(browser,base){
  const context=await browser.newContext({locale:"ko-KR",viewport:{width:1400,height:960},serviceWorkers:"block"});
  context.setDefaultTimeout(13000);
  await context.exposeBinding("device",(_,method)=>observations.devices.push(method));
  await context.addInitScript(()=>{
    for(const method of ["getUserMedia","getDisplayMedia"])if(navigator.mediaDevices)Object.defineProperty(navigator.mediaDevices,method,
      {value:async()=>{await window.device(method);throw Error("No devices in a rehearsal")}});
    window.peerStats=[];
    window.signals=[];
    window.channels=[];
    const stats=RTCPeerConnection.prototype.getStats;
    const ids=new Map();
    RTCPeerConnection.prototype.getStats=async function(...args){
      const rows=await stats.apply(this,args);
      if(!ids.has(this))ids.set(this,ids.size);
      for(const report of rows.values())if(report.type==="inbound-rtp"&&report.kind==="audio"){
        peerStats[ids.get(this)]={packets:report.packetsReceived,bytes:report.bytesReceived};
      }
      return rows;
    };
    const send=RTCDataChannel.prototype.send;
    RTCDataChannel.prototype.send=function(text){
      channels.push(performance.now());
      return send.apply(this,arguments);
    };
    const read=AnalyserNode.prototype.getFloatTimeDomainData;
    AnalyserNode.prototype.getFloatTimeDomainData=function(buf){
      read.call(this,buf);
      if(signals.length<60)signals.push(Math.max(...buf));
    };
    window.peers=()=>[...ids.keys()].map(x=>x.connectionState);
    window.sampleSignal=async id=>{
      const item=document.getElementById(id);
      const c=new AudioContext({sampleRate:48000});
      await c.resume();
      const stream=item.captureStream();
      const source=c.createMediaStreamSource(stream);
      const analyser=c.createAnalyser();
      analyser.fftSize=16384;
      analyser.smoothingTimeConstant=0;
      source.connect(analyser);
      try {
        const windows=[];
        const until=performance.now()+3500;
        let hz=0,rms=0;
        while(performance.now()<until){
          await new Promise(r=>setTimeout(r,250));
          const wave=new Float32Array(analyser.fftSize);
          analyser.getFloatTimeDomainData(wave);
          let crossings=0,energy=0;
          for(let i=1;i<wave.length;i++){
            if(wave[i-1]<=0&&wave[i]>0)crossings++;
            energy+=wave[i]*wave[i];
          }
          hz=crossings*c.sampleRate/wave.length;
          rms=Math.sqrt(energy/wave.length);
          const bins=new Float32Array(analyser.frequencyBinCount);
          analyser.getFloatFrequencyData(bins);
          let index=0;
          for(let j=1;j<bins.length;j++)if(bins[j]>bins[index])index=j;
          windows.push({crossings:hz,frequency:index*c.sampleRate/analyser.fftSize,rms});
          if(windows.length===6)break;
        }
        const stable=windows.slice(1);
        hz=stable.map(w=>w.frequency).sort((a,b)=>a-b)[2];
        return {hz,rms,at:item.currentTime,rate:c.sampleRate,muted:item.muted,playbackRate:item.playbackRate,windows};
      } finally {
        stream.getTracks().forEach(t=>t.stop());
        await c.close();
      }
    };
  });
  await context.route("**/*",r=>{
    const req=r.request(),u=new URL(req.url());
    if(u.origin===publicOrigin&&u.pathname.startsWith("/studio/"))observations.private.push(u.pathname);
    if(!["GET","HEAD"].includes(req.method()))observations.writes.push(u.pathname);
    if(u.origin!==base||!["GET","HEAD"].includes(req.method()))return r.abort();
    return r.continue();
  });
  const page=await context.newPage();
  page.on("pageerror",e=>observations.errors.push(e.message));
  page.on("response",r=>{
    const name=new URL(r.url()).pathname;
    if(name.startsWith("/media/")||name.startsWith("/replays"))observations.responses.push([name.split("/")[1],r.status(),r.headers()["content-type"]]);
  });
  return {context,page};
}
async function check(page){
  await page.goto(local+"/?ch=main");
  await page.click("#preview-open-check");
  const at=performance.now();
  await page.click("#preview-audio");
  await page.waitForSelector("#preview-audio-result[data-state=passed]");
  observations.audioMs=Math.round(performance.now()-at);
  observations.peak=await page.evaluate(()=>Math.max(...signals));
  const peerAt=performance.now();
  await page.click("#preview-run");
  await page.waitForSelector("#preview-result[data-state=passed]");
  observations.rtcMs=Math.round(performance.now()-peerAt);
  Object.assign(observations,await page.evaluate(()=>({peerStats,peers:peers(),echo:channels})));
  await page.screenshot({path:path.join(out,"device.png")});
  assert.equal(observations.peerStats.length,2);
  assert(observations.peerStats.every(x=>x.packets>0&&x.bytes>0));
  assert(observations.echo.length>=2);
  assert(observations.peak>0);
}
async function stage(page){
  await page.goto(publicOrigin+"/?ch=main&video=auto");
  await page.waitForSelector("#studio-screen[aria-label]:visible");
  observations.cue=await page.getAttribute("#studio-screen","aria-label");
  await page.click("#tune");
  await page.waitForFunction(()=>{
    const video=document.getElementById("vault-video");
    return (!video.paused&&video.readyState>=2)||!document.getElementById("hear").hidden;
  });
  if(await page.isVisible("#hear"))await page.click("#hear");
  await page.waitForSelector("#vault-video:visible");
  await page.waitForFunction(()=>document.getElementById("vault-video").currentTime>0);
  const image=()=>page.evaluate(()=>{
    const el=document.getElementById("vault-video");
    const canvas=document.createElement("canvas");
    canvas.width=80;canvas.height=45;
    const pen=canvas.getContext("2d");
    pen.drawImage(el,0,0,80,45);
    const bytes=pen.getImageData(0,0,80,45).data;
    return {width:el.videoWidth,height:el.videoHeight,at:el.currentTime,pixels:bytes.reduce((h,x)=>(h*31+x)>>>0,0),
      rendered:el.getVideoPlaybackQuality().totalVideoFrames};
  });
  observations.first=await image();
  observations.top=await page.locator("#vault-video").evaluate(v=>v.getBoundingClientRect().top+scrollY);
  observations.featured=await page.locator("#stage-jump").isVisible();
  await page.screenshot({path:path.join(out,"stage-receiver.png")});
  observations.stage=await page.evaluate(()=>sampleSignal("vault-video"));
  await page.waitForFunction(at=>document.getElementById("vault-video").currentTime>at+.5,observations.first.at);
  observations.next=await image();
  await page.locator("#vault-video").screenshot({path:path.join(out,"stage.png")});
  assert(observations.next.pixels!==observations.first.pixels&&observations.next.rendered>observations.first.rendered);
  if(observations.featured){
    assert(observations.top<200);
    assert(await page.isHidden("#studio-screen"));
    await page.click("#picture-fullscreen");
    await page.waitForFunction(()=>document.fullscreenElement===document.getElementById("broadcast-stage"));
    await page.screenshot({path:path.join(out,"stage-full.png")});
    await page.evaluate(()=>document.exitFullscreen());
  }
  await page.click("#replay-card > summary");
  await page.click("#replay-list .replay-rows button");
  await page.waitForFunction(()=>document.getElementById("replay-audio").currentTime>.1);
  await page.waitForSelector("#studio-screen",{state:"hidden"});
  observations.replay=await page.evaluate(()=>sampleSignal("replay-audio"));
  observations.stagePaused=await page.evaluate(()=>document.getElementById("vault-video").paused);
  await page.screenshot({path:path.join(out,"replay.png")});
  assert(observations.stagePaused&&Math.abs(observations.replay.hz-500)<12);
  await page.click("#replay-close");
  if(observations.featured)await page.waitForSelector("#stage-jump:visible");
  else await page.waitForSelector("#studio-screen[aria-label]:visible");
  await page.waitForFunction(at=>{
    const v=document.getElementById("vault-video");
    return !v.paused&&v.currentTime>at;
  },observations.next.at);
  observations.returned=await image();
  observations.final=await page.evaluate(()=>sampleSignal("vault-video"));
  assert(Math.abs(observations.final.hz-750)<12&&await page.isHidden("#replay"));
  assert(Math.abs(observations.stage.hz-750)<12&&observations.stage.rms>0);
  assert(observations.featured,"The media must be visible in the primary picture position");
  await page.click("#picture-fullscreen");
  await page.waitForFunction(()=>document.fullscreenElement===document.getElementById("broadcast-stage"));
  // Seek only the local fixture to the tail and let it end naturally.
  // The playout cue is deliberately still active when the clip ends.
  await page.evaluate(()=>{
    const video=document.getElementById("vault-video");
    video.currentTime=video.duration-.45;
  });
  await page.waitForFunction(()=>document.getElementById("vault-video").ended);
  observations.earlyEnd=await page.evaluate(()=>({
    fullscreen:document.fullscreenElement?.id==="broadcast-stage",
    stage:!document.getElementById("stage-jump").hidden,auto:!document.getElementById("studio-screen").hidden
  }));
  await page.screenshot({path:path.join(out,"stage-end.png")});
  const nextURL=publicOrigin+"/media/"+second;
  let release;
  const hold=new Promise(done=>{release=done});
  await page.route(nextURL,async route=>{await hold;await route.fallback()});
  const state=()=>page.evaluate(()=>({
    fullscreen:document.fullscreenElement?.id==="broadcast-stage",
    auto:!document.getElementById("studio-screen").hidden,
    stage:!document.getElementById("stage-jump").hidden,ready:document.getElementById("vault-video").readyState,
  }));
  try{
    const requested=page.waitForRequest(nextURL);
    console.log("NEXT");
    await requested;
    await page.waitForFunction(()=>document.getElementById("vault-video").readyState===0);
    await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))));
    observations.pending=await state();
    await page.screenshot({path:path.join(out,"stage-switch-pending.png")});
  }finally{release()}
  await page.waitForFunction(()=>{
    const v=document.getElementById("vault-video");
    return v.videoWidth===960&&v.readyState>=2&&!v.paused&&v.currentTime>0;
  });
  observations.loaded=await state();
  observations.following=await image();
  observations.nextSignal=await page.evaluate(()=>sampleSignal("vault-video"));
  await page.screenshot({path:path.join(out,"stage-switch.png")});
  assert(Math.abs(observations.nextSignal.hz-1000)<12&&observations.nextSignal.rms>0);
  for(const state of [observations.earlyEnd,observations.pending,observations.loaded]){
    assert(state.fullscreen&&state.stage&&!state.auto,"Fullscreen lost during the stage change");
  }
  await page.evaluate(()=>document.exitFullscreen());
}
async function run(){
  const browser=await chromium.launch();
  try{
    for(const [base,fn] of [[publicOrigin,stage],[local,check]]){
      const {page,context}=await monitor(browser,base);
      try{
        await fn(page);
      }catch(e){
        console.error(e);
        observations.failures.push(fn.name);
        await page.screenshot({path:path.join(out,"error-"+fn.name+".png")});
        console.log(await page.evaluate(()=>({audio:document.getElementById("preview-audio-result")?.innerText,
          rtc:document.getElementById("preview-result")?.innerText,peerStats,peers:peers(),echo:channels,
          video:[document.getElementById("vault-video").error?.message,document.getElementById("vault-video").readyState],
          title:document.querySelector("#np-title")?.innerText})));
      }finally{await context.close()}
    }
  } finally {
    console.log(JSON.stringify(observations));
    await fs.writeFile(path.join(out,"paths.json"),JSON.stringify(observations,null,2));
    await browser.close();
  }
  for(const key of ["errors","devices","private","writes","failures"])assert.deepEqual(observations[key],[]);
}
run().catch(e=>{console.error(e);process.exitCode=1});
