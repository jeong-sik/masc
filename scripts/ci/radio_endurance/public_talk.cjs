const {chromium}=require("node:module").createRequire(process.cwd()+"/package.json")("playwright");
const fs=require("node:fs"),crypto=require("node:crypto"),{execFileSync}=require("node:child_process"),path=require("node:path"),assert=require("node:assert/strict");
const out=process.argv[2],base="https://station.test",site=path.resolve("../addons/radio/site"),cases=[],assets={};
const channel={id:"main",name:"FM 24",schedule_mode:"daily"}, programme="d".repeat(64);
const ids=["a","b","c"].map(s=>s.repeat(64)), fragment="#talk/"+[programme,...ids].join("/"),url=base+"/?ch=main"+fragment;
const stamp=1798820893.329;
const music=(key,at)=>({id:key.repeat(64),kind:"track",started_at:at,title:"Music marker",duration:40,track:null});
const voices=ids.map((id,i)=>({kind:"voice",id,started_at:stamp+i*1.5,duration:1.5,starts_exchange:i===0,is_panel:i===1,
 speaker:i===1?"초대 손님":"진행자",text:["오늘 마지막 한 자리를 비워 뒀어요.","그 옆에 접는 의자 하나 더 놓으면 안 될까요?","그럼 오늘은 두 분 다 들어오세요."][i],
 audio_url:"/replays/voice/"+id+".mp3"}));
const signal=execFileSync("ffmpeg",["-nostdin","-v","error","-f","lavfi","-i","sine=f=700:r=48000:d=1.5","-af","volume=0.02","-c:a","libmp3lame","-b:a","96k","-f","mp3","pipe:1"]);
const file=path.join(out,"..","test-pattern.webm"),mediaPath="/media/"+"e".repeat(64);
execFileSync("ffmpeg",["-nostdin","-v","error","-f","lavfi","-i","testsrc2=size=320x180:rate=12:duration=60","-f","lavfi","-i","sine=f=300:r=48000:d=60","-af","volume=0.01","-c:v","libvpx","-deadline","realtime","-cpu-used","6","-threads","1","-g","12","-b:v","190k","-c:a","libopus","-b:a","32k","-y",file]);
const videoBytes=fs.readFileSync(file);
const files={".js":"text/javascript",".css":"text/css",".svg":"image/svg+xml",".html":"text/html",".mjs":"text/javascript"};
(async()=>{
 const browser=await chromium.launch();
 try{
   for(const width of [320,390,768,1366]){
     const language=width===768?"en":"ko",height=width===320?640:850,live=width===390||width===1366;
     const ctx=await browser.newContext({viewport:{width,height},locale:language==="ko"?"ko-KR":"en-US",reducedMotion:"reduce",serviceWorkers:"block"});
     await ctx.grantPermissions(["clipboard-read","clipboard-write"],{origin:base});
     const page=await ctx.newPage(), q={width,height,live,language,requests:[],errors:[],otherHosts:[],stages:[]};
     page.setDefaultTimeout(9000);cases.push(q);
     let mode="all",epoch=0;
     const call=(o)=>o.toString().replace(/[a-f0-9]{64}/g,v=>v.slice(0,1));
     page.on("pageerror",e=>q.errors.push(e.message));
     page.on("console",m=>{if(m.type()==="error"&&/Uncaught/.test(m.text()))q.errors.push(m.text())});
     await page.addInitScript(()=>{
       window.events=[];
       for(const name of ["playing","pause","ended","error"]){
         document.addEventListener(name,ev=>{
           if(ev.target.id!=="replay-audio")return;
           const a=ev.target;
           window.events.push({name,id:a.currentSrc.split("/").at(-1).charAt(0),clock:Math.round(performance.now()),at:+a.currentTime.toFixed(3),tuned:window.RadioPlayer?.isTuned()});
         },true);
       }
     });
     await page.route("**/*",async route=>{
       const request=route.request(),u=new URL(request.url()),p=u.pathname;
       const json=obj=>route.fulfill({json:obj,headers:{"Cache-Control":"no-store"}});
       if(u.origin!==base){q.otherHosts.push(u.origin);return route.abort()}
       const name=p==="/"?"index.html":p.slice(1);
       if(/^[a-z0-9_]+\.[a-z0-9]+$/.test(name)&&files[path.extname(name)]&&fs.existsSync(path.join(site,name))){
         const body=fs.readFileSync(path.join(site,name));
         assets[name]=crypto.createHash("sha256").update(body).digest("hex");
         return route.fulfill({body,contentType:files[path.extname(name)]+"; charset=utf-8"});
       }
       if(p==="/station")return json({channels:[channel],station:{name:"MASC FM · Studio",timezone:"Asia/Seoul",language},capabilities:{stage:true},selected_channel:"main",schedule:[]});
       if(p===mediaPath){
         const range=request.headers().range?.match(/^bytes=(\d+)-(\d*)$/),headers={"accept-ranges":"bytes","cache-control":"no-store"};
         if(!range)return route.fulfill({status:200,body:videoBytes,contentType:"video/webm",headers});
         const start=Number(range[1]),end=range[2]?Number(range[2]):videoBytes.length-1;
         return route.fulfill({status:206,body:videoBytes.subarray(start,end+1),contentType:"video/webm",headers:{...headers,"content-range":"bytes "+start+"-"+end+"/"+videoBytes.length}});
       }
       if(p==="/on-air"&&mode==="stage"){
         if(!epoch) epoch=Date.now()-1500;
         const now=Date.now(),elapsed=(now-epoch)/1000;
         return json({channel,state:"live",playing:null,up_next:[],now:now/1000,stage:{id:"stage-screen",visual_kind:"video",visual_url:mediaPath,mode:"film",title:"영상 시험 · STUDIO",started_at:epoch/1000,ends_at:epoch/1000+60,duration:60,elapsed,remaining:60-elapsed}});
       }
       if(p==="/on-air")return json({channel,state:"waiting",playing:null,up_next:[],now:Date.now()/1000});
       if(p==="/playlist"||p==="/scripts")return json({channel:"main",items:[],next_before:null});
       if(p==="/events")return route.fulfill({status:204});
       if(p==="/replays")return json({channel:"main",programmes:[{id:programme,title:"우리 동네 상영관",seconds:4.5,started_at:stamp}]});
       if(p.startsWith("/replays/")){
         q.requests.push([mode,call(p+u.search),request.headers().range||""]);
         if(p==="/replays/"+programme){
           if(u.search!=="?ch=main")return route.fulfill({status:400});
           if(mode==="expired")return route.fulfill({status:404});
           const rows=mode==="missing"?[voices[0],voices[2]]:voices;
           return json({channel:"main",items:[music("f",stamp-40),...rows,music("e",stamp+4.5)]});
         }
         if(voices.some(v=>v.audio_url===p)){
           if(mode==="withdrawn"&&p===voices[1].audio_url)return route.fulfill({status:404});
           const from=Number((request.headers().range||"").match(/^bytes=(\d+)-/)?.[1]||0);
           const body=signal.subarray(from);
           return route.fulfill({status:206,body,contentType:"audio/mpeg",headers:{"accept-ranges":"bytes","content-range":"bytes "+from+"-"+(signal.length-1)+"/"+signal.length,"cache-control":"no-store","cross-origin-resource-policy":"same-origin"}});
         }
       }
       return route.fulfill({status:404});
     });
     const timeline=async()=>page.evaluate(()=>window.events);
     const tuned=async()=>page.evaluate(()=>window.RadioPlayer.isTuned());
     const screen=async (sel,stage)=>{
       const record=await page.locator(sel).evaluate(el=>{
         const box=el.getBoundingClientRect();
         const btn=el.querySelector("button:not([hidden]):not(:disabled)");
         const rect=btn.getBoundingClientRect();
         return {top:Math.round(box.top),minHeight:Math.round(rect.height),buttonVisible:rect.top>=0&&rect.bottom<=innerHeight,
           reachable:btn.contains(document.elementFromPoint(rect.left+rect.width/2,rect.top+rect.height/2)),
           pageOverflow:Math.max(document.documentElement.scrollWidth-innerWidth,0),innerOverflow:Math.max(el.scrollWidth-el.clientWidth,0)};
       });
       q.stages.push({stage,...record});
       await page.locator(sel).screenshot({path:path.join(out,stage+"-"+width+".png")});
     };
     try{
       await page.goto(url.replace("main#","main&receipt=never-copy#"),{waitUntil:"domcontentloaded"});
       await page.waitForFunction(l=>document.documentElement.lang===l&&document.title.includes("MASC")&&!!window.RadioReplay?.session,language);
       await page.waitForSelector("#replay-listen",{state:"visible"});
       assert.equal(await tuned(),false);
       assert.deepEqual(q.requests,[]);assert.deepEqual(await timeline(),[]);
       await screen("#replay-invite","offer");
       const first=q.stages[0];
       assert.equal(first.reachable&&first.buttonVisible,true);
       await page.keyboard.press("Tab");
       assert.equal(await page.evaluate(()=>document.activeElement.id),"replay-listen");
       await page.evaluate(()=>window.scrollTo(0,0));
       await page.screenshot({path:path.join(out,"first-view-"+width+".png")});
       if(live){await page.click("#tune");await page.waitForFunction(()=>window.RadioPlayer.isTuned())}
       await page.focus("#replay-listen");await page.keyboard.press("Enter");
       await page.waitForFunction(()=>events.some(e=>e.name==="playing"));
       await page.keyboard.press("Space");
       await page.waitForFunction(()=>document.querySelector("#replay-audio").paused&&window.RadioReplay.session.active);
       assert.equal(await tuned(),false);
       assert.equal(await page.locator("#replay-lines li").count(),3);
       assert.equal(await page.locator("#replay-lines [aria-current]").count(),1);
       assert.equal(await page.locator("#replay-lines").textContent().then(s=>s.includes("Music marker")),false);
       await screen("#replay","deck");
       await page.click("#replay-share");
       await page.waitForFunction(()=>document.querySelector("#replay-status").textContent.length>0);
       const copied=await page.evaluate(()=>navigator.clipboard.readText());
       assert.equal(copied,url);q.cleanCopy=true;
       await page.click("#replay-pause");
       await page.waitForFunction(()=>events.filter(e=>e.name==="ended").length>=3&&!window.RadioReplay.session.active);
       q.history=await timeline();
       assert.equal(await tuned(),live);
       assert.deepEqual(q.history.filter(e=>e.name==="ended").map(e=>e.id),["a","b","c"]);
       assert.equal(q.history.filter(e=>e.name==="playing").every(e=>!e.tuned),true);
       assert.equal(await page.locator("#replay-lines li").count(),0);
       q.returned=true;
       for(const status of ["missing","expired"]){
         mode=status;await page.click("#replay-listen");
         await page.waitForFunction(()=>document.querySelector("#replay-result").textContent.length>0);
         assert.equal(await tuned(),live);assert.equal(q.requests.filter(r=>r[0]===status&&r[1].includes("voice/")).length,0);
       }
       mode="withdrawn";await page.evaluate(()=>{events.length=0});
       await page.click("#replay-listen");
       await page.waitForFunction(()=>events.some(e=>e.name==="error")&&!window.RadioReplay.session.active);
       q.refused=await timeline();
       assert.deepEqual(q.refused.filter(e=>e.name==="playing").map(e=>e.id),["a"]);
       assert.ok(q.requests.some(r=>r[0]==="withdrawn"&&r[1].includes("voice/b.")));
       assert.ok(!q.requests.some(r=>r[0]==="withdrawn"&&r[1].includes("voice/c.")));
       assert.equal(await page.locator("#replay-lines li").count(),0);
       assert.equal(await tuned(),live);
       await screen("#replay-invite","withdrawn");
       await page.click("#replay-dismiss");
       assert.equal(new URL(page.url()).hash,"");
       assert.equal(await page.isVisible("#replay-invite"),false);
       mode="listed";
       await page.locator("#replay-card summary").click();
       await page.locator("#replay-list .replay-rows button").first().click();
       await page.waitForFunction(()=>window.RadioReplay.session.active&&document.querySelector("#replay-audio").currentTime>0);
       assert.equal(await page.locator("#replay-lines li").count(),5);
       assert.equal(await page.evaluate(()=>document.activeElement.id),"replay-pause");
       assert.equal(await page.locator("#replay-share").isVisible(),true);
       await page.click("#replay-share");
       await page.waitForFunction(()=>document.querySelector("#replay-status").textContent.length>0);
       assert.equal(await page.evaluate(()=>navigator.clipboard.readText()),url);
       await page.click("#replay-close");
       assert.equal(await tuned(),live);q.full=true;
       mode="stage";
       q.stage=[];
       await page.goto(url,{waitUntil:"domcontentloaded"});
       await page.waitForFunction(()=>document.title.includes("MASC")&&!!window.RadioReplay?.session&&document.querySelector("#replay-listen").offsetHeight>0);
       if(!(await tuned()))await page.click("#tune");
       const movie=async()=>page.evaluate(()=>{
         const v=document.querySelector("#vault-video");
         return {ready:v.readyState,paused:v.paused,muted:v.muted,time:+v.currentTime.toFixed(3),at:Date.now(),frames:v.getVideoPlaybackQuality().totalVideoFrames,
           seen:!v.hidden,stageLink:!document.querySelector("#stage-jump").hidden,live:window.RadioPlayer.isTuned()};
       });
       await page.waitForFunction(()=>{const v=document.querySelector("#vault-video");return !v.paused&&v.readyState>=2&&v.currentTime>.12&&!document.querySelector("#stage-jump").hidden});
       await page.click("#stage-jump");
       await page.waitForFunction(()=>location.hash==="#broadcast-stage");
       await page.evaluate(()=>new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(ok))));
       assert.ok(await page.isVisible("#replay-invite"));
       const prior=await movie();
       q.stage.push(prior);
       assert.ok(prior.seen&&!prior.paused&&prior.live);
       await page.locator("#broadcast-stage").screenshot({path:path.join(out,"video-"+width+".png")});
       await page.click("#replay-listen");await page.waitForFunction(()=>events.some(e=>e.name==="playing"));
       const whileTalking=await movie();
       q.stage.push(whileTalking);
       assert.ok(!whileTalking.live&&whileTalking.paused);
       await page.evaluate(()=>{Object.defineProperty(navigator,"clipboard",{value:{async writeText(){throw new DOMException("refused","NotAllowedError")}},configurable:true})});
       await page.click("#replay-share");
       await page.waitForFunction(()=>!document.querySelector("#replay-manual").hidden);
       await page.waitForFunction(()=>events.some(e=>e.name==="playing"&&e.id==="b"));
       const selected=await page.locator("#replay-link").evaluate(el=>({value:el.value,start:el.selectionStart,end:el.selectionEnd,focused:document.activeElement===el}));
       assert.equal(selected.value,url);assert.equal(selected.start,0);assert.equal(selected.end,url.length);assert.ok(selected.focused);
       await screen("#replay-manual","manual");
       await page.waitForFunction(()=>events.filter(e=>e.name==="ended").length===3&&!window.RadioReplay.session.active);
       await page.waitForFunction(()=>{const v=document.querySelector("#vault-video");return window.RadioPlayer.isTuned()&&!v.paused&&v.readyState>=2&&!document.querySelector("#stage-jump").hidden});
       const returned=await movie();q.stage.push(returned);
       q.resumeErrorMs=Math.round(Math.abs((returned.time-prior.time)*1000-(returned.at-prior.at)));
       assert.ok(returned.time>prior.time+4&&returned.frames>0);
       assert.ok(await page.isVisible("#replay-manual"));assert.equal(await page.inputValue("#replay-link"),url);
       await page.click("#replay-done");
       assert.ok(!(await page.isVisible("#replay-manual")));q.manualStayed=true;
       assert.deepEqual((await timeline()).filter(e=>e.name==="ended").map(e=>e.id),["a","b","c"]);
       assert.deepEqual(q.errors,[]);
       assert.equal(q.stages.every(s=>s.innerOverflow===0&&s.pageOverflow===0&&s.minHeight>=44),true);
       console.log("Observed",JSON.stringify(q));
     }catch(err){
       q.problem=String(err);q.current=await timeline().catch(()=>[]);console.error(JSON.stringify(q));
       await page.screenshot({path:path.join(out,"error-"+width+".png")}).catch(()=>{});
       throw err;
     }finally{await ctx.close()}
   }
 }finally{
   fs.writeFileSync(path.join(out,"replay-journey.json"),JSON.stringify({browser:browser.version(),assets,cases},null,1));await browser.close();
 }
})().catch(err=>{console.error(err);process.exitCode=1});
