// One real browser per workflow, separate station and studio/monitor contexts for each window.
const engines = require('node:module').createRequire(process.cwd()+'/dashboard/package.json')('playwright')
const read = require('node:readline').createInterface({input:process.stdin})
const fs=require('node:fs/promises'), path=require('node:path'), assert=require('node:assert/strict')
const [dest,engine]=process.argv.slice(2)
async function serve(){
  const browser=await engines[engine].launch()
  let contexts=[],desk,watch,errors=[],seq,method
  console.log(JSON.stringify({version:browser.version()}))
  try{
    for await(const next of read){
      const q=JSON.parse(next)
      if(q.command==='done')break
      if(q.command==='start'){
        assert.equal(contexts.length,0)
        errors=[];seq=q.seq;method=q.method
        for(const width of q.extra?[1400,1152,960]:[1400,1152]){
          const ctx=await browser.newContext({viewport:{width,height:960},locale:'ko-KR',serviceWorkers:'block'})
          contexts.push(ctx)
          await ctx.route('**/*',route=>{
            const req=route.request()

            return new URL(req.url()).origin===q.origin&&req.method()==='GET'?route.continue():route.abort()
          })
          if(contexts.length===1){
            await ctx.addInitScript(method=>{
              const original=HTMLCanvasElement.prototype.toBlob
              let serial=0,active=false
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
              const bitmap=window.createImageBitmap
              const send=WebSocket.prototype.send
              const post=Worker.prototype.postMessage
              window.encoderStarts=0
              window.encoderEnds=0
              const Existing=window.Worker
              window.Worker=class extends Existing{
                constructor(url,opts){
                  super(url,opts)
                  if(opts?.name==="studio-jpeg") window.encoderStarts++
                }
                terminate(){ window.encoderEnds++; return super.terminate() }
              }
              function enter(canvas){
                if(active)throw Error("overlap")
                const index=++serial
                const before=index<5?new Promise(resolve=>original.call(canvas,resolve,"image/jpeg",.83)):null
                const start=performance.now()
                active={index,start,copied:start,before}
              }
              HTMLCanvasElement.prototype.toBlob=function(...args){
                if(this.id!=="output")return original.apply(this,args)
                if(method!=="dom")window.losses.push("fallback")
                enter(this)
                const result=original.apply(this,args)
                active.copied=performance.now()
                return result
              }
              window.createImageBitmap=function(canvas,...args){
                if(canvas.id==="output")enter(canvas)
                return bitmap.call(this,canvas,...args)
              }
              Worker.prototype.postMessage=function(...args){
                const result=post.apply(this,args)
                if(active&&args[0]?.frame)active.copied=performance.now()
                return result
              }
              WebSocket.prototype.send=function(file){
                const result=send.call(this,file)
                if(file instanceof Blob && new URL(this.url).pathname==="/studio/publish"){
                  const end=performance.now()
                  if(!active||file.type!=="image/jpeg"){window.losses.push("unexpected");return result}
                  const {start,copied,before,index}=active
                  active=null
                  if(before)compare(index,before,file)
                  window.captures.push([start,end,copied,file.size,index])
                }
                return result
              }
            },q.method)
            desk=await ctx.newPage()
            desk.on('pageerror',e=>errors.push(e.message))
            await desk.goto(q.origin+'/studio?ch=main')
            assert(await desk.isHidden('#encoder-choice'))
            await desk.check('#hls-enable')
            assert(!(await desk.isChecked('#separate-jpeg')))
            if(method==="worker"){
              await desk.check('#separate-jpeg')
              if(seq==="02")await desk.locator("#hls-choice").screenshot({path:path.join(dest,'choice.png')})
            }
            await desk.click('#toggle')
            await desk.waitForSelector('#hls-tv[href]')
            assert.equal(await desk.getAttribute("#encoder-state","data-mode"),method==="worker"?"separate":null)
            if(seq==="02")await desk.locator("#delivery").screenshot({path:path.join(dest,'encoder.png')})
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
        const lifecycle=await desk.evaluate(()=>[window.encoderStarts,window.encoderEnds,document.querySelector('#encoder-state').hidden,document.querySelector('#separate-jpeg').checked])
        assert.deepEqual(lifecycle,method==="worker"?[1,1,true,false]:[0,0,true,false])
        await Promise.all(contexts.map(c=>c.close()))
        contexts=[]
        assert.deepEqual(errors,[])
        console.log(JSON.stringify({ended:seq,checks,blocks,proof,errors,lifecycle}))
      }
    }
  }finally{
    for(const ctx of contexts)await ctx.close()
    await browser.close()
    read.close()
  }
}
serve().catch(e=>{console.error(e);process.exitCode=1})
