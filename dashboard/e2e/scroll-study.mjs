import assert from 'node:assert/strict'

export function sequence(modes) {
 const rows=[]
 for(let j=0;j<4;j++){
   const spin=(j>>1)*Math.ceil(modes.length/2)
   const r=modes.slice(spin).concat(modes.slice(0,spin))
   rows.push(...(j%2?r.reverse():r))
 }
 return rows
}

export async function sampleScore(page,app,mode,n){
 const el=name=>app.locator('[data-el="'+name+'"]')
 const container=el('score')
 const first=el('recent').getByRole('button').first()
 await first.waitFor()
 await page.evaluate(()=>document.fonts.ready)
 await app.evaluate(root=>{
  const d=window.__openState={}
  root.addEventListener('click',e=>d.at=e.timeStamp,{capture:true,once:true})
  const observer=new MutationObserver(()=>{
   if(!d.at)return
   const one=root.querySelector('[data-el=score] svg')
   if(one&&!root.querySelector('[data-el=document][aria-busy=true]')){
    d.ready=+(performance.now()-d.at).toFixed(1)
    d.first=root.querySelectorAll('[data-el=score] > svg:not(:empty)').length
    observer.disconnect()
   }
  })
  observer.observe(root,{subtree:true,childList:true,attributes:true,attributeFilter:['aria-busy']})
 })
 await first.click()
 await container.locator('svg path').first().waitFor({state:'attached'})
 await page.waitForFunction(()=>window.__openState.ready>0)
 await container.evaluate(el=>el.scrollIntoView({block:'center',inline:'nearest'}))
 const a=await container.evaluate(async node=>{
  const wait=async count=>{for(let i=0;i<count;i++)await new Promise(requestAnimationFrame)}
  await wait(10)
  const h=node.clientHeight, end=node.scrollHeight-h
  const children=[...node.querySelectorAll(':scope > svg')].map(svg=>({svg,top:parseFloat(svg.style.top),bottom:parseFloat(svg.style.top)+parseFloat(svg.getAttribute('height'))}))
  const count=()=>children.filter(e=>e.svg.hasChildNodes()).length
  const runs=[]
  for(const [step,length] of [[36,96],[36,24]]){
   node.scrollTop=0
   await wait(3)
   let t0=0,t=0,events=0,blank=0
   const start=()=>{t0=performance.now()}
   const finish=()=>{cost[t]=+(performance.now()-t0).toFixed(1);events++}
   const gaps=[],elapsed=[],cost=[],edits=[]
   const before=count()
   const mo=new MutationObserver(records=>{for(const r of records)if(r.target.nodeName.toLowerCase()==='svg'&&r.addedNodes.length&&r.target.parentNode===node) edits.push(t)})
   mo.observe(node,{subtree:true,childList:true})
   node.addEventListener('scroll',start,{capture:true,passive:true})
   node.addEventListener('scroll',finish,{passive:true})
   let last=await new Promise(requestAnimationFrame),stamp=performance.now()
   for(t=0;t<length;t++){
     cost[t]=0
     const to=end-Math.abs((step*(t+1))%(2*end)-end)
     node.scrollTop=to
     const at=await new Promise(requestAnimationFrame)
     const now=performance.now()
     gaps.push(+(at-last).toFixed(1));elapsed.push(+(now-stamp).toFixed(1))
     if(children.some(e=>e.bottom>to+1&&e.top<to+h-1&&!e.svg.hasChildNodes()))blank++
     last=at;stamp=now
   }
   mo.disconnect()
   node.removeEventListener('scroll',start,true);node.removeEventListener('scroll',finish)
   runs.push({gaps,elapsed,cost,edits,before,after:count(),blank,events})
  }
  node.scrollTop=end
  await wait(3)
  return {...window.__openState,idle:!!window.requestIdleCallback,all:children.length,finish:count(),h,end,runs,alerts:node.querySelectorAll('[role=alert]').length}
 })
 console.info('FRAME_SCORE '+JSON.stringify({mode,n,...a}))
 assert(a.end>1000&&a.all>10&&a.finish===a.all&&a.runs[0].events>0&&!a.alerts)
}

export async function reloadStudy(page,app,mode,n){
  const el=name=>app.locator('[data-el="'+name+'"]')
  const at=async(value,check)=>{
    await el('libraryMenu').locator('summary').click()
    await el('library').evaluate((select,id)=>{
      delete window.__restore
      select.addEventListener('change',e=>{
        if(e.target.value!==id)throw new Error('Wrong song')
        const d=window.__restore={start:e.timeStamp,layouts:[],gaps:[]}
        const holder=document.querySelector('[data-el=score]')
        const host=document.querySelector('[data-el=document]')
        const observer=new MutationObserver(events=>{
          for(const ev of events)if(ev.target===holder&&Array.from(ev.addedNodes).some(node=>node.localName==='svg'))d.layouts.push([...ev.addedNodes].length)
          if(!host.hasAttribute('aria-busy')&&events.some(ev=>ev.attributeName==='aria-busy')){
            d.ready=+(performance.now()-d.start).toFixed(1)
            d.profile=document.querySelector('[data-el=profile]').value
            d.track=document.querySelector('[data-el=trackName]').textContent
            d.view=document.querySelector('[data-el=sourceView]').getAttribute('aria-pressed')==='true'?'source':'roll'
            d.ink=!!holder.querySelector('svg path')
            observer.disconnect()
            requestAnimationFrame(()=>requestAnimationFrame(()=>{d.next=+(performance.now()-d.start).toFixed(1)}))
          }
        })
        observer.observe(host,{attributes:true,childList:true,subtree:true,attributeFilter:['aria-busy']})
        let last=performance.now()
        function step(){
          const now=performance.now()
          d.gaps.push(+(now-last).toFixed(1))
          last=now
          if(d.next===undefined)requestAnimationFrame(step)
        }
        requestAnimationFrame(step)
      },{once:true,capture:true})
    },value)
    await el('library').selectOption(value)
    await page.waitForFunction(()=>window.__restore?.next!==undefined)
    const d=await page.evaluate(()=>window.__restore)
    if(check){
      console.info('FRAME_REOPEN '+JSON.stringify({mode,n,kind:check,...d}))
      assert.equal(d.track,'Part 12')
      assert.equal(d.view,check)
      assert.equal(d.profile,'tab')
      if(check==='source')assert(d.ink)
    }
    return d
  }
  await app.locator('.ms-track-row').last().locator('.ms-track-info button').first().click()
  await el('profile').selectOption('tab')
  await at('other')
  await el('profile').selectOption('score-tab')
  await at('preview','source')
  const distant=await el('score').evaluate(async el=>{
    const svgs=Array.from(el.querySelectorAll(':scope>svg'))
    const loaded=()=>svgs.filter(s=>s.hasChildNodes()).length
    const first=loaded()
    const top=el.scrollHeight-el.clientHeight
    let started,spent
    el.addEventListener('scroll',()=>{started=performance.now()},{capture:true,once:true})
    el.addEventListener('scroll',()=>{spent=performance.now()-started},{once:true})
    el.scrollTop=top
    await new Promise(requestAnimationFrame)
    await new Promise(requestAnimationFrame)
    const h=el.clientHeight
    const visible=svgs.filter(s=>parseFloat(s.style.top)+parseFloat(s.getAttribute('height'))>el.scrollTop+1&&parseFloat(s.style.top)<el.scrollTop+h-1)
    return {first,after:loaded(),all:svgs.length,top,y:el.scrollTop,spent,cnt:visible.length,blank:visible.filter(s=>!s.hasChildNodes()).length}
  })
  console.info('FRAME_JUMP '+JSON.stringify({mode,n,...distant}))
  assert(distant.top>0&&distant.cnt&&distant.y>distant.top-1&&!distant.blank)
  await el('rollView').click()
  await at('other')
  await at('preview','roll')
  await el('sourceView').click()
  await el('score').locator('svg path').first().waitFor({state:'attached'})
}

export async function switchStudy(page,app,mode,n) {
  const el=name=>app.locator('[data-el="'+name+'"]')
  await el('score').evaluate(el=>el.scrollTop=0)
  await page.evaluate(async()=>{for(let i=0;i<4;i++)await new Promise(requestAnimationFrame)})
  const wide=await el('score').evaluate(el=>[...el.querySelectorAll(':scope>svg')].reduce((w,s)=>Math.max(w,s.getBoundingClientRect().width),0))
  const before=await el('score').evaluate(node=>[node.scrollWidth,node.scrollHeight]);const moves=[]
  for(let i=0;i<5;i++){
    for(const next of ['scoreView','sourceView']){
      await app.evaluate(root=>{
        const holder=root.querySelector('[data-el=score]')
        const cl=new AbortController()
        const d=window.__move={parts:0,paint:{},gaps:[],focus:false}
        const observer=new MutationObserver(events=>{
          for(const event of events) for(const node of event.removedNodes)if(node.localName==='svg')d.parts++
        })
        observer.observe(holder,{childList:true})
        let dispatch,at,last
        const take=entries=>{
          for(const event of entries)if(at!==undefined&&event.startTime>=at-0.1&&['pointerdown','pointerup','click'].includes(event.name))d.paint[event.name]=event.duration
        }
        const timer=window.PerformanceObserver?.supportedEntryTypes?.includes('event')?new PerformanceObserver(list=>take(list.getEntries())):null
        timer?.observe({type:'event',durationThreshold:16})
        const tick=()=>{
          const t=performance.now()
          d.gaps.push(+(t-last).toFixed(1))
          last=t
          if(d.gaps.length===2)d.until=+(t-at).toFixed(1)
          if(d.gaps.length<5)requestAnimationFrame(tick)
          else{
            if(timer){take(timer.takeRecords());timer.disconnect()}
            cl.abort();observer.disconnect()
            d.focus=document.activeElement===root.querySelector('[data-el=paper]')
            d.done=true
          }
        }
        window.addEventListener('pointerdown',e=>{at=e.timeStamp},{capture:true,once:true,signal:cl.signal})
        window.addEventListener('click',e=>{dispatch=performance.now();last=dispatch;requestAnimationFrame(tick)},{capture:true,once:true,signal:cl.signal})
        window.addEventListener('click',()=>{d.cost=+(performance.now()-dispatch).toFixed(1)},{once:true,signal:cl.signal})
      })
      await el(next).click()
      await page.waitForFunction(()=>window.__move?.done)
      const result=await page.evaluate(()=>window.__move)
      moves.push({i,next,...result})
      if(next==='scoreView')assert(result.focus)
      if(next==='sourceView')assert.equal(result.parts,0)
    }
  }
  console.info('FRAME_SWITCH '+JSON.stringify({mode,n,wide,moves}))
  const returned=await el('score').evaluate(async node=>{
    const height=node.clientHeight, end=node.scrollHeight-height
    const rows=[...node.querySelectorAll(':scope > svg')].map(svg=>({svg,top:parseFloat(svg.style.top),bottom:parseFloat(svg.style.top)+parseFloat(svg.getAttribute('height'))}))
    let t=0,start=0,events=0,blank=0
    const gaps=[],cost=[],elapsed=[]
    const begin=()=>{start=performance.now()}
    const finish=()=>{cost[t]=+(performance.now()-start).toFixed(1);events++}
    node.addEventListener('scroll',begin,{capture:true,passive:true})
    node.addEventListener('scroll',finish,{passive:true})
    let when=await new Promise(requestAnimationFrame),stamp=performance.now()
    for(t=0;t<64;t++){
      cost[t]=0
      const y=Math.abs(end-Math.abs(end-36*(t+1)))
      node.scrollTop=y
      const current=await new Promise(requestAnimationFrame),now=performance.now()
      gaps.push(+(current-when).toFixed(1))
      elapsed.push(+(now-stamp).toFixed(1))
      if(rows.some(({top,bottom,svg})=>bottom>y+1&&top<y+height-1&&(!svg.hasChildNodes()||svg.hasAttribute('data-distant'))))blank++
      when=current;stamp=now
    }
    node.removeEventListener('scroll',begin,true)
    node.removeEventListener('scroll',finish)
    const jumps=[]
    for(const amount of [1,.41,.84,.15,0]){
      node.scrollTop=end*amount
      await new Promise(requestAnimationFrame);await new Promise(requestAnimationFrame)
      const y=node.scrollTop
      const active=rows.filter(({top,bottom})=>bottom>y+1&&top<y+height-1)
      jumps.push({y,count:active.length,blank:active.filter(({svg})=>!svg.hasChildNodes()||!svg.getBoundingClientRect().height).length})
    }
    return{limits:[node.scrollWidth,node.scrollHeight],gaps,cost,elapsed,blank,events,jumps}
  })
  console.info('FRAME_RETURN '+JSON.stringify({mode,n,before,returned}))
  assert.deepEqual(returned.limits,before)
  assert(!returned.blank&&returned.jumps.every(r=>r.count>0&&r.blank===0))
  await el('scoreView').click()
  await page.setViewportSize({width:390,height:844})
  await el('sourceView').click()
  await page.waitForFunction(max=>{
    const width=Math.max(...[...document.querySelectorAll('.rt-music-studio [data-el=score]>svg')].map(s=>s.getBoundingClientRect().width))
    return width>0&&width<max
  },wide)
  const narrow=await el('score').evaluate(el=>Math.max(...[...el.querySelectorAll(':scope>svg')].map(s=>s.getBoundingClientRect().width)))
  await page.setViewportSize({width:1512,height:982})
  await page.waitForFunction(max=>{
    return Math.max(...[...document.querySelectorAll('.rt-music-studio [data-el=score]>svg')].map(s=>s.getBoundingClientRect().width))>max
  },narrow)
}
