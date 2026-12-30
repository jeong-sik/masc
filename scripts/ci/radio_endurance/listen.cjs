const fs=require("node:fs/promises"),path=require("node:path")
const assert=require("node:assert/strict")
module.exports=async function open(browser,site,out){
 const script=JSON.parse(await fs.readFile(path.join(out,"script.json"),"utf8"))
 const report={version:browser.version(),source:process.env.SOURCE,errors:[],requests:[],visits:[],turns:[],observed:[]}
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:390,height:850},serviceWorkers:"block"})
 const page=await ctx.newPage(),blocks=[]
 page.setDefaultTimeout(11000)
 const save=()=>fs.writeFile(path.join(out,'mobile.json'),JSON.stringify(report,null,2)+"\n")
 page.on("pageerror",e=>report.errors.push(e.message))
 await page.route("**/*",r=>{
   const q=r.request(),u=new URL(q.url())
   if(u.origin!==site||q.method()!=="GET"||u.pathname.startsWith("/studio/")){
     report.errors.push([q.method(),u.origin,u.pathname]);return r.abort()
   }
   report.requests.push([Date.now(),u.pathname])
   return r.continue()
 })
 page.on("response",async resp=>{
   if(new URL(resp.url()).pathname!=="/on-air")return
   const t=Date.now(),q=await resp.json().catch(()=>null)
   if(q)report.visits.push([t,q.playing?.title,q.playing?.speaker,q.playing?.elapsed])
 })
 await page.exposeFunction("pushPCM",(start,bytes)=>blocks.push({start,pcm:Buffer.from(bytes,"base64")}))
 await page.addInitScript(()=>{
   localStorage.setItem("masc.radio.player.v1","station")
   const old=AudioNode.prototype.connect,start=AudioBufferSourceNode.prototype.start
   const diag=window.diag={started:[],events:[],titles:[],people:[],decoded:[],allStarts:[]}
   // The sandbox station plays only the five synthetic speech recordings.
   // Identify each by the encoded bytes accepted by the ordinary decoder.
   // Keep the legacy one-second counter and do not delay playback.
   const decoded=new WeakMap(),pending=[]
   const decode=BaseAudioContext.prototype.decodeAudioData
   BaseAudioContext.prototype.decodeAudioData=function(bytes,callback,...args){
      const index=diag.decoded.length
      const info={bytes:bytes.byteLength,index}
      diag.decoded.push(info)
      pending.push(crypto.subtle.digest("SHA-256",bytes).then(v=>{
        info.sha256=Array.from(new Uint8Array(v),b=>b.toString(16).padStart(2,'0')).join('')
      }))
      const mark=buf=>{
         decoded.set(buf,index)
         Object.assign(info,{samples:buf.length,hz:buf.sampleRate,seconds:buf.duration})
      }
      const done=typeof callback==='function'?function(buf){mark(buf);return callback.call(this,buf)}:callback
      const r=decode.call(this,bytes,done,...args)
      r?.then?.(mark,()=>{})
      return r
   }
   AudioBufferSourceNode.prototype.start=function(...args){
      const item={at:Date.now(),audio:this.context.currentTime,hz:this.context.sampleRate,index:decoded.get(this.buffer),
          samples:this.buffer?.length,seconds:this.buffer?.duration,legacy:this.buffer?.duration>=1,rate:this.playbackRate.value,args}
      const answer=start.apply(this,args)
      diag.allStarts.push(item)
      this.addEventListener("ended",()=>item.endedAt=this.context.currentTime,{once:true})
      if(item.legacy)diag.started.push([item.at,item.audio,item.seconds,item.rate,...args])
      return answer
   }
   window.waitHashes=()=>Promise.all(pending)
   AudioNode.prototype.connect=function(...args){
      const res=old.apply(this,args)
      if(this instanceof AnalyserNode&&args[0]===this.context.destination)window.meter=this
      return res
   }
   window.addEventListener("DOMContentLoaded",()=>{
       const current=()=>{
         const label=document.getElementById("studio-screen")?.getAttribute("aria-label")
         const person=document.querySelector(".cab-people [aria-current=true] bdi")?.textContent
         if(diag.titles.at(-1)?.[1]!==label)diag.titles.push([Date.now(),label])
         if(diag.people.at(-1)?.[1]!==person)diag.people.push([Date.now(),person])
       }
       new MutationObserver(current).observe(document.body,{childList:true,subtree:true,attributes:true,attributeFilter:["aria-label","aria-current"]})
   })
 })
 try{
   await page.goto(site+"/?ch=main&video=auto",{waitUntil:"domcontentloaded"})
   await page.waitForSelector("#tune")
   await page.click("#tune")
   await page.waitForFunction(()=>window.meter?.context.state==="running")
   await page.evaluate(async()=>{
     const ctx=meter.context
     await ctx.audioWorklet.addModule("/measurement-tap.js")
     const node=window.pcmTap=new AudioWorkletNode(ctx,"listen",{numberOfOutputs:1,outputChannelCount:[1]})
     const writes=[]
     window.finished=new Promise(done=>{
       node.port.onmessage=async e=>{
          if("stop" in e.data){
            await Promise.all(writes)
            await window.waitHashes()
            done({rate:ctx.sampleRate,...e.data,blocks:writes.length,...diag})
          }else{
            const bytes=new Uint8Array(e.data.wave.buffer)
            writes.push(window.pushPCM(e.data.start,btoa(String.fromCharCode(...bytes))))
          }
       }
     })
     meter.connect(node);node.connect(ctx.destination)
   })
   // Leave the tap running for a full second before the station starts.
   // Keep that pre-roll in the evidence, including any cold starts.
   const stamp=await page.evaluate(()=>meter.context.currentTime)
   await page.waitForFunction(t=>meter.context.currentTime>=t+1,stamp)
   await save()
 }catch(err){report.errors.push(String(err));await save();throw err}
 return {
   async visit(n){
     const line=script[n-1]
     const at=Date.now()
     await page.waitForFunction(line=>document.getElementById("studio-screen")?.getAttribute("aria-label")?.includes(line.title)
       &&document.querySelector(".cab-people [aria-current=true] bdi")?.textContent===line.speaker,line,{timeout:2800})
       .catch(()=>{})
     await page.waitForTimeout(270)
     const seen=await page.evaluate(()=>{
       const canvas=document.getElementById("studio-screen")
       return {label:canvas?.getAttribute("aria-label"),width:canvas?.width,hidden:canvas?.hidden,
         name:document.querySelector(".cab-people [aria-current=true] bdi")?.textContent,
         scroll:document.documentElement.scrollWidth,clock:meter.context.currentTime,at:Date.now()}
     })
     report.turns.push({n,at,expected:line.title,speaker:line.speaker,...seen})
     const visible=await page.locator("#studio-screen").isVisible()
     if(visible)await page.locator("#studio-screen").screenshot({path:path.join(out,"listener-"+n+".png")})
     if(script.length<=6||n===3||n===6||n===9||n===12)await page.screenshot({path:path.join(out,"phone-"+n+".png"),fullPage:true})
     await save()
   },
   async done(){
     const got=report.output=await page.evaluate(()=>{window.pcmTap.port.postMessage("done");return window.finished})
     await ctx.close()
     blocks.sort((a,b)=>a.start-b.start)
     const pcm=Buffer.concat(blocks.map(x=>x.pcm))
     report.first=blocks[0].start
     report.frames=pcm.length/2
     report.gaps=blocks.flatMap((row,i)=>{
       if(!i)return []
       const expected=blocks[i-1].start+blocks[i-1].pcm.length/2
       return expected===row.start?[]:[{expected,got:row.start,skipped:row.start-expected}]
     })
     report.missing=report.gaps.reduce((a,b)=>a+b.skipped,0)
     report.firstVoice=Math.floor(got.started[0][1]*got.rate)
     report.programmeGaps=report.gaps.filter(g=>g.got>report.firstVoice)
     report.selected=report.turns.filter(row=>row.label?.includes(row.expected)&&row.name===row.speaker&&row.width===960&&!row.hidden).length
     const ledger=got.allStarts.map(b=>{
       const observed=got.decoded[b.index]
       const scriptIndex=script.findIndex(s=>s.sha256===observed?.sha256)
       return {...b,observed,scriptIndex}
     })
     report.traced=ledger.filter(a=>a.scriptIndex!==-1)
     await fs.writeFile(path.join(out,"voice-starts.json"),JSON.stringify({
       hz:got.rate,starts:ledger,legacy:got.started.length,expected:script.map(r=>r.sha256)},null,2)+"\n")
     await fs.writeFile(path.join(out,"listener.s16le"),pcm)
     await save()
     assert.deepEqual(report.errors,[])
     assert.equal(blocks.length,got.blocks)
     assert.deepEqual(report.gaps,got.holes)
     assert.equal(report.frames+report.missing,got.stop-report.first)
     assert.equal(report.turns.length,script.length)
   }
 }
}
