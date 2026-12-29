import assert from 'node:assert/strict'
import { setTimeout as pause } from 'node:timers/promises'
import { observeGesture } from './studio-gesture.mjs'

// The fixture has a 360 x 276 drawing and a 312 x 51 title at (24,76).
// Sample the browser clock, without reading layout or writing to the sheet.
async function watch(primary,scale,heading) {
  const data=await primary.evaluateHandle((root,{scale,heading})=>{
    const inputs=[], commits=[],frames=[]
    const listeners=new AbortController()
    const events={signal:listeners.signal,capture:true}
    const now=()=>performance.now()
    let down, start, up, last
    const values=()=>root.querySelector('.db-move-box')?.style.translate
    const read=()=>{
      const axes=root.querySelector('.db-drag-at')?.textContent.trim().split(/\s+/)
      if(!axes)return null
      const data=[...document.querySelectorAll('.db-geometry data')].map(e=>Number(e.textContent))
      return data[0]===Number(axes[1])&&data[1]===Number(axes[3])
    }
    let frame
    const sample=()=>{
      const same=read()
      if(same!==null)frames.push(+same)
      frame=requestAnimationFrame(sample)
    }
    frame=requestAnimationFrame(sample)
    const see=new MutationObserver(()=>{
      if (up!==undefined || !inputs.length) return
      const translate=values()
      if(!translate || last===translate)return
      const pair=translate.split(' ').map(v=>parseFloat(v))
      last=translate
      if(!pair[0]&&!pair[1])return
      const instant=now()
      const n=inputs.findLastIndex(([x,y])=>x===pair[0]&&y===(pair[1]??0))
      const tag=root.querySelector('.db-drag-at')
      const axes=tag?.textContent?.trim().split(/\s+/)
      const mismatch=tag && !(Number(axes[1])===heading.x+pair[0]/scale && Number(axes[3])===heading.y+(pair[1]??0)/scale)
      commits.push([pair[0],pair[1]??0,n,n<0?null:instant-inputs[n][2],instant,tag?mismatch?0:1:null,Number(read())])
    })
    see.observe(root,{subtree:true,attributes:true,childList:true,attributeFilter:['style']})
    window.addEventListener('pointerdown',e=>{
      if(!root.contains(e.target))return
      down={x:e.clientX,y:e.clientY}
      start=now()
      last=values()
    },events)
    window.addEventListener('pointermove',e=>{
      if(!down||up!==undefined)return
      inputs.push([e.clientX-down.x,e.clientY-down.y,now()])
    },events)
    window.addEventListener('pointerup',()=>{up=now()},events)
    return ()=>{
      listeners.abort();see.disconnect();cancelAnimationFrame(frame)
      return {elapsed:up-start,inputs,commits,frames}
    }
  },{scale,heading})
  return async()=>{try{return await data.evaluate(f=>f())}finally{await data.dispose()}}
}

const next=page=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))))


async function steady({page,number,zoom,primary,centre,coords,waitForPiece,studio,readings}){
 const scale=zoom/100
 const order=[
 ['rest','label','fixed','both'],['label','both','rest','fixed'],
 ['both','fixed','label','rest'],['fixed','rest','both','label']
 ][Math.floor(number/2)%4]
 const baseline=[24,76]
 const sequence=[...order,...order.slice().reverse()]
 for(const [round,mode] of sequence.entries()){
   await page.evaluate(mode=>{
    globalThis.noDragReadout=mode==='label'
    document.querySelector('#extra')?.remove()
    document.querySelector('#glass')?.remove()
    if(mode==='fixed'){
      const extra=document.createElement('style')
      extra.id='extra'
      extra.textContent='.db-geometry data{display:inline-block;inline-size:3ch;block-size:1.3em;vertical-align:bottom;contain:strict;}'
      document.head.append(extra)
    }
    if(mode==='rest'){
      const glass=document.createElement('div')
      glass.id='glass'
      glass.style.cssText='position:fixed;inset:0;z-index:2147483646;cursor:default;'
      document.body.append(glass)
    }
   },mode)
   await next(page)
   assert.deepEqual(await coords(),baseline)
   const [x,y]=await centre(),shift={x:12*scale,y:72*scale}
   await page.mouse.move(x,y)
   await next(page)
   const handle=await page.evaluateHandle(()=>{
     const log={input:[],handler:[],frame:[],wall:[],loads:[]}
     const group=new AbortController(),signal=group.signal
     let start,at,frame
     const node=document.querySelector('.db-inspect-head')
     const before=document.querySelector('img.db-page')
     const ro=new ResizeObserver(entries=>{if(start)log.loads.push(...entries.map(e=>[e.target===node?'details':'picture',e.contentRect.width,e.contentRect.height]))})
     ro.observe(node);ro.observe(before)
     const cb=t=>{
       if(start!==undefined){log.frame.push(t);log.wall.push(performance.now())}
       frame=requestAnimationFrame(cb)
     }
     window.addEventListener('pointerdown',e=>{
       start=performance.now()
       frame=requestAnimationFrame(cb)
     },{capture:true,signal})
     window.addEventListener('pointermove',e=>{
       if(start===undefined)return
       at=performance.now()
       log.input.push(at)
     },{capture:true,signal})
     window.addEventListener('pointermove',e=>{
       if(at===undefined)return
       log.handler.push(performance.now()-at)
       at=undefined
     },{signal})
     return ()=>{cancelAnimationFrame(frame);group.abort();ro.disconnect();return log}
   })
   let timings,position,label
   try{
     await page.mouse.down()
     const zero=performance.now()
     for(let i=1;i<=24;i++){
       const until=zero+i*1000/60-performance.now()
       if(until>0)await pause(until)
       await page.mouse.move(x+Math.round(shift.x*i/24),y+Math.round(shift.y*i/24))
     }
     await next(page)
     timings=await handle.evaluate(f=>f())
     if(mode!=='rest')await waitForPiece(page,shift)
     label=await page.locator('.db-drag-at').allTextContents()
     position=await coords()
     if(mode!=='rest')await page.keyboard.press('Escape')
   }finally{await handle.dispose();await page.mouse.up()}
   await next(page)
   const final=await coords()
   const sends=studio.calls.filter(a=>a.kind==='pin').length
   console.info('RHYTHM '+JSON.stringify({number,zoom,mode,round,timings,position,label,final,sends,reads:readings.length},(_,v)=>typeof v==='number'?+v.toFixed(3):v))
   assert.equal(sends,0);assert.equal(readings.length,1)
   assert.deepEqual(final,baseline)
   assert.deepEqual(position,['both','fixed'].includes(mode)?[36,148]:baseline)
   if(mode==='rest')assert.equal(label.length,0)
   else assert.deepEqual(label[0].trim().split(/\s+/),['X','36','Y','148'])
   assert.equal(timings.input.length,24)
   assert.equal(timings.handler.length,24)
 }
}

export async function readMove({page,trial,primary,card,press,board,readings,studio,waitForPiece,capture}){
 const {number,variant,zoom,cancel}=trial, {heading,shot}=card
 const scale=zoom/100
 const picture=primary.locator('img.db-page')
 const selected=board.getByRole('region',{name:'요소 속성'})
 const proposal=board.getByRole('group',{name:'배치와 부품 제안'})
 const coords=()=>selected.locator('.db-geometry data').evaluateAll(nodes=>nodes.map(n=>Number(n.textContent)))
 const centre=async()=>{
  const box=await picture.boundingBox()
  return [Math.round(box.x+(heading.x+heading.w/2)*scale),Math.round(box.y+(heading.y+heading.h/2)*scale)]
 }
 await press('확대 '+zoom+'%')
 await page.evaluate(()=>document.fonts.ready)
 await picture.scrollIntoViewIfNeeded()
 const xy=await centre()
 if(trial.gate){
   const phase=trial.phase,[x,y]=xy
   const response=page.waitForResponse(r=>r.request().method()==='POST'&&r.url().endsWith('/api/v1/lane-addons/operator')&&r.request().postDataJSON()?.arguments?.action?.kind==='elements',{timeout:4500})
   try{
    await page.mouse.move(x,y)
    if(phase==='left'){
      await page.mouse.move(4,4)
    }else{
      await page.mouse.down()
      await page.mouse.move(x+12*scale,y+72*scale)
      if(phase==='escaped')await page.keyboard.press('Escape')
    }
    assert.equal(await primary.locator('.db-move-box,.db-selection-box').count(),0)
    trial.gate.resolve()
    await (await response).finished()
    await next(page)
    if(phase==='held'){
      await waitForPiece(page,{x:12*scale,y:72*scale})
      const text=await primary.locator('.db-drag-at').textContent({timeout:2000})
      assert.deepEqual(text.trim().split(/\s+/),['X','36','Y','148'])
      assert.equal(await proposal.count(),0)
      await page.keyboard.press('Escape')
    }
   }finally{
     trial.gate.resolve()
     if(phase!=='left')await page.mouse.up()
   }
   await next(page)
   assert.equal(await primary.locator('.db-move-box,.db-selection-box').count(),0)
   assert.equal(await proposal.count(),0)
   assert.equal(studio.calls.filter(a=>a.kind==='pin').length,0)
   assert.equal(readings.length,1)
   console.info('LATE_HIT '+JSON.stringify({zoom,phase,reads:readings.length}))
   return
 }
 await page.mouse.move(...xy)
 await primary.locator('.db-selection-box[data-over]').waitFor({timeout:4500})
 assert.equal(readings.length,1)
 console.info('FIRST_HOVER '+JSON.stringify({variant,number,zoom,hover:1,readings:readings.length,position:xy}))
 await page.mouse.click(...xy)
 await selected.getByRole('button',{name:heading.reads,pressed:true}).waitFor({timeout:4000})
 await next(page)
 const origin=[heading.x,heading.y]
 assert.deepEqual(await coords(),origin)
 if(variant==='clock')return steady({page,number,zoom,primary,centre,coords,waitForPiece,studio,readings})
 const [x,y]=await centre(),shift={x:12*scale,y:72*scale},target=[heading.x+12,heading.y+72]
 await page.mouse.move(x,y)
 const stop=await watch(primary,scale,heading)
 const finish=await observeGesture(primary)
 await page.mouse.down()
 let pending,css,summary
 try{
   const zero=performance.now()
   for(let i=1;i<=24;i++){
     const until=zero+i*1000/60-performance.now()
     if(until>0)await pause(until)
     await page.mouse.move(x+Math.round(shift.x*i/24),y+Math.round(shift.y*i/24))
   }
   await next(page)
   summary=await finish()
   css=await stop()
   await waitForPiece(page,shift)
   pending=await coords()
   assert.equal(await proposal.count(),0)
   if(number<2)await capture(page,'desktop-design-float-'+(zoom===50?'half':'full'))
   if(cancel)await page.keyboard.press('Escape')
 }finally{await page.mouse.up()}
 if(!cancel)await proposal.getByRole('status').getByText(heading.reads).waitFor({timeout:4000})
 await next(page)
 const final=await coords(),sends=studio.calls.filter(a=>a.kind==='pin').length
 console.info('DIRECT '+JSON.stringify({...trial,summary,css,pending,final,sends,reads:readings.length},(_,v)=>typeof v==='number'?+v.toFixed(3):v))
 assert.equal(sends,0)
 assert.deepEqual(final,cancel?origin:target)
 assert.deepEqual(pending,variant==='idle'?origin:target)
 assert(css.commits.every(t=>t[5]===1))
 if(variant!=='idle')assert(css.frames.length>0&&css.frames.every(Boolean),'Frame shows stale coordinates')
}
