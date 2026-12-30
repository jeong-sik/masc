const api=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path")
const [out,url]=process.argv.slice(2),engines={},outcomes=[],errors=[]
const lines=require("node:readline").createInterface({input:process.stdin})
async function go(){
 try{
  for await (const line of lines){
    const [kind,late]=JSON.parse(line)
    const b=engines[kind]??=await api[kind].launch()
    const ctx=await b.newContext({locale:"ko-KR",viewport:{width:790,height:840},serviceWorkers:"block"})
    await ctx.route("**/*",route=>new URL(route.request().url()).origin===url&&route.request().method()==="GET"?route.continue():route.abort())
    const p=await ctx.newPage()
    p.on("pageerror",e=>errors.push(e.message))
    await p.addInitScript(()=>{
      const begin=AudioBufferSourceNode.prototype.start
      const into=AudioNode.prototype.connect
      window.starts=0
      AudioBufferSourceNode.prototype.start=function(...args){
        if(this.buffer?.duration>1){window.starts++;window.lastSource=this;window.startedAt=args[1]}
        return begin.apply(this,args)
      }
      AudioNode.prototype.connect=function(...args){
        if(this instanceof AnalyserNode&&args[0]===this.context.destination)window.bus=this
        return into.apply(this,args)
      }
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

    })
    p.setDefaultTimeout(11000)
    try{
      await p.goto(url+"/?ch=main",{waitUntil:"domcontentloaded"})
      await p.waitForFunction(()=>document.getElementById("np-title").textContent.includes("1 kHz"))
      await p.click("#tune")
      await p.waitForFunction(()=>window.signal()?.rms>.001||!document.querySelector("#hear").hidden)
      const gesture=await p.isVisible("#hear")
      if(gesture)await p.click("#hear")
      await p.waitForFunction(()=>window.signal()?.rms>.001)
      const points=await p.evaluate(async ()=>{
        const x=[]
        for(let n=0;n<13;n++){
          const raw=window.signal(1000)
          const timed=window.signal(1000,true)
          x.push({raw,timed,position:window.startedAt})
          await new Promise(r=>setTimeout(r,32))
        }
        return x
      })
      outcomes.push({kind,version:b.version(),late,gesture,points})
    }catch(e){
      errors.push([kind,late,e.message,await p.evaluate(()=>[window.signal?.(1000,true),window.lastSource?.playbackRate.value,document.getElementById("hear").hidden])])
    }finally{
      await fs.writeFile(path.join(out,"timing.json"),JSON.stringify({source:process.env.SOURCE,outcomes,errors},null,2))
      await ctx.close()
    }
    console.log("done")
  }
  assert.equal(errors.length,0,JSON.stringify(errors.slice(0,2)))
 }finally{
   await Promise.allSettled(Object.values(engines).map(b=>b.close()))
   lines.close()
 }
}
go().catch(e=>{console.error(e);process.exit(1)})
