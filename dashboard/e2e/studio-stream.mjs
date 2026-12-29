import assert from 'node:assert/strict'
export async function musicStream(page,app,mode){
 const el=name=>app.locator('[data-el="'+name+'"]')
 await el('recent').getByRole('button').first().click()
 const view=el('score')
 await view.locator('svg path').first().waitFor({state:'attached'})
 await page.waitForFunction(()=>!document.querySelector('[data-el=document][aria-busy=true]'))
 await view.evaluate(n=>n.scrollIntoView({block:'center',inline:'nearest'}))
 const trip=await view.evaluate(async node=>{
   await document.fonts.ready
   const wait=async count=>{for(let j=0;j<count;j++)await new Promise(requestAnimationFrame)}
   await wait(10)
   const end=node.scrollHeight-node.clientHeight
   const pieces=()=>[...node.querySelectorAll(':scope > svg')]
   const ready=()=>pieces().filter(s=>s.childNodes.length>0).length
   const runs=[]
   for(const phase of ['first','again']){
     node.scrollTop=0
     await wait(8)
     const before=ready(),total=pieces().length
     let watching=0,begin
     const entry=[],time=[],now=[],cost=[],visible=[]
     const observe=new MutationObserver(records=>{
       for(const r of records)if(r.target.localName==='svg'&&r.addedNodes.length>0&&r.target.parentNode===node)
         visible[watching]=(visible[watching]??0)+1
     })
     observe.observe(node,{childList:true,subtree:true})
     const start=()=>{begin=performance.now()}
     const finish=()=>{entry[watching]=(entry[watching]??0)+1;cost[watching]=+(performance.now()-begin).toFixed(2)}
     node.addEventListener('scroll',start,{passive:true,capture:true})
     node.addEventListener('scroll',finish,{passive:true})
     let last=await new Promise(requestAnimationFrame),epoch=performance.now()
     for(let n=1;n<=120;n++){
        watching=n-1
        visible[watching]=0;entry[watching]=0;cost[watching]=0
        node.scrollTop=end-Math.abs((36*n)%(end*2)-end)
        const point=await new Promise(requestAnimationFrame)
        const actual=performance.now()
        time.push(+(point-last).toFixed(2));now.push(+(actual-epoch).toFixed(2))
        last=point;epoch=actual
     }
     node.removeEventListener('scroll',start,true)
     node.removeEventListener('scroll',finish)
     observe.disconnect()
     await wait(3)
     runs.push({phase,before,after:ready(),total,end,top:node.scrollTop,visible,entry,time,now,cost})
   }
   return runs
 })
 console.info('SOURCE_FRAMES '+JSON.stringify({mode,trip}))
 const [first,again]=trip
 assert(first.end>0&&first.end<=120*36)
 assert(first.before<first.after)
 assert.equal(first.total,first.after)
 assert.equal(first.after-first.before,first.visible.reduce((a,b)=>a+b,0))
 assert.equal(again.before,again.total)
 assert.equal(again.after,again.total)
 assert.equal(again.visible.reduce((a,b)=>a+b,0),0)
 assert.equal(again.top,first.top)
}
