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
        for(const width of [1400,1152]){
          const ctx=await browser.newContext({viewport:{width,height:960},locale:'ko-KR',serviceWorkers:'block'})
          contexts.push(ctx)
          await ctx.route('**/*',route=>{
            const req=route.request()
            return new URL(req.url()).origin===q.origin&&req.method()==='GET'?route.continue():route.abort()
          })
          if(contexts.length===1){
            await ctx.addInitScript(slow=>{
              const original=HTMLCanvasElement.prototype.toBlob
              let serial=0
              window.captures=[]
              HTMLCanvasElement.prototype.toBlob=function(callback,...params){
                if(this.id!=="output") return original.call(this,callback,...params)
                const index=++serial
                const started=performance.now()
                return original.call(this,file=>{
                  const ready=performance.now()
                  const send=()=>{
                    window.captures.push([started,ready,performance.now(),file?.size,slow&&index%7===0])
                    callback(file)
                  }
                  if(slow&&index%7===0)setTimeout(send,Math.max(0,44-(ready-started)))
                  else send()
                },...params)
              }
            },q.slow)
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
        await desk.evaluate(()=>window.captures.length=0)
        console.log(JSON.stringify({started:seq}))
      }
      if(q.command==='stop'){
        const trace=await desk.evaluate(()=>window.captures)
        const proof=await watch.locator('#studio-screen').evaluate(t=>[t.width,t.height])
        assert(trace.length>200)
        await fs.writeFile(path.join(dest,seq+'-encoder.json'),JSON.stringify(trace))
        await watch.locator('#studio-screen').screenshot({path:path.join(dest,seq+'.png')})
        await desk.click('#toggle')
        await desk.waitForSelector('#hls-tv[href]',{state:'detached'})
        await Promise.all(contexts.map(c=>c.close()))
        contexts=[]
        assert.deepEqual(errors,[])
        console.log(JSON.stringify({ended:seq,proof,errors}))
      }
    }
  }finally{
    for(const ctx of contexts)await ctx.close()
    await browser.close()
    read.close()
  }
}
serve().catch(e=>{console.error(e);process.exitCode=1})
