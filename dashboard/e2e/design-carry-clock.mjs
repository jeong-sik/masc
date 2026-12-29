import assert from 'node:assert/strict'
import { setTimeout as pause } from 'node:timers/promises'
import { observeGesture } from './studio-gesture.mjs'

// The fixture has a 360 x 276 drawing and a 312 x 51 title at (24,76).
// Sample the browser clock, without reading layout or writing to the sheet.
async function watch(primary,scale,heading) {
  const data=await primary.evaluateHandle((root,{scale,heading})=>{
    const inputs=[], commits=[]
    const listeners=new AbortController()
    const events={signal:listeners.signal,capture:true}
    const now=()=>performance.now()
    let down, start, up, last
    const values=()=>root.querySelector('.db-move-box')?.style.translate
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
      commits.push([pair[0],pair[1]??0,n,n<0?null:instant-inputs[n][2],instant,tag?mismatch?0:1:null])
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
      listeners.abort();see.disconnect()
      return {elapsed:up-start,inputs,commits}
    }
  },{scale,heading})
  return async()=>{try{return await data.evaluate(f=>f())}finally{await data.dispose()}}
}

const next=page=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))))

async function traceDecisions(page) {
  await page.evaluate(()=>{
    let kind
    const records=[]
    const register=(name,source)=>{
      const t=performance.now()
      kind={name,t,source:source?.className,calls:[]}
      records.push(kind)
    }
    for(const name of ['pointerup','click']){
      window.addEventListener(name,e=>register(name,e.target),true)
      window.addEventListener(name,e=>{if(kind){kind.duration=performance.now()-kind.t;kind=undefined}})
    }
    function track(object,name) {
      const desc=Object.getOwnPropertyDescriptor(object,name)
      if(!desc?.configurable)return
      const property=desc.get?'get':'value'
      const before=desc[property]
      if(typeof before!=='function')return
      Object.defineProperty(object,name,{...desc,[property]:function(...args){
        const record=kind
        if(!record)return before.apply(this,args)
        const start=performance.now()
        const v=before.apply(this,args)
        const end=performance.now()
        if(end>start+.09||name==='focus'||name==='scrollIntoView'){
          const who=typeof this.className==='string'?this.className.slice(0,58):this.localName||''
          record.calls.push([name,who,start-record.t,end-start])
        }
        return v
      }})
    }
    track(HTMLElement.prototype,'focus')
    for(const metric of ['scrollIntoView','getBoundingClientRect','getClientRects','clientHeight','clientWidth','scrollTop','scrollLeft','scrollHeight','scrollWidth'])track(Element.prototype,metric)
    for(const metric of ['offsetTop','offsetLeft','offsetHeight','offsetWidth'])track(HTMLElement.prototype,metric)
    window.studyEvents=records
  })
}

// Use hit testing at each animation frame. Do not use Playwright's automatic click retry.
async function readyToPress(page,names) {
  const stop=await page.evaluateHandle(names=>{
    let finish
    const ready=new Promise(done=>{finish=done})
    window.addEventListener('click',()=>{
      const start=performance.now()
      let frame=0
      const results={}
      const sample=()=>{
        frame++
        for(const [key,selector] of Object.entries(names)){
          if(results[key]?.reach!==undefined)continue
          const el=document.querySelector(selector)
          if(!el)continue
          const rect=el.getBoundingClientRect()
          const hit=rect.width&&rect.height&&el.contains(document.elementFromPoint(rect.x+rect.width/2,rect.y+rect.height/2))
          const t=performance.now()-start
          const item=results[key]??=( {frame,seen:t,firstHit:!!hit,state:getComputedStyle(el).pointerEvents} )
          if(hit){item.reach=t;item.readyFrame=frame}
        }
        if(frame===90||Object.keys(names).every(k=>results[k]?.reach!==undefined))finish(results)
        else requestAnimationFrame(sample)
      }
      requestAnimationFrame(sample)
    },{once:true,capture:true})
    return ()=>ready
  },names)
  return async()=>{try{return await stop.evaluate(f=>f())}finally{await stop.dispose()}}
}

export async function exercise({page,trial,primary,card,press,board,readings,studio,waitForPiece,capture}) {
  const {heading,shot}=card
  const {number,zoom,first,variant}=trial
  const scale=zoom/100
  const image=primary.locator('img.db-page')
  const props=board.getByRole('region',{name:'요소 속성'})
  const proposed=board.getByRole('group',{name:'배치와 부품 제안'})
  const coords=()=>board.locator('.db-geometry data').evaluateAll(nodes=>nodes.map(n=>Number(n.innerText)))
  const sends=()=>studio.calls.filter(a=>a.kind==='pin').length
  await press('확대 '+zoom+'%')
  const options=await readyToPress(page,{list:'.db-pick-sheet select'})
  await press('요소 속성')
  await board.getByRole('combobox',{name:'시안 1 요소 선택'}).locator('option[value="'+heading.mark+'"]').waitFor({state:'attached'})
  const list=await options()
  await press('요소 속성')
  await page.evaluate(()=>document.fonts.ready.then(()=>undefined))
  await image.scrollIntoViewIfNeeded()
  const mid=async()=>{
    const box=await image.boundingBox()
    assert(Math.abs(box.width/shot.width-scale)<0.001)
    return [Math.round(box.x+(heading.x+heading.w/2)*scale), Math.round(box.y+(heading.y+heading.h/2)*scale)]
  }
  const ready=async()=>{
    await image.scrollIntoViewIfNeeded()
    const xy=await mid()
    await page.mouse.move(...xy)
    await primary.locator('.db-selection-box[data-over]').waitFor({timeout:5000})
    await next(page)
    return xy
  }
  const choose=async(xy)=>{
    const hits=await readyToPress(page,{move:'.db-arrange-toggle',note:'.db-pin-editor .db-words',preset:'.db-ready-word'})
    const record=await page.evaluateHandle(()=>{
      let clicked,at
      const writing=new MutationObserver(()=>{
        if(clicked!==undefined&&at===undefined&&document.querySelectorAll('.db-geometry data').length===2)at=performance.now()
      })
      writing.observe(document.querySelector('.db-room'),{subtree:true,childList:true})
      window.addEventListener('click',()=>{clicked=performance.now()},{capture:true,once:true})
      return ()=>{writing.disconnect();return at-clicked}
    })
    const end=await observeGesture(primary)
    await page.mouse.click(...xy)
    await props.getByRole('button',{name:heading.reads,pressed:true}).waitFor()
    await next(page)
    const cost=await end()
    const dom=await record.evaluate(f=>f())
    await record.dispose()
    assert.deepEqual(await coords(),[heading.x,heading.y])
    return {dispatch:cost.dispatch.click,dom,hits:{...list,...await hits()}}
  }
  await traceDecisions(page)
  for(const kind of first==='direct'?['direct','handle']:['handle','direct']){
    await page.evaluate(()=>window.studyEvents.length=0)
    let [x,y]=await ready()
    let click=null
    if(kind==='handle'){
      click=await choose([x,y])
      await press('배치·부품 제안')
      const grip=primary.getByRole('button',{name:'선택한 요소 이동'})
      await grip.and(page.locator(':focus')).waitFor()
      await next(page)
      const rect=await grip.boundingBox()
      x=Math.round(rect.x+rect.width/2);y=Math.round(rect.y+rect.height/2)
      await page.mouse.move(x,y)
    }
    const shift={x:12*scale,y:72*scale}
    const stop=await watch(primary,scale,heading)
    const finish=await observeGesture(primary)
    await page.mouse.down()
    try{
      const zero=performance.now()
      for(let i=1;i<=24;i++){
        const until=zero+i*1000/60-performance.now()
        if(until>0)await pause(until)
        await page.mouse.move(x+Math.round(shift.x*i/24),y+Math.round(shift.y*i/24))
      }
    }finally{await page.mouse.up()}
    const summary=await finish()
    const css=await stop()
    await proposed.getByRole('status').getByText(heading.reads).waitFor({timeout:5000})
    await waitForPiece(page,shift)
    const final=await coords()
    assert.deepEqual(final,[heading.x+12,heading.y+72])
    assert.equal(readings.length,1)
    assert.equal(sends(),0)
    const trace=await page.evaluate(()=>window.studyEvents.map(({name,duration,source,calls})=>({name,duration,source:typeof source==='string'?source:'',calls})))
    console.info('CARRY_CLOCK '+JSON.stringify({number,zoom,first,kind,variant,css,summary,click,final,trace,reads:readings.length,sends:sends()},
      (_,v)=>typeof v==='number'?Number(v.toFixed(3)):v))
    if(kind==='direct')assert(css.commits.length&&css.commits.every(m=>m[5]===1),'Displayed coordinates should follow each translated piece')
    if(click){
      for(const k of ['list','move','note'])assert(click.hits[k]?.firstHit, k+' is ready on the first frame')
      assert(click.hits.preset?.firstHit===false&&click.hits.preset.reach>=175,'A fast second tap cannot send a preset')
    }
    if(number===0)await capture(page,'desktop-design-'+variant+'-'+kind+'-end')
    await press('그만두기')
    await props.waitFor({state:'detached'})
  }
  if(number<2) {
    const [x,y]=await ready()
    await page.mouse.down()
    try{
      await page.mouse.move(x+12*scale,y+72*scale,{steps:8})
      await waitForPiece(page,{x:12*scale,y:72*scale})
      const tag=await primary.evaluate(el=>{
        const label=el.querySelector('.db-drag-at'),pic=el.querySelector('.db-page').getBoundingClientRect()
        const box=label.getBoundingClientRect(),em=parseFloat(getComputedStyle(label).fontSize)
        return {dx:box.left-pic.left,dy:box.top-pic.top,em,w:pic.width,h:pic.height,inside:box.right<=pic.right+1&&box.bottom<=pic.bottom+1}
      })
      console.info('PREVIEW_RECT '+JSON.stringify({zoom,variant,tag}))
      assert(tag.inside&&Math.abs(tag.dx-Math.max(0,Math.min(36*scale,tag.w-12*tag.em)))<1, 'Keep the moving X and Y label in the drawing')
      assert(Math.abs(tag.dy-Math.max(0,Math.min(148*scale-2.4*tag.em,tag.h-2*tag.em)))<1, 'Position the label above the moving box')
      if(variant==='live')await capture(page,'desktop-design-float-'+(zoom===50?'half':'full'))
      await page.keyboard.press('Escape')
    }finally{await page.mouse.up()}
    assert.equal(await primary.locator('.db-drag-at').count(),0)
    assert.equal(await proposed.count(),0)
    assert.equal(sends(),0)
  }
  // An independent, fresh press on the pin after the timing samples.
  // The in-page studio and chat fixtures handle every API call.
  if(number===0){
    await choose(await ready())
    const pin=primary.locator('.db-pin[data-in-hand="true"]')
    assert(await pin.evaluate(el=>el===document.activeElement))
    await page.evaluate(()=>{
      window.recent=[]
      window.addEventListener('keydown',e=>{
        if(e.key==='Enter')window.recent.push({repeat:e.repeat,pin:e.target.matches('.db-pin'),preset:e.target.matches('.db-ready-word')})
      }, true)
    })
    await page.keyboard.down('Enter')
    try{
      await page.keyboard.down('Enter')
      await next(page)
    }finally{await page.keyboard.up('Enter')}
    await next(page)
    const keys=await page.evaluate(()=>window.recent)
    console.info('HELD_PRESET '+JSON.stringify({keys,sends:sends(),note:await props.count()}))
    assert.deepEqual(keys,[{repeat:false,pin:true,preset:false},{repeat:true,pin:false,preset:true}])
    assert.equal(sends(),0)
    assert.equal(await props.count(),1)
    await page.keyboard.press('Enter')
    await primary.locator('button.db-pin[data-way=kept]').waitFor({timeout:5000})
    assert.equal(sends(),1)
    const message=studio.calls.find(a=>a.kind==='pin')
    assert.equal(message.say,'더 크게')
    console.info('PRESET_CONFIRMED '+JSON.stringify({separatePress:true,sends:sends(),say:message.say}))
  }
}
