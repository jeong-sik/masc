import { connectorTimelinePath } from '../src/routes/paths.ts'
import assert from 'node:assert/strict'

export async function checkFeed({ page, mobile, label, capture }) {
  const settle = () => page.evaluate(() => new Promise(r => requestAnimationFrame(()=>requestAnimationFrame(r))))
  await page.evaluate(path => { location.hash = path }, connectorTimelinePath())
  const list = page.locator('.cf-view .cf-subjects').filter({hasText:'AGENTS-101'}).first()
  try {
    await list.waitFor()
    await page.evaluate(()=>document.fonts.ready)
    const more = list.locator('button.cf-more')
    const button = list.locator('button.cf-subject')
    const external = list.locator('li').filter({has:page.locator('button.cf-subject')}).locator('a')
    const url = 'https://tracker.example/browse/AGENTS-56789123456789123456789'
    const center = async el => {
      await el.evaluate(node=>node.scrollIntoView({block:'center',behavior:'instant'}))
      await settle()
    }
    const inspect = async loc => {
      await center(loc)
      return loc.evaluate(box => {
        const r=box.getBoundingClientRect()
        const refs=Array.from(box.querySelectorAll('.cf-subject-ref')).map(el=>[el.clientWidth,el.scrollWidth,el.clientHeight,el.scrollHeight])
        const hit=(x,y)=>box.contains(document.elementFromPoint(x,y))
        const cx=r.left+r.width/2, cy=r.top+r.height/2
        return {name:box.className,w:r.width,h:r.height,refs,
          inside:[hit(cx,cy),hit(r.left+3,cy),hit(r.right-3,cy),hit(cx,r.top+3),hit(cx,r.bottom-3)],
          overflow:Math.max(document.documentElement.scrollWidth-innerWidth,box.closest('ul').scrollWidth-box.closest('ul').clientWidth)}
      })
    }
    const facts=[]
    for(const loc of [button,external,list.locator('li').first().locator('a'),more]) facts.push(await inspect(loc))
    const ref=list.locator('li').first().locator('.cf-subject-ref')
    assert.equal(await ref.textContent(),'AGENTS-101')
    assert.equal(await external.getAttribute('href'),url)
    await center(more)
    await more.focus()
    await page.keyboard.press('Enter')
    const fourth = list.locator('li').nth(3)
    await fourth.waitFor()
    await settle()
    const focus = await fourth.evaluate(el=>{
      const r=el.getBoundingClientRect()
      const h=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2)
      return {row:el.textContent,focused:el===document.activeElement,visible:el.contains(h),style:getComputedStyle(el).outlineStyle,
        top:Math.round(r.top),bottom:Math.round(r.bottom),hit:h?.tagName}
    })
    console.log('Feed focus',label,JSON.stringify(focus))
    await capture(page,label+'-more')
    await center(button)
    await button.focus()
    await settle()
    const key = await button.evaluate(b=>({visible:b.matches(':focus-visible'),outline:getComputedStyle(b).outlineStyle}))
    await capture(page,label+'-ref')
    await page.keyboard.press('Tab')
    const linkFocused=await external.evaluate(el=>document.activeElement===el)
    await capture(page,label+'-link')
    await center(button)
    if (mobile) await button.tap()
    else await button.press('Enter')
    const detail=page.locator('.cf-view .cf-head h2 a')
    await detail.waitFor()
    const target=await detail.getAttribute('href')
    const hits=await page.locator('.cf-view .cf-head p').first().textContent()
    await capture(page,label+'-open')
    console.log('Feed actions',label,JSON.stringify({facts,key,linkFocused,target,hits}))
    assert.ok(focus.focused && focus.visible && focus.row.includes('AGENTS-104'))
    assert.ok(key.visible && key.outline!=='none' && linkFocused)
    assert.equal(target,url)
    assert.ok(facts.every(f=>f.overflow===0 && f.inside.every(Boolean)))
    if(mobile) assert.ok(facts.every(f=>f.w>=44 && f.h>=44 && f.refs.every(([w,W,h,H])=> w>=W && h>=H)))
  } catch(error) {
    console.log('Feed probe state',label,await page.evaluate(()=>[location.hash,document.querySelectorAll('.cf-subjects').length,document.querySelector('.cf-view')?.textContent.slice(0,154)]))
    await capture(page,label+'-failed')
    throw error
  }
}
