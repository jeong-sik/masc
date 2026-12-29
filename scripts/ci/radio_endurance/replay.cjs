// Verify the portable aircheck on a local file origin with networking disabled.
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const [show,out]=process.argv.slice(2);
const log=[];
const save=()=>fs.writeFile(path.join(out,"viewed.json"),JSON.stringify(log,null,2));
async function exercise(browser,width,height){
  const context=await browser.newContext({locale:"ko-KR",viewport:{width,height},offline:true,serviceWorkers:"block"});
  try {
    const page=await context.newPage();
    const row={width,height,external:[],errors:[],jumps:[]};
    log.push(row);
    page.on("pageerror",err=>row.errors.push(String(err)));
    page.on("request",req=>{if(!req.url().startsWith("file:"))row.external.push(req.url())});
    await page.goto(pathToFileURL(path.join(show,"index.html")).href);
    await page.waitForFunction(()=>document.querySelectorAll(".step").length===5&&
      [...document.images].every(n=>n.complete&&n.naturalWidth>0)&&document.querySelector("#tv").readyState>0&&
      document.querySelector("#radio").readyState>0,null,{timeout:12000});
    const measure=()=>page.evaluate(()=>{
      const p=document.querySelector("video:not([hidden]),audio:not([hidden])");
      return {kind:p.id,at:p.currentTime,paused:p.paused,muted:p.muted,width:p.videoWidth,height:p.videoHeight,
        active:document.querySelector(".step[aria-current=true] b").textContent,
        words:document.querySelector("#words").textContent,onlyOne:[...document.querySelectorAll("video,audio")].filter(p=>!p.paused).length,
        pageWidth:document.documentElement.scrollWidth,warning:document.querySelector("#alert").textContent};
    });
    const image=async name=>page.screenshot({path:path.join(out,width+"-"+name+".png"),fullPage:true});
    await page.evaluate(()=>document.fonts.ready);
    row.initial=await measure();
    assert(row.initial.pageWidth<=width&&row.initial.paused);
    await image("first");
    const cues=JSON.parse(await fs.readFile(path.join(show,"cues.json"),"utf8")).chapters;
    for(const [i,cue] of cues.entries()){
      await page.locator(".step").nth(i).click();
      await page.waitForFunction(t=>{
        const p=document.querySelector("#tv");
        return !p.paused&&!p.seeking&&p.currentTime>t+.25&&p.readyState>=2;
      },cue.from_s,{timeout:8000});
      const point=await measure();
      assert(point.width===1920&&point.height===1080);
      assert(point.at<cue.to_s && point.onlyOne===1 && !point.muted && point.pageWidth<=width);
      assert.equal(point.active,cue.title);
      assert.equal(point.words,cue.text);
      row.jumps.push(point);
      if(i===1){
        await image("rain");
        await page.click("#sound");
        await page.waitForFunction(t=>{const p=document.querySelector("#radio");
          return !p.paused&&!p.seeking&&p.currentTime>t+.25;},point.at,{timeout:8000});
        row.audio=await measure();
        assert(row.audio.kind==="radio"&&row.audio.onlyOne===1&&row.audio.at<cue.to_s);
        await image("radio");
        await page.click("#av");
        await page.waitForFunction(t=>{const p=document.querySelector("#tv");
          return !p.paused&&!p.seeking&&p.currentTime>t+.25;},row.audio.at,{timeout:8000});
        row.returned=await measure();
        assert(row.returned.kind==="tv"&&row.returned.onlyOne===1&&row.returned.at<cue.to_s);
        row.captions=await page.evaluate(()=>{
          const p=document.querySelector("#tv");
          const track=p.textTracks[0];
          track.mode="showing";
          return {n:track.cues.length,shown:track.activeCues[0]?.text};
        });
        assert.equal(row.captions.n,5);
        assert(row.captions.shown.includes(cue.text));
        await page.evaluate(()=>document.querySelector("#tv").textTracks[0].mode="hidden");
      }
    }
    await page.evaluate(()=>document.querySelector("#tv").pause());
    await page.click("#sound");
    row.paused=await measure();
    assert(row.paused.paused&&row.paused.onlyOne===0);
    await page.click("details summary");
    assert(await page.locator("#script li").last().isVisible());
    assert.deepEqual(row.errors,[]);
    assert.deepEqual(row.external,[]);
    assert.equal(row.paused.warning,"");
    for(const file of await page.locator("a").evaluateAll(a=>a.map(x=>x.getAttribute("href")).filter(x=>!x.startsWith("https:")))){
      assert((await fs.stat(path.join(show,file))).size>0);
    }
    console.log(width,row.jumps.map(j=>[j.kind,j.at]),row.audio.at,row.returned.at,row.captions.n);
  } finally {await save();await context.close()}
}
async function main(){
  const browser=await chromium.launch();
  try {
    for(const [w,h] of [[1360,960],[390,844]])await exercise(browser,w,h);
  } finally {await browser.close()}
}
main().catch(err=>{console.error(err);process.exitCode=1});
