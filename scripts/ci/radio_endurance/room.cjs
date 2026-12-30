"use strict"
const assert=require("node:assert/strict")
const pw=require("playwright")
const {spawn}=require("node:child_process")
async function output(page,native) {
 const pcm=spawn("parec",["--raw","--device=room_monitor.monitor","--format=s16le","--channels=1","--rate=48000","--latency-msec=30"],{stdio:["ignore","pipe","inherit"]})
 const chunks=[]
 pcm.stdout.on("data",b=>chunks.push(b))
 try{
   await page.waitForFunction(()=>document.querySelector("#screen video,#screen audio")?.currentTime>=4.0)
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
const cases=["bell.mp4","club.mp4","station.mp4","bell.m4a","draft.m4a","station.m4a","club.m4a","correction.mp3"]
const deadlines={"bell.mp4":26,"club.mp4":39,"station.mp4":93,"bell.m4a":24.627,"draft.m4a":46.409,"correction.mp3":16.656}
const report={engines:{},problems:[],network:[]}
const save=()=>fs.writeFileSync(path.join(out,"observations.json"),JSON.stringify(report,null,2))
const limit=async(p,d)=>{let t;try{return await Promise.race([p,new Promise((_,r)=>{t=setTimeout(()=>r(Error("action exceeded "+d)),d)})])}finally{clearTimeout(t)}}
const summary=err=>String(err.message||err).slice(0,360)
async function selected(browser,engine,width,height){
 const result={width,height,clicks:[],readings:[],layout:[],screen:false}
 report.engines[engine].views.push(result)
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height},offline:true,acceptDownloads:false})
 try{
  const p=await ctx.newPage()
  p.on('request',r=>{if(/^https?:/i.test(r.url()))report.network.push(r.url().slice(0,180))})
  p.on('pageerror',e=>report.problems.push({engine,width,unhandled:summary(e)}))
  p.setDefaultTimeout(8000)
  const arrive=async()=>{await p.goto(origin,{waitUntil:"domcontentloaded"});await p.waitForSelector("a.primary")}
  await arrive()
  await p.screenshot({path:path.join(out,engine+"-"+width+".png"),fullPage:true})
  result.screen=true
  for(const s of await p.locator("summary").all()){
    await s.click()
    const a=await s.evaluate(x=>({open:x.parentElement.open,overflow:document.documentElement.scrollWidth-innerWidth,content:x.parentElement.querySelector("p").getBoundingClientRect().height}))
    assert.ok(a.open&&a.overflow<=1&&a.content>0)
    result.layout.push(a)
    await s.click()
  }
  await p.locator('a[href="listen.html"]').click()
  for(let i=0;i<4;i++){
    await p.locator('nav button').nth(i).click()
    for(let j=0;j<4;j++){
     try{
       const audio=p.locator("audio").nth(j)
       await audio.evaluate(a=>{a.play().catch(e=>a.dataset.failure=e.name)})
       await p.waitForFunction(n=>{const a=document.querySelectorAll('audio')[n];return a&&(a.currentTime>.17||a.error||a.dataset.failure)},j)
       let item=await audio.evaluate(a=>({time:a.currentTime,paused:a.paused,seconds:a.duration,playing:[...document.querySelectorAll("audio")].filter(q=>!q.paused).length,error:a.error?.message??a.error?.code??a.dataset.failure??null}))
       result.readings.push(item)
       if(item.paused||item.time<.17||item.error||item.playing!==1)throw Error("compare playback "+JSON.stringify(item))
     }catch(e){report.problems.push({engine,width,i,j,reason:summary(e)})}
    }
    await p.locator('article button').nth(i).click()
    await p.locator('#reveal').click()
    assert.equal(await p.locator('#origin').isVisible(),true)
    await p.locator('audio').last().evaluate(z=>z.pause())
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
      await p.waitForFunction(()=>{const v=document.querySelector('video,audio');return v&&(v.currentTime>.25||v.error||v.dataset.failure)})
      let stats=await native.evaluate(v=>({position:v.currentTime,duration:v.duration,at:v.currentSrc.split("/").at(-1),width:v.videoWidth||0,height:v.videoHeight||0,played:v.played.length,error:v.error?.message??v.error?.code??v.dataset.failure??null,volume:v.volume,muted:v.muted,within:Math.ceil(v.getBoundingClientRect().right)<=innerWidth&&v.getBoundingClientRect().left>=0,controls:v.controls,alt:v.getAttribute('aria-labelledby')}))
      item.stats=stats
      assert.ok(stats.played&&stats.position>.25&&!stats.error&&stats.duration>0&&stats.controls&&stats.within&&stats.volume>0&&!stats.muted&&stats.alt&&stats.at===file,JSON.stringify(stats))
      if(file.endsWith('.mp4'))assert.ok(stats.width===1920&&stats.height===1080)
      if(deadlines[file])assert.ok(Math.abs(stats.duration-deadlines[file])<.26)
      if(width===1300){
        item.monitor=await output(p,native)
        console.log(engine,width,file,JSON.stringify(item.monitor))
      }
      await native.evaluate(v=>{v.currentTime=v.duration*.72})
      await p.waitForFunction(()=>{let v=document.querySelector('video,audio');return v&&!v.seeking&&v.currentTime>v.duration*.72+.1})
      item.seek=await native.evaluate(v=>v.currentTime)
      if(file==="bell.mp4"||file==="draft.m4a"){
        await native.evaluate(v=>v.pause())
        await p.screenshot({path:path.join(out,engine+"-"+width+"-"+file+".png")})
        await native.evaluate(v=>v.play())
      }
      let old=await native.elementHandle()
      if(file.endsWith("m4a"))await p.keyboard.press("Escape")
      else await p.locator("#close").click()
      await p.waitForFunction(()=>!document.querySelector("dialog[open], #screen audio,#screen video"))
      item.stopped=await old.evaluate(v=>v.paused&&!v.hasAttribute("src"))
      assert.ok(item.stopped)
      await old.dispose()
    }catch(e){item.issue=summary(e);report.problems.push({engine,width,file,reason:item.issue})}
    result.clicks.push(item);save()
  }
 }finally{await ctx.close()}
}
async function run(){
 for(const engine of ['chromium','firefox','webkit']){
  const browser=await pw[engine].launch({headless:true,...(engine==='chromium'?{ignoreDefaultArgs:['--mute-audio']}:{})})
  report.engines[engine]={version:browser.version(),views:[]}
  try{
    for(const [width,height] of [[1300,880],[360,800]]){
      try{await limit(selected(browser,engine,width,height),130000)}
      catch(err){report.problems.push({engine,width,reason:summary(err)})}
      save()
    }
  }finally{await browser.close()}
 }
 save()
 assert.deepEqual(report.network,[])
 assert.deepEqual(report.problems,[])
 for(const take of report.engines.chromium.views[0].clicks)assert.ok(take.monitor.nonzero>0&&take.monitor.peak>0&&take.monitor.frames>0)
 for(const result of Object.values(report.engines))for(const view of result.views)assert.ok(view.screen&&view.clicks.length===cases.length&&view.readings.length===16)
}
run().catch(e=>{console.error(e);save();process.exitCode=1})
