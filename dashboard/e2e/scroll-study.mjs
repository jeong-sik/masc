import assert from 'node:assert/strict'

export async function pairs(page,app,mode,n) {
 const el=name=>app.locator('[data-el="'+name+'"]')
 const first=el('recent').getByRole('button').first()
 await first.waitFor()
 await page.evaluate(()=>document.fonts.ready)
 await first.click()
 await el('score').locator('svg path').first().waitFor({state:'attached'})
 const buttons=el('tracks').locator('.ms-track-info button[aria-current]')
 await buttons.nth(2).waitFor()
 await page.evaluate(async()=>{for(let i=0;i<6;i++)await new Promise(requestAnimationFrame)})
 await el('score').evaluate(el=>{window.__ink=new WeakSet([el.querySelector('svg path')])})
 const moves=[],scrolls=[]
 const series=[2,1,2,1,2,1,2,1,2,3,2,1,2,1]
 for(const [i,next] of series.entries()){
   await page.evaluate(()=>{window.__timed=[]})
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
      await buttons.nth(next-1).click()
      await page.waitForFunction(()=>window.__move?.done)
      const result=await page.evaluate(()=>window.__move)

   const data=await el('score').evaluate(node=>{
    const rows=[...node.querySelectorAll(':scope>svg')],length=node.scrollHeight
    const count=rows.filter(x=>x.hasChildNodes()).length
    const first=rows.find(r=>r.querySelector('text,path'))
    const ink=node.querySelector('svg path'),reused=!!ink&&window.__ink.has(ink)
    if(ink)window.__ink.add(ink)
    return {top:node.scrollTop,count,length,glyphs:!!first,layout:window.__timed,parts:rows.length,reused}
   })
   const name=await el('trackName').innerText()
   assert.equal(name,'Part '+next)
   assert(data.glyphs&&data.top===0&&data.parts>4)
   const expected=['cached','change'].includes(mode)&&![0,9,11].includes(i)
   if(data.reused!==expected)console.info('REUSE_OUTLIER',mode,n,i,data.reused,expected)
   moves.push({i,next,...result,data})
   if(i===3||i===7||i===10){
     const sample=await el('score').evaluate(async node=>{
       const rows=[...node.querySelectorAll(':scope>svg')],end=node.scrollHeight-node.clientHeight
       let time=performance.now()
       node.scrollTop=end
       await new Promise(requestAnimationFrame)
       await new Promise(requestAnimationFrame)
       const y=node.scrollTop
       const visible=rows.filter(r=>parseFloat(r.style.top)+parseFloat(r.getAttribute('height'))>y+1&&parseFloat(r.style.top)<y+node.clientHeight-1)
       return {time:performance.now()-time,end,y,blank:visible.some(r=>!r.hasChildNodes()||!r.getBoundingClientRect().height),count:visible.length}
     })
     assert(!sample.blank&&sample.count>0&&Math.abs(sample.end-sample.y)<1)
     scrolls.push(sample)
   }
 }
 console.info('STUDIO_TRACK '+JSON.stringify({n,mode,moves,scrolls}))
}
