const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path");
const {pathToFileURL}=require("node:url");
const engines=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const out=process.argv[2], log=[];
const save=()=>fs.writeFile(path.join(out,"viewed.json"),JSON.stringify(log,null,2));
async function review(engine,browser,name,width,height){
  const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height},offline:engine!=="webkit",serviceWorkers:"block"});
  const folder=path.join(out,name)
  const data=JSON.parse(await fs.readFile(path.join(folder,"captions.json"),"utf8"));
  const row={engine,version:browser.version(),name,width,height,network:[],localMedia:[],errors:[],jumps:[],tests:[]};
  log.push(row);
  try {
    ctx.setDefaultTimeout(7000)
    const page=await ctx.newPage();
    await ctx.route(/^https?:\/\//,route=>route.abort());
    page.on("pageerror",e=>row.errors.push(e.message));
    page.on("request",r=>{
      if(/^blob:null\/[0-9a-f-]{36}$/.test(r.url()))row.localMedia.push({url:r.url(),method:r.method(),resource:r.resourceType()})
      else if(!r.url().startsWith("file:"))row.network.push(r.url())
    });
    page.on("websocket",s=>row.network.push(s.url()));
    await page.goto(pathToFileURL(path.join(folder,"index.html")).href);
    await page.waitForFunction(n=>document.querySelectorAll("li button").length===n&&
      [...document.querySelectorAll("video,audio")].every(p=>p.readyState>=1),data.cues.length);
    await page.evaluate(()=>document.fonts.ready);
    const capture=async label=>page.screenshot({path:path.join(out,name+"-"+engine+"-"+width+"-"+label+".png"),fullPage:true});
    const read=()=>page.evaluate(()=>{
      const media=[...document.querySelectorAll("video,audio")],p=media.find(p=>!p.hidden);
      return {id:p.id,at:p.currentTime,playing:media.filter(x=>!x.paused).length,muted:p.muted,rate:p.playbackRate,
        current:[...document.querySelectorAll("li button")].findIndex(b=>b.getAttribute("aria-current")==="true"),
        text:document.getElementById("reading").textContent,warning:document.getElementById("alert").textContent,
        selected:document.querySelector('[aria-pressed="true"]')?.id,overflow:document.documentElement.scrollWidth-innerWidth}
    });
    row.before=await read();
    assert.equal(row.before.playing,0);
    assert.equal(await page.locator("h1").textContent(),data.title)
    assert.equal(await page.locator("img").count(),0)
    const list=page.locator("li button");
    for(const [index,cue] of data.cues.entries()){
      await list.nth(index).click()
      await page.waitForFunction(({t,index})=>{
        const p=document.querySelector("video");
        return !p.paused&&!p.seeking&&p.currentTime>=t+.03&&
          document.querySelectorAll("li button")[index].getAttribute("aria-current")==="true";
      },{t:cue.begin/1000,index})
      const mark=await read();row.jumps.push(mark)
      assert(mark.playing===1&&mark.current===index&&mark.text===cue.text&&mark.at<cue.end/1000&&!mark.warning&&!mark.muted&&mark.overflow<=0)
      if(index===(name==="episode"?1:0))await capture("play");
      if(name==="episode"&&index===5){
        await capture("quiet")
        await page.waitForFunction(()=>document.querySelectorAll("li button")[6].getAttribute("aria-current")==="true");
        row.next=await read()
        assert(row.next.text===data.cues[6].text&&row.next.playing===1);
      }
    }
    row.tracks=await page.evaluate(()=>[...document.getElementById("tv").textTracks].map(t=>({kind:t.kind,lang:t.language,count:t.cues?.length})));
    assert(row.tracks.some(t=>t.lang==="ko"));
    row.transcriptLanguage=await page.locator("ol").getAttribute("lang");
    assert.equal(row.transcriptLanguage,"ko")
    const offset=data.radio_offset_ms/1000
    const move=async(button,medium,at,playing)=>{
      await page.locator(button).click()
      await page.waitForFunction(([medium,at,playing])=>{
        const el=document.getElementById(medium)
        return !el.hidden&&!el.seeking&&el.paused!==playing&&(playing?el.currentTime>at+.04:Math.abs(el.currentTime-at)<.002);
      },[medium,at,playing])
      const t=await read();row.tests.push(t)
      assert(!t.warning&&t.id===medium&&t.playing===Number(playing)&&t.overflow<=0)
      return t
    }
    await page.locator("#tv").evaluate((p,at)=>{p.pause();p.currentTime=at},data.cues[0].begin/1000+.08)
    await page.waitForFunction(()=>!document.getElementById("tv").seeking);
    const p=await read()
    const q=await move("#sound","radio",p.at+offset,false);
    assert.equal(q.text,data.cues[0].text);
    const t=await move("#picture","tv",q.at-offset,false);
    assert.equal(t.text,data.cues[0].text);
    if (name==="episode") {
      await page.locator("li button").nth(3).focus()
      await page.keyboard.press("Enter");
      await page.waitForFunction(()=>document.querySelectorAll("li button")[3].getAttribute("aria-current")==="true")
      const a=await move("#sound","radio",data.cues[3].begin/1000,true)
      assert.equal(a.text,data.cues[3].text)
      await capture("radio")
      const b=await move("#picture","tv",a.at,true)
      assert.equal(b.text,data.cues[3].text)
      // Verify a genuine caption-free gap.
      await page.locator("#tv").evaluate((v,at)=>{v.pause();v.currentTime=at},(data.cues[0].end+data.cues[1].begin)/2000)
      await page.waitForFunction(()=>!document.getElementById("tv").seeking&&!document.getElementById("reading").textContent);
      assert.equal((await read()).current,-1)
    }
    assert.deepEqual(row.network,[]);assert.deepEqual(row.errors,[]);
  }finally{await save();await ctx.close()}
}
(async()=>{
  let bad=0;
  for(const name of ["chromium","webkit","firefox"]){
    const b=await engines[name].launch()
    try{
      for(const [program,w,h] of [["episode",1360,920],["episode",390,844],["episode",320,640],["late",390,844]]){
        try{await review(name,b,program,w,h)}catch(e){bad++;log.at(-1).failure=e.stack;console.error(e.stack);await save()}
      }
    }finally{await b.close()}
  }
  console.log("screens",log.map(t=>[t.name,t.engine,t.width,t.jumps.length,t.tests.length,t.tracks,t.errors]))
  assert.equal(bad,0)
})().catch(e=>{console.error(e.stack);process.exitCode=1})
