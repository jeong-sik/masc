const assert=require("node:assert/strict"),fs=require("node:fs/promises"),path=require("node:path");
const engines=require("node:module").createRequire(process.cwd()+"/dashboard/package.json")("playwright");
const {promisify}=require("node:util");
const execute=promisify(require("node:child_process").execFile);
const [hd,full,folder,engine]=process.argv.slice(2);
async function cycle(browser,origin,profile){
const out=path.join(folder,profile);
await fs.mkdir(out);
const solo=profile==="full-hd", W=solo?1920:1280, H=solo?1080:720, fps=solo?30:24;
const record={engine,profile,source:process.env.SOURCE,frames:[],windows:[],errors:[],checks:[]};
function stats(seq){
  const values=seq.sort((a,b)=>a-b);
  return {n:seq.length,median:values[values.length>>1],p95:values[Math.floor(values.length*.95)],max:values.at(-1)};
}
  record.browser=browser.version();
  async function page(width,probe=false,variant="control"){
    const ctx=await browser.newContext({locale:"ko-KR",viewport:{width,height:960},serviceWorkers:"block"});
    await ctx.route("**/*",route=>{
      const req=route.request(),url=new URL(req.url());
      if(url.origin!==origin||!["GET","HEAD"].includes(req.method()))return route.abort();
      return route.continue();
    });
    if(probe)await ctx.addInitScript(variant=>{
      window.cadence=[];
      window.hintState={requested:variant==="read",reported:null};
      if(variant==="read"){
        const context=HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext=function(kind,opts){
          if(this.id==="output"&&kind==="2d"){
            const pen=context.call(this,kind,{...opts,willReadFrequently:true});
            window.hintState.reported=pen.getContextAttributes?.()?.willReadFrequently??null;
            return pen;
          }
          return context.apply(this,arguments);
        };
      }
      window.previewCopies=0;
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
        if(args[0]?.id==="output"){
          window.previewCopies++;
        }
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
    },variant);
    const p=await ctx.newPage();
    p.on("pageerror",err=>record.errors.push(err.message));
    p.setDefaultTimeout(17000);

    return {ctx,p};
  }
  let p;
  const status=async()=>{
    const response=await fetch(origin+"/studio/status?ch=main");
    const s=(await response.json()).transmission,o=s.output;
    assert.equal(o.state,"live");assert.equal(o.height,H);assert.equal(o.channels,2);
    return {at:performance.now(),clock:s.elapsed_ms,source:s.accepted,painted:s.painted,skipped:s.skipped,viewers:s.viewers,
      frames:o.frames,held:o.held_frames,slate:o.slate_frames,zero:o.silent_blocks,cap:o.input_fps_limit,
      late:o.max_encoder_late_ms,media:o.playlists.tv};
  };
  const measure=async(mode,seq)=>{
    const started=performance.now(),watch=[];
    if(!solo){
      const viewer=await page(390);
      watch.push(viewer);
      await viewer.p.goto(origin+"/?ch=main&video=1");
      await viewer.p.waitForSelector("#studio-screen:visible");
    }
    if(!solo){
      const viewer=await page(1440);
      watch.push(viewer);
      await viewer.p.goto(origin+"/?ch=main&video=auto");
      await viewer.p.waitForSelector("#studio-screen[aria-label]:visible");
      assert.equal(await viewer.p.locator("#studio-screen").evaluate(n=>n.width),1920);
    }
    await p.waitForTimeout(1500);
    await p.evaluate(()=>{window.cadence.length=0;window.previewCopies=0});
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
    row.hint=await p.evaluate(()=>window.hintState);
    row.previewCopies=await p.evaluate(()=>window.previewCopies);
    if(!solo) row.motion=await watch[1].p.evaluate(()=>({width:document.querySelector("#studio-screen").width,title:document.querySelector("#studio-screen").getAttribute("aria-label")}));
    record.windows.push(row);
    console.log(JSON.stringify(row));
    if(seq<2)await p.screenshot({path:path.join(out,"sender-"+seq+".png")});
    await fs.writeFile(path.join(out,"profile.json"),JSON.stringify(record,null,2));
    assert(readings.length>=15&&b.frames-a.frames>=200&&b.zero===a.zero&&b.slate===a.slate);
    if(!solo)assert(b.painted>a.painted&&b.viewers===1);else assert.equal(b.viewers,0);
    for(const listener of watch)await listener.ctx.close();
  };
  // After the sender is stopped, compare fixed-time frames in the very same output contexts.
  async function samples(mode) {
    const labels={station:"MASC",channel:"MAIN",programme:"새벽 산책",title:"비가 그친 뒤",byline:"유진과 지호",tag:"방송 중",progress:.42};
    await p.evaluate(()=>document.fonts.ready.then(()=>true));
    for(const [name,w] of [["booth",1280],["rain",1920],["tide",960],["vinyl",1280]]){
      const file=await p.evaluate(async({name,w,labels})=>{
        const { booth }=await import("/studio/auto/booth.mjs");
        const { defaults,paintFrame }=await import("/studio/layers.mjs");
        const canvas=document.getElementById("output");
        canvas.width=w;canvas.height=w*9/16;
        const c=canvas.getContext("2d");
        paintFrame(c,{plate:name==="booth"?booth:name,label:"방송실"},{seconds:11.5,labels},defaults,false);
        const jpeg=await new Promise(resolve=>canvas.toBlob(resolve,"image/jpeg",.83));
        return await new Promise(resolve=>{
          const reader=new FileReader();
          reader.onload=()=>resolve(reader.result.split(",")[1]);
          reader.readAsDataURL(jpeg);
        });
      },{name,w,labels});
      assert(file.length>4000);
      await fs.writeFile(path.join(out,mode+"-"+name+".jpg"),Buffer.from(file,"base64"));
    }
  }
  try{
    const modes=solo?["read","control","control","read"]:["control","read","read","control","control","read"];
    for(const [i,label] of modes.entries()){
      const desk=await page(1440,true,label);
      p=desk.p;
      await p.goto(origin+"/studio?ch=main");
      await p.click("#auto-toggle");
    await p.check("#hls-enable");
    await p.click("#toggle");
    await p.waitForSelector("body[data-sending]");
    await p.waitForSelector("#hls-tv[href]");
    await measure(label,i);
    await p.click("#toggle");
    await p.waitForSelector("body:not([data-sending])");
      if(i<2&&!solo) await samples(label);
      await desk.ctx.close();
      assert.deepEqual(record.errors,[]);
    }
    for(const [i,label] of modes.entries()){
      const file=path.join(out,"sample-"+i+".mp4");
      const meta=JSON.parse((await execute("ffprobe",["-v","error","-threads","1","-count_frames","-show_entries","stream=codec_type,channels,width,height,nb_read_frames","-of","json",file])).stdout);
      const v=meta.streams.find(s=>s.codec_type==="video"),a=meta.streams.find(s=>s.codec_type==="audio");
      record.checks.push({i,label,v,a});
      assert.equal(v.width,W);assert.equal(v.height,H);assert.equal(Number(v.nb_read_frames),fps*8);
      assert(a.channels===2&&Number(a.nb_read_frames)>=374);
    }
  }finally{
    await fs.writeFile(path.join(out,"profile.json"),JSON.stringify(record,null,2));
  }
}
async function main(){
  const browser=await engines[engine].launch();
  try{
    await cycle(browser,hd,"hd");
    await cycle(browser,full,"full-hd");
  }finally{
    await browser.close();
  }
}
main().catch(e=>{console.error(e);process.exitCode=1});
