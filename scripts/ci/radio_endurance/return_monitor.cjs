// Listen to the console's own elements. The worklet is a passive tap.
// Both players have an independent browser context in the same process.
const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const fs=require("node:fs/promises"),path=require("node:path"),readline=require("node:readline"),assert=require("node:assert/strict")
const [origin,out]=process.argv.slice(2)
const info={history:[],receivers:[],network:[],errors:[],checks:{}}
const ms=()=>performance.timeOrigin+performance.now()
const save=()=>fs.writeFile(path.join(out,"players.json"),JSON.stringify(info,null,2))
async function run(){
 const browser=await chromium.launch(),contexts=[],pages=[],steps=readline.createInterface({input:process.stdin})
 info.version=browser.version()
 let intercept
 async function page(name,width){
   const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height:950},serviceWorkers:"block"})
   contexts.push(ctx)
   const p=await ctx.newPage()
   pages.push(p)
   p.setDefaultTimeout(20000)
   p.on("pageerror",e=>info.errors.push([name,e.message]))
   p.on("console",e=>{if(e.type()==="error")console.error(name,e.text().slice(0,220))})
   await ctx.route("**/*",async route=>{
     const req=route.request(),url=new URL(req.url())
     if(url.origin!==origin||!["GET","HEAD"].includes(req.method())){info.errors.push([name,req.method(),url.origin]);return route.abort()}
     if(url.pathname.includes("/studio/output/")&&name==="radio"&&intercept&&url.pathname.endsWith("tv.m3u8"))return intercept(route)
     return route.continue()
   })
   p.on("response",res=>{
     const url=new URL(res.url())
     if(url.pathname.startsWith("/studio/output/"))info.network.push({name,file:path.basename(url.pathname),at:ms(),status:res.status()})
   })
   await p.goto(origin+"/studio?ch=main")
   await p.evaluate(async name=>{
     const stamp=()=>performance.timeOrigin+performance.now()
     const ctx=window.audio=new AudioContext({sampleRate:48000})
     const request=window.request={steps:[],frames:[],samples:[],sessions:[],events:[],errors:[]}
     document.addEventListener("error",e=>{
       const media=e.target
       if(media instanceof HTMLMediaElement)request.events.push({kind:"failure",tag:media.tagName,at:stamp(),
           pos:media.currentTime,code:media.error?.code,reason:media.error?.message?.slice(0,170),
           backend:media.src.startsWith("blob:")?"mse":"native"})
     },{capture:true})
     await ctx.audioWorklet.addModule("/studio/meter-test.js")
     document.addEventListener("click",e=>{
       if(["return-radio","return-tv","return-stop"].includes(e.target.id)){
         ctx.resume()
         request.steps.push({name:e.target.id,at:stamp()})
       }
     },{capture:true})
     const box=document.getElementById("return-playback")
     new MutationObserver(records=>{
       for(const r of records)for(const media of r.addedNodes)if(media instanceof HTMLMediaElement){
         const id=request.sessions.length
         request.sessions.push({id,tag:media.tagName,opened:stamp()})
         const src=ctx.createMediaElementSource(media)
         const node=new AudioWorkletNode(ctx,"tones",{numberOfOutputs:1,outputChannelCount:[1]})
         // Forward the unmodified signal directly. The analyser produces only silence.
         src.connect(ctx.destination)
         src.connect(node);node.connect(ctx.destination)
         node.port.onmessage=e=>request.samples.push({id,...e.data,at:stamp(),playhead:media.currentTime})
         for(const kind of ["playing","waiting","stalled","pause","seeking","seeked","error","emptied"])media.addEventListener(kind,()=>{
           request.events.push({id,kind,at:stamp(),pos:media.currentTime,backend:media.src.startsWith("blob:")?"mse":"native",reason:media.error?.message})
           if(kind==="emptied"&&!media.isConnected){node.disconnect();src.disconnect()}
         })
         if(media.tagName==="VIDEO"){
           const frame=(ts,s)=>{
             request.frames.push({id,at:stamp(),time:s.mediaTime,seen:s.presentedFrames})
             if(media.isConnected)media.requestVideoFrameCallback(frame)
           }
           media.requestVideoFrameCallback(frame)
         }
         const seen=new MutationObserver(()=>{
           if(media.isConnected)return
           request.sessions[id].closed=stamp()
           request.sessions[id].released=!media.hasAttribute("src")&&media.paused
           seen.disconnect()
         })
         seen.observe(box,{childList:true})
       }
     }).observe(box,{childList:true})
   },name)
   return p
 }
 async function audit(p){
   return p.evaluate(()=>({
     status:document.querySelector("#return-state").textContent,visible:!document.querySelector("#return-feed").hidden,
     session:request.sessions.length,screen:document.documentElement.scrollWidth,
     phase:audio.state,last:request.samples.slice(-2),errors:request.errors,events:request.events.slice(-5),
     active:[...document.querySelectorAll("#return-playback audio,#return-playback video")].map(m=>({tag:m.tagName,paused:m.paused,
       at:m.currentTime,ready:m.readyState,backend:m.src.startsWith("blob:")?"mse":"native",buffered:Array.from({length:m.buffered.length},(_,i)=>[m.buffered.start(i),m.buffered.end(i)]),
       width:m.videoWidth,height:m.videoHeight,volume:m.volume,quality:m.getVideoPlaybackQuality?.().totalVideoFrames,dropped:m.getVideoPlaybackQuality?.().droppedVideoFrames}))
   }))
 }
 async function heard(p,hz,last=0){
   const ref=await p.waitForFunction(([hz,last])=>{
     let count=0
     const data=request.samples,id=request.sessions.length-1
     for(let i=last;i<data.length;i++){
       const s=data[i]
       count=(s.id===id&&s.hz===hz)?count+1:0
       if(count===10)return {j:i+1,...data[i-9],rate:audio.sampleRate,tag:request.sessions[id].tag}
     }
     return null
   },[hz,last],{polling:80,timeout:18000})
   const result=await ref.jsonValue();await ref.dispose()
   return result
 }
 async function screen(p,tag){
   await p.locator("#return-feed").screenshot({path:path.join(out,tag+".png")})
 }
 try{
   const tv=await page("tv",1360)
   await tv.click("#auto-toggle")
   await tv.check("#hls-enable")
   await tv.click("#toggle")
   await tv.waitForSelector("#return-feed:visible")
   const radio=await page("radio",390)
   await radio.waitForSelector("#return-feed:visible")
   assert(await radio.isDisabled("#toggle"))
   assert.equal(info.network.length,0)
   console.log("sender")
   for await(const command of steps){
     if(command==="end"){
       await tv.click("#toggle")
       await tv.waitForSelector("body:not([data-sending])")
       break
     }
     if(command==="check"){
       const q=info.checks
       await radio.click("#return-stop")
       assert.equal((await audit(radio)).active.length,0)
       assert.equal(await radio.evaluate(()=>document.activeElement.id),"return-radio")
       q.stop=await audit(radio)
       intercept=route=>route.fulfill({status:503,body:""})
       await radio.click("#return-tv")
       await radio.waitForFunction(()=>request.sessions.length===2&&request.sessions.at(-1).released===true)
       q.failed=await audit(radio)
       await screen(radio,"failed")
       assert(!q.failed.active.length&&q.failed.visible)
       let release,started
       const blocked=new Promise(r=>started=r)
       const hold=new Promise(r=>release=r)
       intercept=async route=>{started();await hold;await route.abort().catch(()=>{})}
       await radio.click("#return-tv")
       await blocked
       await radio.click("#return-radio")
       release();intercept=null
       const fresh=await heard(radio,1000)
       q.restarted={...fresh,atStatus:await audit(radio)}
       assert.equal(fresh.id,3)
       await radio.selectOption("#channel","cinema")
       await radio.waitForFunction(()=>!document.querySelector("#return-playback audio")&&request.sessions.at(-1).released)
       q.channel=await audit(radio)
       assert(!q.channel.visible)
       await radio.selectOption("#channel","main")
       await radio.waitForSelector("#return-feed:visible")
       assert.equal((await audit(radio)).active.length,0)
       await radio.click("#return-radio")
       const next=await heard(radio,1000)
       assert.equal(next.id,4)
       q.back=await audit(radio)
       await radio.locator("#return-volume").press("Home")
       const mute=await radio.evaluate(()=>({volume:document.querySelector("#return-playback audio").volume,n:request.samples.length}))
       assert.equal(mute.volume,0)
       await radio.waitForTimeout(750)
       q.muted=await radio.evaluate(i=>request.samples.slice(i+6).map(t=>t.rms),mute.n)
       await radio.locator("#return-volume").press("End")
       const marker=await radio.evaluate(()=>request.samples.length)
       q.unmuted=await heard(radio,1000,marker)
       q.after=await audit(tv)
       assert.deepEqual(info.errors,[])
       await save()
       console.log("checked")
       continue
     }
     if(command==="withdraw"){
       const rows=await Promise.all(pages.map(async p=>{
         await p.waitForFunction(()=>document.querySelector("#return-feed").hidden&&request.sessions.at(-1).released===true)
         const initial=await audit(p)
         const state=await p.evaluate(()=>window.request)
         assert(state.sessions.every(s=>s.released))
         assert.equal(initial.active.length,0)
         return {state,at:state.sessions.at(-1).closed,initial}
       }))
       info.withdrawn=rows.map(t=>t.at)
       for(const [i,r] of rows.entries()){
         await fs.writeFile(path.join(out,"trace-"+i+".json"),JSON.stringify(r.state))
         info.receivers.push({events:r.state.events,steps:r.state.steps,sessions:r.state.sessions,sampleCount:r.state.samples.length,
           frames:r.state.frames.length,initial:r.initial})
       }
       await save()
       await tv.waitForTimeout(1100)
       assert(await tv.locator("body[data-sending]").count())
       assert.equal((await audit(radio)).active.length,0)
       assert.equal((await audit(tv)).active.length,0)
       console.log("released")
       continue
     }
     if(command==="start")await Promise.all([tv.click("#return-tv"),radio.click("#return-radio")])
     const hz=command==="start"?500:Number(command)
     const measurements=await Promise.all(pages.map(async(p,i)=>{
       const reading=await heard(p,hz,info.history.at(-1)?.pages[i].j)
       const a=await audit(p)
       assert.equal(a.active.length,1)
       assert(!a.active[0].paused&&a.active[0].buffered.length>0)
       assert(a.screen<=(i===0?1360:390))
       if(!i)assert.equal(a.active[0].width,1920)
       return {...reading,active:a.active[0],screen:a.screen}
     }))
     info.history.push({index:info.history.length,hz,pages:measurements})
     await save()
     await tv.waitForTimeout(1350)
     if(info.history.length===3){
       await screen(tv,"tv")
       await screen(radio,"radio")
     }
     console.log("heard")
   }
   await save()
   console.log("closed")
 }catch(e){
   info.failure=String(e)
   info.status=await Promise.all(pages.map(p=>audit(p).catch(()=>null)))
   await save()
   for(const [i,p] of pages.entries())await p.screenshot({path:path.join(out,"error-"+i+".png"),fullPage:true}).catch(()=>{})
   throw e
 }finally{
   steps.close()
   await Promise.all(contexts.map(ctx=>ctx.close()))
   await browser.close()
 }
}
run().catch(e=>{console.error(e);process.exitCode=1})
