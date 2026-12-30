const api=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path")
const out=process.argv[2],address=process.argv[3],wait=require("node:timers/promises").setTimeout
const lines=require("node:readline").createInterface({input:process.stdin})
const it=lines[Symbol.asyncIterator]()
const modules=["/air_screen.mjs","/frame.mjs","/layers.mjs","/art.js","/director.mjs","/booth.mjs"]
const controller=process.env.COMPARE_PLAYER==="app.js"
const instrumented=process.env.RADIO_TIMING==="true"
const report={instrumented,controller,source:process.env.SOURCE,browsers:{},checks:[],failures:[]}
const persist=()=>fs.writeFile(path.join(out,"screens.json"),JSON.stringify(report,null,2)+"\n")
async function run(browser,engine,mode,delay,trial,side){
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:1440,height:940},serviceWorkers:"block"})
 const sample={engine,mode,delay,trial,side,millis:[],providers:[],denied:[],errors:[],sockets:[],files:[]}
 report.checks.push(sample)
 try{
  process.stdout.write("start\n")
  assert.equal((await it.next()).value,"ok")
  let closing=false,stamp
  ctx.setDefaultTimeout(13000)
  await ctx.addInitScript(()=>{
    window.points=[]
    const now=(phase,context,extra={})=>window.points.push({phase,ms:performance.now(),time:context?.currentTime,state:context?.state,
         sampleRate:context?.sampleRate,base:context?.baseLatency,output:context?.outputLatency,...extra})
    const connect=AudioNode.prototype.connect
      AudioNode.prototype.connect = function (...args) {
        if (this instanceof AnalyserNode && args[0] === this.context.destination) {
          window.bus=this
          now("connected",this.context)
          this.context.addEventListener("statechange",()=>now("state",this.context))
        }
        return connect.apply(this, args);
      };
      window.signal = (frequency, speech = false) => {
        if (!window.bus) return null;
        const samples = new Float32Array(window.bus.fftSize);
        window.bus.getFloatTimeDomainData(samples);
        const energy = samples.reduce((sum, x) => sum + x * x, 0);
        // Only speech can be sped up to catch the station clock. Read
        // the scheduled rate and independently measure the resulting tone.
        const speed = speech ? window.lastSource?.playbackRate.value ?? 1 : 1;
        const target = frequency * speed;
        const crossing = [];
        for (let i = 1; i < samples.length; i++) {
          const a = samples[i - 1], b = samples[i];
          if (a <= 0 && b > 0) crossing.push(i - b / (b - a));
        }
        const cycles = crossing.length;
        const hz = cycles >= 2 ? (cycles - 1) * window.bus.context.sampleRate / (crossing.at(-1) - crossing[0]) : 0;
        let fraction = 0;
        if (target && energy) {
          let sine = 0, cosine = 0;
          for (const [index, sample] of samples.entries()) {
            const angle = 2 * Math.PI * target * index / window.bus.context.sampleRate;
            sine += sample * Math.sin(angle);
            cosine += sample * Math.cos(angle);
          }
          fraction = 2 * (sine ** 2 + cosine ** 2) / (energy * samples.length);
        }
        return { starts: window.starts, contextTime: window.bus.context.currentTime, fraction, speed, hz,
          rms: Math.sqrt(energy / samples.length), cycles, size: samples.length, rate: window.bus.context.sampleRate };
      };


    window.starts=0
    const start=AudioBufferSourceNode.prototype.start
    AudioBufferSourceNode.prototype.start=function(){
       window.starts++;if(this.buffer?.duration>1){
          window.lastSource=this
          now("buffer",this.context,{when:arguments[0],offset:arguments[1],rate:this.playbackRate.value})
       }
       return start.apply(this,arguments)
    }
    const play=HTMLMediaElement.prototype.play
    HTMLMediaElement.prototype.play=function(){
       window.starts++;return play.apply(this,arguments)
    }
    window.addEventListener("click",ev=>{
      if(ev.target.closest("#air-screen"))window.chosen=performance.now()
      for(const control of ["tune","hear"]){
        if(ev.target.closest("#"+control))now(control,window.bus?.context)
      }
    },true)
    function live(){
      if(document.querySelector("#live-pill.is-live")){
        window.liveAt=performance.now()
        return
      }
      requestAnimationFrame(live)
    }
    requestAnimationFrame(live)
    function observe(){
      const screen=document.getElementById("studio-screen")
      if(screen&&!screen.hidden&&screen.getAttribute("aria-label")&&screen.getBoundingClientRect().width>0){
        const probe=document.createElement("canvas")
        probe.width=48;probe.height=27
        const pen=probe.getContext("2d")
        pen.drawImage(screen,0,0,48,27)
        const data=pen.getImageData(0,0,48,27)
        const colors=new Set(new Uint32Array(data.data.buffer)).size
        if(colors>12){
          const when=performance.now()
          window.first={ms:when-(window.chosen||0),when,clicked:window.chosen||null,
            width:screen.width,height:screen.height,colors,label:screen.getAttribute("aria-label")}
          requestAnimationFrame(()=>window.first.next=performance.now())
          return
        }
      }
      requestAnimationFrame(observe)
    }
    requestAnimationFrame(observe)
  })
  await ctx.route("**/*",async route=>{
    const req=route.request(),u=new URL(req.url()),name=u.pathname
    if(u.href==="https://www.youtube.com/iframe_api"&&req.method()==="GET"){
       // Existing request by the public player at page load. Record and block it in both trials.
       sample.providers.push(u.href)
       return route.abort()
    }
    if(u.origin!==address||req.method()!=="GET"||name.startsWith("/studio/")){
       sample.denied.push([u.origin===address,name,req.method()])
       return route.abort()
    }
    if(name===(controller?"/app.js":"/studio_watch.js")){
      const file=process.cwd()+"/"+(side==="before"?"prior/":"")+"addons/radio/site"+name
      sample.hash=require("node:crypto").createHash("sha256").update(await fs.readFile(file)).digest("hex")
      return route.fulfill({status:200,path:file,contentType:"text/javascript"})
    }
    if(modules.includes(name)||["/station","/on-air"].includes(name)){
      const e=[name,Math.round(performance.now()-stamp)]
      sample.millis.push(e)
      if(modules.includes(name))sample.files.push(name)
      if(delay)await wait(delay)
      e.push(Math.round(performance.now()-stamp))
      if(mode==="denied"&&name==="/art.js")return route.fulfill({status:503,body:""})
    }
    if(!closing)await route.continue().catch(e=>{if(!closing)throw e})
  })
  const page=await ctx.newPage()
  page.on("websocket",socket=>sample.sockets.push(new URL(socket.url()).pathname))
  page.on("pageerror",e=>sample.errors.push(e.message.slice(0,250)))
  const query=mode==="popup"?"&mini=1":mode==="mini"?"&mini=1&video=auto":mode==="manual"||mode==="audio"||mode==="listen"?"":"&video=auto"
  stamp=performance.now()
  await page.goto(address+"/?ch=main"+query,{waitUntil:"domcontentloaded"})
  sample.hints=await page.evaluate(()=>Boolean(document.createElement("link").relList.supports?.("modulepreload")))
  if(mode==="manual"){
    await page.waitForSelector("#air-screen:visible")
    await page.waitForFunction(()=>performance.getEntriesByType("resource").some(x=>new URL(x.name).pathname==="/on-air"&&x.responseEnd>0))
    assert.equal(sample.files.length,0)
    await page.click("#air-screen")
  }
  if(mode==="listen"){
    await page.waitForFunction(()=>window.liveAt>0)
    assert.equal(await page.evaluate(()=>window.starts),0)
    assert.equal(await page.evaluate(()=>window.RadioPlayer.isTuned()),false)
    sample.click=await page.evaluate(()=>performance.now())
    await page.click("#tune")
    await page.waitForFunction(()=>window.signal(1000,true)?.rms>0||!document.getElementById("hear").hidden)
    sample.unmuted=await page.isVisible("#hear")
    if(sample.unmuted)await page.click("#hear")
    const good=await page.waitForFunction(()=>{
      const s=window.signal(1000,true)
      return s&&s.speed>=1&&s.speed<1.061&&s.rms>.001&&s.fraction>.8&&Math.abs(s.hz-1000*s.speed)<10?{...s,ms:performance.now()}:undefined
    })
    sample.sound=await good.jsonValue()
    sample.events=await page.evaluate(()=>window.points)
    sample.entries=await page.evaluate(()=>performance.getEntriesByType("resource")
        .filter(e=>/^\/(voice|station|on-air|buffer)(\/|\?|$)/.test(new URL(e.name).pathname))
        .map(e=>[new URL(e.name).pathname,e.startTime,e.responseStart,e.responseEnd,e.transferSize]))
    assert.equal(sample.events.filter(e=>e.phase==="tune").length,1)
    assert.equal(sample.files.length,0)
    assert.equal(await page.isVisible("#studio-screen"),false)
  }else if(["manual","auto"].includes(mode)){
    await page.waitForFunction(()=>window.first?.next>0)
    sample.screen=await page.evaluate(()=>window.first)
    assert.equal(sample.screen.width,1920)
    assert.equal(sample.screen.height,1080)
    assert.equal(Boolean(sample.screen.clicked),mode==="manual")
    assert.deepEqual([...sample.files].sort(),[...modules].sort())
    if(trial===0&&mode==="auto")await page.screenshot({path:path.join(out,[engine,side,delay].join("-")+".png")})
    await page.click("#air-screen")
    await page.waitForSelector("#studio-screen",{state:"hidden"})
  }else if(mode==="denied"){
    await page.waitForSelector("#studio-message:visible")
    await page.waitForSelector("#air-screen[aria-pressed=false]:visible")
    sample.message=await page.textContent("#studio-message")
    assert(sample.message)
    assert.equal(await page.isVisible("#studio-screen"),false)
  }else{
    await page.waitForFunction(()=>performance.getEntriesByType("resource").some(x=>new URL(x.name).pathname==="/on-air"&&x.responseEnd>0))
    await wait(200)
    assert.equal(sample.files.length,0)
    assert.equal(await page.isVisible("#studio-screen"),false)
  }
  sample.liveAt=await page.evaluate(()=>window.liveAt??null)
  sample.started=await page.evaluate(()=>window.starts)
  sample.tuned=await page.evaluate(()=>window.RadioPlayer.isTuned())
  if(mode==="listen"){
    assert.equal(sample.tuned,true)
    assert(sample.started>=1)
  }else if(["mini","popup"].includes(mode)){
    assert.equal(sample.tuned,true)
    assert(sample.started<=1)
  }else{
    assert.equal(sample.tuned,false)
    assert.equal(sample.started,0)
  }
  assert.deepEqual(sample.sockets,[])
  assert.deepEqual(sample.denied,[])
  assert(sample.providers.length<=1)
  assert.deepEqual(sample.errors,[])
  sample.ok=true
  closing=true
 }catch(e){
  sample.failure=e.stack.slice(0,700)
  report.failures.push([engine,mode,delay,trial,side,sample.failure])
 }finally{
   await ctx.close()
   console.error(engine,mode,delay,trial,side,sample.screen?.ms||"-",sample.ok||sample.failure)
   await persist()
 }
}
async function main(){
 try{
  for(const engine of ["chromium","firefox","webkit"]){
    const browser=await api[engine].launch()
    report.browsers[engine]=browser.version()
    try{
      if(instrumented){
        assert(controller)
        for(const delay of [750,0]){
          for(let trial=0;trial<12;trial++){
            const initial=([0,3].includes(trial%4)!==Boolean(delay))
            for(const side of initial?["before","after"]:["after","before"]){
              await run(browser,engine,"listen",delay,trial,side)
              if(report.failures.length>=4)throw Error("Four failed visits")
            }
          }
        }
        continue
      }
      for(const delay of [750,0])for(let trial=0;trial<3;trial++){
       for(const mode of controller?["auto","manual","listen"]:["auto","manual"])for(const side of ((trial+Number(!delay)+Number(mode==="auto"))%2?["before","after"]:["after","before"])){
         await run(browser,engine,mode,delay,trial,side)
         if(report.failures.length>=6)throw Error("Six failed visits")
       }
      }
      for(const mode of ["audio","mini","popup","denied"])for(const side of ["before","after"])await run(browser,engine,mode,0,0,side)
    }finally{await browser.close()}
  }
  assert.equal(report.checks.length,instrumented?144:controller?132:96)
  assert.deepEqual(report.failures,[])
 }finally{await persist();lines.close()}
}
main().catch(err=>{console.error(err);process.exitCode=1})
