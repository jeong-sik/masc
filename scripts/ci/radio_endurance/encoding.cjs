// One real browser per workflow, separate station and studio/monitor contexts for each window.
const engines = require('node:module').createRequire(process.cwd()+'/dashboard/package.json')('playwright')
const read = require('node:readline').createInterface({input:process.stdin})
const fs=require('node:fs/promises'), path=require('node:path'), assert=require('node:assert/strict')
const [dest,engine]=process.argv.slice(2)
async function serve(){
  const browser=await engines[engine].launch()
  let contexts=[],desk,watch,errors=[],seq
  console.log(JSON.stringify({version:browser.version()}))
  try{
    for await(const next of read){
      const q=JSON.parse(next)
      if(q.command==='done')break
      if(q.command==='start'){
        assert.equal(contexts.length,0)
        errors=[];seq=q.seq
        for(const width of q.extra?[1400,1152,960]:[1400,1152]){
          const ctx=await browser.newContext({viewport:{width,height:960},locale:'ko-KR',serviceWorkers:'block'})
          contexts.push(ctx)
          await ctx.route('**/*',route=>{
            const req=route.request()
            if(req.url()===q.origin+"/studio/encoder-probe.js")return route.fulfill({status:200,contentType:"application/javascript",body:q.method==="bitmap"?"let surface,context\nself.onmessage=async ({data:{bitmap,type,quality}})=>{\n  try{\n    if(!surface||surface.width!==bitmap.width||surface.height!==bitmap.height){\n      surface=new OffscreenCanvas(bitmap.width,bitmap.height)\n      context=surface.getContext(\"bitmaprenderer\",{alpha:false})\n    }\n    try{context.transferFromImageBitmap(bitmap)}finally{bitmap.close()}\n    self.postMessage(await surface.convertToBlob({type,quality}))\n  }catch(e){self.postMessage({error:e.message})}\n}":"let surface\nself.onmessage=async ({data:{bitmap,type,quality}})=>{\n  try{\n    if(!surface||surface.canvas.width!==bitmap.width||surface.canvas.height!==bitmap.height){\n      surface=new OffscreenCanvas(bitmap.width,bitmap.height).getContext(\"2d\",{alpha:false,willReadFrequently:true})\n    }\n    try{surface.drawImage(bitmap,0,0)}finally{bitmap.close()}\n    self.postMessage(await surface.canvas.convertToBlob({type,quality}))\n  }catch(error){self.postMessage({error:error.message})}\n}"})
            return new URL(req.url()).origin===q.origin&&req.method()==='GET'?route.continue():route.abort()
          })
          if(contexts.length===1){
            await ctx.addInitScript(method=>{
              const original=HTMLCanvasElement.prototype.toBlob
              let serial=0,stage,worker,active=false
              window.captures=[]
              window.testFrames=[]
              window.blocks=[]
              window.losses=[]
              if(PerformanceObserver.supportedEntryTypes.includes('longtask')){
                new PerformanceObserver(list=>{for(const e of list.getEntries())window.blocks.push(e.duration)}).observe({type:'longtask'})
              }
              async function compare(i,raw,blob){
                async function meta(f){
                  const data=new Uint8Array(await f.arrayBuffer())
                  const hash=new Uint8Array(await crypto.subtle.digest('SHA-256',data))
                  return {size:f.size,sha256:Array.from(hash,x=>x.toString(16).padStart(2,'0')).join('')}
                }
                window.testFrames.push({i,dom:await meta(await raw),candidate:await meta(blob)})
              }
              HTMLCanvasElement.prototype.toBlob=function(callback,type,quality){
                if(this.id!=="output") return original.call(this,callback,type,quality)
                const index=++serial
                const before=index<5?new Promise(resolve=>original.call(this,resolve,type,quality)):null
                const start=performance.now()
                let copied=start
                if(active)throw Error("overlap")
                active=true
                const deliver=file=>{
                  const end=performance.now()
                  active=false
                  if(!file||file.type!=="image/jpeg"){window.losses.push(index);callback(null);return}
                  if(before)compare(index,before,file)
                  window.captures.push([start,end,copied,file.size,index])
                  callback(file)
                }
                if(method==="dom"){
                  original.call(this,deliver,type,quality)
                  copied=performance.now()
                  return
                }
                if(method==="scratch"){
                  stage??=new OffscreenCanvas(this.width,this.height).getContext('2d',{alpha:false,willReadFrequently:true})
                  stage.drawImage(this,0,0)
                  stage.canvas.convertToBlob({type,quality}).then(deliver)
                  copied=performance.now()
                  return
                }
                if(!["bitmap","worker"].includes(method))throw Error(method)
                worker??=new Worker("/studio/encoder-probe.js")
                worker.onmessage=e=>deliver(e.data)
                createImageBitmap(this).then(bitmap=>{
                  worker.postMessage({bitmap,type,quality},[bitmap])
                  copied=performance.now()
                })
              }
            },q.method)
            desk=await ctx.newPage()
            desk.on('pageerror',e=>errors.push(e.message))
            await desk.goto(q.origin+'/studio?ch=main')
            await desk.check('#hls-enable')
            await desk.click('#toggle')
            await desk.waitForSelector('#hls-tv[href]')
          }else{
            watch=await ctx.newPage()
            watch.on('pageerror',e=>errors.push(e.message))
            await watch.goto(q.origin+'/?ch=main&video=1')
            await watch.waitForSelector('#studio-screen:visible')
          }
        }
        await desk.waitForTimeout(1100)
        await desk.waitForFunction(()=>window.testFrames.length===4)
        await desk.evaluate(()=>{window.captures.length=0;window.blocks.length=0})
        console.log(JSON.stringify({started:seq}))
      }
      if(q.command==='stop'){
        const {trace,checks,blocks,losses}=await desk.evaluate(()=>({trace:window.captures,checks:window.testFrames,blocks:window.blocks,losses:window.losses}))
        assert.deepEqual(losses,[])
        const proof=await watch.locator('#studio-screen').evaluate(t=>[t.width,t.height])
        assert(trace.length>200)
        await fs.writeFile(path.join(dest,seq+'-encoder.json'),JSON.stringify(trace))
        await watch.locator('#studio-screen').screenshot({path:path.join(dest,seq+'.png')})
        await desk.click('#toggle')
        await desk.waitForSelector('#hls-tv[href]',{state:'detached'})
        await Promise.all(contexts.map(c=>c.close()))
        contexts=[]
        assert.deepEqual(errors,[])
        console.log(JSON.stringify({ended:seq,checks,blocks,proof,errors}))
      }
    }
  }finally{
    for(const ctx of contexts)await ctx.close()
    await browser.close()
    read.close()
  }
}
serve().catch(e=>{console.error(e);process.exitCode=1})
