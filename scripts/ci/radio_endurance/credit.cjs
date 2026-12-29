const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const assert=require("node:assert/strict");
const fs=require("node:fs/promises");
const path=require("node:path");
const [origin,out]=process.argv.slice(2);
async function run(){
  const browser=await chromium.launch();
  const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:390,height:900},serviceWorkers:"block"});
  const blocked=[];
  await ctx.route("**/*",route=>{
    const req=route.request();
    const url=new URL(req.url());
    if(url.origin!==origin||req.method()!=="GET"){blocked.push(url.origin);return route.abort()}
    return route.continue();
  });
  try{
    const page=await ctx.newPage();
    page.setDefaultTimeout(11000);
    await page.goto(origin+"/?ch=main&video=auto");
    await page.waitForSelector("#studio-screen[aria-label]:visible");
    await page.waitForFunction(()=>document.getElementById("np-title").textContent.includes("표시 확인용"));
    await page.screenshot({path:path.join(out,"before.png")});
    const result=await page.evaluate(async()=>{
      const snapshot=await (await fetch("/on-air?ch=main")).json();
      const meta=()=>document.querySelector(".np-meta").innerText;
      const before=meta();
      const seg=window.RadioListening.slot(snapshot);
      // Change only the displayed local player selection. Do not tune or fetch any provider.
      const selection=window.RadioListening.choose(seg,{channel:"main",continuity:snapshot.continuity});
      window.RadioListening.render(seg);
      const after=meta();
      return {before,after,source:selection.provider,continuity:snapshot.continuity,tuned:window.RadioPlayer.isTuned(),
        text:document.getElementById("studio-screen").getAttribute("aria-label")};
    });
    console.log(JSON.stringify({result,blocked}));
    await page.screenshot({path:path.join(out,"after.png")});
    await fs.writeFile(path.join(out,"credit.json"),JSON.stringify({result,blocked},null,2));
    assert(result.continuity&&!result.tuned&&result.source==="youtube");
    assert(result.before.includes("예비 방송")&&result.after.includes("예비 방송"),"Lost backup credit");
    await require("./credit_hold.cjs")(browser,origin,out);
  }finally{await ctx.close();await browser.close()}
}
run().catch(e=>{console.error(e);process.exitCode=1});
