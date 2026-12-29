import assert from 'node:assert/strict'

export async function compact(page,app,width,height,view){
 const el=name=>app.locator('[data-el="'+name+'"]')
 const list=el('tracks'),toggle=el('toggleTracks'),grip=el('trackSize'),area=el('document')
 const draw=()=>page.evaluate(async()=>{for(let i=0;i<4;i++)await new Promise(requestAnimationFrame)})
 const read=phase=>app.evaluate((node,phase)=>{
    const get=n=>node.querySelector('[data-el="'+n+'"]')
    const d=get('document'),r=get('tracks'),last=[...r.querySelectorAll('.ms-track-row')].at(-1)
    const bounds=el=>{const b=el?.getBoundingClientRect();return b&&[+b.top.toFixed(1),+b.bottom.toFixed(1)]}
    const c=last?.getBoundingClientRect()
    const t=c&&document.elementFromPoint(c.x+c.width/2,c.y+c.height/2)
    return{phase,aria:get('trackSize').getAttribute('aria-valuenow'),max:getComputedStyle(r).maxHeight,world:[innerWidth,innerHeight],shell:node.closest('.wk-music').clientHeight,section:node.clientHeight,top:bounds(get('name')),doc:bounds(d),space:d.clientHeight,extent:d.scrollHeight,
       transport:bounds(node.querySelector('.ms-transport')),grip:bounds(get('trackSize')),toggle:bounds(get('toggleTracks')),menu:bounds(get('addMenu')),add:bounds(get('addTrack')),panel:bounds(r),height:r.clientHeight,total:r.scrollHeight,y:r.scrollTop,n:r.querySelectorAll('.ms-track-row').length,
       last:bounds(last),hit:t?.classList?.[0]||t?.tagName||null,ok:!!last&&!!t&&last.contains(t)}
 },phase)
 let stage='open',states=[]
 const control=async(name,loc)=>{
   stage=name;await page.evaluate(n=>{globalThis.__stage=n},name)
   const click=loc||el(name)
   await click.evaluate(e=>e.scrollIntoView({block:'center',inline:'nearest'}))
   await click.tap({timeout:3300})
 }
 try{
   await el('recent').getByRole('button').first().tap({timeout:9000})
   await el('score').locator('svg').first().waitFor()
   await draw()
   if(view!=='source')await control(view+'View')
   if(await toggle.getAttribute('aria-expanded')==='false')await control('toggleTracks')
   await draw()
   await page.evaluate(()=>{globalThis.__stage='End'})
   await grip.press('End')
   await draw()
   states.push(await read('before'))
   await control('toggleTracks')
   assert.equal(await toggle.getAttribute('aria-expanded'),'false')
   await page.evaluate(()=>{globalThis.__stage="rotate"})
   await page.setViewportSize({width,height})
   await draw()
   states.push(await read('rotated'))
   await control('menu',el('addMenu').locator('summary'))
   await control('addTrack')
   await draw()
   stage='active'
   const added=await read('added')
   states.push(added)
   assert.equal(added.n,13)
   assert(added.height>0&&added.space>0)
   assert(added.height<=Math.ceil(added.space/2),'Must be clamped')
   assert.equal(Number(added.aria),added.height)
   assert(added.ok,'Last track was not touchable at its center')
   assert(Math.abs(added.height+added.y-added.total)<=1,'Not at end')
   stage='complete'
 }catch(e){
   const current=await read('failed').catch(()=>null)
   if(current)states.push(current)
   console.info('COMPACT_PROBLEM '+JSON.stringify({width,height,view,stage,message:e.message.slice(0,254),now:current}))
   throw e
 }finally{
   console.info('COMPACT_TRACK '+JSON.stringify({width,height,view,stage,states}))
 }
}
