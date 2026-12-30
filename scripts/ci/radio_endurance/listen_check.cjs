const browserAPI=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const assert=require("node:assert/strict")
const fs=require("node:fs"),path=require("node:path")
const {pathToFileURL}=require("node:url")
const root=process.argv[2],folder=path.join(root,"listening")
const scenarios=[]
async function check(browser,engine,width,height) {
 const x={engine,width,height,version:browser.version(),errors:[],network:[],checks:[],sizes:[],jump:[],policy:[]}
 scenarios.push(x)
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height},reducedMotion:"reduce"})
 const tab=await ctx.newPage()
 tab.setDefaultTimeout(10000)
 tab.on("pageerror",e=>x.errors.push(e.message))
 await ctx.route(/^https?:\/\//,r=>{x.network.push(r.request().url());return r.abort()})
 const bounds=async ()=>{
    const dims=await tab.evaluate(()=>[innerWidth,document.documentElement.scrollWidth,
      Array.from(document.querySelectorAll("a,button,audio,canvas,video,input")).filter(q=>{
        const z=q.getBoundingClientRect();return z.width>0&&(z.left<-.75||z.right>innerWidth+.75)
      }).map(q=>[q.id,q.tagName,q.textContent.slice(0,30)])])
    x.sizes.push(dims);assert.equal(dims[0],dims[1]);assert.deepEqual(dims[2],[])
 }
 try{
    await tab.goto(pathToFileURL(path.join(folder,"index.html")).href)
    await tab.waitForFunction(()=>document.querySelectorAll("audio").length===4&&Array.from(document.querySelectorAll("audio")).every(e=>Math.abs(e.duration-24)<1e-4))
    await tab.evaluate(()=>document.fonts.ready.then(()=>null))
    await bounds()
    const start=await tab.evaluate(()=>{
      const samples=JSON.parse(document.getElementById("source").textContent).tracks
      const links=Array.from(document.querySelectorAll("a")).map(t=>t.getAttribute("href"))
      return {samples,links,quiet:Array.from(document.querySelectorAll("audio")).every(p=>p.paused),n:document.querySelectorAll("canvas").length}
    })
    assert(start.quiet&&start.n===3)
    for(const file of start.links.filter(k=>k&&!k.startsWith("#")))assert(fs.statSync(path.join(folder,file)).size>0)
    if(engine==="chromium")await tab.screenshot({path:path.join(root,"lab-"+width+".png"),fullPage:true})
    for(const q of start.samples){
      await tab.click('[data-jump="'+q.key+'"]')
      await tab.waitForFunction(at=>{
         const a=document.querySelector("audio:not([hidden])")
         return a.paused&&!a.seeking&&Math.abs(a.currentTime-at)<.02
      },q.start)
      const seen=await tab.evaluate(()=>[document.querySelector("audio:not([hidden])").currentTime,
         document.querySelector("button[aria-pressed=true]").dataset.audio])
      assert.equal(seen[1],"stereo")
      x.jump.push(seen)
      await tab.click('[data-audio="'+q.key+'"]')
      await tab.waitForFunction(at=>Math.abs(document.querySelector("audio:not([hidden])").currentTime-at)<.02,q.start)
      await bounds()
    }
    await tab.click('[data-audio="left"]')
    await tab.evaluate(async ()=>{const m=document.querySelector("audio:not([hidden])");m.volume=.1;await m.play()})
    for(const target of ["left","mono","right","stereo"]){
      const prior=await tab.evaluate(()=>document.querySelector("audio:not([hidden])").currentTime)
      if(target!=="left")await tab.click('[data-audio="'+target+'"]')
      await tab.waitForFunction(([target,at])=>{
        const a=document.querySelector("audio:not([hidden])")
        return a.currentSrc.endsWith("/"+target+".wav")&&!a.paused&&!a.seeking&&a.currentTime>at+.12
      },[target,prior])
      const state=await tab.evaluate(()=>{
        const a=document.querySelector("audio:not([hidden])")
        return {key:document.querySelector("button[aria-pressed=true]").dataset.audio,at:a.currentTime,
            playing:Array.from(document.querySelectorAll("audio")).filter(m=>!m.paused).length,
            level:a.volume,errors:Array.from(document.querySelectorAll("audio")).filter(m=>m.error).length}
      })
      assert(state.at>=12&&state.at<19&&state.key===target&&state.playing===1&&!state.errors)
      x.checks.push(state)
    }
    await tab.evaluate(()=>document.querySelector("audio:not([hidden])").pause())
    await tab.locator("#cursor").press("Home")
    await tab.waitForFunction(()=>document.querySelector("audio:not([hidden])").currentTime<.02)
    await tab.getByText("원본과 판정 보기 →",{exact:true}).click()
    await tab.waitForFunction(()=>Array.from(document.querySelectorAll("#tv,#radio")).length===2&&["tv","radio"].every(k=>document.getElementById(k)?.readyState>0))
    const controls=tab.locator("#programme-limits button")
    assert.equal(await controls.count(),6)
    for(let i=0;i<6;i++){
      await controls.nth(i).click()
      const key=i<3?"tv":"radio"
      const cut=start.samples[i%3].start-.5
      await tab.waitForFunction(([key,cut])=>{
         const p=document.getElementById(key)
         return document.activeElement===p&&p.paused&&!p.seeking&&Math.abs(p.currentTime-cut)<.1
      },[key,cut])
      x.policy.push(await tab.evaluate(()=>[document.activeElement.id,document.activeElement.currentTime]))
    }
    await bounds()
    if(engine==="chromium")await tab.screenshot({path:path.join(root,"aircheck-"+width+".png"),fullPage:true})
    assert.deepEqual(x.errors,[]);assert.deepEqual(x.network,[])
    x.ok=true
 }catch(e){
    x.failure=e.stack.slice(0,720)
    x.status=await tab.evaluate(()=>({where:location.href,players:Array.from(document.querySelectorAll("audio,video")).map(a=>[a.currentTime,a.currentSrc,a.paused,a.hidden,a.error?.message])})).catch(()=>null)
    console.error(x.failure,x.status,x.errors)
    await tab.screenshot({path:path.join(root,engine+"-"+width+"-error.png"),fullPage:true}).catch(()=>{})
 }finally{
    fs.writeFileSync(path.join(root,"browser.json"),JSON.stringify(scenarios,null,2))
    await ctx.close()
    console.log(engine,width,x.ok,x.checks.length,x.policy.length)
 }
}
async function run(){
 for(const engine of ["chromium","webkit","firefox"]){
   const browser=await browserAPI[engine].launch()
   try{
     for(const [w,h] of [[1360,980],[390,844],[320,640]]){
       await check(browser,engine,w,h)
       if(!scenarios.at(-1).ok)break
     }
   }finally{await browser.close()}
 }
 assert.equal(scenarios.length,9)
 assert(scenarios.every(x=>x.ok))
}
run().catch(e=>{console.error(e);process.exitCode=1})
