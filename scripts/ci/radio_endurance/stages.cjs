"use strict"
const assert=require("node:assert/strict")
const {chromium}=require("playwright")
const fs=require("node:fs"),path=require("node:path"),{pathToFileURL}=require("node:url")
const out=process.argv[2]
const record={rows:[],errors:[],network:[]}
const save=()=>fs.writeFileSync(path.join(out,"movement.json"),JSON.stringify(record,null,2))
async function probe(browser,width,variant,screenshot,touch){
 const ctx=await browser.newContext({offline:true,locale:'ko-KR',viewport:{width,height:830},hasTouch:touch})
 try{
  const p=await ctx.newPage();p.setDefaultTimeout(6000)
  p.on('pageerror',e=>record.errors.push(e.message))
  p.on('request',r=>{if(/^https?:/.test(r.url()))record.network.push(r.url())})
  await p.goto(pathToFileURL(path.join(out,"after.html")).href)
  if(variant==='two')await p.addStyleTag({content:"@media(max-width:420px){\n .filters{grid-template-columns:minmax(0,1fr) auto}\n .filters input{grid-column:1;grid-row:2}\n .filters select{width:100%;min-width:0}\n .filters button{grid-column:2}\n}"})
  if(variant==='no-anchor')await p.addStyleTag({content:"html,body{overflow-anchor:none}"})
  const tab=p.locator("[data-view=spoken]")
  await tab.focus();await tab.press("Enter")
  const line=p.locator("[data-card=spoken]:visible")
  assert.equal(await line.count(),2)
  await p.locator("#where").selectOption("main")
  await p.locator("#query").fill("환승")
  assert.equal(await line.count(),1)
  const first=await line.evaluate(c=>({open:c.open,h:c.getBoundingClientRect().height,w:document.documentElement.scrollWidth,top:scrollY}))
  assert.ok(first.open)
  if(screenshot)await p.screenshot({fullPage:true})
  await p.evaluate(()=>{
    window.taps=[]
    for(const kind of ["pointerdown","pointerup","mousedown","mouseup","click","input","change","focusout","focusin","scroll"]){
      document.addEventListener(kind,e=>{
        const r=document.getElementById('expand').getBoundingClientRect()
        window.taps.push({type:kind,at:performance.now(),target:e.target.id||e.target.tagName,
          down:e.clientY,scrollY,top:r.top,height:r.height,active:document.activeElement.id,anc:document.querySelector('[data-card=spoken]:not([hidden])').open})
      },true)
    }
  })
  const b=p.locator("#expand")
  if(touch)await b.tap()
  else await b.click()
  const end=await line.evaluate(async c=>{
     await new Promise(fin=>requestAnimationFrame(()=>requestAnimationFrame(fin)))
     const click=document.getElementById("expand")
     return {open:c.open,scrollY,events:window.taps,width:document.documentElement.scrollWidth,
       height:click.getBoundingClientRect().height}
  })
  record.rows.push({width,variant,screenshot,touch,first,...end})
  console.log(width,variant,screenshot,touch,end.open,end.events.filter(e=>e.type.startsWith('pointer')).map(e=>[e.target,e.down,e.scrollY]))
  if(width===320&&!touch&&screenshot)await p.screenshot({fullPage:true,path:path.join(out,"diagnose-"+variant+".png")})
  save()
 }finally{await ctx.close()}
}
;(async()=>{
 const b=await chromium.launch()
 record.engine=b.version()
 try{
   for(let width of [320,345,360,390,420])for(let variant of ['original','two','no-anchor'])for(let touch of [false,true])for(let screenshot of [false,true])await probe(b,width,variant,screenshot,touch)
   assert.equal(record.rows.length,60);assert.deepEqual(record.errors,[]);assert.deepEqual(record.network,[])
 }finally{save();await b.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
