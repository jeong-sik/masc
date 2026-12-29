const {chromium} = require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const assert = require("node:assert/strict");
const readline = require("node:readline");
const path = require("node:path");
const [origin, out] = process.argv.slice(2);
const pipe = readline.createInterface({input:process.stdin});
const input = pipe[Symbol.asyncIterator]();
async function run(){
  const browser = await chromium.launch();
  const tabs = [], errors = [];
  async function tab(url, small){
    const context = await browser.newContext({locale:"ko-KR", viewport:small?{width:390,height:800}:{width:1280,height:970}, serviceWorkers:"block"});
    tabs.push(context);
    await context.route("**/*", r => {
      const req = r.request();
      if (new URL(req.url()).origin !== origin || !["GET","HEAD"].includes(req.method())) return r.abort();
      return r.continue();
    });
    const page = await context.newPage();
    page.setDefaultTimeout(18000);
    page.on("pageerror",e=>errors.push(e.message));
    await page.goto(origin+url);
    return page;
  }
  async function start(ch){
    const desk = await tab("/studio?ch="+ch);
    await desk.click("#auto-toggle");
    await desk.check("#hls-enable");
    await desk.click("#toggle");
    await desk.waitForSelector("body[data-sending]");
    const audience = await tab("/?ch="+ch+"&video=1",true);
    await audience.waitForSelector("#studio-screen:visible");
    await desk.waitForSelector("#hls-tv[href]");
    return {desk,audience};
  }
  async function step(sent,expect){
    console.log(sent);
    const line = await input.next();
    assert.equal(line.value,expect);
  }
  async function snap(page,name){
    await page.screenshot({path:path.join(out,name+".png"),fullPage:true});
  }
  try {
    const a = await start("main"), b = await start("cinema");
    await snap(a.desk,"main-start");
    await step("ready","stopped");
    await b.desk.waitForSelector("#hls-state[data-state=failed]");
    assert(await a.audience.isVisible("#studio-screen"));
    assert(await b.audience.isVisible("#studio-screen"));
    await snap(b.desk,"secondary-failed");
    await b.desk.click("#toggle");
    await b.audience.waitForSelector("#studio-screen",{state:"hidden"});
    await b.desk.waitForSelector("#hls-enable:enabled");
    await b.desk.check("#hls-enable");
    await b.desk.click("#toggle");
    await b.desk.waitForSelector("#hls-tv[href]");
    await b.audience.click("#studio-watch");
    await b.audience.waitForSelector("#studio-screen:visible");
    await snap(b.desk,"secondary-restarted");
    await step("restarted","revoked");
    await b.desk.waitForSelector("#hls-state[data-state=revoked]");
    assert(await b.audience.isVisible("#studio-screen"));
    await snap(b.desk,"secondary-revoked");
    await b.desk.click("#toggle");
    await b.audience.waitForSelector("#studio-screen",{state:"hidden"});
    await step("secondary-closed","finish");
    assert(await a.audience.isVisible("#studio-screen"));
    await snap(a.desk,"main-end");
    await a.desk.click("#toggle");
    await a.audience.waitForSelector("#studio-screen",{state:"hidden"});
    assert.deepEqual(errors,[]);
  } finally {
    pipe.close();
    for (const ctx of tabs) await ctx.close();
    await browser.close();
  }
}
run().catch(e=>{console.error(e);process.exitCode=1});
