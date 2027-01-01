const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const fs=require("node:fs/promises"),assert=require("node:assert/strict"),path=require("node:path");
const pipe=require("node:readline").createInterface({input:process.stdin});
const input=pipe[Symbol.asyncIterator]();
const out=process.argv[2];
async function line(){
 const data=await input.next(); assert(!data.done);return data.value.split(" ");
}
async function run(){
 const browser=await chromium.launch({ignoreDefaultArgs:["--mute-audio"]});
 try {
 for(const width of [1366,1366,390,390,1366,1366,390,390]){
  const [idx,length,origin]=await line();
  assert(Number.isSafeInteger(+idx));
  let res={width,version:browser.version(),samples:[],http:[],errors:[],mutations:[],access:[],synthetic:true};
  const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height:width>500?900:844},serviceWorkers:"block"});
  await ctx.route("**/*",route=>{
   const req=route.request(),url=new URL(req.url());
   if(url.origin!==origin)return route.abort();
   if(url.pathname.startsWith("/studio/"))res.access.push(url.pathname);
   if(!["GET","HEAD"].includes(req.method())){res.mutations.push(req.method());return route.abort()}
   return route.continue();
  });
  const page=await ctx.newPage();
  page.on("pageerror",e=>res.errors.push(e.message));
  page.on("response",async r=>{
   const u=new URL(r.url());
   if(u.origin===origin && u.pathname==="/app.js")res.app=require("node:crypto").createHash("sha256").update(await r.body()).digest("hex");
   if(u.origin===origin && /^\/(on-air|station|voice\/|continuity\/|breaks\/)/.test(u.pathname))
    res.http.push([Date.now(),u.pathname.split("/")[1],r.status(),r.headers()["x-radio-receiver"]||null]);
  });
  try{
   const sample=async()=>{
    let m=await page.evaluate(()=>{
      const b=document.getElementById("studio-screen"),c=document.getElementById("relay-source");
      return {at:Date.now(),label:b?.getAttribute("aria-label"),visible:!!b&&!b.hidden&&b.getBoundingClientRect().height>0,
       width:b?.width,source:c&&!c.hidden?c.textContent:"",state:document.getElementById("live-state")?.textContent,
       overflow:Math.max(0,document.documentElement.scrollWidth-innerWidth)};
    });
    const last=res.samples.at(-1);
    if(!last||last.label!==m.label||last.source!==m.source||last.state!==m.state||m.at-last.at>1000)res.samples.push(m);
   };
   const grab=async s=>{await sample();await page.screenshot({path:path.join(out,idx+"-"+s+".jpg"),quality:74})};
   await page.goto(origin+"/?ch=main&video=auto");
   await page.click("#tune");
   await page.waitForTimeout(550);
   if(await page.isVisible("#hear"))await page.click("#hear");
   await page.waitForTimeout(3100);
   await grab("first");
   console.log("on");let [tag,down]=await line();assert.equal(tag,"down");res.down=Number(down);
   let got=false;
   while(Date.now()<res.down+Number(length)*1000){
    await sample();
    if(!got&&Date.now()-res.down>16300){await grab("bridge");got=true}
    await page.waitForTimeout(Math.min(180,Math.max(1,res.down+Number(length)*1000-Date.now())));
   }
   console.log("heard");let [up,t]=await line();assert.equal(up,"up");res.up=Number(t);
   for(let i=0;i<35;i++){await sample();await page.waitForTimeout(190)}
   await grab("back");
   assert.deepEqual(res.errors,[]);assert.deepEqual(res.mutations,[]);assert.deepEqual(res.access,[]);
   console.error("Display "+width+" "+JSON.stringify(res.samples.filter((x,i)=>!i||x.label!==res.samples[i-1].label).map(x=>[Math.round(x.at-res.down),x.label,x.visible,x.width,x.overflow])));
  }finally{
   await fs.writeFile(path.join(out,idx+"-screen.json"),JSON.stringify(res));
   await ctx.close();
  }
  console.log("done");
 }
 }finally{await browser.close();pipe.close()}
}
run().catch(e=>{console.error(e);process.exitCode=1});
