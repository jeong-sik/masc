// One browser, isolated sender and screen. No provider audio or capture devices.
const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const assert=require("node:assert/strict");
const fs=require("node:fs/promises"),path=require("node:path"),readline=require("node:readline");
const [origin,out]=process.argv.slice(2);
async function run(){
  const browser=await chromium.launch(), errors=[],pages=[],contexts=[];
  const separate=process.env.PROFILE==="radio-shift";
  const steps=readline.createInterface({input:process.stdin});
  try {
    for(const [url,width,height] of [["/studio?ch=main",1440,1050],["/?ch=main&video=1",414,860]]){
      const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height},serviceWorkers:"block"});
      contexts.push(ctx);
      await ctx.route("**/*",r=>{
        const req=r.request();
        if(new URL(req.url()).origin!==origin||!["GET","HEAD"].includes(req.method()))return r.abort();
        return r.continue();
      });
      const p=await ctx.newPage();
      pages.push(p);
      p.on("pageerror",err=>errors.push(err.message));
      p.setDefaultTimeout(17000);
      await p.goto(origin+url);
      if(pages.length===1){
        await p.click("#auto-toggle");
        await p.check("#hls-enable");
        if(separate)await p.check("#separate-jpeg");
        await p.click("#toggle");
        await p.waitForSelector("body[data-sending]");
        await p.waitForSelector("#hls-tv[href]");
        if(separate)await p.waitForSelector("#encoder-state[data-mode=separate]");
      }else await p.waitForSelector("#studio-screen:visible");
    }
    const [desk,viewer]=pages;
    const history=[];
    console.log("ready");
    for await(const command of steps){
      if(command==="end"){
        await desk.click("#toggle");
        await desk.waitForSelector("body:not([data-sending])");
        assert.deepEqual(errors,[]);
        console.log("closed");
        break;
      }
      const [label,hz]=command.split("/");
      await desk.waitForFunction(v=>document.querySelector("#now").textContent.includes(v),hz+" Hz");
      const row=await desk.evaluate(()=>({caption:document.querySelector("#now").textContent,
          meter:document.querySelector("#stereo-input:not([hidden])") ? {
            db:[...document.querySelectorAll("#stereo-input meter")].map(e=>e.value),
            low:document.querySelector("#low-input").textContent,history:document.querySelector("#low-history").textContent
          }:null,
          encoder:document.querySelector("#encoder-state")?.dataset.mode,
          output:document.querySelector("#hls-state").dataset.state,scene:document.querySelector("#sending-scene").textContent}));
      assert.equal(row.output,"live");
      if(separate)assert.equal(row.encoder,"separate");
      assert(await viewer.isVisible("#studio-screen"));
      const screen=await viewer.locator("#studio-screen").screenshot({path:path.join(out,"screen-"+label+".png")});
      if(["01","15","30"].includes(label))await desk.screenshot({path:path.join(out,"desk-"+label+".png")});
      history.push({label,...row,received_png_bytes:screen.length,at:Date.now()});
      await fs.writeFile(path.join(out,"console.json"),JSON.stringify({history,errors},null,2));
      console.log(label);
    }
  } finally{
    for(const ctx of contexts)await ctx.close();
    await browser.close();
  }
}
run().catch(e=>{console.error(e);process.exitCode=1});
