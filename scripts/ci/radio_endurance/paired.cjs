const api=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path")
const out=process.argv[2],address=process.argv[3],engines=[],pages=[]
const mark=()=>Math.round(performance.timeOrigin+performance.now())
const lines=require("node:readline").createInterface({input:process.stdin})
const report={source:process.env.SOURCE,engines:{},errors:[],blocked:[]}
async function go(){
 try{
   for(const kind of ["chromium","webkit","firefox"]){
     const b=await api[kind].launch()
     engines.push(b)
     for(const side of (kind==="webkit"?["after","before"]:["before","after"])){
     const name=kind+"-"+side
     const loads=[]
     const ctx=await b.newContext({locale:"ko-KR",viewport:{width:390,height:840},serviceWorkers:"block"})
     await ctx.addInitScript(()=>localStorage.setItem("masc.radio.player.v1","station"))
     await ctx.route("**/*",route=>{
       let r=route.request(),u=new URL(r.url())
       if(u.origin===address && r.method()==="GET"){
          if(["/player.js","/station_audio.js"].includes(u.pathname)){
            const path=process.cwd()+"/"+(side==="before"?"prior/":"")+"addons/radio/site"+u.pathname
            loads.push([u.pathname,require("node:crypto").createHash("sha256").update(require("node:fs").readFileSync(path)).digest("hex")])
            return route.fulfill({status:200,path,contentType:"text/javascript"})
          }
          return route.continue()
       }
       report.blocked.push([name,u.origin,u.pathname,r.method()])
       return route.abort()
     })
     const p=await ctx.newPage()
     p.setDefaultTimeout(14000)
     pages.push({p,name})
     const info=report.engines[name]={version:b.version(),loads,fetches:[],segments:[],failures:[]}
     p.on("pageerror",e=>report.errors.push([name,e.message]))
     p.on("requestfailed",r=>info.failures.push([mark(),new URL(r.url()).pathname,r.failure()?.errorText]))
     p.on("response",async r=>{
       const url=new URL(r.url()),file=url.pathname
       if(file==="/on-air"){
         const d=await r.json().catch(()=>null)
         if(d)info.segments.push([mark(),d.state,d.playing?.kind,d.playing?.id,d.playing?.elapsed])
       }
       if(file.startsWith("/track/"))info.fetches.push([mark(),r.request().resourceType(),r.status(),r.headers()["content-range"],r.headers()["content-length"]])
     })
        await p.addInitScript(label=>{
          const record=window.seen={audio:[],media:[],starts:[],sound:[],sse:[],schedule:[]}
          const c=AudioNode.prototype.connect
          const time=()=>Math.round(performance.timeOrigin+performance.now())
          const start=AudioBufferSourceNode.prototype.start
          AudioBufferSourceNode.prototype.start=function(...args){
            if(this.buffer?.duration>1)record.starts.push([time(),this.buffer.duration,args[1],this.context.currentTime])
            return start.apply(this,args)
          }
          AudioNode.prototype.connect=function(...args){
            if(this instanceof AnalyserNode&&args[0]===this.context.destination)window.bus=this
            return c.apply(this,args)
          }
          for(const evt of ["playing","seeking","seeked","loadedmetadata","error","emptied","waiting","pause","stalled","ended"]){
            document.addEventListener(evt,e=>{
              if(e.target instanceof HTMLMediaElement){
                const m=e.target
                record.media.push([time(),m.id,evt,m.currentTime,m.error?.code,m.readyState,m.paused,m.duration,m.error?.message?.slice(0,200)])
              }
            },true)
          }
          if(!label){
            const EventBase=window.EventSource
            window.EventSource=class extends EventBase{
              constructor(...args){
                super(...args)
                for(const evt of ["open","message","error","playback","segment"]){
                  this.addEventListener(evt,e=>record.sse.push([time(),evt,String(e.data).slice(0,100)]))
                }
              }
            }
            let last
            function observe(){
              const a=window.bus,media=document.querySelector("#direct-audio")
              if(a){
                const n=a.fftSize,arr=new Float32Array(n)
                a.getFloatTimeDomainData(arr)
                const power=arr.reduce((v,x)=>v+x*x,0)
                const rises=arr.filter((x,i)=>x>0&&arr[i-1]<=0).length
                function tone(f){
                  let s=0,c=0
                  for(let i=0;i<n;i++){
                    const theta=2*Math.PI*f*i/a.context.sampleRate
                    s+=arr[i]*Math.sin(theta)
                    c+=arr[i]*Math.cos(theta)
                  }
                  return +(2*(s*s+c*c)/n/Math.max(1e-10,power)).toFixed(3)
                }
                record.audio.push([time(),a.context.currentTime,+(Math.sqrt(power/n)).toFixed(6),rises,n,a.context.sampleRate,
                  tone(1000),tone(2000),media?.currentTime,media?.paused,document.querySelector("#hear")?.hidden])
              }
              const title=document.querySelector("#np-title")?.textContent
              if(last!==title){last=title;record.schedule.push([time(),title])}
            }
            setInterval(observe,25)
          }
        },0)
     await p.goto(address+"/?ch=main",{waitUntil:"domcontentloaded"})
     await p.waitForSelector("#air-screen:visible")
     await p.waitForFunction(()=>document.getElementById("np-title").textContent.includes("1 kHz"))
     await p.click("#tune")
     await p.waitForFunction(()=>document.getElementById("tune").classList.contains("is-tuned"))
     if(await p.isVisible("#hear"))await p.click("#hear")
     await p.click("#air-screen")
     await p.waitForSelector("#studio-screen[aria-label]:visible")
     assert.equal(loads.length,2)
     }
   }
   for(const {p,name} of pages){
      const initial=await p.evaluate(()=>({samples:window.seen.audio.length,direct:window.seen.media,
         n:window.seen.starts,ask:!document.getElementById("hear").hidden,tuned:document.getElementById("tune").className}))
      report.engines[name].initial=initial
   }
   console.log("listening")
   for await(const line of lines){
     if(line!=="finish")throw new Error("unexpected")
     for(const {p,name} of pages){
       await p.screenshot({path:path.join(out,name+".png"),fullPage:true})
       const player=await p.evaluate(()=>window.seen)
       await fs.writeFile(path.join(out,name+".json"),JSON.stringify(player))
     }
     break
   }
   assert(!report.blocked.length&&!report.errors.length,JSON.stringify(report))
 }finally{
   await fs.writeFile(path.join(out,"receivers.json"),JSON.stringify(report,null,2))
   await Promise.allSettled(engines.map(b=>b.close()))
   lines.close()
 }
}
go().catch(e=>{console.error(e);process.exit(1)})
