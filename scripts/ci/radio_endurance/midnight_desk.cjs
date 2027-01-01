const {chromium}=require("node:module").createRequire(process.cwd()+"/package.json")("playwright");
const fs=require("node:fs"),crypto=require("node:crypto"),{execFileSync}=require("node:child_process"),path=require("node:path"),assert=require("node:assert/strict"),{pathToFileURL}=require("node:url");
const out=process.argv[2],pagefile=path.join(out,"..","midnight-fixture.html");
const template=fs.readFileSync(path.join(__dirname,"midnight_desk.html"),"utf8");
const hash=crypto.createHash("sha256").update(template).digest("hex");
const info=[36.74,57.2,26.36,33.46,40.88].map((length,i)=>{
 const bytes=execFileSync("ffmpeg",["-nostdin","-v","error","-f","lavfi","-i","sine=f="+(400+i*113)+":r=48000:d="+length,"-af","afade=t=in:st=0:d=8","-c:a","libmp3lame","-b:a","96k","-f","mp3","pipe:1"],{maxBuffer:4194304});
 return {length,audio:bytes.toString("base64"),seq:i+1,voice:"진행　라디오 DJ",radio:"라디오 DJ",short:["우체부 변신 중","응원보다 목격담","빨간 펜","먼저 건넨 작별","자정 너머"][i],
 name:["우체통에 새해 첫날을 넣는다면","내가 나를 너무 잘 알 때","미래의 나는 답을 다 아는데","답장을 못 보냈어도 잘 자요","잘 자요 해 놓고 또 나타났어요"][i],subtitle:["한 해 늦게 도착하는 편지","같은 DJ가 자기 말을 뒤집는 순간","새해 계획을 봉투에서 빼는 또 하나의 이유","보내지 않은 답장　·　마지막 진행","엔딩 크레딧 뒤에서　·　첫 진행"][i],time:"00:03:54",
 body:"이 화면은 시험용입니다. 프로그램을 연 순간부터 다음 순서까지 이어지는 말을 브라우저가 어떻게 보여 주는지 확인합니다.",
 refs:i===2?[]:[["취재 자료","https://example.org/"],["기획 문서","https://example.org/test"]],
 skip:i<4?"다음 편지까지 방송한 4분 10초짜리 곡을 뺐습니다.":"이 편지가 마지막 이야기입니다.",
 lines:["낡은 우편함에 어제는 없던 봉투 한 장이 도착했습니다. 여백을 보려고 조금 긴 문장을 적어봅니다. 이 글은 화면을 확인하기 위한 예문입니다. 상대의 이름을 쓰고, 인사를 하고, 그날 있었던 한 가지 일을 떠올립니다. 시간을 들여 고른 표현이 너무 길어지면 문장을 나눠서 읽습니다.","주소를 적고 나서 소인이 찍히는 시간을 기다립니다. 길게 끌었던 말 대신 한마디만 남깁니다. 이 재생 시험에서는 진짜 방송과 같은 길이의 시험 신호를 씁니다."]};
});
fs.writeFileSync(pagefile,template.replace("__ITEMS__",JSON.stringify(info)));
const cases=[];
(async()=>{
 const browser=await chromium.launch();
 try{
  for(const width of [320,390,740,1366]){
   const ctx=await browser.newContext({viewport:{width,height:890},offline:true,locale:"ko-KR",reducedMotion:width<740?"reduce":"no-preference"});
   const pg=await ctx.newPage(),q={width,errors:[],external:[],timeline:[],jumps:[]};cases.push(q);
   pg.on("pageerror",e=>q.errors.push(e.message));pg.on("request",r=>{if(/^https?:/.test(r.url()))q.external.push(r.url())});
   try{
    await pg.goto(pathToFileURL(pagefile).href);
    const wave=()=>pg.waitForFunction(()=>document.getElementById('wave').dataset.bars==='320');
    await wave();q.overflow=await pg.evaluate(()=>document.documentElement.scrollWidth-innerWidth);
    await pg.screenshot({path:path.join(out,width+".png"),fullPage:true});
    assert.equal(q.overflow,0);
    await pg.click("#toggle");
    await pg.waitForFunction(()=>!media.paused&&media.currentTime>.23);
    await pg.click("#toggle");assert.ok(await pg.evaluate(()=>media.paused));
    await pg.locator("#seek").focus();await pg.keyboard.press("End");await pg.keyboard.press("Home");
    await pg.locator(".cut").nth(3).click();await pg.waitForFunction(()=>i===3&&!media.paused);
    await pg.click("#prev");await pg.waitForFunction(()=>i===2&&!media.paused);
    await pg.click("#next");await pg.waitForFunction(()=>i===3&&!media.paused);
    await pg.locator(".cut").first().click();
    for(let k=0;k<5;k++){
     await pg.waitForFunction(k=>i===k&&!media.paused&&media.currentTime>.14,k);
     await wave();
     const shot=await pg.evaluate(()=>({i,paused:media.paused,time:media.currentTime,duration:media.duration,selected:document.querySelectorAll('[aria-current=true]').length,link:document.getElementById("save").download}));
     assert.equal(await pg.locator("#byline").innerText(),info[k].voice);assert.equal(await pg.evaluate(()=>document.documentElement.scrollWidth-innerWidth),0);assert.equal(shot.selected,1);assert.equal(shot.link,"Radio24-"+(k+1)+".mp3");assert.ok(Math.abs(shot.duration-info[k].length)<.12);
     q.timeline.push(shot);
     const elapsed=await pg.evaluate(()=>{media.currentTime=media.duration-.32;return performance.now()});
     if(k<4)await pg.waitForFunction(k=>i===k+1&&!media.paused&&media.currentTime>.05,k);
     else await pg.waitForFunction(()=>ended&&media.paused);
     q.jumps.push(Math.round(await pg.evaluate(()=>performance.now())-elapsed));
    }
    await pg.click("#toggle");await pg.waitForFunction(()=>i===0&&!media.paused&&media.currentTime>.1);
    assert.deepEqual(q.errors,[]);assert.deepEqual(q.external,[]);q.restart=true;
   }finally{await ctx.close()}
  }
 } finally {fs.writeFileSync(path.join(out,"midnight-readback.json"),JSON.stringify({template:hash,cases},null,1));await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)});
