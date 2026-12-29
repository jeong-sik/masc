import assert from 'node:assert/strict'
import { observeGesture } from './studio-gesture.mjs'

export async function sweep(target,where){
  await target.waitFor()
  await target.evaluate(n=>n.scrollIntoView({block:'center',inline:'nearest'}))
  for(const moving of [false,true]){
    const data=await target.evaluate(async(el,moving)=>{
      await document.fonts.ready
      el.scrollTop=0
      for(let k=0;k<8;k++)await new Promise(requestAnimationFrame)
      const end=el.scrollHeight-el.clientHeight, step=Math.min(end,36)
      const intervals=[],elapsed=[]
      let count=0
      const note=()=>count++
      el.addEventListener('scroll',note,{passive:true})
      const t0=await new Promise(requestAnimationFrame)
      let at=t0, last=performance.now(),wanted=0
      for(let n=1;n<=120;n++){
        if(moving&&end>0){
          wanted=end-Math.abs(n*step%(2*end)-end)
          el.scrollTop=wanted
        }
        const t=await new Promise(requestAnimationFrame)
        const now=performance.now()
        intervals.push(+(t-at).toFixed(2))
        elapsed.push(+(now-last).toFixed(2))
        at=t;last=now
      }
      await new Promise(requestAnimationFrame)
      el.removeEventListener('scroll',note)
      return {moving,count,step,end,view:el.clientHeight,wanted,top:el.scrollTop,visible:document.visibilityState,intervals,elapsed}
    },moving)
    console.info('SCROLL_120 '+JSON.stringify({where,...data}))
    assert.equal(data.visible,'visible')
    assert(data.view>0&&data.intervals.length===120)
    if(data.end<=0){console.info('SCROLL_FITS '+where);break}
    if(moving)assert(data.count>0)
    assert(Math.abs(data.wanted-data.top)<=2)
  }
  await target.evaluate(node=>{node.scrollTop=0})
}

export async function musicStream(page,app,mode){
 const el=name=>app.locator('[data-el="'+name+'"]')
 await el('recent').getByRole('button').first().click()
 await el('score').locator('svg').first().waitFor()
 await page.waitForFunction(()=>!document.querySelector('[data-el=document][aria-busy=true]'))
 const frames=async()=>page.evaluate(async()=>{for(let k=0;k<6;k++)await new Promise(requestAnimationFrame)})
 await frames()
 const toggle=el('toggleTracks')
 if(mode!=='detail'){
   await sweep(el('score'),mode+'-original')
   await sweep(el('tracks'),mode+'-tracks')
   await el('scoreView').click()
   await el('paper').locator('[data-part=staff][data-note-id]').first().waitFor({state:'attached'})
   await sweep(el('paper'),mode+'-paper')
   return
 }
 await page.evaluate(()=>{
   const b=document.createElement('button')
   b.id='reference'
   b.textContent='No action'
   b.style.cssText='position:fixed;top:120px;right:50px;z-index:9000;background:white;color:black;padding:6px'
   document.body.append(b)
 })
 const sample=[]
 for(const which of ['quiet','switch','switch','quiet','switch','quiet','quiet','switch']){
   for(let n=0;n<8;n++){
     const target=which==='quiet'?page.locator('#reference'):toggle
     await target.scrollIntoViewIfNeeded()
     await frames()
     await page.evaluate(()=>{window.__panelPhases=[]})
     const get=await observeGesture(target)
     await target.click()
     await frames()
     const metric=await get()
     const phases=await page.evaluate(()=>window.__panelPhases)
     const dispatch=['pointerdown','pointerup','click'].flatMap(t=>metric.dispatch[t]??[]).reduce((a,b)=>a+b,0)
     const tag=which==='quiet'?which:(n%2?'expand':'collapse')
     sample.push({tag,dispatch:+dispatch.toFixed(1),near:metric.span==null?null:+metric.span.toFixed(1),paint:metric.toPaint?.click??null,gaps:metric.gaps.map(x=>+x.toFixed(1)),phases})
     if(which==='switch')assert.equal(await toggle.getAttribute('aria-expanded'),String(n%2===1))
   }
 }
 console.info('TOGGLE_PHASES '+JSON.stringify({sample}))
}
