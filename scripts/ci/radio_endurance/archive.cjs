const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const {pathToFileURL}=require("node:url");
const path=require("node:path"),fs=require("node:fs/promises"),assert=require("node:assert/strict");
const [folder,out]=process.argv.slice(2),checks=[];
async function device(browser,width,height){
  const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height},serviceWorkers:"block",offline:true});
  const report={width,height,minutes:[],errors:[],requests:[]};
  checks.push(report);
  try{
    const data=JSON.parse(await fs.readFile(path.join(folder,"receipt.json")));
    const p=await ctx.newPage();
    p.on("pageerror",e=>report.errors.push(e.message));
    p.on("request",r=>{if(!r.url().startsWith("file:"))report.requests.push(r.url())});
    p.on("console",m=>{if(m.type()==="error")console.log("browser",m.text().slice(0,260))});
    p.setDefaultTimeout(12000);
    await p.goto(pathToFileURL(path.join(folder,"index.html")).href);
    await p.evaluate(()=>document.fonts.ready);
    await p.waitForFunction(()=>document.querySelectorAll("#sweep button").length===30&&[...document.images].every(i=>i.naturalWidth));
    for(const href of await p.locator("a").evaluateAll(nodes=>nodes.map(e=>e.getAttribute("href")))){
      if(href.startsWith("#")){assert.equal(await p.locator(href).count(),1);continue}
      assert((await fs.stat(path.join(folder,href))).size>0);
    }
    await p.screenshot({path:path.join(out,width+"-overview.png"),fullPage:true});
    for(const [i,row] of data.files.entries()){
      await p.locator("#sweep button").nth(i).click();
      await p.waitForFunction(image=>{const s=document.querySelector("#screen");return s.getAttribute("src")===image&&s.complete&&s.naturalWidth===896},row.image);
      const x=await p.evaluate(()=>({
        minute:Number(document.querySelector("#sweep button[aria-pressed=true]").textContent),
        hz:Number(document.querySelector("#hz").textContent.split(" Hz")[0].replaceAll(",","")),
        edge:document.querySelector("#edge").textContent,caption:document.querySelector("#screen").alt,
        bars:document.querySelectorAll("#plot rect").length,
        scroll:document.documentElement.scrollWidth,
        image:document.querySelector("#jpeg").getAttribute("href"),
        disabled:[document.querySelector("#prev").disabled,document.querySelector("#next").disabled]
      }));
      assert(x.minute===row.minute&&x.scroll<=width&&x.hz===row.target&&x.bars===58&&x.image===row.image);
      assert.deepEqual(x.disabled,[i===0,i===29]);
      assert.equal(x.caption,row.caption);
      if(row.edge&&row.edge.offset_ms)assert(x.edge.includes(String(Math.abs(row.edge.offset_ms))));
      report.minutes.push(x);
    }
    await p.click("#prev");
    assert.equal(Number(await p.locator("#sweep button[aria-pressed=true]").textContent()),29);
    await p.click("#next");
    await p.locator("#sweep button").last().focus();
    await p.keyboard.press("Home");
    await p.keyboard.press("ArrowRight");
    assert.equal(Number(await p.locator("#sweep button[aria-pressed=true]").textContent()),2);
    await p.keyboard.press("End");
    assert.equal(Number(await p.locator("#sweep button[aria-pressed=true]").textContent()),30);
    await p.locator("#tour").screenshot({path:path.join(out,width+"-detail.png")});
    report.profiles=[];
    for(const mode of ["variable","aligned"]){
      await p.click("#"+mode);
      const values=await p.locator("#engines tr td:nth-child(2)").allTextContents();
      assert.deepEqual(values,mode==="aligned"?["720p24","720p24","720p24"]:["1080p30","540p12","720p24"]);
      report.profiles.push([mode,values]);
    }
    report.readers=[];
    for(const n of [1,8,32,64]){
      await p.locator('#concurrency [data-n="'+n+'"]').click();
      assert.equal(await p.locator("#http tr").count(),3);
      const values=await p.locator("#http tr td:nth-child(2)").allTextContents();
      assert.deepEqual(values,Array(3).fill((n*2)+"건"));
      assert(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
      report.readers.push([n,values]);
    }
    await p.locator("#reports").screenshot({path:path.join(out,width+"-measurements.png")});
    await p.click("#show");
    const cue=JSON.parse(await fs.readFile(path.join(folder,"programme","cues.json"))).chapters[1];
    await p.locator(".step").nth(1).click();
    await p.waitForFunction(t=>{const v=document.querySelector("#tv");return v&&!v.paused&&v.currentTime>t+.4&&v.readyState>=2},cue.from_s);
    report.movie=await p.evaluate(()=>{const v=document.querySelector("#tv");return {width:v.videoWidth,seconds:v.currentTime,caption:document.querySelector("#words").textContent}});
    assert.equal(report.movie.width,1920);
    assert.equal(report.movie.caption,cue.text);
    assert.deepEqual(report.requests,[]);
    assert.deepEqual(report.errors,[]);
    console.log("checked",width,"minutes",report.minutes.length,"movie",report.movie);
  }finally{
    await ctx.close();
    await fs.writeFile(path.join(out,"checks.json"),JSON.stringify(checks,null,2));
  }
}
async function run(){
  const browser=await chromium.launch();
  try{for(const [w,h] of [[1360,1000],[390,844],[320,640]])await device(browser,w,h)}
  finally{await browser.close()}
}
run().catch(e=>{console.error(e);process.exitCode=1});
