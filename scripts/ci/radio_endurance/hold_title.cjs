const {chromium}=require("node:module").createRequire(process.cwd()+"/package.json")("playwright");
const fs=require("node:fs"),assert=require("node:assert/strict"),path=require("node:path"),crypto=require("node:crypto");
const [dest,previous]=process.argv.slice(2);
const catalogue={"frame.mjs":"studio_frame.mjs","layers.mjs":"studio_layers.mjs","art.js":"studio_art.js","air_screen.mjs":"air_screen.mjs","booth.mjs":"booth.mjs","director.mjs":"director.mjs"};
const hash=b=>crypto.createHash("sha256").update(b).digest("hex");
const records=[];
const publisher="http://stage.local";
async function sample(browser,variant,root,width,reduce){
 const cx=await browser.newContext({viewport:{width,height:830},locale:"ko-KR",reducedMotion:reduce?"reduce":"no-preference",deviceScaleFactor:1});
 const errors=[],refused=[],used={},page=await cx.newPage();
 await page.route("**/*",r=>{
  const req=r.request(),url=new URL(req.url()),key=url.pathname.slice(1);
  if(url.origin===publisher && req.method()==="GET"){
   if(url.pathname==="/")return r.fulfill({contentType:"text/html",body:'<!doctype html><html lang="ko"><meta charset="utf-8"><style>html,body{margin:0} canvas{width:100%;display:block}</style><canvas></canvas></html>'});
   if(Object.hasOwn(catalogue,key)){
    const body=fs.readFileSync(path.join(root,"addons/radio/site",catalogue[key]));
    used[key]=hash(body);
    return r.fulfill({contentType:"application/javascript",body});
   }
  }
  refused.push(req.resourceType());return r.abort();
 });
 page.on("pageerror",e=>errors.push(e.message));
 try{
  await page.goto(publisher+"/");
  const take=await page.evaluate(async()=>{
   await document.fonts.ready;
   const {airScreen}=await import("/air_screen.mjs");
   const el=document.querySelector("canvas"),marks=[],visibility=[],faults=[];
   let raf=new Map(),time=343,seq=0;
   const normal=CanvasRenderingContext2D.prototype.fillText;
   CanvasRenderingContext2D.prototype.fillText=function(s,...args){
    marks.push(s);return normal.apply(this,[s,...args]);
   };
   window.requestAnimationFrame=cb=>{const n=++seq;raf.set(n,cb);return n};
   window.cancelAnimationFrame=n=>raf.delete(n);
   Object.defineProperty(performance,"now",{value:()=>time});
   const tick=t=>{
    const work=[...raf.values()];raf.clear();time=t;
    for(const cb of work)cb(t);
   };
   const view=airScreen(el,"main",(en,ko)=>ko,x=>visibility.push(x),()=>faults.push("draw"));
   const a={channel:"main",station:"주파수 24",name:"라디오",programme:"밤의 우편함",host:"진행자",state:"live",kind:"track",now:1798809230.532958,start:1798808989.7358148,end:1798809232.7358148,until:1798815600,title:"그날의 곡",byline:"밴드"};
   const b={...a,kind:"voice",now:1798809233.7558541,start:1798809232.764926,end:1798809269.1049259,title:"편지 한 통",byline:"진행자"};
   const cut=(a.end-a.now)*1000;
   const frames=[];
   function record(label){
    frames.push({label,at:time,aria:el.getAttribute("aria-label"),marks:marks.splice(0),jpg:el.toDataURL("image/jpeg",0.9).split(",")[1],width:el.width,height:el.height});
   }
   view.update({data:a,requestedAt:0});
   tick(cut-8);record("track");
   tick(cut+0.01);record("between");
   for(let t=cut+16;t<3669;t+=16.7)tick(t);
   time=3669;
   view.update({data:b,requestedAt:3149});
   record("voice");
   time=9000;
   view.update({data:{...a,until:a.end+0.25},requestedAt:9000});
   tick(9000+cut-5);
   marks.length=0;
   tick(9000+cut+0.01);record("near");
   tick(9000+cut+250.01);record("closed");
   time=14000;
   view.update({data:{...a,continuity:true,programme:""},requestedAt:14000});
   tick(14000+cut+1);record("relay");
   time=18000;
   view.update({data:a,requestedAt:18000});
   tick(18000+cut+0.01);
   tick(18000+cut+8000.01);record("stale");
   view.close();
   return {frames,cut,wait:3669-cut,raf:raf.size,faults,visibility};
  });
  const id=[variant,width,reduce?"reduce":"motion"].join("-");
  for(const q of take.frames){
   const bytes=Buffer.from(q.jpg,"base64");delete q.jpg;
   q.file=id+"-"+q.label+".jpg";
   fs.writeFileSync(path.join(dest,q.file),bytes);q.sha256=hash(bytes);
  }
  records.push({variant,width,reduce,errors,refused,used,...take});
  console.log(id,take.frames.map(q=>[q.label,q.aria]));
  assert.deepEqual(errors,[]);assert.deepEqual(refused,[]);assert.deepEqual(take.faults,[]);assert.equal(take.raf,0);
  const [start,waiting,next,near,closed,relay,stale]=take.frames;
  for(const q of take.frames){
   assert.equal(q.width,width>960?1920:960);
   assert.equal(q.height,q.width*9/16);
  }
  for(const q of [start,next,waiting,near]){
   const title=q.aria.includes("밤의 우편함");
   const expected=q===start||q===next||variant==="change";
   assert.equal(title,expected);
  }
  assert.ok(start.aria.includes("그날의 곡")&&next.aria.includes("편지 한 통"));
  for(const q of [waiting,near,closed,relay,stale]){
   for(const stale of ["그날의 곡","진행자","밴드"])assert.ok(!q.aria.includes(stale));
  }
  for(const q of [closed,relay,stale])assert.ok(!q.aria.includes("밤의 우편함"));
  assert.equal(waiting.marks.includes("밤의 우편함"),variant==="change");
 } finally {await cx.close()}
}
(async()=>{
 const browser=await chromium.launch({headless:true});
 try{
  for(const [width,reduce]of [[390,true],[1366,false]]){
   for(const [version,root]of [["parent",previous],["change",path.resolve("..")]])await sample(browser,version,root,width,reduce);
  }
 }finally{
  fs.writeFileSync(path.join(dest,"pictures.json"),JSON.stringify(records,null,1));
  await browser.close()
 }
})().catch(e=>{console.error(e);process.exit(1)});
