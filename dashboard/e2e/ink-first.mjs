import assert from 'node:assert/strict'
import { readPng } from '../../tools/design/src/eyes/png.ts'
const step=page=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))))
const inside=(png,where)=>{
 const {data,channels,width,height}=readPng(png)
 let white=0,navy=0,green=0
 const f=width/where.inner, z=f*where.zoom
 const x0=Math.round(f*where.x),y0=Math.round(f*where.y)
 for(let y=y0+Math.round(5*z);y<y0+Math.round(46*z);y++)for(let x=x0+Math.round(5*z);x<x0+Math.round(129*z);x++){
   const i=(x+y*width)*channels
   const r=data[i],g=data[i+1],b=data[i+2]
   if(r>199&&g>199&&b>180)white++
   if(r<50&&b>g&&g>r)navy++
   if(g>b&&g>r)green++
 }
 return {white,navy,green,width,height}
}
export async function inspectInk({page,primary,board,card,trial,readings,studio,capture}){
 const {number,mode,tap,empty}=trial
 const {heading}=card
 const picture=primary.locator('img.db-page')
 const selected=board.getByRole('region',{name:'요소 속성'})
 const grip=primary.getByRole('button',{name:'선택한 요소 이동'})
 const measure=async()=>await picture.evaluate((img,{x,y})=>{
   const box=img.getBoundingClientRect(),zoom=box.width/360
   const base=img.closest('.db-sheet'), button=base.querySelector('button.db-move-box')
   const hb=button?.getBoundingClientRect()
   return {x:box.left+x*zoom,y:box.top+y*zoom,inner:innerWidth,zoom,
     hole:!!base.querySelector('.db-move-hole'),left:hb?.left,
     background:!!button&&getComputedStyle(button).backgroundImage!=='none',
     ready:img.complete&&img.naturalWidth>0,
     xy:[...document.querySelectorAll('.db-geometry data')].map(e=>+e.value)}
 },heading)
 const method=tap?'tap':'click'
 await board.getByRole('button',{name:'확대 100%',exact:true}).click()
 await page.evaluate(()=>document.fonts.ready)
 await picture[method]({position:{x:heading.x+heading.w/2,y:heading.y+heading.h/2}})
 await selected.getByRole('button',{name:heading.reads,pressed:true}).waitFor({timeout:4500})
 const toggle=board.getByRole('button',{name:'배치·부품 제안',exact:true})
 if(empty)await page.addStyleTag({content:'.db-move-box{background-image:none!important}'})
 await toggle[method]()
 const begin=performance.now()
 const image=await capture(page,'phone-start-'+mode+'-'+number)
 const ms=performance.now()-begin
 const where=await measure()
 const first=inside(image,where)
 await step(page)
 const next=inside(await page.screenshot(),await measure())
 await grip.and(page.locator(':focus')).waitFor({timeout:3000})
 await page.keyboard.press('ArrowRight')
 const moved=await measure()
 await page.keyboard.press('ArrowLeft')
 const home=await measure()
 const again=inside(await page.screenshot(),home)
 const sends=studio.calls.filter(a=>a.kind==='pin').length
 console.info('GRIP '+JSON.stringify({...trial,first,next,again,where,moved,home,ms:Math.round(ms),sends,reads:readings.length}))
 assert.equal(readings.length,1);assert.equal(sends,0)
 assert.deepEqual(where.xy,[24,76]);assert.deepEqual(moved.xy,[25,76]);assert.deepEqual(home.xy,[24,76])
 assert(moved.hole)
 if(mode==='keep'){
  assert(!where.hole&&!home.hole)
  assert(first.white>50&&next.white>50&&again.white>50)
 }
}
