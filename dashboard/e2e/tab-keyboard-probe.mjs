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
  await page.evaluate(() => {
    globalThis.frameCalls = []
    const wrap = (obj,key,mode='value') => {
      const d = Object.getOwnPropertyDescriptor(obj,key)
      if (!d || typeof d[mode] !== 'function') return
      const fn = d[mode]
      Object.defineProperty(obj,key,{...d,[mode]:function(...args) {
        if(!globalThis.inKey) return fn.apply(this,args)
        const t = performance.now()
        const v = fn.apply(this,args)
        const cost = performance.now()-t
        if(cost>=0.45) {
          const stack = new Error().stack.split('\n').filter(s=>s.includes('/studio-web/')).slice(0,3)
            .map(s=>s.split('/studio-web/')[1].replace(/:\d+\)?$/,''))
          globalThis.frameCalls.push([key+' '+mode+' '+(this?.dataset?.el||this?.tagName||''),Math.round(cost*100)/100,stack])
        }
        return v
      }})
    }
    for(const k of ['getBoundingClientRect','getClientRects','scrollIntoView','scrollBy','scrollTo'])wrap(Element.prototype,k)
    for(const k of ['focus','blur','click'])wrap(HTMLElement.prototype,k)
    for(const k of ['clientHeight','clientWidth','scrollHeight','scrollWidth','scrollTop','scrollLeft']){
      wrap(Element.prototype,k,'get')
      wrap(Element.prototype,k,'set')
    }
    for(const k of ['offsetLeft','offsetTop','offsetWidth','offsetHeight','innerText'])wrap(HTMLElement.prototype,k,'get')
    for(const k of ['getComputedStyle','scrollTo','scrollBy'])wrap(window,k)
    wrap(HTMLCanvasElement.prototype,'getContext')
    wrap(CanvasRenderingContext2D.prototype,'font','set')
    wrap(CanvasRenderingContext2D.prototype,'fillText')
    wrap(CanvasRenderingContext2D.prototype,'measureText')
  })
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
        globalThis.frameCalls.length=0
        globalThis.inKey=true
        at = performance.now()
        requestAnimationFrame(()=>{
          const frame = performance.now()-at
          events.abort()
          resolve({dispatch:took,frame,calls:globalThis.frameCalls})
        })
      },{capture:true,signal})
      window.addEventListener('keydown', e=>{
        if (at !== undefined && isSample(e)) {
          took = performance.now()-at
          globalThis.inKey=false
        }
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
      const cdp=await page.context().newCDPSession(page)
      await cdp.send('Performance.enable')
      const read=async()=>Object.fromEntries((await cdp.send('Performance.getMetrics')).metrics.map(r=>[r.name,r.value]))
      const settle=async()=>await page.evaluate(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r()))))
      const grid='.ms-collaboration {display:grid!important;grid-template-columns:minmax(0,1fr)}'
      const notice='.music-studio .ms-notice {position:static!important;height:auto!important}.music-studio .ms-notice > div {position:static!important}'
      const pane='.ms-document {container-type:inline-size!important}'
      const block='.ms-collaboration {display:block!important}'
      const quiet='.ms-collaboration > :not(.ms-score-coach){display:none!important}'
      const score='.music-studio [data-el=paper]{contain:strict!important}'
      const lite='.ms-document > :not(.ms-collaboration){contain:size layout style!important}'
      const containers='.ms-document,.ms-document * {container-type:normal!important}'
      const noEffects='.ms-document,.ms-document *,.ms-document *::before,.ms-document *::after {transition:none!important; animation:none!important}'
      const test={base:'',containers,noEffects,grid,gridNoEffects:grid+noEffects}
      const events=[]
      cdp.on('Tracing.dataCollected',({value})=>events.push(...value))
      const completed=new Promise(r=>cdp.once('Tracing.tracingComplete',r))
      await page.keyboard.press('Control+c')
      await settle()
      await cdp.send("Tracing.start",{categories:'devtools.timeline,blink,disabled-by-default-devtools.timeline,disabled-by-default-devtools.timeline.invalidationTracking,disabled-by-default-devtools.timeline.css-selector-stats,disabled-by-default-blink.debug',transferMode:'ReportEvents'})
      await page.keyboard.press('k')
      await settle()
      await cdp.send('Tracing.end')
      await completed
      await page.keyboard.press('Escape')
      const slices=events.filter(e=>e.cat?.includes('devtools')||e.cat?.includes('blink')).sort((a,b)=>(b.dur??0)-(a.dur??0))
      const byNode={}
      for (const evt of slices.filter(e=>e.name.match(/InvalidationTracking/))){
        const d=evt.args.data??{}
        const key=[evt.name,d.reason,d.invalidationSet,d.changedAttribute,d.selectorPart,d.nodeName?.split(/[ .#]/)[0]].filter(Boolean).join(' ').slice(0,135)
        byNode[key]=(byNode[key]??0)+1
      }
      console.log('BARS_STYLE '+JSON.stringify(slices.filter(e=>e.name==='UpdateLayoutTree'||e.name==='RecalculateStyles').slice(0,10).map(e=>[e.name,e.dur,e.args?.elementCount,e.args?.endData?.elementCount,Object.keys(e.args)])))
      console.log('BARS_REASONS '+JSON.stringify(Object.entries(byNode).sort((a,b)=>b[1]-a[1]).slice(0,20)))
      console.log('BARS_SLOW '+JSON.stringify(slices.slice(0,28).map(e=>[e.name,e.dur])))
      for(const e of slices.filter(e=>e.name.toLowerCase().includes('selectorstat')).slice(0,3)){
        const rows=e.args?.selector_stats?.selector_timings??e.args?.selector_timings
        console.log('BARS_SELECT '+JSON.stringify(Array.isArray(rows)?rows.sort((a,b)=>b.elapsed-a.elapsed).slice(0,9):e.args).slice(0,1920))
      }
      console.log('BARS_TREE',await app.locator('.ms-collaboration').evaluate(n=>[...n.children].map(c=>[c.dataset.el,c.childElementCount,c.querySelectorAll('*').length])))
      for(const [name,content] of Object.entries(test)){
        const style=await page.addStyleTag({content:content||"/* current style */"})
        const group=[]
        for(let i=0;i<5;i++){
          await page.keyboard.press('Control+c')
          await settle()
          const a=await read()
          await measure('ask-'+name,'k')
          const b=await read()
          group.push([samples.at(-1).dispatch,b.LayoutCount-a.LayoutCount,1000*(b.LayoutDuration-a.LayoutDuration),1000*(b.RecalcStyleDuration-a.RecalcStyleDuration)].map(n=>Math.round(10*n)/10))
          await page.keyboard.press('Escape')
        }
        console.log('BARS_COST '+JSON.stringify([name,group]))
        await style.evaluate(node=>node.remove())
      }
      console.log('BARS_SHEETS '+JSON.stringify(await page.evaluate(()=>Array.from(document.styleSheets,s=>[s.href?.split('/').at(-1)?.slice(0,40),s.ownerNode?.tagName,s.ownerNode?.textContent?.length]).slice(-25))))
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
    const median = group.toSorted((a,b)=>a.dispatch-b.dispatch)[Math.floor(group.length/2)]
    console.info('KEY_LAYOUT '+JSON.stringify({kind,name,median,slow:group.toSorted((a,b)=>b.dispatch-a.dispatch)[0]}))
    const times = field => {
      const rows = group.map(s=>s[field]).sort((a,b)=>a-b)
      return [0.5,0.95,1].map(p=>+rows[Math.ceil(rows.length*p)-1].toFixed(2))
    }
    timing[name] = [group.length,...times('dispatch'),...times('frame')]
  }
  console.info('TABCOST_RESULT '+JSON.stringify({kind,timing}))
  await appendFile(join(directory,'tab-costs.jsonl'),JSON.stringify(report)+'\n')
}
