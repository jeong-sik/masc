// Operate the normal console in a disposable station. No camera, no microphone.
const {chromium}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const readline=require("node:readline");
const fs=require("node:fs/promises");
const path=require("node:path");
const assert=require("node:assert/strict");
const [origin,out,total,site]=process.argv.slice(2);
const pipe=readline.createInterface({input:process.stdin});
async function main(){
  const browser=await chromium.launch(site?{ignoreDefaultArgs:["--mute-audio"]}:{});
  const context=await browser.newContext({locale:"ko-KR",viewport:{width:1400,height:1060},serviceWorkers:"block"});
  const desk=await context.newPage();
  const errors=[],actions=[];
  desk.setDefaultTimeout(9000);
  desk.on("pageerror",e=>errors.push(e.message));
  await desk.route("**/*",r=>{
    const q=r.request();
    if(new URL(q.url()).origin!==origin||!["GET","HEAD"].includes(q.method()))return r.abort();
    return r.continue();
  });
  try{
    await desk.goto(origin+"/studio?ch=main");
    await desk.click("#auto-toggle");
    await desk.check("#hls-enable");
    if(site)await desk.check("#separate-jpeg");
    const listener=site?await require("./listen.cjs")(browser,site,out):null;
    await desk.waitForSelector("#toggle:enabled");
    console.log("ready");
    for await(const cmd of pipe){
      if(cmd==="start"){
        await desk.click("#toggle");
        await desk.waitForSelector("#hls-tv[href]");
        if(site)await desk.waitForSelector("#encoder-state[data-mode=separate]");
      }else if(cmd==="finish"){
        await desk.click("#toggle");
        await desk.waitForSelector("#hls-tv[href]",{state:"detached"});
        if(listener)await listener.done();
        break;
      }else{
        await desk.click(cmd==="booth"?"#auto-toggle":"[data-scene="+cmd+"]");
        await desk.click("#take");
        await desk.waitForSelector("#take",{state:"hidden"});
        await desk.waitForFunction(cmd=>{
          const expected={booth:"라디오 부스",tide:"새벽 바다",rain:"비 내리는 도시"};
          return document.getElementById("sending-scene").textContent.includes(expected[cmd]);
        },cmd);
      }
      const item={
        command:cmd,at:Date.now(),
        scene:await desk.textContent("#sending-scene"),heading:await desk.textContent("#now"),
      };
      actions.push(item);
      console.log(cmd);
      await desk.locator("#output").screenshot({path:path.join(out,"scene-"+actions.length+".png")});
      if(cmd==="start")await desk.screenshot({path:path.join(out,"console.png"),fullPage:true});
      if(listener)await listener.visit(actions.length);
    }
    assert.deepEqual(errors,[]);
    assert.equal(actions.length,+total);
  }catch(e){
    await desk.screenshot({path:path.join(out,"error.png"),fullPage:true});
    throw e;
  }finally{
    await fs.writeFile(path.join(out,"takes.json"),JSON.stringify({actions,errors},null,2));
    pipe.close();await context.close();await browser.close();
  }
}
main().catch(e=>{console.error(e);process.exitCode=1});
