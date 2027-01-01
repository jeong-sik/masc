const {chromium}=require("node:module").createRequire(process.cwd()+"/package.json")("playwright");
const fs=require('node:fs'),assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url'),{execFileSync}=require('node:child_process'),crypto=require('node:crypto');
const out=process.argv[2];
async function run(){
 const template=fs.readFileSync(path.join(__dirname,"pot_read.html"),"utf8");
 const sum=crypto.createHash('sha256').update(template).digest('hex');
 const rows=[44.82,39.72,40.98,59.36,37.5,36.7,35.240249].map((seconds,i)=>{
  const data=execFileSync("ffmpeg",["-nostdin","-v","error","-f","lavfi","-i","sine=f="+(590+i*219)+":r=48000:d="+seconds,"-c:a","libmp3lame","-b:a","96k","-f","mp3","pipe:1"],{maxBuffer:4194304});
  return {seq:11+i,src:"data:audio/mpeg;base64,"+data.toString("base64"),time:["21:18:54","21:22:57","21:28:23","21:34:10","21:37:36","21:39:08","21:41:20"][i],role:"진행 · 구양봉",title:["원수를 기다리는 자리","먼저 데운 잔","형님, 두 글자","수련장 밖에서","그릇이 닿는 소리","누구의 귀로 들을까","말끝을 놓친 손님"][i],skip:i===6?null:"다음 멘트까지 8분 45초 · 소개와 곡 두 쌍 생략",length:seconds,lines:["지금은 재생 시험 중입니다. 문이 열리고 첫 손님이 들어옵니다. 두 번째 손님이 오기 전, 누가 먼저 말을 건넬까요?","앞뒤로 움직여도 이 장면의 제목과 방송 시각, 남은 시간이 함께 표시되는지 확인합니다."],bytes:data.length,note:"화면 점검에 쓴 예문입니다. 이 시험에서는 실제 녹음과 길이가 같은 신호음을 들려줍니다.",links:[["정보","https://example.org/a"],["데이터","https://example.org/b"]]};
 });
 const file=path.join(out,"..","episode-fixture.html");
 fs.writeFileSync(file,template.replace("__ITEMS__",JSON.stringify(rows)));
 const browser=await chromium.launch(), reports=[];
 try{
 for(const width of [1366,390,320]){
  const context=await browser.newContext({locale:'ko-KR',serviceWorkers:"block",viewport:{width,height:width===320?700:900}});
  const errors=[],external=[];
  try {
   const page=await context.newPage();
   page.on('pageerror',e=>errors.push(e.message));
   page.on("request",r=>{if(/^https?:/.test(r.url()))external.push(r.resourceType())});
   await context.setOffline(true);page.setDefaultTimeout(10000);
   await page.goto(pathToFileURL(file).href);
   const wait=(pos,playing)=>page.waitForFunction(([index,go])=>{const a=document.getElementById("deck");return a.readyState>=1&&document.querySelectorAll(".chapter")[index].getAttribute("aria-current")==="true"&&(go?(!a.paused&&a.currentTime>0.05):a.paused)},[pos,playing]);
   const advance=async()=>page.evaluate(()=>{const m=document.getElementById('meter');m.value=Number(m.max)-.3;m.dispatchEvent(new Event('input'))});
   await wait(0,false);
   const overflow=await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth);
   assert.equal(overflow,0);assert(await page.locator("#prev").isDisabled());
   await page.screenshot({path:path.join(out,width+'.png'),fullPage:true});
   await page.click("#toggle");await wait(0,true);
   await page.click("#toggle");await wait(0,false);
   await page.click("#next");await wait(1,false);
   await page.click("#prev");await wait(0,false);
   await page.click("#toggle");await wait(0,true);
   const actual=[0],deltas=[];
   for(let i=1;i<rows.length;i++){
      const t=Date.now();await advance();await wait(i,true);
      deltas.push(Date.now()-t);actual.push(i);
      assert.equal(await page.locator("#narrator").textContent(),rows[i].role+"　·　"+rows[i].title);
      assert.equal(await page.locator(i<3?"#part-one":"#part-two").getAttribute("aria-pressed"),"true");
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth),0);
      if(i===3&&width===390)await page.screenshot({path:path.join(out,"chapter-four.png"),fullPage:true});
   }
   assert(await page.locator("#next").isDisabled());
   const downloaded=await page.locator("#save").evaluate(a=>atob(a.href.split(',')[1]).length);
   assert.equal(downloaded,rows.at(-1).bytes);
   await advance();await page.waitForFunction(()=>document.getElementById('deck').ended);
   await page.click("#toggle");await wait(0,true);
   await page.locator(".chapter").nth(1).click();await wait(1,true);
   await page.click("#part-two");await wait(3,true);
   await page.focus("#part-one"); await page.keyboard.press("Enter");await wait(0,true);
   actual.push(0,1,3,0);
   const count=await page.evaluate(()=>document.querySelectorAll('.chapter[aria-current="true"]').length);
   assert.equal(count,1);assert.deepEqual(errors,[]);assert.deepEqual(external,[]);
   reports.push({width,hash:sum,overflow,active:count,bytes:downloaded,played:actual,deltas,errors,external});
   console.log("Observed "+JSON.stringify(reports.at(-1)));
  }finally{await context.close()}
 }
 }finally{await browser.close();fs.writeFileSync(path.join(out,'screens.json'),JSON.stringify(reports))}
}
run().catch(e=>{console.error(e);process.exitCode=1})
