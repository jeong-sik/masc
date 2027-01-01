const {chromium}=require(process.cwd()+'/node_modules/playwright');
const {pathToFileURL}=require('node:url'),assert=require('node:assert/strict'),fs=require('node:fs');
(async()=>{
 const browser=await chromium.launch({headless:true});
 const measured=[],dest=process.argv[2];
 try {
  for(const width of [1366,390]){
   const context=await browser.newContext({viewport:{width,height:width==390?844:930},locale:'ko-KR',deviceScaleFactor:1});
   try{
    const errors=[];
    await context.route(/^https?:\/\//,r=>{errors.push("external");return r.abort()});
    const page=await context.newPage();page.setDefaultTimeout(6000);
    page.on('pageerror',e=>errors.push(e.message));
    const visit=async key=>{await page.goto(pathToFileURL(dest+"/"+key+".html").href);await page.evaluate(()=>document.fonts.ready)};
    const visible=page.locator('details[data-card]:visible');
    const row=page.locator('details[data-card="programmes"][data-ch="main"]');
    const query=page.locator('#query');
    async function focus(){
      await query.fill("라이브 녹음");
      assert.equal(await visible.count(),1);
      assert.equal(await visible.evaluate(el=>el.open),true);
      assert.equal(await row.count(),1);
      await page.locator('#where').selectOption('lounge');
      assert.equal(await visible.count(),0);
      await page.click('#clear');
      await page.locator('#where').selectOption('main');
      assert.equal(await visible.count(),1);
    }
    await visit("before-saved");
    await focus();
    const oldText=await row.innerText();
    assert(!oldText.includes("18:00:07"));
    await visit("after-saved");
    await focus();
    const newText=await row.innerText();
    assert(newText.includes("18:00:07"));
    assert(newText.includes("시연 그룹")&&newText.includes("시험 연주자"));
    const sizes=await page.evaluate(()=>[window.innerWidth,document.documentElement.scrollWidth]);
    assert(sizes[0]>=sizes[1]);
    await row.screenshot({path:dest+"/choices-"+width+".png"});
    await page.click('button[data-view="playlist"]');
    assert.equal(await visible.count(),1);
    await query.fill('시험 연주자');
    assert.equal(await visible.count(),0);
    await query.fill('시연 그룹');
    assert.equal(await visible.count(),1);
    await page.click('button[data-view="programmes"]');
    assert.equal(await query.inputValue(),"");
    await query.fill('내일만의 첫 선곡');
    assert.equal(await visible.count(),0);
    await visit("after-tomorrow");
    await query.fill('내일만의 첫 선곡');
    assert.equal(await visible.count(),1);
    assert.equal(await visible.evaluate(el=>el.open),true);
    const preview=await visible.innerText();
    assert(!preview.includes("18:00:07"));
    await page.click('button[data-view="missing"]');
    await query.fill('내일만의 첫 선곡');
    assert.equal(await visible.count(),1);
    assert.deepEqual(errors,[]);
    measured.push({width,sizes,oldStart:oldText.includes("18:00:07"),newStart:newText.includes("18:00:07"),
      candidates:2,playlist:1,isolatedTomorrow:true,missingNoteVisible:true,externalRequests:0,pageErrors:errors.length});
    console.log('Studio '+JSON.stringify(measured.at(-1)));
   } finally {await context.close()}
  }
 } finally {await browser.close()}
 fs.writeFileSync(dest+'/screens.json',JSON.stringify(measured,null,2))
})().catch(e=>{console.error(e);process.exitCode=1})
