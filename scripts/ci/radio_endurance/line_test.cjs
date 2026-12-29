const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path"),readline=require("node:readline");
const [origin,out]=process.argv.slice(2);
const saved={origin:"loopback",errors:[],samples:[]};
async function main(){
 const browser=await chromium.launch();
 const ctx=await browser.newContext({locale:"ko-KR",viewport:{width:390,height:850},serviceWorkers:"block"});
 const reader=readline.createInterface({input:process.stdin});
 const actions=reader[Symbol.asyncIterator]();
 const post=async name=>{console.log(name);if(name!=="done")assert.equal((await actions.next()).value,name)};
 await ctx.route("**/*",route=>new URL(route.request().url()).origin===origin&&["GET","HEAD"].includes(route.request().method())?route.continue():route.abort());
 const desk=await ctx.newPage();
 desk.setDefaultTimeout(15000);
 desk.on("pageerror",e=>saved.errors.push(e.message));
 const snap=async name=>{
    await desk.locator("#hls-choice").screenshot({path:path.join(out,name+".png")});
    await fs.writeFile(path.join(out,"browser.json"),JSON.stringify(saved,null,2));
 };
 const inspect=()=>desk.evaluate(()=>({focus:document.activeElement.id,message:document.getElementById("sample-result").innerText,
    visible:!!document.getElementById("sample-result").getClientRects().length,active:document.getElementById("sample-result").hasAttribute("data-signal"),
    busy:document.getElementById("sample").disabled||document.getElementById("sample").getAttribute("aria-disabled")==="true"}));
 const launch=async name=>{
    const button=desk.locator("#sample");await button.focus();
    const start=performance.now();
    const response=desk.waitForResponse(origin+"/studio/signal?ch=main");
    await button.press("Enter");
    const res=await response;
    const data=res.ok()?await res.json():null;
    await desk.waitForFunction(()=>!document.getElementById("sample").disabled&&document.getElementById("sample").getAttribute("aria-disabled")!=="true");
    const receipt={name,elapsed:Math.round(performance.now()-start),status:res.status(),data,view:await inspect()};
    saved.samples.push(receipt);
    console.error("line",JSON.stringify(receipt));
    await snap(name);
    return receipt;
 };
 try{
    await desk.goto(origin+"/studio?ch=main");
    await desk.waitForSelector("#sample:visible");
    const before=await launch("late");
    assert.equal(before.data?.offset,1805.125*48000);
    assert(before.data.peak_dbfs.every(p=>p!==null&&p<-10));
    await post("switch");
    for(let n=0;n<2;n++)await desk.waitForResponse(origin+"/studio/status?ch=main");
    saved.afterGrantChange=await inspect();
    await snap("changed-grant");
    console.error("changed",JSON.stringify(saved.afterGrantChange));
    assert.equal((await launch("denied")).data.sound,"unapproved");
    await post("grant");
    for(let n=0;n<2;n++)await desk.waitForResponse(origin+"/studio/status?ch=main");
    await post("broken");
    const broken=await launch("exit-17");
    assert.equal(broken.data.sound,"unreadable");
    await post("timeout");
    const other=await ctx.newPage();
    await other.goto(origin+"/studio?ch=main");
    await other.waitForSelector("#sample:visible");
    const request=desk.waitForRequest(origin+"/studio/signal?ch=main");
    const pending=launch("timeout");
    await request;
    await desk.waitForFunction(()=>document.getElementById("sample").disabled||document.getElementById("sample").getAttribute("aria-disabled")==="true");
    const conflict=other.waitForResponse(origin+"/studio/signal?ch=main");
    await other.click("#sample");
    const status=(await conflict).status();
    await other.waitForFunction(()=>!document.getElementById("sample").disabled&&document.getElementById("sample").getAttribute("aria-disabled")!=="true");
    saved.occupied={status,message:await other.locator("#sample-result").innerText()};
    await other.locator("#hls-choice").screenshot({path:path.join(out,"conflict.png")});
    const stalled=await pending;
    assert.equal(status,409);
    assert.equal(stalled.status,503);
    await post("actual");
    assert.equal((await launch("recovered")).data.sound,"air");
    await post("early");
    const quiet=await launch("early");
    assert.deepEqual(quiet.data.peak_dbfs,[null,null]);
    assert.deepEqual(saved.errors,[]);
    if(process.env.CHECK_UI==="1"){
        assert(!saved.afterGrantChange.visible&&!saved.afterGrantChange.active);
        assert.notEqual(stalled.view.message,saved.occupied.message);
        assert(saved.samples.every(r=>r.view.focus==="sample"));
    }
    await post("done");
 }finally{
    await fs.writeFile(path.join(out,"browser.json"),JSON.stringify(saved,null,2));
    reader.close();await ctx.close();await browser.close();
 }
}
main().catch(e=>{console.error(e);process.exitCode=1});
