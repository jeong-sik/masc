const api=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path")
const lines=require("node:readline").createInterface({input:process.stdin})
const out=process.argv[2],log=[]
async function go(){
 const browser=await api.chromium.launch(),mark=()=>Math.round(performance.timeOrigin+performance.now())
 let pages,contexts,caseId,notes
 const trace=async p=>p.evaluate(()=>window.seen)
 const close=async()=>{await Promise.all(contexts.map(c=>c.close()));contexts=[]}
 try{
  for await(const line of lines){
    const q=JSON.parse(line)
    if(q.cmd==="end")break
    if(q.cmd==="start"){
      contexts=[];pages=[];caseId=q.i
      notes={caseId,blocked:[],network:[],errors:[],workers:[],onAir:[],failed:[],started:mark()}
      for(const [address,link,w] of [[q.public,"/?ch=main",320],[q.origin,"/studio?ch=main",1350],[q.origin,"/?ch=main&video=1",390]]){
        const label=pages.length
        const ctx=await browser.newContext({viewport:{width:w,height:800},locale:"ko-KR",serviceWorkers:"block"})
        contexts.push(ctx)
        await ctx.route("**/*",route=>{
          const r=route.request(),url=new URL(r.url())
          if(url.origin!==address||!["GET","HEAD"].includes(r.method())){
            notes.blocked.push([label,url.origin,url.pathname,r.method()])
            if(url.href!=="https://www.youtube.com/iframe_api"||r.method()!=="GET")notes.errors.push([url.origin,url.pathname,r.method()])
            return route.abort()
          }
          return route.continue()
        })
        const p=await ctx.newPage()
        pages.push(p);p.setDefaultTimeout(15000)
        p.on("pageerror",error=>notes.errors.push([label,error.message]))
        if(label===0){
          p.on("requestfailed",r=>notes.failed.push([mark(),new URL(r.url()).pathname,r.failure()?.errorText]))
          p.on("response",async r=>{
            const url=new URL(r.url()),file=url.pathname
            if(file==="/on-air"){
              const d=await r.json().catch(()=>null)
              const s=d?.playing
              notes.onAir.push([mark(),s?.kind,s?.track?.source,s?.title,s?.track?.title,!!s?.track?.audio_url,s?.elapsed])
            }
            if(file.startsWith("/track/")||file.startsWith("/voice/")||file==="/events")notes.network.push([mark(),file,r.status(),r.headers()["content-range"]])
          })
        }
        await p.addInitScript(label=>{
          const record=window.seen={audio:[],media:[],sound:[],sse:[],schedule:[]}
          const c=AudioNode.prototype.connect
          const time=()=>Math.round(performance.timeOrigin+performance.now())
          AudioNode.prototype.connect=function(...args){
            if(this instanceof AnalyserNode&&args[0]===this.context.destination)window.bus=this
            return c.apply(this,args)
          }
          for(const evt of ["playing","seeking","seeked","loadedmetadata","error","emptied","waiting","pause","stalled","ended"]){
            document.addEventListener(evt,e=>{
              if(e.target instanceof HTMLMediaElement){
                const m=e.target
                record.media.push([time(),m.id,evt,m.currentTime,m.error?.code,m.readyState,m.paused])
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
          }else if(label===1){
            let previous
            setInterval(()=>{
              const state=document.querySelector("#hls-sound")?.dataset.sound
              if(state!==previous){previous=state;record.sound.push([time(),state])}
            },25)
          }
        },label)
        await p.goto(address+link,{waitUntil:"domcontentloaded"})
        if(label===0){
          await p.waitForSelector("#air-screen:visible")
          await p.click("#tune")
          await p.waitForFunction(()=>window.seen.audio.some(x=>x[6]>.8)||!document.getElementById("hear").hidden)
          if(await p.isVisible("#hear"))await p.click("#hear")
          await p.waitForFunction(()=>window.seen.audio.some(x=>x[6]>.8))
          await p.click("#air-screen")
          await p.waitForSelector("#studio-screen[aria-label]:visible")
        }else if(label===1){
          await p.click("#auto-toggle");await p.check("#hls-enable");await p.click("#toggle")
          await p.waitForSelector("#hls-tv[href]")
        }else await p.waitForSelector("#studio-screen:visible")
      }
      notes.ready=mark()
      console.log("ready")
    }
    if(q.cmd==="stop"){
      notes.player=await trace(pages[0])
      notes.desk=await trace(pages[1])
      if(caseId===1)await pages[0].screenshot({path:path.join(out,"receiver.png"),fullPage:true})
      await pages[1].click("#toggle")
      await close()
      await fs.writeFile(path.join(out,"trial-"+caseId+".json"),JSON.stringify(notes))
      console.log("finished")
    }
  }
 }finally{
  if(contexts?.length){
   if(notes&&pages?.length){
    notes.player=await trace(pages[0]).catch(()=>null)
    await fs.writeFile(path.join(out,"failed-"+caseId+".json"),JSON.stringify(notes))
   }
   await close()
  }
  await browser.close();lines.close()
 }
}
go().catch(e=>{console.error(e);process.exit(1)})
