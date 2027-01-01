const {chromium}=require(process.cwd()+'/node_modules/playwright');
const {pathToFileURL}=require('node:url'),assert=require('node:assert/strict'),fs=require('node:fs');
(async()=>{
 const browser=await chromium.launch({headless:true});
 const metrics=[],out=process.argv[2];
 try {
  for(const width of [390,1366]){
   const context=await browser.newContext({viewport:{width,height:width===390?844:930},locale:'ko-KR',deviceScaleFactor:1});
   try {
    const errors=[];
    await context.route(/^https?:\/\//,r=>{errors.push('external');return r.abort()});
    const page=await context.newPage();page.setDefaultTimeout(6000);
    page.on('pageerror',e=>errors.push(e.message));
    const seen=page.locator('details[data-card]:visible');
    const q=page.locator('#query');
    async function choose(step,count){
     await page.goto(pathToFileURL(out+'/'+step+'.html').href);
     await page.evaluate(()=>document.fonts.ready);
     await page.click('button[data-view="programmes"]');
     await q.fill("오후 두 번째 후보");
     assert.equal(await seen.count(),1);
     await q.fill('GBABC0700020');
     const n=await seen.count();
     assert.equal(n,count);
     return n;
    }
    const parent=await choose('parent-other',0);
    const other=await choose('change-other',1);
    assert(await seen.evaluate(e=>e.open));
    assert((await seen.innerText()).includes('18:10:01'));
    const delta=await page.evaluate(()=>Math.max(document.documentElement.scrollWidth-window.innerWidth,0));
    assert.equal(delta,0);
    await seen.screenshot({path:out+'/catalogue-'+width+'.png'});
    await page.locator('#where').selectOption('lounge');
    assert.equal(await seen.count(),0);
    await page.locator('#where').selectOption('main');
    assert.equal(await seen.count(),1);
    const both=await choose('change-both',1);
    assert((await seen.innerText()).includes('18:13:25'));
    const corrected=await choose('change-corrected',0);
    const afterClose=[];
    for(const key of ['closed','revised','restored']){
     await visitClose(key);
     await q.fill("GBABC0700020");
     const n=await seen.count();
     assert.equal(n,key==='revised'?0:1);
     if(n) assert((await seen.innerText()).includes("SoundCloud"));
     afterClose.push(n);
    }
    async function visitClose(key){
     await page.goto(pathToFileURL(out+'/change-'+key+'.html').href);
     await page.click('button[data-view="programmes"]');
    }
    assert.equal(errors.length,0);
    metrics.push({width,parent,other,both,corrected,afterClose,overflow:delta,errors});
   } finally {await context.close()}
  }
 } finally {await browser.close()}
 fs.writeFileSync(out+'/screens.json',JSON.stringify(metrics,null,2));
 process.stdout.write(JSON.stringify(metrics));
})().catch(e=>{console.error(e);process.exitCode=1});
