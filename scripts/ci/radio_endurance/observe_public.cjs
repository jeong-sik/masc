// Observe the visual on a public receiver. No listen gesture, media request,
// studio visit, outbound action, or access to the private fixture.
const fs=require("node:fs/promises"),path=require("node:path"),assert=require("node:assert/strict");
const hash=v=>require("node:crypto").createHash("sha256").update(v).digest("hex");
module.exports=async function inspect(browser,out,origin){
  assert.equal(hash(origin),"f12f42b1ba59641a0773207dde604fbc551b7155665b55764f7f743e60b21999");
  const row={at:new Date().toISOString(),version:browser.version(),allowed:[],refused:0,errors:[],sockets:0,writes:0};
  const ctx=await browser.newContext({viewport:{width:1320,height:940},locale:"ko-KR",permissions:[],serviceWorkers:"block"});
  try {
    await ctx.route("**/*",r=>{
      const q=r.request(),u=new URL(q.url());
      if(q.method()!=="GET")row.writes++;
      const file=/^\/[a-z0-9_]+\.(m?js|css|svg)$/.test(u.pathname);
      const page=["/","/on-air","/station"].includes(u.pathname);
      if(q.method()!=="GET"||u.origin!==origin||q.resourceType()==="media"||!(file||page)){row.refused++;return r.abort()}
      row.allowed.push(u.pathname);return r.continue();
    });
    await ctx.routeWebSocket(/.*/,s=>{row.sockets++;return s.close()});
    const p=await ctx.newPage();
    p.setDefaultTimeout(10500);
    p.on("pageerror",e=>row.errors.push(e.name));
    p.on("response",res=>{
      if(new URL(res.url()).pathname==="/station"){
        row.pkg=res.headers()["x-radio-package"];row.site=res.headers()["x-radio-site"];row.receiver=res.headers()["x-radio-receiver"];
      }
    });
    const start=performance.now();
    const response=await p.goto(origin+"/?ch=main&video=auto",{waitUntil:"domcontentloaded",timeout:18000});
    row.status=response.status();assert.equal(row.status,200);
    const id="#studio-screen";
    await p.waitForSelector(id+"[aria-label]:visible");
    row.firstReadMs=Math.round(performance.now()-start);
    async function observe(label){
      const result=await p.locator(id).evaluate(async el=>{
        const tile=document.createElement("canvas");tile.width=96;tile.height=32;
        const c=tile.getContext("2d",{willReadFrequently:true}),frames=[];
        const section=[0,el.height*.16,el.width,el.height*.30];
        for(let i=0;i<10;i++){
          c.drawImage(el,...section,0,0,tile.width,tile.height);
          frames.push(c.getImageData(0,0,tile.width,tile.height).data);
          await new Promise(r=>setTimeout(r,135));
        }
        const sums=frames.slice(1).map((f,i)=>f.reduce((s,v,k)=>s+Math.abs(v-frames[i][k]),0));
        const crop=document.createElement("canvas");
        crop.width=el.width;crop.height=Math.round(section[3]);
        crop.getContext("2d").drawImage(el,...section,0,0,crop.width,crop.height);
        return {width:el.width,height:el.height,difference:sums,changed:sums.filter(q=>q>0).length,crop:crop.toDataURL().split(",")[1]};
      });
      await fs.writeFile(path.join(out,label+".png"),Buffer.from(result.crop,"base64"));
      delete result.crop;return result;
    }
    row.picture=await observe("public-wide");
    assert.equal(row.picture.width,1920);
    assert(!await p.isVisible("#studio-link")&&!await p.isVisible("#studio-watch"));
    await p.click("#air-screen");await p.waitForSelector(id,{state:"hidden"});
    await p.setViewportSize({width:390,height:844});
    await p.click("#air-screen");
    await p.waitForSelector(id+"[aria-label]:visible");
    row.narrow=await observe("public-narrow");
    assert.equal(row.narrow.width,960);
    row.audioPlaying=await p.locator("audio,video").evaluateAll(els=>els.filter(e=>!e.paused).length);
    assert(row.picture.changed>0&&row.narrow.changed>0);
    assert(!row.audioPlaying&&!row.sockets&&!row.errors.length&&row.pkg&&row.allowed.includes("/on-air"));
    row.passed=true;
  } catch(e) {row.failure=e.name;row.passed=false}
  finally {
    await ctx.close();
    await fs.writeFile(path.join(out,"public.json"),JSON.stringify(row,null,2));
    console.error("public receiver",JSON.stringify({...row,allowed:row.allowed.length}));
  }
}
