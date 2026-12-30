// Verify the portable aircheck on a local file origin with networking disabled.
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path");
const {pathToFileURL}=require("node:url");
const engines=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const [show,out]=process.argv.slice(2);
const log=[];
const save=()=>fs.writeFile(path.join(out,"viewed.json"),JSON.stringify(log,null,2));
async function exercise(browser,name,width,height){
  const context=await browser.newContext({locale:"ko-KR",viewport:{width,height},offline:name!=="webkit",serviceWorkers:"block"});
  try {
    const page=await context.newPage();
    // WebKit also blocks file: navigation in offline mode. Intercept all HTTP(S) requests.
    await context.route(/^https?:\/\//,route=>route.abort());
    const row={engine:name,version:browser.version(),width,height,localObjects:[],external:[],errors:[],jumps:[],routes:[]};
    log.push(row);
    page.on("pageerror",err=>row.errors.push(String(err)));
    page.on("request",req=>{
      const src=req.url()
      if(/^blob:null\/[a-f0-9-]{36}$/.test(src))row.localObjects.push({resource:req.resourceType(),method:req.method(),url:src})
      else if(!src.startsWith("file:"))row.external.push(src)
    })
    page.on("websocket",s=>row.external.push(s.url()))
    await page.addInitScript(()=>{window.playbackErrors=[];document.addEventListener("securitypolicyviolation",e=>window.playbackErrors.push(["csp",e.blockedURI]));document.addEventListener("error",event=>{
      if(event.target instanceof HTMLMediaElement)window.playbackErrors.push([event.target.id,event.target.error?.message])
    },true)});
    await page.goto(pathToFileURL(path.join(show,"index.html")).href);
    const info=JSON.parse(await fs.readFile(path.join(show,"cues.json"),"utf8")), cues=info.chapters;
    assert([5,12].includes(cues.length));
    const subtitles=info.club?info.episode.subtitles:cues.length+(info.episode?1:0)
    await page.waitForFunction(desired=>document.querySelectorAll(".step").length===desired&&
      [...document.images].every(n=>n.complete&&n.naturalWidth>0)&&document.querySelector("#tv").readyState>0&&
      [...document.querySelectorAll("video,audio")].every(p=>p.readyState>0),cues.length,{timeout:18000});
    const measure=()=>page.evaluate(()=>{
      const p=document.querySelector("video:not([hidden]),audio:not([hidden])");
      return {kind:p.id,at:p.currentTime,paused:p.paused,muted:p.muted,width:p.videoWidth,height:p.videoHeight,
        active:document.querySelector(".step[aria-current=true] b").textContent,
        words:document.querySelector("#words").textContent,onlyOne:[...document.querySelectorAll("video,audio")].filter(p=>!p.paused).length,
        pageWidth:document.documentElement.scrollWidth,warning:document.querySelector("#alert").textContent};
    });
    const image=async name=>page.screenshot({path:path.join(out,row.engine+"-"+width+"-"+name+".png"),fullPage:true});
    await page.evaluate(()=>document.fonts.ready);
    row.initial=await measure();
    assert(row.initial.pageWidth<=width&&row.initial.paused);
    await image("first");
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
      if(info.episode){
        const shots=await page.evaluate(async()=>{
          const pair=["desk-shot","phone-shot"].map(x=>document.getElementById(x))
          await Promise.all(pair.map(img=>img.decode()))
          return pair.map(img=>[img.getAttribute("src"),img.naturalWidth,img.naturalHeight])
        })
        assert.equal(shots[0][0],cue.image)
        assert.equal(shots[1][0],cue.listener)
        assert(shots.every(a=>a[1]>0&&a[2]>0))
        point.shots=shots
      }
      if(info.research){
        point.source=await page.evaluate(()=>({
          number:Number(document.querySelector("#story").dataset.turn),
          note:document.querySelector("#fact").textContent,
          speaker:document.querySelector("#person").textContent,
          role:document.querySelector("#person").dataset.role,
          url:document.querySelector("#story a").getAttribute("href")
        }));
        assert.equal(point.source.number,i+1);
        assert.equal(point.source.speaker,cue.speaker);
        assert.equal(point.source.role,i%2?"손님":"진행");
        assert(point.source.note.length>24 && point.source.url===info.research.facts[0].url);
      }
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
        assert.equal(row.captions.n,subtitles);
        if(info.club){
          assert(cue.phrases.some(p=>row.captions.shown===p.speaker+" · "+p.text))
        }else assert(row.captions.shown.includes(cue.text));
        await page.evaluate(()=>document.querySelector("#tv").textTracks[0].mode="hidden");
      }
    }
    if(cues.length===12||info.club){
      const which=info.club?2:4
      const start=cues[which].from_s;
      await page.locator(".step").nth(which).click()
      await page.waitForFunction(t=>{const p=document.querySelector("#tv");return !p.paused&&!p.seeking&&p.currentTime>t+.2;},start);
      const previous=await measure();
      let cursor=previous.at
      for(const [key,media] of [["show-srt","srt"],["show-rtmp","rtmp"],["sound","radio"],["av","tv"]]){
        await page.click("#"+key)
        await page.waitForFunction(([id,t])=>{
          const p=document.getElementById(id)
          return !p.hidden&&!p.paused&&!p.seeking&&p.currentTime>t+.18&&p.readyState>=2
        },[media,cursor],{timeout:10000})
        const m=await measure()
        assert(m.kind===media && m.onlyOne===1 && m.at<cursor+2 && m.pageWidth<=width)
        if(media!=="radio")assert(m.width===1920 && m.height===1080)
        row.routes.push(m)
        cursor=m.at
        if(media==="srt"||media==="rtmp")await image(media)
      }
      for(const [button,tag] of [["show-srt","srt"],["show-rtmp","rtmp"]]){
        const before=await page.evaluate(()=>{const v=document.querySelector("video:not([hidden])");v.pause();return v.currentTime})
        await page.click("#"+button)
        await page.waitForFunction(([id,at])=>{const p=document.getElementById(id);return Math.abs(p.currentTime-at)<.1 && !p.seeking && p.paused},[tag,before])
        const m=await measure()
        assert(m.onlyOne===0 && m.paused && m.kind===tag)
        const captions=await page.evaluate(name=>[...document.getElementById(name).textTracks].map(t=>t.cues?.length),tag)
        assert(captions.includes(subtitles))
        row.routes.push(m)
      }
    }
    if(info.club){
      await page.click("#av")
      await page.click("#last-line")
      await page.waitForFunction(t=>{
        const p=document.getElementById("tv")
        return !p.paused&&!p.seeking&&p.currentTime>t+.25&&document.querySelector("#story").dataset.turn==="5"
      },cues[4].from_s,{timeout:8000})
      row.closing=await measure()
      assert.equal(row.closing.words,cues[4].text)
      assert(row.closing.at<cues[4].to_s&&row.closing.onlyOne===1&&row.closing.pageWidth<=width)
      await page.evaluate(()=>document.getElementById("tv").pause())
      await image("closing")
      row.cues=await page.evaluate(async()=>{
        const video=document.getElementById("tv"),track=video.textTracks[0]
        track.mode="showing"
        const items=[]
        for(const c of track.cues){
          const target=(c.startTime+c.endTime)/2
          await new Promise((ok,fail)=>{
             const deadline=setTimeout(()=>fail(Error("seek timeout")),5000)
             video.addEventListener("seeked",()=>{clearTimeout(deadline);ok()},{once:true})
             video.currentTime=target
          })
          await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))
          items.push([track.activeCues[0]?.text,document.querySelector("#words .current")?.textContent,
                    document.querySelector("#person").textContent,video.paused,video.currentTime])
        }
        return items
      })
      assert.equal(row.cues.length,subtitles)
      const expected=cues.flatMap(q=>q.phrases)
      for(const [i,[reading,now,speaker,paused,t]] of row.cues.entries()){
        let q=expected[i]
        assert(reading===q.speaker+" · "+q.text&&now===q.text&&speaker===q.speaker&&paused&&q.begin<=t&&t<=q.end)
      }
    }else if(info.episode){
      await page.click("#av")
      await page.click("#listen-pause")
      await page.waitForFunction(t=>{
        const p=document.getElementById("tv")
        return !p.paused&&!p.seeking&&p.currentTime>t+.25&&document.getElementById("person").textContent==="쉼"
      },info.episode.pause[0],{timeout:8000})
      row.quiet=await measure()
      assert.equal(row.quiet.onlyOne,1)
      assert(row.quiet.at<info.episode.pause[1]&&row.quiet.pageWidth<=width)
      await image("quiet")
      await page.waitForFunction(t=>{
        const p=document.getElementById("tv")
        return !p.paused&&p.currentTime>t+.2&&document.getElementById("person").textContent!=="쉼"
      },info.episode.pause[1],{timeout:8000})
      row.resumed=await measure()
      assert.equal(row.resumed.words,cues[5].text)
    }
    await page.evaluate(()=>document.querySelector("#tv").pause());
    await page.click("#sound");
    row.paused=await measure();
    assert(row.paused.paused&&row.paused.onlyOne===0);
    await page.click("details summary");
    assert(await page.locator("#script li").last().isVisible());
    assert.deepEqual(row.errors,[]);
    assert.deepEqual(row.external,[]);
    row.playbackErrors=await page.evaluate(()=>window.playbackErrors)
    assert.deepEqual(row.playbackErrors,[])
    assert.equal(row.paused.warning,"");
    for(const file of await page.locator("a").evaluateAll(a=>a.map(x=>x.getAttribute("href")).filter(x=>!x.startsWith("https:")))){
      assert((await fs.stat(path.join(show,file))).size>0);
    }
    console.log(width,row.jumps.map(j=>[j.kind,j.at]),row.audio.at,row.returned.at,row.captions.n);
  } catch(e){
    const entry=log.at(-1)
    const view=context.pages().at(0)
    if(view){
      entry.diagnostic=await view.evaluate(()=>[...document.querySelectorAll("video,audio")].map(p=>[p.id,p.hidden,p.readyState,p.paused,p.currentTime,p.src,p.error?.message])).catch(()=>null)
      await view.screenshot({path:path.join(out,"failed-"+name+"-"+width+".png"),fullPage:true}).catch(()=>null)
    }
    entry.failure=String(e)
    throw e
  } finally {await save();await context.close()}
}
async function main(){
  const play=JSON.parse(await fs.readFile(path.join(show,"cues.json"),"utf8"))
  const feature=play.club||play.chapters.length===12
  for(const name of feature?["chromium","firefox","webkit"]:["chromium"]){
    const browser=await engines[name].launch();
    try{
      for(const [w,h] of feature?[[1360,960],[390,844],[320,640]]:[[1360,960],[390,844]])await exercise(browser,name,w,h)
    }finally{await browser.close()}
  }
}
main().catch(err=>{console.error(err);process.exitCode=1});
