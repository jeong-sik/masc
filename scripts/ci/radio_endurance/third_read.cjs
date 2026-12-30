"use strict"
const {chromium}=require("playwright")
const assert=require("node:assert/strict")
const fs=require("node:fs"),path=require("node:path")
const {pathToFileURL}=require("node:url")
const folder=process.argv[2], loc=name=>path.join(folder,name)
const meta=JSON.parse(fs.readFileSync(loc('clips.json')))
async function exercise(){
 const browser=await chromium.launch({headless:true})
 const report={browser:browser.version(),contexts:[],errors:[],requests:[]}
 try{
  for(const [width,height] of [[1220,904],[375,812],[320,715]]){
   const ctx=await browser.newContext({viewport:{width,height},locale:"ko-KR",offline:true})
   const page=await ctx.newPage()
   page.setDefaultTimeout(7500)
   page.on('request',r=>{if(!/^(file|data):/.test(r.url()))report.requests.push(r.url().slice(0,100))})
   page.on('pageerror',x=>report.errors.push(String(x).slice(0,180)))
   page.on('console',x=>{if(x.type()==="error")report.errors.push(x.text().slice(0,220))})
   await page.goto(pathToFileURL(loc('listen.html')).href)
   const rec={width,height,seek:[],play:[],revealed:0,selected:0,exclusive:0,read:0}
   report.contexts.push(rec)
   for(let j=0;j<meta.records.length;j++){
    assert.equal(await page.locator('article').count(),meta.records[j].length)
    assert.equal(await page.locator('#origin').isVisible(),false)
    assert.equal(await page.locator('nav button').nth(j).getAttribute('aria-current'),'page')
    assert.equal(await page.locator('article h3 span').allInnerTexts().then(s=>s.some(v=>v!=='')),false)
    await page.waitForFunction(()=>Array.from(document.querySelectorAll("audio")).every(z=>z.readyState>=1&&!z.error))
    if(j===0)await page.screenshot({path:loc('before-'+width+'.png'),fullPage:true})
    for(let i=0;i<meta.records[j].length;i++){
      const entry=meta.records[j][i], p=page.locator('article').nth(i),a=p.locator('audio')
      let v=await a.evaluate(async z=>{
        await z.play()
        while(!z.paused&&z.currentTime<.15)await new Promise(requestAnimationFrame)
        return {time:z.currentTime,seconds:z.duration,ready:z.readyState,paused:z.paused,solo:document.querySelectorAll('audio').length-Array.from(document.querySelectorAll('audio')).filter(t=>t.paused).length}
      },undefined,{timeout:7500})
      assert.ok(v.time>=.14&&v.ready>=2&&!v.paused&&Math.abs(v.seconds-entry.duration)<.2,JSON.stringify(v))
      assert.equal(v.solo,1)
      rec.play.push([entry.file,v.time,v.seconds])
      const slide=p.getByRole("slider")
      assert.ok(entry.peaks.length===96 && Math.max(...entry.peaks)===22)
      await slide.click({position:{x:Math.round((await slide.boundingBox()).width*.62),y:18}})
      await a.evaluate(z=>z.pause())
      await slide.press("ArrowLeft")
      const pos=await a.evaluate(z=>z.currentTime/z.duration)
      assert.ok(pos>.52&&pos<.8,[entry.file,pos].join(" "))
      await slide.press("Home")
      const start=await a.evaluate(z=>z.currentTime)
      assert.ok(start<.05,[entry.file,start].join(" "))
      await slide.press("End")
      const last=await a.evaluate(z=>z.currentTime)
      assert.ok(last>v.seconds-.05,[entry.file,last].join(" "))
      rec.seek.push([entry.file,pos,start,last])
      if(i)rec.exclusive++
      await p.locator('summary').click()
      assert.equal(await p.locator('details p').innerText(),entry.text)
      rec.read++
      assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth+1))
      await a.evaluate(async z=>{z.currentTime=0;await z.play()})
    }
    await page.locator('article').nth(j%meta.records[j].length).locator('button').click()
    assert.equal(await page.locator('article[data-chosen]').count(),1)
    rec.selected++
    await page.locator('#reveal').click()
    assert.equal(await page.locator('#origin').isVisible(),true)
    assert.equal(await page.locator('#origin p').count(),meta.records[j].length)
    assert.ok(await page.locator('article h3 span').allInnerTexts().then(s=>s.every(v=>v.length>0)))
    assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth+1))
    rec.revealed++
    if(j===0)await page.screenshot({path:loc('after-'+width+'.png'),fullPage:true})
    await page.locator('#next').click()
   }
   assert.equal(await page.locator('#origin').isVisible(),true)
   assert.equal(await page.locator('article[data-chosen]').count(),1)
   await page.locator('nav button').last().click()
   assert.equal(await page.locator('article[data-chosen]').count(),1)
   await page.locator('#reset').click()
   for(let j=0;j<meta.records.length;j++){
    await page.locator('nav button').nth(j).click()
    assert.equal(await page.locator('article[data-chosen]').count(),0)
    assert.equal(await page.locator('#origin').isVisible(),false)
   }
   await ctx.close()
  }
  assert.deepEqual(report.errors,[])
  assert.deepEqual(report.requests,[])
 }finally{
  fs.writeFileSync(loc('browser.json'),JSON.stringify(report,null,2))
  await browser.close()
 }
}
exercise().catch(e=>{console.error(e);process.exitCode=1})
