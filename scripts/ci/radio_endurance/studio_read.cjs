const {chromium}=require("node:module").createRequire(process.cwd()+"/package.json")("playwright");
const fs=require('node:fs'),assert=require('node:assert/strict'),path=require('node:path'),{pathToFileURL}=require('node:url'),{execFileSync}=require('node:child_process'),crypto=require('node:crypto');
const out=process.argv[2];
async function run(){
 const template=fs.readFileSync(path.join(__dirname,"studio_read.html"),"utf8");
 const sum=crypto.createHash('sha256').update(template).digest('hex');
 const rows=[42.58,31.62,34.34].map((seconds,i)=>{
  const data=execFileSync("ffmpeg",["-nostdin","-v","error","-f","lavfi","-i","sine=f="+(590+i*219)+":r=48000:d="+seconds,"-c:a","libmp3lame","-b:a","96k","-f","mp3","pipe:1"]);
  return {seq:11+i,src:"data:audio/mpeg;base64,"+data.toString("base64"),time:"17:0"+i+":12",title:["목소리 첫 번째","두 번째 진행 멘트","마지막으로 돌아오는 길"][i],skip:["2분 36초","3분 54초",null][i],length:seconds,lines:["이 문단은 방송이 아닌 브라우저 시험용입니다. ".repeat(5),"재생과 일시 정지, 앞뒤 이동을 확인합니다. ".repeat(3)],bytes:data.length,note:"한 곳에서 들은 이야기를 다음 대화에서 어떻게 받는지 살펴봅니다. ".repeat(2),links:[["정보","https://example.org/a"],["데이터","https://example.org/b"]]};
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
   await advance();await wait(1,true);
   await advance();await wait(2,true);
   assert(await page.locator("#next").isDisabled());
   const downloaded=await page.locator("#save").evaluate(a=>atob(a.href.split(',')[1]).length);
   assert.equal(downloaded,rows[2].bytes);
   await advance();await page.waitForFunction(()=>document.getElementById('deck').ended);
   await page.click("#toggle");await wait(0,true);
   await page.locator(".chapter").nth(1).click();await wait(1,true);
   const count=await page.evaluate(()=>document.querySelectorAll('.chapter[aria-current="true"]').length);
   assert.equal(count,1);assert.deepEqual(errors,[]);assert.deepEqual(external,[]);
   reports.push({width,hash:sum,overflow,active:count,bytes:downloaded,played:[0,1,2,0,1],errors,external});
   console.log("Observed "+JSON.stringify(reports.at(-1)));
  }finally{await context.close()}
 }
 }finally{await browser.close();fs.writeFileSync(path.join(out,'screens.json'),JSON.stringify(reports))}
}
run().catch(e=>{console.error(e);process.exitCode=1})
