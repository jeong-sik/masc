const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const fs=require("node:fs/promises"),path=require("node:path"),assert=require("node:assert/strict")
const [out,base,file]=process.argv.slice(2)
async function go(){
 const b=await chromium.launch()
 const report={source:process.env.SOURCE,engine:b.version(),ranges:[],errors:[],rows:[]}
 try{
   const positions=[.400184,.402641,.375343,.412982,.360266,.368489,0,.1,.25,.5,.95,1.334,2.111,10.4,27.654,52.12]
   for(const pass of [0,1]){
    const ctx=await b.newContext({serviceWorkers:"block",locale:"ko-KR"})
    await ctx.addInitScript(()=>localStorage.setItem("masc.radio.player.v1","station"))
    await ctx.route("**/*",route=>{
      const r=route.request()
      if(new URL(r.url()).origin===base&&r.method()==="GET")return route.continue()
      report.errors.push([new URL(r.url()).origin,r.method()])
      return route.abort()
    })
    const page=await ctx.newPage()
    page.on("response",r=>{if(r.url()===base+file)report.ranges.push([r.status(),r.headers()["content-range"]])})
    page.on("pageerror",e=>report.errors.push(e.message))
    await page.goto(base+"/?ch=main",{waitUntil:"domcontentloaded"})
    await page.waitForSelector("#air-screen:visible")
    await page.evaluate(file=>{
      const button=document.createElement("button")
      button.id="run-audio";button.textContent="decoding";document.body.prepend(button)
      const media=new Audio(),ctx=new AudioContext()
      const node=ctx.createMediaElementSource(media),probe=ctx.createAnalyser()
      probe.fftSize=512;node.connect(probe);probe.connect(ctx.destination)
      button.onclick=()=>ctx.resume()
      const sample=()=>{
        const a=new Float32Array(512)
        probe.getFloatTimeDomainData(a)
        let power=0,s=0,c=0
        for(let [i,x] of a.entries()){const ph=2*Math.PI*1000*i/ctx.sampleRate;s+=x*Math.sin(ph);c+=x*Math.cos(ph);power+=x*x}
        return {rms:Math.sqrt(power/a.length),ratio:2*(s*s+c*c)/a.length/Math.max(1e-12,power)}
      }
      const pause=t=>new Promise(f=>setTimeout(f,t))
      window.read=async function({at,policy}){
        media.pause();media.removeAttribute("src");media.load()
        await pause(45)
        let result={at,policy}
        const start=performance.now()
        const ready=new Promise(resolve=>{
           const timer=setTimeout(()=>resolve("timeout"),2000)
           const settle=k=>{clearTimeout(timer);resolve(k)}
           media.onloadedmetadata=()=>{if(policy!=="ready")settle("ok")}
           media.oncanplay=()=>{if(policy==="ready")settle("ok")}
           media.onerror=()=>settle("error")
        })
        media.src=file
        let reason=await ready
        if(reason==="ok"){
          if(policy!=="start")media.currentTime=at
          const did=await Promise.race([
            media.play().then(()=>"playing",e=>e.name),
            new Promise(resolve=>{media.onerror=()=>resolve("error")}),
            pause(1500).then(()=>"timeout")
          ])
          result.play=did
          if(did==="playing"){
            for(let i=0;i<15;i++){
              await pause(15)
              let s=sample()
              if(s.rms>.005&&s.ratio>.75){
                result.signal=s;result.current=media.currentTime
                break
              }
            }
          }
        }
        result.status=reason
        result.error=media.error?[media.error.code,media.error.message.slice(0,320)]:null
        result.ms=Math.round(performance.now()-start)
        media.onerror=media.onloadedmetadata=media.oncanplay=null
        media.pause()
        return result
      }
    },file)
    await page.click("#run-audio")
    for(const at of (pass?[...positions].reverse():positions)){
      for(const policy of (pass?["ready","metadata","start"]:["start","metadata","ready"])){
        const row=await page.evaluate(q=>window.read(q),{at,policy})
        report.rows.push({...row,pass})
        console.log(at,policy,row.signal?"signal":row.error??row.play)
      }
      await fs.writeFile(path.join(out,"seek.json"),JSON.stringify(report,null,2))
    }
    await ctx.close()
   }
   assert.equal(report.rows.length,96)
   assert(report.rows.filter(x=>x.policy==="start").every(x=>x.signal))
   assert(!report.errors.length,JSON.stringify(report.errors))
 }finally{await b.close()}
}
go().catch(e=>{console.error(e);process.exit(1)})
