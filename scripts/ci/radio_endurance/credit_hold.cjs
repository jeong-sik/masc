// Keep a credited, already-started file during a lost poll. Only the
// HTTP offer and outages are staged, the actual player and MP3 run.
const {execFileSync}=require("node:child_process");
const fs=require("node:fs/promises"),path=require("node:path"),assert=require("node:assert/strict");
module.exports=async function hold(browser,origin,out){
  const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:414,height:960},serviceWorkers:"block"});
  const page=await ctx.newPage();
  const details={phases:[],states:[],errors:[],blocked:[]};
  const save=()=>fs.writeFile(path.join(out,"hold.json"),JSON.stringify(details,null,2));
  page.on("pageerror",e=>details.errors.push(e.message));
  page.setDefaultTimeout(16500);
  const filename=path.join(out,"station.mp3");
  execFileSync("ffmpeg",["-nostdin","-v","error","-f","lavfi","-i","sine=f=830:d=45:r=48000","-c:a","libmp3lame","-b:a","96k",filename]);
  const url="/interval/"+"a".repeat(64)+".mp3";
  const original=await (await page.request.get(origin+"/on-air?ch=main")).json();
  const start=Date.now();
  let phase="origin";
  async function capture(point){
    const view=await page.evaluate(()=>{
      const el=id=>document.getElementById(id),media=el("direct-audio");
      return {title:el("np-title").textContent,state:el("live-state").textContent,meta:document.querySelector(".np-meta").innerText,
        backup:!el("relay-source").hidden,position:media.currentTime,paused:media.paused,ready:media.readyState,
        error:media.error?.message,src:media.currentSrc.split("/").at(-1),tuned:window.RadioPlayer.isTuned()};
    });
    details.states.push({phase:point,...view});
    await save();
    await page.screenshot({path:path.join(out,"hold-"+point+".png")});
    return view;
  }
  try{
    await ctx.route("**/*",async route=>{
      const req=route.request(),target=new URL(req.url());
      if(target.origin!==origin||!["GET","HEAD"].includes(req.method())){details.blocked.push(target.origin);return route.abort()}
      if(target.pathname===url)return route.fulfill({path:filename,contentType:"audio/mpeg"});
      if(target.pathname==="/on-air"){
        details.phases.push(phase);
        if(phase==="interrupt"||phase==="denied")return route.fulfill({status:phase==="interrupt"?503:403,json:{}});
        const now=(Date.now()-start)/1000,begin=original.now;
        const seg={...original.playing,track:{source:"apple_music",apple_song:"111",title:"시험 항목",artist:"기술팀"},
          started_at:begin,ends_at:begin+120,duration:120,elapsed:now,remaining:120-now};
        if(phase==="origin")seg.station_fallback={title:"방송국 고지 음원",audio_url:url,seconds:45,manual_only:false,music_after:6};
        return route.fulfill({status:200,json:{...original,now:begin+now,playing:seg,continuity:phase!=="origin"}});
      }
      return route.continue();
    });
    await page.goto(origin+"/?ch=main");
    await page.click("#tune");
    await page.waitForFunction(()=>{
      const a=document.querySelector("#direct-audio");
      return !a.paused&&a.currentTime>.6;
    });
    const first=await capture("playing");
    assert(first.tuned&&!first.backup&&!first.paused);
    phase="relay";
    await page.waitForSelector("#relay-source:visible");
    const relayed=await capture("relayed");
    assert(relayed.backup&&!relayed.paused&&relayed.position>first.position);
    phase="interrupt";
    await page.waitForFunction(()=>document.querySelector("#live-state").textContent.includes("다시 연결"));
    const lost=await capture("interrupted");
    phase="denied";
    await page.waitForFunction(()=>!document.querySelector("#np-title").textContent);
    const denied=await capture("refused");
    assert(lost.position>relayed.position&&!lost.paused&&lost.title===relayed.title&&lost.title);
    assert(!denied.backup&&denied.paused&&!denied.title);
    assert.deepEqual(details.errors,[]);
    assert(lost.backup,"The file was still playing, but lost the relay credit");
  }catch(e){
    await capture("end");
    console.log(details);
    throw e;
  }finally{await save();await ctx.close()}
};
