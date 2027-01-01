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
    const tab='button[data-view="dialogue"]';
    const query=page.locator('#query');
    const byPhrase=async (key, count)=>{
      await visit(key);
      await page.click(tab);
      await query.fill('차고지');
      assert.equal(await visible.count(),1);
      assert.equal(await visible.evaluate(el=>el.open),true);
      assert(!(await visible.innerText()).includes("비공개 자료"));
      await query.fill('반대편');
      assert.equal(await visible.count(),count);
      return await visible.count();
    };
    const prior=await byPhrase("parent-finished",0);
    const pending=await byPhrase("change-playing",0);
    const completed=await byPhrase("change-finished",1);
    const content=await visible.innerText();
    assert(content.includes('7.404초')&&content.includes('종료 7.404초 후'));
    assert(content.includes('차고지')&&content.includes('첫차')&&content.includes('반대편'));
    const sizes=await page.evaluate(()=>[window.innerWidth,document.documentElement.scrollWidth]);
    assert(sizes[0]>=sizes[1]);
    await visible.screenshot({path:dest+"/dialogue-"+width+".png"});
    await page.locator("#where").selectOption("lounge");
    assert.equal(await visible.count(),0);
    await page.locator("#where").selectOption("main");
    assert.equal(await visible.count(),1);
    await page.click('button[data-view="spoken"]');
    await query.fill('반대편');
    assert.equal(await visible.count(),1);
    assert.deepEqual(errors,[]);
    measured.push({width,sizes,prior,pending,completed,externalRequests:0,pageErrors:errors.length});
    console.log('Studio '+JSON.stringify(measured.at(-1)));
   } finally {await context.close()}
  }
 } finally {await browser.close()}
 fs.writeFileSync(dest+'/screens.json',JSON.stringify(measured,null,2))
})().catch(e=>{console.error(e);process.exitCode=1})
