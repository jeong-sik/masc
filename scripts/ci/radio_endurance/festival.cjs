"use strict"
const assert=require("node:assert/strict")
const pw=require("playwright")
const {spawn}=require("node:child_process")
async function output(page,native) {
 const pcm=spawn("parec",["--raw","--device=room_monitor.monitor","--format=s16le","--channels=1","--rate=48000","--latency-msec=30"],{stdio:["ignore","pipe","inherit"]})
 const chunks=[]
 pcm.stdout.on("data",b=>chunks.push(b))
 try{
   await page.waitForFunction(()=>document.querySelector("#screen video,#screen audio")?.currentTime>=4.0,undefined,{polling:25})
 }finally{
   const finish=new Promise(resolve=>pcm.once("close",resolve))
   if(pcm.exitCode===null){pcm.kill("SIGTERM");await limit(finish,2500)}
 }
 const raw=Buffer.concat(chunks)
 let peak=0,n=0
 for(let i=0;i+1<raw.length;i+=2){
   const a=Math.abs(raw.readInt16LE(i));peak=Math.max(peak,a);n+=a!==0?1:0
 }
 return {frames:Math.floor(raw.length/2),nonzero:n,peak,clock:await native.evaluate(v=>v.currentTime)}
}
const fs=require("node:fs"),path=require("node:path")
const {pathToFileURL}=require("node:url")
const out=process.argv[2],kit=process.argv[3],origin=pathToFileURL(path.join(kit,"index.html")).href
const cases=["market.mp4","market.m4a","ice.mp3","dawn-news.mp3","bus.mp4","bus.m4a","bell-radio.m4a","bell.mp4","club.mp4","station.mp4","bell.m4a","draft.m4a","station.m4a","club.m4a","correction.mp3"]
const deadlines={"market.mp4":30,"market.m4a":30,"ice.mp3":23.153,"dawn-news.mp3":14.582,"bus.mp4":40,"bus.m4a":40,"bell-radio.m4a":26,"bell.mp4":26,"club.mp4":39,"station.mp4":93,"bell.m4a":24.627,"draft.m4a":46.409,"correction.mp3":16.656}
const report={engines:{},problems:[],network:[]}
const save=()=>fs.writeFileSync(path.join(out,"observations.json"),JSON.stringify(report,null,2))
const limit=async(p,d)=>{let t;try{return await Promise.race([p,new Promise((_,r)=>{t=setTimeout(()=>r(Error("action exceeded "+d)),d)})])}finally{clearTimeout(t)}}
const summary=err=>String(err.message||err).slice(0,360)
async function selected(browser,engine,width,height){
 const entered=Date.now()
 const result={width,height,clicks:[],timings:[],readings:[],layout:[],screen:false}
 report.engines[engine].views.push(result)
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height},offline:true,acceptDownloads:false})
 try{
  const p=await ctx.newPage()
  let cut=Date.now()
  function mark(step){
    const now=Date.now()
    result.timings.push({step,ms:now-cut})
    cut=now
  }
  // Wait for the media clocks themselves. A page can skip animation
  // frames while its audio device runs at the normal sample rate.
  const until=(expression,argument)=>p.waitForFunction(expression,argument,{polling:25})
  p.on('request',r=>{if(/^https?:/i.test(r.url()))report.network.push(r.url().slice(0,180))})
  p.on('pageerror',e=>report.problems.push({engine,width,unhandled:summary(e)}))
  p.setDefaultTimeout(8000)
  const arrive=async()=>{await p.goto(origin,{waitUntil:"domcontentloaded"});await p.waitForSelector("a.primary")}
  await arrive()
  await until(()=>Array.from(document.querySelectorAll('.lead img')).length===2&&Array.from(document.querySelectorAll('.lead img')).every(m=>m.naturalWidth>0))
  const dims=await p.evaluate(()=>[innerWidth,document.documentElement.scrollWidth])
  assert.ok(dims[1]<=dims[0]+1,"layout "+dims)
  if(width===1300){
    const binary=fs.readFileSync(path.join(out,"reaction.original.mp3")).toString("base64")
    result.reaction=await p.evaluate(async binary=>{
      const decoded=[]
      const data=Uint8Array.from(atob(binary),c=>c.charCodeAt(0))
      for(const hz of [44100,48000]){
        const context=new OfflineAudioContext(1,hz,hz)
        const buf=await context.decodeAudioData(data.slice().buffer)
        decoded.push({hz:buf.sampleRate,samples:buf.length,seconds:buf.duration,logged:buf.duration>=1})
      }
      return decoded
    },binary)
  }
  await p.screenshot({path:path.join(out,engine+"-"+width+".png"),fullPage:true})
  result.screen=true
  for(const s of await p.locator("summary").all()){
    await s.click()
    const a=await s.evaluate(x=>({open:x.parentElement.open,overflow:document.documentElement.scrollWidth-innerWidth,content:x.parentElement.querySelector("p").getBoundingClientRect().height}))
    assert.ok(a.open&&a.overflow<=1&&a.content>0)
    result.layout.push(a)
    await s.click()
  }
  mark("front")
  for(const [file,n] of [["listen.html",4],["dawn.html",6]]){
   await arrive()
   await p.locator('a[href="'+file+'"]').click()
   await p.waitForSelector("nav button")
   assert.equal(await p.locator("nav button").count(),n)
   for(let i=0;i<n;i++){
    await p.locator('nav button').nth(i).click()
    for(let j=0;j<4;j++){
     try{
       const audio=p.locator("audio").nth(j)
       const item=await audio.evaluate(async a=>{
         const began=performance.now()
         await a.play()
         while(a.currentTime<=.17&&!a.error&&!a.paused&&performance.now()-began<7100)await new Promise(f=>setTimeout(f,22))
         return {time:a.currentTime,began:performance.now()-began,paused:a.paused,seconds:a.duration,playing:[...document.querySelectorAll("audio")].filter(q=>!q.paused).length,error:a.error?.message??a.error?.code??a.dataset.failure??null}
       })
       Object.assign(item,{file,scene:i,slot:j})
       result.readings.push(item)
       if(item.paused||item.time<.17||item.error||item.playing!==1)throw Error("compare playback "+JSON.stringify(item))
       if(file==="dawn.html"){
         await audio.evaluate(a=>a.pause())
         const r=p.getByRole("slider").nth(j)
         await r.focus()
         await p.keyboard.press("Home")
         await p.keyboard.press("ArrowRight")
         await p.keyboard.press("End")
         const offset=await audio.evaluate(a=>a.currentTime/a.duration)
         assert.ok(offset>.99,[i,j,offset])
         await p.keyboard.press("Home")
         const back=await audio.evaluate(a=>a.currentTime)
         assert.ok(back<.1)
         item.controls={offset,back}
       }
     }catch(e){report.problems.push({engine,width,i,j,reason:summary(e)})}
    }
    await p.locator('article button').nth(i%4).click()
    await p.locator('#reveal').click()
    assert.equal(await p.locator('#origin').isVisible(),true)
    await p.locator('audio').last().evaluate(z=>z.pause())
    mark(file+" scene "+i)
   }
  }
  save()
  for(const file of cases){
    console.log(engine,width,file)
    let item={file}
    try{
      if(file===cases[0]||!p.url().endsWith('/index.html')||await p.locator("dialog[open]").count())await arrive()
      const trigger=p.locator('article a[href="'+file+'"]')
      await trigger.click()
      await p.locator("dialog[open]").waitFor({state:"visible"})
      const native=p.locator('#screen video,#screen audio')
      await native.waitFor({state:"visible"})
      await until(()=>{const v=document.querySelector('video,audio');return v&&(v.currentTime>.25||v.error||v.dataset.failure)})
      let stats=await native.evaluate(v=>({position:v.currentTime,duration:v.duration,at:v.currentSrc.split("/").at(-1),width:v.videoWidth||0,height:v.videoHeight||0,played:v.played.length,error:v.error?.message??v.error?.code??v.dataset.failure??null,volume:v.volume,muted:v.muted,within:Math.ceil(v.getBoundingClientRect().right)<=innerWidth&&v.getBoundingClientRect().left>=0,controls:v.controls,alt:v.getAttribute('aria-labelledby')}))
      item.stats=stats
      assert.ok(stats.played&&stats.position>.25&&!stats.error&&stats.duration>0&&stats.controls&&stats.within&&stats.volume>0&&!stats.muted&&stats.alt&&stats.at===file,JSON.stringify(stats))
      if(file.endsWith('.mp4'))assert.ok(stats.width===1920&&stats.height===1080)
      if(deadlines[file])assert.ok(Math.abs(stats.duration-deadlines[file])<.26)
      mark(file+" opened")
      if(width===1300){
        item.monitor=await output(p,native)
        console.log(engine,width,file,JSON.stringify(item.monitor))
      }
      await native.evaluate(v=>{v.currentTime=v.duration*.72})
      await until(()=>{let v=document.querySelector('video,audio');return v&&!v.seeking&&v.currentTime>v.duration*.72+.1})
      mark(file+" clock and seek")
      item.seek=await native.evaluate(v=>v.currentTime)
      if(file==="market.mp4"||file==="bus.mp4"||file==="bell.mp4"||file==="draft.m4a"){
        await native.evaluate(v=>v.pause())
        await p.waitForTimeout(280)
        await p.screenshot({path:path.join(out,engine+"-"+width+"-"+file+".png")})
        await native.evaluate(v=>v.play())
      }
      if(!file.endsWith(".mp3")){
        const where=file.startsWith("bus.")?7:1
        const texts=p.locator("#transcript button")
        const total=await texts.count()
        assert.ok(total>=5)
        // Verify the playing offset against the separately downloaded VTT.
        const vtt=file.startsWith('bell-r')||file==='bell.mp4'?'bell-tv.vtt':file.split('.')[0]+'.vtt'
        const records=fs.readFileSync(path.join(kit,vtt),'utf8').trim().split(/\r?\n\r?\n/).slice(1)
        assert.equal(records.length,total)
        const [time,...parts]=records[where].split(/\r?\n/)
        const expected=time.split(' --> ')[0].split(':').reduce((a,b)=>60*a+(+b),0)
        await native.evaluate(v=>v.pause())
        await texts.nth(where).focus()
        await p.keyboard.press('Enter')
        await until(({i,t})=>{
           const v=document.querySelector('#screen video,#screen audio')
           return v&&!v.paused&&!v.seeking&&v.currentTime>t+.025&&
             document.querySelectorAll('#transcript button')[i].getAttribute('aria-current')==='true'
        },{i:where,t:expected})
        const focus=await native.evaluate(v=>{v.pause();return v.currentTime})
        const display=await p.locator('#words').textContent()
        assert.equal(display,parts.join(" "))
        assert.ok(focus>=expected&&focus-expected<1)
        const layout=await p.locator('dialog').evaluate(el=>[el.clientWidth,el.scrollWidth,el.getBoundingClientRect().x])
        assert.ok(layout[1]<=layout[0]+2&&layout[2]>=0,"dialog overflow "+layout)
        item.transcript={where,total,expected,position:focus,display,layout}
        if(file==="bus.mp4"){
          await p.waitForTimeout(180)
          await p.screenshot({path:path.join(out,engine+"-"+width+"-reaction.png")})
        }
      }
      mark(file+" transcript")
      const match=({'market.mp4':'market.m4a','market.m4a':'market.mp4','club.mp4':'club.m4a','bus.mp4':'bus.m4a','station.mp4':'station.m4a','bell.mp4':'bell-radio.m4a',
        'club.m4a':'club.mp4','bus.m4a':'bus.mp4','station.m4a':'station.mp4','bell-radio.m4a':'bell.mp4'})[file]
      if(match){
        const stop=await native.evaluate(v=>{v.pause();v.muted=true;return v.currentTime})
        let previous=await native.elementHandle()
        await p.locator("#flip").click()
        await until(([tail,at])=>{
          const v=document.querySelector('#screen video,#screen audio')
          return v&&v.currentSrc.endsWith('/'+tail)&&v.readyState>=2&&v.paused&&!v.seeking&&v.muted&&Math.abs(v.currentTime-at)<.09
        },[match,stop])
        assert.ok(await previous.evaluate(v=>v.paused&&!v.hasAttribute("src")))
        await previous.dispose()
        const second=await native.evaluate(v=>{v.muted=false;return v.currentTime})
        await native.evaluate(v=>v.play())
        await until(t=>document.querySelector('#screen video,#screen audio').currentTime>t+.055,second)
        const back=await native.evaluate(v=>v.currentTime)
        await p.locator("#flip").click()
        await until(([tail,at])=>{
          const v=document.querySelector('#screen video,#screen audio')
          return v&&v.currentSrc.endsWith('/'+tail)&&v.readyState>=2&&!v.paused&&!v.seeking&&!v.muted&&v.currentTime>at+.07
        },[file,back])
        const last=await native.evaluate(v=>v.currentTime)
        assert.ok(last-back<2,"long switch "+(last-back))
        item.switch={match,stop,second,back,last,drift:Math.abs(stop-second)}
      }else assert.ok(await p.locator("#flip").isHidden())
      mark(file+" switch")
      let old=await native.elementHandle()
      if(file.endsWith("m4a"))await p.keyboard.press("Escape")
      else await p.locator("#close").click()
      await until(()=>!document.querySelector("dialog[open], #screen audio,#screen video"))
      item.stopped=await old.evaluate(v=>v.paused&&!v.hasAttribute("src"))
      assert.ok(item.stopped)
      await old.dispose()
    }catch(e){item.issue=summary(e);report.problems.push({engine,width,file,reason:item.issue})}
    mark(file+" close")
    result.clicks.push(item);save()
  }
 }finally{await ctx.close();result.duration_ms=Date.now()-entered}
}
// Keep an actual level meter open on the isolated receiver, never on a microphone.
// Count samples and store only silence and timing measurements.
async function withMeter(scope,task){
 const stream=spawn('parec',['--raw','--device=room_monitor.monitor','--format=s16le','--channels=1','--rate=48000','--latency-msec=30'],{stdio:['ignore','pipe','inherit']})
 const ended=new Promise(resolve=>stream.once('close',resolve))
 const started=Date.now()
 const stats={scope,samples:0,nonzero:0,peak:0}
 const ready=new Promise((resolve,reject)=>{
  stream.on('error',reject)
  stream.stdout.on('data',buf=>{
   for(let pos=0;pos+1<buf.length;pos+=2){
    const value=Math.abs(buf.readInt16LE(pos))
    stats.samples++
    if(value){stats.nonzero++;stats.peak=Math.max(stats.peak,value)}
   }
   if(stats.samples>=1440)resolve()
  })
 })
 try{
  await limit(ready,6000)
  stats.ready_ms=Date.now()-started
  return await task()
 }finally{
  if(stream.exitCode===null)stream.kill('SIGTERM')
  await limit(ended,2500)
  stats.closed_ms=Date.now()-started
  report.monitor.push(stats)
  save()
 }
}
function sampleSink(){
 const listing=require('node:child_process').execFileSync('pactl',['list','sinks'],{encoding:'utf8'})
 const group=listing.split('Sink #').find(s=>s.includes('Name: room_monitor'))
 return (group||'').trim().split('\n').map(s=>s.trim()).filter(s=>s.startsWith('State:')||s.startsWith('Latency:'))
}
async function playbackControls(browser){
 for(const [n,running] of [false,true,true,false].entries()){
  const take=async()=>{
   const ctx=await browser.newContext({locale:'ko-KR',viewport:{width:1300,height:880},offline:true})
   try{
    const p=await ctx.newPage()
    p.setDefaultTimeout(8000)
    p.on('request',r=>{if(/^https?:/i.test(r.url()))report.network.push(r.url().slice(0,180))})
    p.on('pageerror',e=>report.problems.push({engine:'firefox',probe:n,unhandled:summary(e)}))
    await p.goto(pathToFileURL(path.join(kit,'dawn.html')).href,{waitUntil:'domcontentloaded'})
    await p.locator('nav button').first().click()
    const proof={n,running,sink:sampleSink(),clips:[]}
    for(let j=0;j<4;j++){
     const audio=p.locator('audio').nth(j)
     const v=await audio.evaluate(async a=>{
      const before=performance.now()
      await a.play()
      const accepted=performance.now()
      while(a.currentTime<=.17&&!a.error&&!a.paused&&performance.now()-before<7100)await new Promise(f=>setTimeout(f,22))
      return {accepted:accepted-before,toPosition:performance.now()-before,t:a.currentTime,ok:!a.paused&&!a.error}
     })
     assert.ok(v.t>.17&&v.ok,JSON.stringify(v))
     proof.clips.push({...v,sink:sampleSink()})
     await audio.evaluate(a=>a.pause())
     const seek=p.getByRole('slider').nth(j)
     await seek.focus()
     for(const key of ['Home','ArrowRight','End'])await p.keyboard.press(key)
     assert.ok(await audio.evaluate(a=>a.currentTime/a.duration>.99))
     await p.keyboard.press('Home')
     assert.ok(await audio.evaluate(a=>a.currentTime<.10))
    }
    report.controls.push(proof)
    console.log('read-clock',n,running,proof.clips.map(c=>Math.round(c.toPosition)))
   }finally{await ctx.close()}
  }
  if(running)await withMeter('control-'+n,take);else await take()
  save()
 }
}
async function run(){
 report.controls=[]
 report.monitor=[]
 for(const engine of ['chromium','firefox','webkit']){
  const browser=await pw[engine].launch({headless:true,...(engine==='chromium'?{ignoreDefaultArgs:['--mute-audio']}:{})})
  report.engines[engine]={version:browser.version(),views:[]}
  try{
    if(engine==='firefox')await playbackControls(browser)
    await withMeter(engine,async()=>{
    for(const [width,height] of [[1300,880],[360,800]]){
      try{await selected(browser,engine,width,height)}
      catch(err){report.problems.push({engine,width,reason:summary(err)})}
      save()
    }
    })
  }finally{await browser.close()}
 }
 save()
 assert.equal(report.controls.length,4)
 assert.equal(report.monitor.length,5)
 for(const level of report.monitor)assert.ok(level.nonzero>0&&level.samples>0&&level.peak>0,JSON.stringify(level))
 assert.deepEqual(report.network,[])
 assert.deepEqual(report.problems,[])
 for(const engine of Object.values(report.engines))for(const take of engine.views[0].clicks)assert.ok(take.monitor.nonzero>0&&take.monitor.peak>0&&take.monitor.frames>0)
 for(const result of Object.values(report.engines))for(const view of result.views){
    assert.ok(view.screen&&view.clicks.length===cases.length&&view.readings.length===40&&view.readings.filter(t=>t.controls).length===24)
    assert.equal(view.clicks.filter(c=>c.switch).length,10)
    assert.equal(view.clicks.filter(c=>c.transcript).length,12)
    assert.ok(view.duration_ms>0 && view.duration_ms<=240000,JSON.stringify([view.width,view.duration_ms]))
 }
}
run().catch(e=>{console.error(e);save();process.exitCode=1})
