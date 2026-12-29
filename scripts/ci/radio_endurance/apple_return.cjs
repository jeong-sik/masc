const {webkit}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const fs=require("node:fs/promises"),path=require("node:path"),readline=require("node:readline"),assert=require("node:assert/strict")
const [origin,out]=process.argv.slice(2)
const log={choices:[],errors:[],requests:[],players:[],closed:[]},contexts=[]
const write=()=>fs.writeFile(path.join(out,"browser.json"),JSON.stringify(log,null,2))
async function perform(){
 const browser=await webkit.launch()
 log.version=browser.version()
 const messages=readline.createInterface({input:process.stdin})
 const reader=messages[Symbol.asyncIterator]()
 async function expect(s){const a=await reader.next();assert.equal(a.value,s)}
 async function open(mode,width){
   const ctx=await browser.newContext({viewport:{width,height:930},locale:"ko-KR",serviceWorkers:"block"})
   contexts.push(ctx)
   if(mode!=="auto")await ctx.addInitScript(m=>{
     Object.defineProperty(window,"MediaSource",{configurable:true,value:undefined})
     if(m==="unavailable"){
       const supports=HTMLMediaElement.prototype.canPlayType
       HTMLMediaElement.prototype.canPlayType=function(type){return type.includes("mpegurl")?"":supports.call(this,type)}
     }
   },mode)
   const p=await ctx.newPage()
   p.setDefaultTimeout(18000)
   p.on("pageerror",e=>log.errors.push([mode,e.message]))
   p.on("request",r=>{
      const a=new URL(r.url())
      if(a.protocol==="http:"||a.protocol==="https:"){
        if(a.origin!==origin||!["GET","HEAD"].includes(r.method()))log.errors.push([mode,a.origin,r.method()])
        if(a.pathname.startsWith("/studio/output/"))log.requests.push([mode,path.basename(a.pathname),r.method()])
      }
   })
   p.on("console",m=>{if(m.type()==="error")console.error(mode,m.text().slice(0,150))})
   await p.goto(origin+"/studio?ch=main")
   const support=await p.evaluate(()=>({
     native:document.createElement("video").canPlayType("application/vnd.apple.mpegurl"),
     mse:!!window.MediaSource?.isTypeSupported('video/mp4; codecs="avc1.640028,mp4a.40.2"'),
     clock:Date.now(),platform:navigator.platform
   }))
   await p.evaluate(()=>{
     window.active=[]
     window.received=[]
     new MutationObserver(list=>{
       for(const r of list)for(const el of r.addedNodes){
         if(!(el instanceof HTMLMediaElement))continue
         const row={tag:el.tagName,start:Date.now(),events:[],pictures:0}
         active.push(el);received.push(row)
         if(el.requestVideoFrameCallback){
           const frame=(_,meta)=>{
             if(!el.isConnected)return
             row.pictures++;row.last=meta.mediaTime
             el.requestVideoFrameCallback(frame)
           }
           el.requestVideoFrameCallback(frame)
         }
         for(const type of ["playing","waiting","error","stalled","pause","emptied","seeked"]){
           el.addEventListener(type,()=>row.events.push({type,at:Date.now(),time:el.currentTime,code:el.error?.code,message:el.error?.message}))
         }
       }
       active.forEach((m,i)=>{if(!m.isConnected&&!received[i].closed)received[i].closed=Date.now()})
     }).observe(document.getElementById("return-playback"),{childList:true})
   })
   log.choices.push({mode,support})
   return {mode,p,support}
 }
 async function play(win,key){
   const {p,mode}=win
   const start=Date.now()
   await p.click("#return-"+key)
   const state=await p.waitForFunction(()=>{
     const el=active.at(-1),row=received.at(-1)
     if(!el)return null
     if(!el.isConnected)return {failed:document.querySelector("#return-state").textContent,aborted:true}
     if(!el.paused&&!el.seeking&&el.readyState>=2&&row.events.some(x=>x.type==="playing")){
       return {initial:el.currentTime,kind:el.src.startsWith("blob:")?"mse":"native",age:Date.now()-row.start}
     }
     return null
   })
   const entry=await state.jsonValue();await state.dispose()
   const record={mode,key,...entry}
   log.players.push(record)
   await write()
   if(!entry.aborted){
     await p.waitForFunction(first=>{
       const el=active.at(-1)
       return el?.isConnected&&!el.paused&&!el.seeking&&el.currentTime>first+1
     },entry.initial)
     Object.assign(record,await p.evaluate(()=>{
       const m=active.at(-1),all=document.querySelectorAll("#return-playback audio,#return-playback video")
       return {at:m.currentTime,total:m.getVideoPlaybackQuality?.().totalVideoFrames,dropped:m.getVideoPlaybackQuality?.().droppedVideoFrames,
          width:m.videoWidth,height:m.videoHeight,range:m.buffered.length,muted:m.muted,quality:!document.getElementById("return-quality").hidden,
          count:all.length,sole:active.slice(0,-1).every(p=>p.paused&&!p.isConnected&&!p.hasAttribute("src"))}
     }))
     assert(record.sole&&record.count===1&&!record.muted)
     if(key==="tv")assert(record.width===1280&&record.height===720)
   }
   record.duration=Date.now()-start
   await p.locator("#return-feed").screenshot({path:path.join(out,mode+"-"+key+".png")})
   await write()
   return record
 }
 try{
   const desk=await open("auto",1360)
   await desk.p.check("#hls-enable")
   await desk.p.click("#toggle")
   await desk.p.waitForSelector("#return-feed:visible")
   console.log("sender")
   const native=await open("native",390),noSupport=await open("unavailable",320)
   await expect("join")
   assert.equal(log.requests.length,0)
   const windows=[desk,native]
   for(const item of windows){
     const tv=await play(item,"tv")
     const radio=await play(item,"radio")
     if(item.mode==="native"&&!item.support.native)assert(tv.aborted&&radio.aborted)
   }
   const rejected=await play(noSupport,"tv")
   assert(rejected.aborted&&await noSupport.p.isVisible("#hls-tv[href]"))
   assert(await desk.p.isVisible("body[data-sending]"))
   console.log("listening")
   await expect("revoke")
   for(const win of [desk,native,noSupport]){
     await win.p.waitForSelector("#return-feed",{state:"hidden"})
     const closing=await win.p.evaluate(()=>({events:received,released:active.every(p=>p.paused&&!p.isConnected&&!p.hasAttribute("src"))}))
     log.closed.push({mode:win.mode,...closing})
     assert(closing.released)
   }
   await write()
   console.log("stopped")
   await expect("end")
   await desk.p.click("#toggle")
   await desk.p.waitForSelector("body:not([data-sending])")
   console.log("closed")
   assert(!log.players.filter(x=>x.mode==="auto"||(x.mode==="native"&&native.support.native)).some(x=>x.aborted))
 }catch(error){
   log.failure=String(error)
   for(const ctx of contexts){
     const p=ctx.pages()[0]
     if(p)await p.screenshot({path:path.join(out,"error-"+contexts.indexOf(ctx)+".png"),fullPage:true}).catch(()=>{})
   }
   throw error
 }finally{
   await write()
   messages.close()
   await Promise.all(contexts.map(ctx=>ctx.close()))
   await browser.close()
 }
}
perform().catch(e=>{console.error(e);process.exitCode=1})
