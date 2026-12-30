"use strict"
const assert=require("node:assert/strict")
const {chromium}=require("playwright")
const fs=require("node:fs"),path=require("node:path"),{pathToFileURL}=require("node:url")
const out=process.argv[2]
const obs={requests:[],errors:[],cases:[]}
async function open(browser,width,archive){
 const context=await browser.newContext({offline:true,locale:'ko-KR',viewport:{width,height:width>800?950:830}})
 try{
   const page=await context.newPage()
   page.on('request',r=>{if(/^https?:/i.test(r.url()))obs.requests.push(r.url())})
   page.on("pageerror",e=>obs.errors.push(e.message))
   const file=archive?"after-archived.html":"after.html"
   await page.goto(pathToFileURL(path.join(out,file)).href)
   const tab=page.locator('[data-view=unlogged]')
   await tab.focus();await tab.press("Enter")
   const active=page.locator('[data-card=unlogged]:visible')
   assert.equal(await active.count(),2)
   await page.locator("#where").selectOption('main')
   await page.locator("#query").fill("저녁")
   assert.equal(await active.count(),1)
   const book=await active.evaluate(c=>({channel:c.dataset.ch,visible:c.open,summary:c.querySelector('summary small').textContent,
     body:c.querySelector('.card').textContent,width:document.documentElement.scrollWidth,client:innerWidth,
     hints:[...c.querySelectorAll('.label')].map(q=>q.textContent)}))
   assert.ok(book.visible&&book.width<=book.client+1&&book.channel==='main')
   const times=t=>[...t.matchAll(/([0-9]+\.[0-9]+)초/g)].map(v=>Number(v[1]))
   assert.deepEqual(times(book.summary),[157.34,124.025])
   assert.deepEqual(times(book.hints.join(' ')),[124.025,29.19,4])
   assert.ok(!book.body.includes('UNAIRED'))
   await page.screenshot({fullPage:true,path:path.join(out,"daily-"+(archive?"zip":"today")+"-"+width+".png")})
   await page.locator('#expand').click();assert.equal(await active.evaluate(c=>c.open),false)
   await page.locator("#clear").click();assert.equal(await active.count(),2)
   await page.locator("#where").selectOption("lounge")
   const other=await active.evaluate(c=>({channel:c.dataset.ch,summary:c.querySelector('summary small').textContent}))
   assert.equal(other.channel,"lounge")
   assert.deepEqual(times(other.summary),[262.01,262.01])
   await page.locator('[data-view=intervals]').click()
   assert.equal(await active.count(),0)
   assert.ok(await page.locator('[data-card=intervals][data-ch=main]:visible').count()>0)
   obs.cases.push({width,file,book,other})
   console.log(width,file,book.summary)
 }finally{await context.close()}
}
;(async()=>{
 let b=await chromium.launch()
 obs.version=b.version()
 try{
   for(let width of [1320,390,320])for(let zip of [false,true])await open(b,width,zip)
   const c=await b.newContext({locale:'ko-KR',viewport:{width:390,height:855},offline:true})
   try{
     const p=await c.newPage()
     await p.goto(pathToFileURL(path.join(out,"repeat.html")).href)
     await p.locator('[data-view=unlogged]').click()
     await p.locator('#where').selectOption('main')
     const stamps=await p.locator('[data-card=unlogged]:visible .label').allInnerTexts()
     const measured=stamps.map(s=>s.match(/\d\d:\d\d:\d\d\.\d{3}[-+]\d\d:\d\d/g)).filter(x=>x&&x.length===2)
       .map(([a,z])=>(Date.parse("2027-11-07T"+z)-Date.parse("2027-11-07T"+a))/1000)
     const source=JSON.parse(fs.readFileSync(path.join(out,"time.json"))).csv
     assert.deepEqual(measured,source.map(row=>row[2]))
     obs.repeated_hour={stamps,measured}
     await p.screenshot({path:path.join(out,"repeated.png"),fullPage:true})
   }finally{await c.close()}
   assert.equal(obs.cases.length,6);assert.deepEqual(obs.requests,[]);assert.deepEqual(obs.errors,[])
 }finally{
   fs.writeFileSync(path.join(out,'views.json'),JSON.stringify(obs,null,2))
   await b.close()
 }
})().catch(e=>{console.error(e);process.exitCode=1})
