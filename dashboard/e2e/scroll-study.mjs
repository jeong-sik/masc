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
