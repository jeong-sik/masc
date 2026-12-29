import assert from 'node:assert/strict'

const settle=page=>page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve())))))
async function observe(app){
 const handle=await app.evaluateHandle(root=>{
   const ac=new AbortController(),{signal}=ac
   let start,down,end,frames=[],phase={},timings={}
   globalThis.noteCost=name=>{if(start!==undefined&&!end)phase[name]=performance.now()-start}
   const collect=filtered=>{
    for(const e of filtered)if(down!==undefined&&e.startTime>=down-.1&&['pointerdown','pointerup','click'].includes(e.name))timings[e.name]=e.duration
   }
   const perf=globalThis.PerformanceObserver?.supportedEntryTypes?.includes('event')?new PerformanceObserver(a=>collect(a.getEntries())):null
   perf?.observe({type:'event',durationThreshold:16})
   const raf=()=>{
     frames.push(performance.now()-down)
     if(frames.length<6)requestAnimationFrame(raf)
   }
   window.addEventListener('pointerdown',e=>{down=e.timeStamp},{signal,capture:true,once:true})
   window.addEventListener('click',()=>{start=performance.now();requestAnimationFrame(raf)},{signal,capture:true,once:true})
   window.addEventListener('click',()=>{end=performance.now()},{signal,once:true})
   return async()=>{
     if(end===undefined)throw Error('Button did not dispatch a click')
     while(frames.length<6)await new Promise(requestAnimationFrame)
     if(perf){collect(perf.takeRecords());perf.disconnect()}
     ac.abort()
     globalThis.noteCost=undefined
     const el=key=>root.querySelector('[data-el='+key+']'),p=el('paper'),s=el('score')
     const r=p.getBoundingClientRect(),svg=p.querySelector('svg')
     return {cost:end-start,ack:frames[0],next:frames[1],frames,phase,timings,
      focused:document.activeElement===p,visible:!p.hidden&&!!p.clientWidth,source:!s.hidden&&!!s.clientWidth,
      ink:svg?.querySelectorAll('*').length??0,
      area:[r.x,r.y,p.clientWidth,p.clientHeight,p.scrollWidth,p.scrollHeight],
      original:[s.clientWidth,s.clientHeight,s.scrollWidth,s.scrollHeight],
      editorHidden:el('editor').hidden,top:p.scrollTop}
   }
 })
 return async()=>{try{return await handle.evaluate(f=>f())}finally{await handle.dispose()}}
}

export async function paperStudy(page,app,index){
 const el=key=>app.locator('[data-el="'+key+'"]')
 await el('recent').getByRole('button').first().click()
 await el('score').locator(':scope > svg').first().waitFor()
 await el('tracks').locator('.ms-track-lane canvas').nth(11).waitFor({state:'attached'})
 await page.evaluate(()=>document.fonts.ready)
 await settle(page)
 await page.addStyleTag({content:`
 html[data-keep-page] .music-studio .ms-edit-zone{position:relative}
 html[data-keep-page] .music-studio .ms-edit-zone .ms-editor[hidden]{
  display:flex!important;visibility:hidden;pointer-events:none;position:absolute;inset:0;contain:layout paint;overflow:hidden
 }
 html[data-keep-page] .music-studio .ms-editor[hidden] .ms-score-surface[hidden]{display:block!important}
 `})
 const order=[
  ['base','width','warm','both'],['width','both','base','warm'],
  ['both','warm','width','base'],['warm','base','both','width']
 ][index%4]
 await el('scoreView').click()
 await el('paper').locator('svg').first().waitFor({state:'attached'})
 await settle(page)
 const ref=await el('paper').evaluate(el=>[el.clientWidth,el.clientHeight,el.scrollWidth,el.scrollHeight])
 await el('sourceView').click()
 await settle(page)
 const orig=await el('score').evaluate(el=>[el.clientWidth,el.clientHeight,el.scrollWidth,el.scrollHeight])
 const source=await el('score').locator(':scope>svg').first().evaluateHandle(n=>n)
 const moves=[]
 try{
 for(const [sequence,mode] of [...order,...order.slice().reverse()].entries()){
   await page.evaluate(mode=>{
    window.skipReadingPaper=mode==='width'||mode==='both'
    document.documentElement.toggleAttribute('data-keep-page',mode==='both'||mode==='warm')
   },mode)
   // Open and cover once to establish exactly the desired hidden state.
   await el('scoreView').click()
   await settle(page)
   await el('sourceView').click()
   await settle(page)
   for(let i=0;i<2;i++)for(const target of ['scoreView','sourceView']){
     const finish=await observe(app)
     await el(target).click()
     const result=await finish()
     moves.push({mode,sequence,i,target,...result})
     if(target==='scoreView'){
      assert(result.focused&&result.visible&&!result.source&&result.ink>0)
      assert.deepEqual(result.area.slice(2),ref)
     }else{
      assert(result.source&&!result.visible&&result.editorHidden)
      assert.deepEqual(result.original,orig)
      assert.equal(await source.evaluate(n=>n.isConnected),true)
     }
   }
 }
 }finally{
   console.info('EDIT_COST '+JSON.stringify({index,ref,orig,moves},(_,v)=>typeof v==='number'?+v.toFixed(2):v))
   await source.dispose()
 }
}
