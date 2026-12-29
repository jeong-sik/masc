const { chromium }=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const fs=require("node:fs/promises");
const path=require("node:path");
const assert=require("node:assert/strict");
const [origin,out]=process.argv.slice(2);
const pipe=require("node:readline").createInterface({input:process.stdin});
const input=pipe[Symbol.asyncIterator]();
const results={samples:[],errors:[],writes:[],private:[],responses:[],signals:[]};
async function run(){
  const browser=await chromium.launch(), all=[];
  async function listener(name){
    const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:1360,height:940},serviceWorkers:"block"});
    ctx.setDefaultTimeout(22000);
    await ctx.route("**/*",route=>{
      const req=route.request(),url=new URL(req.url());
      if(url.origin!==origin)return route.abort();
      if(url.pathname.startsWith("/studio/"))results.private.push(url.pathname);
      if(req.method()!=="GET"&&req.method()!=="HEAD"){results.writes.push(url.pathname);return route.abort()}
      return route.continue();
    });
    await ctx.addInitScript(()=>{
      const connect=AudioNode.prototype.connect;
      window.probe=[];
      const start=AudioBufferSourceNode.prototype.start;
      AudioBufferSourceNode.prototype.start=function(...args){
        const result=start.apply(this,args);
        if(this.buffer?.duration>1)window.currentVoice=this;
        return result;
      };
      AudioNode.prototype.connect=function(...args){
        const result=connect.apply(this,args);
        if(this instanceof AnalyserNode&&args[0]===this.context.destination&&!window.meter){
          const m=window.meter=this.context.createAnalyser();
          m.fftSize=8192;
          m.smoothingTimeConstant=0;
          connect.call(this,m);
          setInterval(()=>{
            const buf=new Float32Array(m.frequencyBinCount);
            m.getFloatFrequencyData(buf);
            let ix=0;
            for(let i=1;i<buf.length;i++)if(buf[i]>buf[ix])ix=i;
            const db=buf[ix],hz=ix*m.context.sampleRate/m.fftSize;
            const rate=window.currentVoice?.playbackRate.value??1;
            window.probe.push({at:Date.now(),hz,rate,db,ctx:m.context.currentTime});
          },100);
        }
        return result;
      };
    });
    const page=await ctx.newPage();
    all.push({ctx,page,name});
    page.on("pageerror",e=>results.errors.push(e.message));
    page.on("response",r=>{
      const u=new URL(r.url());
      if(u.pathname.startsWith("/voice/")||["/on-air","/station"].includes(u.pathname))
        results.responses.push([name,Date.now(),u.pathname,r.status(),r.headers()["x-radio-receiver"]]);
    });
    await page.goto(origin+"/?ch=main&video=auto");
    await page.click("#tune");
    await page.waitForFunction(()=>window.probe.some(x=>x.db>-60)||!document.getElementById("hear").hidden);
    if(await page.isVisible("#hear"))await page.click("#hear");
    return page;
  }
  async function capture(page,phase,hz,epoch){
    await page.waitForFunction(hz=>window.probe.length>=3&&window.probe.slice(-3).every(x=>x.db>-60&&x.rate>=1&&x.rate<=1.061&&Math.abs(x.hz-hz*x.rate)<9),hz);
    const row=await page.evaluate(({hz,phase,epoch})=>{
      const watched=document.getElementById("studio-screen");
      const p=window.probe.find(x=>x.at>=epoch&&x.db>-60&&x.rate>=1&&x.rate<=1.061&&Math.abs(x.hz-hz*x.rate)<9);
      return {phase,elapsedMs:p.at-epoch,frequency:p.hz,rate:p.rate,reference:hz,db:p.db,
        width:watched.width,visible:!watched.hidden&&watched.getBoundingClientRect().height>0,
        caption:watched.getAttribute("aria-label"),choice:document.getElementById("air-screen").getAttribute("aria-pressed")};
    },{hz,phase,epoch});
    results.samples.push(row);
    console.error(JSON.stringify(row));
    await page.screenshot({path:path.join(out,phase+".png")});
  }
  async function step(s,expected){
    console.log(s);
    const data=await input.next();
    assert(!data.done);
    const [reply,at]=data.value.split(" ");
    assert.equal(reply,expected);
    return Number(at);
  }
  try {
    const begin=Date.now(),a=await listener("existing");
    await a.waitForSelector("#studio-screen[aria-label]:visible");
    await capture(a,"live",600,begin);
    const down=await step("on","down");
    await capture(a,"outage",1000,down);
    const join=Date.now(),b=await listener("new");
    await capture(b,"joined",1000,join);
    const up=await step("heard","up");
    await Promise.all([capture(a,"returned",1500,up),capture(b,"returned-new",1500,up)]);
    for(const k of ["errors","writes","private"])assert.deepEqual(results[k],[]);
  } catch(e){
    for(const {page,name} of all)await page.screenshot({path:path.join(out,"error-"+name+".png")});
    throw e;
  } finally {
    for(const {page,ctx,name} of all) {
      results.signals.push([name,await page.evaluate(()=>window.probe)]);
      await ctx.close();
    }
    await fs.writeFile(path.join(out,"listeners.json"),JSON.stringify(results,null,2));
    await browser.close();pipe.close();
  }
}
run().catch(e=>{console.error(e);process.exitCode=1});
