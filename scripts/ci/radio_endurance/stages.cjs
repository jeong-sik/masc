"use strict"
const assert=require("node:assert/strict")
const {chromium}=require("playwright")
const fs=require("node:fs"),path=require("node:path"),{pathToFileURL}=require("node:url")
const out=process.argv[2]
const obs={requests:[],errors:[],cases:[]}
const save=()=>fs.writeFileSync(path.join(out,'views.json'),JSON.stringify(obs,null,2))
async function open(browser,width,archive,scenario,touch){
 const context=await browser.newContext({offline:true,hasTouch:touch,locale:'ko-KR',viewport:{width,height:width>800?950:830}})
 try{
   const page=await context.newPage()
   page.on('request',r=>{if(/^https?:/i.test(r.url()))obs.requests.push(r.url())})
   page.on("pageerror",e=>obs.errors.push(e.message))
   page.setDefaultTimeout(6500)
   const code=[width,archive?'archived':'today',scenario,touch?'tap':'click'].join("-")
   const file=archive?"after-archived.html":"after.html"
   await page.goto(pathToFileURL(path.join(out,file)).href)
   const tab=page.locator('[data-view=spoken]')
   await tab.focus();await tab.press("Enter")
   const active=page.locator('[data-card=spoken]:visible')
   assert.equal(await active.count(),2)
   await page.locator("#where").selectOption('main')
   await page.locator("#query").fill("환승")
   assert.equal(await active.count(),1)
   const book=await active.evaluate(c=>({channel:c.dataset.ch,visible:c.open,summary:c.querySelector('summary small').textContent,
     body:c.querySelector('.card').textContent,width:document.documentElement.scrollWidth,client:innerWidth,
     hints:[...c.querySelectorAll('.label')].map(q=>q.textContent)}))
   assert.ok(book.visible&&book.width<=book.client+1&&book.channel==='main')
   const parsed=[...book.body.matchAll(/([0-9]+(?:\.[0-9]+)?)초/g)].map(q=>Number(q[1]))
   const sample=JSON.parse(fs.readFileSync(path.join(out,"after.json"))).measured_seconds
   assert.deepEqual(parsed,sample)
   assert.ok(!book.body.includes("EARLY-VERSION")&&!book.body.includes("webhook:"))
   assert.ok(!book.hints.some(h=>h.includes('1판')))
   if(scenario==="capture")await page.screenshot({fullPage:true,...touch?{}:{path:path.join(out,"daily-"+(archive?"zip":"today")+"-"+width+".png")}})
   if(scenario==="resize"){
      await page.setViewportSize({width,height:490})
      await page.evaluate(()=>document.getElementById("query").scrollIntoView({block:"nearest"}))
      await page.setViewportSize({width,height:width>800?950:830})
   }
   await page.evaluate(()=>{
     window.taps=[]
     for(let type of ["pointerdown","pointerup","click","toggle","focusin","focusout","input","change"]){
        window.addEventListener(type,e=>window.taps.push({type,target:e.target.id||e.target.tagName,scrollY,open:Array.from(document.querySelectorAll('[data-card=spoken]:not([hidden])')).map(el=>el.open)}),true)
     }
   })
   const control=page.locator("#expand")
   if(touch)await control.tap();else await control.click()
   const folded=await page.waitForFunction(()=>[...document.querySelectorAll('[data-card=spoken]')].filter(x=>!x.hidden).every(x=>!x.open),null,{timeout:1600}).then(()=>true,()=>false)
   const events=await page.evaluate(()=>window.taps)
   fs.writeFileSync(path.join(out,"touch-"+code+".json"),JSON.stringify(events,null,2))
   if(!folded)await page.screenshot({path:path.join(out,"unfolded-"+code+".png")})
   assert.ok(folded,JSON.stringify(events))
   const pointer=events.filter(e=>e.type==="pointerdown"||e.type==="pointerup"||e.type==="click")
   assert.deepEqual(pointer.map(e=>e.target),["expand","expand","expand"])
   assert.equal(await active.evaluate(c=>c.open),false)
   await control.focus()
   await control.press('Enter')
   assert.equal(await active.evaluate(c=>c.open),true)
   await control.press('Space')
   assert.equal(await active.evaluate(c=>c.open),false)
   await page.locator("#clear").click();assert.equal(await active.count(),2)
   await page.locator("#where").selectOption("lounge")
   assert.equal(await active.count(),0)
   await page.locator('[data-view=reviews]').click()
   await page.locator('#query').fill("적용 시점")
   assert.equal(await page.locator('[data-card=reviews]:visible').count(),1)
   assert.equal(await active.count(),0)
   obs.cases.push({width,file,scenario,touch,book,parsed,pointer})
   console.log(code,file,book.summary)
 }finally{await context.close()}
}
;(async()=>{
 let b=await chromium.launch()
 obs.version=b.version()
 try{
   for(let width of [1320,420,390,360,345,320])for(let zip of [false,true])for(let kind of ["ordinary","capture","resize"])for(let touch of [false,true]){
     try{await open(b,width,zip,kind,touch)}
     catch(err){obs.errors.push({width,zip,kind,touch,error:String(err.message??err).slice(0,300)});save()}
   }
   assert.equal(obs.cases.length,72);assert.deepEqual(obs.requests,[]);assert.deepEqual(obs.errors,[])
 }finally{
   fs.writeFileSync(path.join(out,'views.json'),JSON.stringify(obs,null,2))
   await b.close()
 }
})().catch(e=>{console.error(e);process.exitCode=1})
