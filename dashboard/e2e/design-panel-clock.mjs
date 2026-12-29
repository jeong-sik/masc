import assert from 'node:assert/strict'
export async function measurePanel({page,trial,primary,board,card,press,studio}){
  const {heading,shot}=card
  await page.evaluate(async mode=>{
    window.deferBefore=mode==='defer'
    await document.fonts.ready
    let recording
    for(const property of ['scrollLeft','scrollTop']){
      const descriptor=Object.getOwnPropertyDescriptor(Element.prototype,property)
      const get=descriptor.get
      Object.defineProperty(Element.prototype,property,{...descriptor,get(){
        if(!recording||!this.matches('.db-stage'))return get.call(this)
        const at=performance.now(),value=get.call(this)
        recording.scroll+=performance.now()-at
        return value
      }})
    }
    window.measure=({event,expect})=>new Promise((resolve,reject)=>{
      const deadline=setTimeout(()=>reject(new Error('No event for '+event+' '+expect)),5000)
      window.addEventListener(event,e=>{
        const start=performance.now()
        const reading=recording={scroll:0,event}
        requestAnimationFrame(()=>{
          recording=null
          const node=document.querySelector(expect)
          reading.appeared=performance.now()-start
          reading.focused=node===document.activeElement
          const target=node?.querySelector('.db-move-grip')??node
          const stage=target?.closest('.db-stage')
          if(stage){
            const a=stage.getBoundingClientRect(),r=target.getBoundingClientRect()
            reading.fits=r.top>=a.top-1&&r.left>=a.left-1&&r.right<=a.left+stage.clientWidth+1&&r.bottom<=a.top+stage.clientHeight+1
          }
          reading.laidOut=performance.now()-start
          requestAnimationFrame(()=>{clearTimeout(deadline);reading.next=performance.now()-start;resolve(reading)})
        })
        window.addEventListener(event,()=>{reading.handler=performance.now()-start;recording=null},{once:true})
      },{once:true,capture:true})
    })
  },trial.mode)
  const pin='.db-pin[data-in-hand]',box='button.db-move-box'
  const measure=async (event,expect,apply)=>{
    const t=await page.evaluateHandle(({event,expect})=>({result:window.measure({event,expect})}),{event,expect})
    try{
      await apply()
      const parts=await t.evaluate(s=>s.result)
      assert(parts.focused&&parts.fits&&Number.isFinite(parts.handler),'First-frame controls '+JSON.stringify(parts))
      return parts
    }finally{await t.dispose()}
  }
  await press('확대 100%')
  await press('요소 속성')
  const picker=board.getByRole('combobox',{name:'시안 1 요소 선택'})
  await picker.locator('option[value="'+heading.mark+'"]').waitFor({state:'attached'})
  const steps={}
  const stablePin=()=>primary.locator(pin).evaluate(async button=>{
    await Promise.all(button.getAnimations().map(animation=>animation.finished))
    const rect=button.getBoundingClientRect(),sheet=button.parentElement.getBoundingClientRect()
    return (rect.top+40-sheet.top)*276/sheet.height
  })
  steps.pick=await measure('change',pin,()=>picker.selectOption(heading.mark))
  const original=await stablePin()
  steps.arrow=await measure('keydown',pin,()=>page.keyboard.press('ArrowDown'))
  const moved=await stablePin()
  assert(Math.abs(moved-original-8)<1,JSON.stringify({trial,original,moved,steps}))
  const coords=()=>board.locator('.db-geometry data').evaluateAll(nodes=>nodes.map(n=>Number(n.innerText)))
  assert.deepEqual(await coords(),[heading.x,heading.y])
  for(let n=1;n<=2;n++){
    steps['open'+n]=await measure('click',box,()=>press('배치·부품 제안'))
    await page.keyboard.press('ArrowRight')
    assert.deepEqual(await coords(),[heading.x+1,heading.y])
    steps['cancel'+n]=await measure('click',pin,()=>press('제안 취소'))
    assert(Math.abs((await stablePin())-moved)<1,'Keep the shifted pin when reverting a proposal')
    assert.deepEqual(await coords(),[heading.x,heading.y])
  }
  assert.equal(studio.calls.filter(a=>a.kind==='pin').length,0)
  console.info('PANEL_CLOCK '+JSON.stringify({...trial,steps},(_,v)=>typeof v==='number'?+v.toFixed(3):v))
}
