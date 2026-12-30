"use strict";
const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright")
const fs=require("node:fs")
const path=require("node:path")
const {spawn,execFileSync}=require("node:child_process")
const {once}=require("node:events")
const assert=require("node:assert/strict")
const {OUT,INPUT}=process.env
const read=file=>JSON.parse(fs.readFileSync(path.join(INPUT,file)))
const observed=read("mixed/live-meter.json"),actual=read("mixed/output.json")
const cases=observed.observations.ws.filter(([f,s,m])=>s==="live"&&m)
const scenes=[]
for(const [frame,state,item] of cases)if(!scenes.length||item.low!==scenes.at(-1).low)
    scenes.push({frame,state,...item})
assert.deepEqual(scenes.map(x=>x.low),[null,"left",null,"right",null,"mono",null])
// Exercise one approved pause within the right-channel loss. At 12 fps
// windows end at 102, 108 and 114. Substitute the observed digital silence
// in the middle without adding a fault to the history for that window.
const index=scenes.findIndex(e=>e.low==="right"), first=scenes[index]
const gap=read("silent/live-meter.json").observations.ws.find(([f,s,m])=>s==="live"&&m&&m.peak_dbfs.every(x=>x===null))[2]
const quiet=first.end_frame+actual.fps/2,repeated=quiet+actual.fps/2
const [frame,state,next]=cases.find(([f,s,m])=>m.end_frame===repeated&&m.low==="right")
assert(next&&next.low_windows===first.low_windows+2)
for(const scene of scenes.slice(index+1))scene.low_windows--
scenes.splice(index+1,0,
  {...first,frame:quiet,end_frame:quiet,peak_dbfs:gap.peak_dbfs,low:gap.low,pause:true},
  {frame,state,...next,low_windows:next.low_windows-1,repeated:true})
const checked=[]
function save(){fs.writeFileSync(path.join(OUT,"reader.json"),JSON.stringify(checked,null,2)+"\n")}
const delay=t=>new Promise(resolve=>setTimeout(resolve,t))
const map={
   "/studio":"studio.html","/studio/style.css":"studio.css","/mark.svg":"mark.svg",
   "/studio/monitor.mjs":"studio_monitor.mjs","/studio/return.mjs":"studio_return.mjs","/studio/fragments.mjs":"studio_fragments.mjs"
}
const boot=`import { outputMonitor } from "./monitor.mjs";
const ko=navigator.language.startsWith("ko")
if (!ko) {
 document.documentElement.lang="en"
 for(const e of document.querySelectorAll("[data-en]"))e.textContent=e.dataset.en
}
const monitor=outputMonitor((en,kr)=>ko?kr:en)
window.playReading=output=>monitor.show({output,accepted:64,skipped:0,painted:64,elapsed_ms:2400,last_paint_ms:null})
`
async function visit(browser,locale,base){
  const folder=path.resolve(base==="base"?"prior":".","addons/radio/site")
  const context=await browser.newContext({viewport:{width:1280,height:920},locale,serviceWorkers:"block"})
  const page=await context.newPage()
  const log={locale,base,version:browser.version(),started:Date.now(),steps:[],errors:[],network:[]}
  checked.push(log)
  page.on("pageerror",e=>log.errors.push(String(e)))
  const origin="http://127.0.0.1:19425"
  await context.route("**/*",r=>{
    const url=new URL(r.request().url()),name=map[url.pathname]
    if(url.origin!==origin){log.network.push(url.origin);return r.abort()}
    const script=url.pathname==="/studio/console.js"
    if(script||url.pathname==="/studio/clip.js")return r.fulfill({contentType:"text/javascript",body:script?boot:""})
    if(!name||!fs.existsSync(path.join(folder,name)))return r.fulfill({status:404})
    return r.fulfill({path:path.join(folder,name),contentType:name.endsWith("mjs")?"text/javascript":name.endsWith(".html")?"text/html; charset=utf-8":name.endsWith(".css")?"text/css":"image/svg+xml"})
  })
  let audio
  try{
    page.setDefaultTimeout(8000)
    await page.goto(origin+"/studio")
    await page.bringToFront()
    await page.waitForFunction(()=>window.playReading)
    let cdp=await context.newCDPSession(page)
    await cdp.send("Accessibility.enable")
    const {root}=await cdp.send("DOM.getDocument")
    const {nodeId}=await cdp.send("DOM.querySelector",{nodeId:root.nodeId,selector:"#low-input"})
    // The same approved, observed peaks are fed into both monitor modules.
    // No music, user data, microphone or physical speaker.
    for(let n=0;n<scenes.length;n++){
      const ev=scenes[n]
      const output={...actual,frames:ev.frame,stereo_input:ev}
      const id=base+"-"+locale+"-"+n
      let raw=[]
      const file=path.join(OUT,id+".wav")
      if(ev.low){
        audio=spawn("parec",["--raw","--format=s16le","--rate=24000","--channels=1","--device=reader.monitor","--latency-msec=30"],
          {stdio:["ignore","pipe","inherit"]})
        audio.stdout.on("data",b=>raw.push(b))
        await delay(450)
      }
      const began=Date.now()
      const state=await page.evaluate(o=>{
        window.playReading(o)
        return {focus:document.activeElement.id,banner:document.getElementById("low-input").textContent,
          layout:getComputedStyle(document.getElementById("low-input")).display,history:document.getElementById("low-history").textContent}
      },output)
      if(!n){
        await page.focus("#return-tv")
        await page.locator("#hls").scrollIntoViewIfNeeded()
      }
      const {nodes}=await cdp.send("Accessibility.getPartialAXTree",{nodeId})
      const status=nodes.find(n=>n.role?.value==="status"&&!n.ignored)
      const props=Object.fromEntries((status?.properties||[]).map(p=>[p.name,p.value.value]))
      const ax={exists:!!status,live:props.live,atomic:props.atomic,id:status?.backendDOMNodeId,
          spokenText:nodes.filter(n=>status&&n.parentId===status.nodeId&&n.role?.value==="StaticText").map(n=>n.name?.value).join("")}
      const item={id,began,state,ax,low:ev.low,ending:ev.end_frame,quiet:!!ev.pause,repeat:!!ev.repeated}
      log.steps.push(item)
      save()
      await delay(n===0?5000:ev.low?4800:2600)
      if(ev.low){
        audio.kill("SIGTERM")
        await once(audio,"close")
        audio=null
        const data=Buffer.concat(raw)
        let peak=0,blocks=0,pre=0
        for(let i=0;i+960<=data.length;i+=960){
          let p=0
          for(let j=i;j<i+960;j+=2)p=Math.max(p,Math.abs(data.readInt16LE(j)))
          peak=Math.max(p,peak)
          if(p>32){blocks++;if(i<14400)pre++}
        }
        item.sound={frames:Math.floor(data.length/2),ms:20*blocks,preMs:20*pre,peak}
        if(peak>32)execFileSync("ffmpeg",["-nostdin","-loglevel","error","-threads","1","-f","s16le","-ar","24000","-ac","1","-i","pipe:0",file],{input:data})
        await page.locator("#hls").screenshot({path:path.join(OUT,id+".png")})
      }
      item.ended=Date.now()
      console.log(id,item.low,state.banner,state.focus,ax.exists,item.sound)
      assert.equal(!!ev.low||!!ev.pause&&base==="head",!!state.banner)
      if((ev.pause&&base==="head")||ev.repeated)assert.equal(state.banner,log.steps[index].state.banner)
      if(n)assert.equal(state.focus,"return-tv")
      if(base==="head"){
        assert(ax.exists&&ax.live==="polite"&&ax.atomic===true)
        assert.equal(ax.id,log.steps[0].ax.id)
        assert.equal(ax.spokenText,state.banner)
      }
      save()
    }
    assert.deepEqual(log.errors,[])
    assert.deepEqual(log.network,[])
    await cdp.detach()
  }finally{if(audio)audio.kill("SIGTERM");await context.close();save()}
}
async function main(){
   const browser=await chromium.launch({headless:false,args:["--force-renderer-accessibility","--disable-notifications","--disable-background-timer-throttling"]})
   try{for(const [locale,base] of [["en-US","base"],["en-US","head"],["ko-KR","head"],["ko-KR","base"]])await visit(browser,locale,base)}
   finally{await browser.close()}
}
main().catch(e=>{console.error(e);process.exitCode=1})
