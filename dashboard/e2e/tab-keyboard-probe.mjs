import assert from 'node:assert/strict'
import { appendFile } from 'node:fs/promises'
import { join } from 'node:path'

// Run only with the synthetic preview bridge. Observe one requested
// keystroke at a time. No user text or event data leaves the page.
export async function probe(page, app, directory, size, dense) {
  const kind = size + (dense ? '-2048' : '-new')
  const el = key => app.locator('[data-el="' + key + '"]')
  const shot = name => app.screenshot({path:join(directory, kind+'-'+name+'.png'), animations:'disabled'})
  const active = async name => {
    const result = await app.evaluate((root, name) => {
      const node = document.activeElement, rect = node?.getBoundingClientRect()
      return { match: root.contains(node) && node.matches(name), onScreen: rect && rect.top < innerHeight && rect.bottom > 0, w:rect?.width, h:rect?.height }
    }, name)
    assert(result.match && result.onScreen, kind + ' ' + name + ' ' + JSON.stringify(result))
  }
  console.info('TABCOST begin',kind)
  await el('startGuitar').click()
  await app.locator('[data-el=paper]:focus').waitFor()
  await page.evaluate(async()=>{await document.fonts.ready;await new Promise(requestAnimationFrame)})
  await active('[data-el=paper]')
  await shot('start')
  const samples = []
  const measure = async (name, combo) => {
    const code = combo.split('+').at(-1)
    const on = await page.evaluateHandle(code => {
      const events = new AbortController(), signal = events.signal
      let at, took, resolve
      const ready = new Promise(r => { resolve = r })
      const isSample = e => e.isTrusted && e.key.toLowerCase() === code.toLowerCase()
      window.addEventListener('keydown', e => {
        if (!isSample(e)) return
        at = performance.now()
        requestAnimationFrame(()=>{
          const frame = performance.now()-at
          events.abort()
          resolve({dispatch:took,frame})
        })
      },{capture:true,signal})
      window.addEventListener('keydown', e=>{
        if (at !== undefined && isSample(e)) took = performance.now()-at
      },{signal})
      return {ready}
    }, code)
    await page.keyboard.press(combo)
    const sample = await on.evaluate(ref=>Promise.race([ref.ready,new Promise(r=>setTimeout(()=>r(null),3000))]))
    await on.dispose()
    assert(sample && sample.dispatch !== undefined, name+' missing key handling')
    samples.push({name,...sample})
  }
  const selected = () => el('paper').locator('[data-part=tab].is-picked').count()
  if (dense) {
    await measure('firstPick','Shift+ArrowUp')
    assert.equal(await selected(),1)
    for(let i=0;i<24;i++) await measure('extend','Shift+ArrowRight')
    assert.equal(await selected(),25)
    for(let i=0;i<24;i++) await measure('shrink','Shift+ArrowLeft')
    assert.equal(await selected(),1)
    await measure('bar','m')
    for(let i=0;i<16;i++) await measure('growBars','Shift+ArrowRight')
    for(let i=0;i<16;i++) await measure('shrinkBars','Shift+ArrowLeft')
    for(let i=0;i<16;i++) await measure('go','ArrowRight')
    assert.equal(await el('seek').inputValue(), String(16 * 3840))
    assert(await el('undo').isDisabled())
    assert(await el('save').isDisabled())
    await shot('far')
  } else {
    const count = size === 'phone' ? 3 : 8
    for(let i=0;i<count;i++) {
      if(i>0) await measure('empty','ArrowRight')
      for(let j=0;j<4;j++) {
        await measure('digit','0')
        await measure('write','ArrowRight')
      }
      await measure('extend','Shift+ArrowLeft')
      assert.equal(await selected(),2)
      if(i===0) await shot('beats')
      await measure('shrink','Shift+ArrowRight')
      assert.equal(await selected(),1)
      await measure('bar','m')
      await measure('copy','Control+c')
      await measure('empty','ArrowRight')
      await measure('paste','Control+v')
      assert.equal(await el('seek').getAttribute('max'),String(7680*(i+1)))
      await measure('growBars','Shift+ArrowLeft')
      if(i===0) await shot('bars')
      await measure('ask','k')
      await active('[data-coach=input]')
      if(i===0) await shot('question')
      await measure('return','Escape')
      await active('[data-el=paper]')
    }
    if (size === 'desktop') {
      // One real context. Isolate the cost of closed controls, reserve
      // scroll space, and keep the visible question and receipt in view.
      const cdp = await page.context().newCDPSession(page)
      await cdp.send('Performance.enable')
      const read = async () => Object.fromEntries((await cdp.send('Performance.getMetrics')).metrics.map(r=>[r.name,r.value]))
      const settle = () => page.evaluate(() => new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r()))))
      const hide = name => name + ' details:not([open])>:not(summary){display:none!important}'
      const closed = name => name + ' details:not([open])::details-content {display:none!important}'
      const group = '.ms-collaboration'
      const stable = '.music-studio .ms-document{scrollbar-gutter:stable}'
      const grid = '.ms-collaboration{display:grid!important;grid-template-columns:minmax(0,1fr)}'
      const quiet = '.ms-collaboration>:not(.ms-score-coach){display:none!important}'
      const notice = '.music-studio .ms-document+.ms-notice{height:auto!important;position:static!important}.music-studio .ms-document+.ms-notice>div{position:static!important}'
      const dock = '.ms-collaboration{display:grid!important;grid-template-columns:repeat(auto-fit,minmax(min(100%,15rem),1fr))!important}.ms-score-coach[open]{grid-column:1/-1}'
      const cases = {base:'', stable, grid, dock, quiet, notice, body:hide(group), details:closed(group),
        nested:hide('.music-studio'), allDetails:closed('.music-studio'),
        closedOther:'.music-studio details:not(.ms-score-coach):not([open])>:not(summary){display:none!important}',
        noInput:hide('.ms-collaboration') + notice,
        nestedGrid:hide('.music-studio')+grid, quietGrid:quiet+grid, gridStable:stable+grid, end:''}
      const style = await page.addStyleTag({content:'/* study */'})
      for(const [name,content] of Object.entries(cases)){
        await style.evaluate((s,c)=>s.textContent=c,content)
        const group=[]
        for(let i=0;i<6;i++){
          await page.keyboard.press('Control+c')
          await settle()
          const a=await read()
          await measure('open-'+name,'k')
          const b=await read()
          await active('[data-coach=input]')
          if(i===2)console.log('COACH_BOX '+name+' '+JSON.stringify(await app.evaluate(el=>{
            const get=s=>el.querySelector(s).getBoundingClientRect()
            const input=get('[data-coach=input]'),notice=get('[data-el=notice] > div'),parent=el.querySelector('[data-el=document]')
            return [input.y,input.bottom,notice.y,notice.height,get('.ms-collaboration').height,parent.clientWidth,parent.scrollHeight,parent.clientHeight]
          })))
          group.push([samples.at(-1).dispatch,1000*(b.LayoutDuration-a.LayoutDuration),1000*(b.RecalcStyleDuration-a.RecalcStyleDuration)].map(n=>Math.round(10*n)/10))
          await page.keyboard.press('Escape')
          await active('[data-el=paper]')
        }
        console.log('COACH_COST '+JSON.stringify([name,group]))
      }
      await style.evaluate(s=>s.remove())
      await cdp.detach()
      await settle()
    }
    const save = page.waitForRequest(r => r.url().endsWith('/api/v1/music/command') && r.postDataJSON().op === 'save')
    await page.keyboard.press('Control+s')
    const parts = (await save).postDataJSON().parts
    assert.equal(parts[0].notes.length, 8*count)
    await el('coach').locator('[data-coach=save]').waitFor({state:'hidden'})
    assert.deepEqual(await page.evaluate(()=>window.studioQuestions),[])
  }
  const report = {kind,samples}
  const timing = {}
  for(const name of new Set(samples.map(sample=>sample.name))) {
    const group = samples.filter(s=>s.name===name)
    const times = field => {
      const rows = group.map(s=>s[field]).sort((a,b)=>a-b)
      return [0.5,0.95,1].map(p=>+rows[Math.ceil(rows.length*p)-1].toFixed(2))
    }
    timing[name] = [group.length,...times('dispatch'),...times('frame')]
  }
  console.info('TABCOST_RESULT '+JSON.stringify({kind,timing}))
  await appendFile(join(directory,'tab-costs.jsonl'),JSON.stringify(report)+'\n')
}
