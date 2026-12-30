const api=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path")
const out=process.argv[2],address=process.argv[3],wait=require("node:timers/promises").setTimeout
const lines=require("node:readline").createInterface({input:process.stdin})
const it=lines[Symbol.asyncIterator]()
const report={source:process.env.SOURCE,browsers:{},checks:[],errors:[]}
async function visit(browser,engine,mode,side){
    const ctx=await browser.newContext({viewport:{width:1440,height:970},locale:"ko-KR",serviceWorkers:"block"})
    const sample={engine,mode,side,errors:[],denied:[],provider:[],times:[],snapshots:[],started:false}
    report.checks.push(sample)
    process.stdout.write("start\n")
    assert.equal((await it.next()).value,"ok")
    const start=performance.now()
    const preference=mode==="station"?"station":mode==="spotify"?"spotify":mode==="picked"?"youtube":"auto"
    const hasVideo=["current","picked","station","spotify"].includes(mode)
    const listen=["speech","visual"].includes(mode)
    try{
       ctx.setDefaultTimeout(12000)
       await ctx.addInitScript(pref=>{
         if(pref!=="auto")localStorage.setItem("masc.radio.player.v1",pref)
      const connect = AudioNode.prototype.connect;
      const start = AudioBufferSourceNode.prototype.start;
      const draw = CanvasRenderingContext2D.prototype.drawImage;
      const send = WebSocket.prototype.send;
      window.jpegByScene = {};
      WebSocket.prototype.send = function (data) {
        if (data instanceof Blob && data.type === "image/jpeg" && new URL(this.url).pathname === "/studio/publish") {
          const name = document.getElementById("sending-scene").textContent;
          window.jpegByScene[name] = Math.max(window.jpegByScene[name] || 0, data.size);
        }
        return send.apply(this, arguments);
      };
      window.monitorPictures = 0;
      CanvasRenderingContext2D.prototype.drawImage = function (...args) {
        const result = draw.apply(this, args);
        if (this.canvas.id === "studio-screen" && args[0] instanceof ImageBitmap) window.monitorPictures++;
        return result;
      };
      window.starts = 0;
      AudioBufferSourceNode.prototype.start = function (...args) {
        if (this.buffer?.duration > 1) {
          window.starts++;
          window.lastSource = this;
        }
        return start.apply(this, args);
      };
      AudioNode.prototype.connect = function (...args) {
        if (this instanceof AnalyserNode && args[0] === this.context.destination) window.bus = this;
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

       },preference)
       await ctx.route("**/*",async route=>{
          const req=route.request(),u=new URL(req.url()),name=u.pathname
          if(u.href==="https://www.youtube.com/iframe_api"&&req.method()==="GET"){
             sample.provider.push(Math.round(performance.now()-start))
             return route.abort()
          }
          if(u.origin!==address||req.method()!=="GET"||name.startsWith("/studio/")){
            sample.denied.push([name,req.method()])
            return route.abort()
          }
          if(name==="/player.js"){
            const file=process.cwd()+"/"+(side==="before"?"prior/":"")+"addons/radio/site"+name
            sample.hash=require("node:crypto").createHash("sha256").update(await fs.readFile(file)).digest("hex")
            return route.fulfill({status:200,path:file,contentType:"text/javascript"})
          }
          if(name==="/on-air"){
            const response=await route.fetch()
            const data=await response.json()
            assert.equal(data.playing.kind,"voice")
            const track={source:"youtube",id:"X".repeat(11),video:"X".repeat(11),title:"수신 시험",artist:"기술팀"}
            const slot={...data.playing,kind:"track",track,audio_url:null,title:"수신 시험",text:""}
            if(hasVideo)data.playing=slot
            if(mode==="future")data.up_next=[slot]
            if(mode==="waiting"){data.state="waiting";data.playing=null}
            if(mode==="stationFile")data.playing={...slot,track:{...track,audio_url:"/track/local:sample01"}}
            if(mode==="broken")data.playing={...slot,track:{...track,video:"bad"}}
            sample.snapshots.push({ms:Math.round(performance.now()-start),state:data.state,kind:data.playing?.kind})
            return route.fulfill({response,json:data})
          }
          return route.continue()
       })
       const page=await ctx.newPage()
       page.on("pageerror",e=>sample.errors.push(e.message))
       const arrived=page.waitForResponse(r=>new URL(r.url()).pathname==="/on-air")
       await page.goto(address+"/?ch=main"+(mode==="visual"?"&video=auto":""))
       assert((await arrived).ok())
       if(mode==="visual")await page.waitForSelector("#studio-screen[aria-label]:visible")
       await page.waitForFunction(()=>window.RadioListening&&window.RadioPlayer)
       await wait(320)
       sample.pref=await page.evaluate(()=>window.RadioListening.preferred)
       assert.equal(sample.pref,preference)
       sample.before=await page.evaluate(()=>[window.RadioPlayer.isTuned(),window.starts])
       assert.deepEqual(sample.before,[false,0])
       if(listen){
          const at=performance.now()
          await page.click("#tune")
          await page.waitForFunction(()=>window.signal(1000,true)?.rms>0||!document.getElementById("hear").hidden)
          if(await page.isVisible("#hear"))await page.click("#hear")
          await page.waitForFunction(()=>{const s=window.signal(1000,true);return s&&s.rms>.001&&s.fraction>.8&&Math.abs(s.hz-1000*s.speed)<10})
          sample.live=await page.evaluate(()=>window.signal(1000,true))
          sample.liveMs=performance.now()-at
          assert.equal(sample.live.starts,1)
       }
       assert.deepEqual(sample.errors,[])
       assert.deepEqual(sample.denied,[])
       const want=side==="before" ? preference!=="station" : ["current","picked"].includes(mode)
       assert.equal(sample.provider.length,Number(want))
       sample.ok=true
    }catch(e){
       sample.failure=e.stack.slice(0,580)
       report.errors.push([engine,mode,side,sample.failure])
    }finally{
       await ctx.close()
       console.error(engine,mode,side,sample.provider,sample.live?.hz||"-",sample.failure||"ok")
       await fs.writeFile(path.join(out,"providers.json"),JSON.stringify(report,null,2)+"\n")
    }
}
async function run(){
 try{
 for(const engine of ["chromium","firefox","webkit"]){
   const browser=await api[engine].launch()
   report.browsers[engine]=browser.version()
   try{
     for(const mode of ["speech","visual","current","future","stationFile","waiting","broken","station","picked","spotify"]){
       for(const side of (engine==="webkit"?["after","before"]:["before","after"]))await visit(browser,engine,mode,side)
     }
   }finally{await browser.close()}
 }
 assert.deepEqual(report.errors,[])
 }finally{lines.close()}
}
run().catch(e=>{console.error(e);process.exitCode=1})
