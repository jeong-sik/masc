const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path");
const {webkit}=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const {promisify}=require("node:util");
const execute=promisify(require("node:child_process").execFile);
const [origin,out]=process.argv.slice(2);
const record={source:process.env.SOURCE,frames:[],windows:[],errors:[],checks:[]};
function stats(seq){
  const values=seq.sort((a,b)=>a-b);
  return {n:seq.length,median:values[values.length>>1],p95:values[Math.floor(values.length*.95)],max:values.at(-1)};
}
async function main(){
  const browser=await webkit.launch();
  async function page(width,probe=false,proxied=false){
    const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height:960},serviceWorkers:"block"});
    await ctx.route("**/*",route=>{
      const req=route.request(),url=new URL(req.url());
      if(url.origin!==origin||!["GET","HEAD"].includes(req.method()))return route.abort();
      return route.continue();
    });
    if(probe)await ctx.addInitScript(()=>{
      window.cadence=[];
      let start=0,preview=0;
      const native=Object.getOwnPropertyDescriptor(WebSocket.prototype,"onmessage");
      Object.defineProperty(WebSocket.prototype,"onmessage",{...native,
        set(callback){
          if(!callback||!this.url.includes("/studio/"))return native.set.call(this,callback);
          return native.set.call(this,function(e){
            start=performance.now();preview=0;
            return callback.call(this,e);
          });
        }
      });
      const raster=CanvasRenderingContext2D.prototype.drawImage;
      CanvasRenderingContext2D.prototype.drawImage=function(...args){
        if(this.canvas.id!=="preview")return raster.apply(this,args);
        const t=performance.now();
        const value=raster.apply(this,args);
        preview+=performance.now()-t;
        return value;
      };
      const encode=HTMLCanvasElement.prototype.toBlob;
      HTMLCanvasElement.prototype.toBlob=function(callback,mime,quality){
        if(this.id!=="output")return encode.call(this,callback,mime,quality);
        const at=performance.now(),stamp=start,cost=preview;
        return encode.call(this,blob=>{
          const now=performance.now(),last=window.cadence.at(-1);
          if(blob&&stamp)window.cadence.push({at,draw:at-stamp,preview:cost,encode:now-at,gap:last?at-last.at:0,bytes:blob.size});
          callback(blob);
        },mime,quality);
      };
    });
    const p=await ctx.newPage();
    p.on("pageerror",err=>record.errors.push(err.message));
    p.setDefaultTimeout(17000);
    if(proxied)await p.routeWebSocket("**/studio/watch?*",s=>{s.connectToServer()});
    return {ctx,p};
  }
  const {ctx,p}=await page(1440,true);
  const status=async()=>{
    const response=await fetch(origin+"/studio/status?ch=main");
    const s=(await response.json()).transmission,o=s.output;
    assert.equal(o.state,"live");assert.equal(o.height,720);assert.equal(o.channels,2);
    return {at:performance.now(),clock:s.elapsed_ms,source:s.accepted,painted:s.painted,skipped:s.skipped,viewers:s.viewers,
      frames:o.frames,held:o.held_frames,slate:o.slate_frames,zero:o.silent_blocks,cap:o.input_fps_limit,
      late:o.max_encoder_late_ms,media:o.playlists.tv};
  };
  const measure=async(mode,seq)=>{
    const started=performance.now(),watch=[];
    if(mode!=="solo"&&mode!=="auto"){
      const viewer=await page(390,false,mode==="proxy");
      watch.push(viewer);
      await viewer.p.goto(origin+"/?ch=main&video=1");
      await viewer.p.waitForSelector("#studio-screen:visible");
    }
    if(["auto","both","proxy"].includes(mode)){
      const viewer=await page(320);
      watch.push(viewer);
      await viewer.p.goto(origin+"/?ch=main&video=auto");
      await viewer.p.waitForSelector("#studio-screen[aria-label]:visible");
      assert.equal(await viewer.p.locator("#studio-screen").evaluate(n=>n.width),960);
    }
    await p.waitForTimeout(1500);
    await p.evaluate(()=>window.cadence.length=0);
    const a=await status();
    const file=path.join(out,"sample-"+seq+".mp4");
    const recordClip=execute("ffmpeg",["-v","error","-nostdin","-xerror","-protocol_whitelist","http,tcp",
      "-f","hls","-live_start_index","-1","-i",origin+a.media,"-t","8","-c","copy",file],{timeout:28000});
    await Promise.all([recordClip,p.waitForTimeout(11000)]);
    const b=await status();
    const readings=await p.evaluate(()=>window.cadence);
    record.frames.push({seq,mode,readings});
    delete a.media;delete b.media;
    const seconds=(b.clock-a.clock)/1000;
    const rate=(x)=>Math.round(x*100)/100;
    const row={mode,seq,begin:a,end:b,delta:b.frames-a.frames,held:b.held-a.held,held_pct:rate(100*(b.held-a.held)/(b.frames-a.frames)),
       accepted:rate((b.source-a.source)/seconds),screens:rate((b.painted-a.painted)/seconds),skips:b.skipped-a.skipped,init_ms:a.at-started};
    for(const key of ["gap","draw","encode","preview","bytes"])row[key]=stats(readings.slice(1).map(v=>v[key]));
    record.windows.push(row);
    console.log(JSON.stringify(row));
    if(seq===0||seq===2)await p.screenshot({path:path.join(out,"sender-"+seq+".png")});
    await fs.writeFile(path.join(out,"profile.json"),JSON.stringify(record,null,2));
    assert(readings.length>=15&&b.frames-a.frames>=200&&b.zero===a.zero&&b.slate===a.slate);
    if(["monitor","both","proxy"].includes(mode))assert(b.painted>a.painted);
    for(const listener of watch)await listener.ctx.close();
  };
  try{
    await p.goto(origin+"/studio?ch=main");
    await p.click("#auto-toggle");
    await p.check("#hls-enable");
    await p.click("#toggle");
    await p.waitForSelector("body[data-sending]");
    await p.waitForSelector("#hls-tv[href]");
    const modes=["solo","monitor","both","proxy","auto","auto","proxy","both","monitor","solo"];
    for(const [i,label] of modes.entries())await measure(label,i);
    await p.click("#toggle");
    await p.waitForSelector("body:not([data-sending])");
    assert.deepEqual(record.errors,[]);
    for(const [i,label] of modes.entries()){
      const file=path.join(out,"sample-"+i+".mp4");
      const meta=JSON.parse((await execute("ffprobe",["-v","error","-threads","1","-count_frames","-show_entries","stream=codec_type,channels,width,height,nb_read_frames","-of","json",file])).stdout);
      const v=meta.streams.find(s=>s.codec_type==="video"),a=meta.streams.find(s=>s.codec_type==="audio");
      record.checks.push({i,label,v,a});
      assert.equal(v.width,1280);assert.equal(v.height,720);assert.equal(Number(v.nb_read_frames),192);
      assert(a.channels===2&&Number(a.nb_read_frames)>=374);
    }
  }finally{
    await fs.writeFile(path.join(out,"profile.json"),JSON.stringify(record,null,2));
    await ctx.close();await browser.close();
  }
}
main().catch(e=>{console.error(e);process.exitCode=1});
