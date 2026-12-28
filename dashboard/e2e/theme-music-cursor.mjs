import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'

const tracks = 12, measures = 64
function project(title) {
  const reader = new engine.importer.AlphaTexImporter()
  const part = Array(measures).fill(':4 0.1 r 0.1 r').join(' | ')
  reader.initFromString(Array.from({ length: tracks }, (_, i) =>
    '\\track "Part ' + (i + 1) + '" \\instrument 25 ' + part).join(' '), new engine.Settings())
  const score = reader.readScore()
  score.title = title
  return { name: title + '.gp', mimeType: 'application/octet-stream',
    buffer: Buffer.from(new engine.exporter.Gp7Exporter().export(score)) }
}

// Count DOM writes and record two animation frames from pointerdown. The
// timing varies with runner load. The regression checks are the selected
// beat, retained controls, reachable last track and unchanged GP file.
export async function checkGpCursor(page, app, directory) {
  const original = project('Another score')
  await app.locator('[data-el=file]').setInputFiles(original)
  await app.locator('[data-el=name]').filter({ hasText: 'Another score' }).waitFor()
  await app.locator('[data-el=score] svg').first().waitFor({ state: 'attached' })
  const launch = app.locator('[data-el=gpEditor]')
  await launch.click()
  const editor = page.locator('.ms-gp-editor[open]')
  const pick = name => editor.locator('[data-gp="' + name + '"]')
  await pick('paper').locator('svg').first().waitFor()
  for (const key of ['showOverview', 'showInspector'])
    if (await pick(key).getAttribute('aria-pressed') !== 'true') await pick(key).click()
  await pick('profile').selectOption('score-tab')
  const initial = await pick('track').inputValue()
  const cell = bar => pick('overview').locator('[data-overview=cell][data-track="' + initial + '"][data-bar="' + bar + '"]')
  const palm = pick('tools').locator('[data-gp-action=PalmMuted]')
  await palm.waitFor({state:'attached'})
  const cdp = await page.context().newCDPSession(page)
  const assess = async () => editor.evaluate(root => {
    const grid = root.querySelector('[data-overview=scroll]')
    const cell = root.querySelector('[data-overview=cell]')
    const button = root.querySelector('[data-gp-action=PalmMuted]')
    const icon = root.querySelector('[data-gp=paper] svg text')
    const bar = root.querySelector('[data-gp=bar]')
    const options = root.querySelector('[data-gp=beat]')
    const parent = root.parentElement
    const result = {}
    function measure(name,fn) {
      const values = []
      for (let i=0; i<4; i++) {
        void grid.offsetHeight
        const t = performance.now()
        fn(i)
        void grid.offsetHeight
        values.push(Math.round(100*(performance.now()-t))/100)
      }
      result[name] = values
    }
    function attr(key,el,name,fake) {
      const was = el.getAttribute(name)
      measure(key, i=>{ if(i%2) { if(was === null)el.removeAttribute(name); else el.setAttribute(name,was) } else el.setAttribute(name,fake) })
    }
    measure('nothing',()=>{})
    attr('cell',cell,'aria-current','false')
    attr('custom',cell,'data-cursor-test','x')
    attr('class',cell,'class','extra')
    attr('svg',icon,'fill','blue')
    attr('button',button,'aria-pressed','true')
    attr('disabled',button,'disabled','')
    attr('cursor',root,'data-cursor-test','foo')
    attr('parent',parent,'data-cursor-test','foo')
    const prev = options.selectedIndex
    measure('option',i=>options.selectedIndex=i%2?prev:-1)
    const first = bar.value
    measure('input',i=>bar.value=i%2?first:'21')
    const tmp = document.createElement('span')
    const label = button.textContent
    if(button.childNodes.length===1&&button.firstChild.nodeType===Node.TEXT_NODE){
      measure('textContent',i=>button.textContent=i%2?label:'check')
      measure('textNode',i=>button.firstChild.data=i%2?label:'check')
    }
    measure('child',i=>i%2?tmp.remove():button.append(tmp))
    measure('focus',i=>(i%2?button:bar).focus({preventScroll:true}))
    return result
  })
  const delay = () => editor.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(()=>resolve()))))
  await delay()
  console.info('SHEET_INFO',JSON.stringify(await editor.evaluate(root=>({elements:document.querySelectorAll('*').length,children:[...root.parentNode.children].map(e=>[e.className,e.querySelectorAll('*').length]),sheets:[...document.styleSheets].map(s=>[s.href?.split('/').at(-1),s.cssRules.length])}))))
  console.info('PROBE_MOUNT',JSON.stringify(await assess()))
  const changes = await editor.evaluateHandle(root => {
    const log = []
    const observer = new MutationObserver(items=>{
      for (const item of items){
        const n=item.target,loc=n.dataset.gp||n.dataset.gpAction||n.dataset.overview||n.className?.baseVal||n.className||n.tagName
        log.push([loc,item.attributeName??'children',item.attributeName?String(n.getAttribute(item.attributeName)).slice(0,24):item.addedNodes.length+'-'+item.removedNodes.length])
      }
    })
    observer.observe(document.documentElement,{attributes:true,childList:true,subtree:true})
    return ()=>{observer.disconnect();return log.slice(0,160)}
  })
  const all=[], keys={}, selectors=new Map(), invalid={}, traced={}
  try {
    const done = new Promise(resolve=>cdp.once('Tracing.tracingComplete',resolve))
    cdp.on('Tracing.dataCollected', ({ value })=>{
      for(const {name,dur,args} of value){
        keys[name]=(keys[name]??0)+1
        if (name==='SelectorStats') for(const item of args?.selector_stats?.selector_timings??[]){
          const row=selectors.get(item.selector)??[0,0,0]
          row[0]+=item['elapsed (us)']
          row[1]+=item.match_attempts
          row[2]+=item.match_count
          selectors.set(item.selector,row)
        }
        if(name.includes('InvalidationTracking')){
          const d=args?.data??{}
          const id=[name,d.reason,d.extraData,d.changedClass,d.changedAttribute,d.changedPseudo].join('|')
          invalid[id]=(invalid[id]??0)+1
          if(!traced[name])traced[name]=JSON.stringify(d).slice(0,250)
        }
        if(name==='UpdateLayoutTree' || name==='RecalculateStyles')all.push([dur,args?.elementCount??args?.endData?.elementCount,JSON.stringify(args??{}).slice(0,100)])
      }
    })
    await cdp.send('Tracing.start',{traceConfig:{includedCategories:['devtools.timeline','blink.user_timing']},transferMode:'ReportEvents'})
    await cell(1).click()
    await delay()
    await cell(3).click()
    await delay()
    await cdp.send('Tracing.end')
    await done
  }finally{await cdp.detach()}
  const order=(x,y)=>y[1]-x[1]
  console.info('TRACE_MOVES',JSON.stringify(await changes.evaluate(read=>read())))
  await changes.dispose()
  console.info('TRACE_LAYOUT',JSON.stringify(all.sort((x,y)=>y[0]-x[0]).slice(0,12)))
  console.info('TRACE_ATTR',JSON.stringify(Object.entries(invalid).sort(order).slice(0,22)))
  console.info('TRACE_FIRST',JSON.stringify(traced))
  console.info('TRACE_SELECTOR',JSON.stringify([...selectors].sort((x,y)=>y[1][0]-x[1][0]).slice(0,30)))
  console.info('TRACE_KEYS',JSON.stringify(Object.entries(keys).sort(order).slice(0,14)))
  const rules=await editor.evaluate(()=>{
    const sheets=[...document.styleSheets]
    return sheets.map((s,index)=>[index,s.href?.split('/').at(-1),s.cssRules.length]).filter(r=>r[2])
  })
  for (const [i,name,count] of rules){
    const valid=await editor.evaluate((root,index)=>{
      const style=document.styleSheets[index]
      style.disabled=true
      return root.querySelector('[data-overview=scroll]')!==null
    },i)
    try {
      if (valid)console.info('PROBE_SHEET',i,name,count,JSON.stringify(await assess()))
    }finally{await editor.evaluate((_,index)=>document.styleSheets[index].disabled=false,i)}
  }
  for (const category of [':root:has(', ':has(', ':disabled', ':focus-within', ':empty', ':hover']) {
    const edges=await editor.evaluate((_,category)=>{
      const changed = [], names=[]
      function patch(sheet,index) {
        for(const rule of sheet.cssRules){
          if (rule.selectorText?.includes(category)) {
            names.push([index,rule.selectorText.slice(0,90)])
            changed.push([rule,rule.selectorText])
            rule.selectorText='.__gp_probe_absent'
          }
          if(rule.styleSheet)patch(rule.styleSheet,index)
          else if(rule.cssRules?.length)patch(rule,index)
        }
      }
      ;[...document.styleSheets].forEach(patch)
      window.restoreMeasuredSelectors=()=>{for(const [rule,selector] of changed)rule.selectorText=selector}
      return [names.length,names.slice(0,3)]
    },category)
    await delay()
    try{console.info('PROBE_RULE',category,JSON.stringify(edges),JSON.stringify(await assess()))}
    finally{await editor.evaluate(()=>window.restoreMeasuredSelectors())}
  }
  await delay()
  console.info('PROBE_AGAIN',JSON.stringify(await assess()))
  assert.equal(await pick('bar').inputValue(),'4')
  await editor.screenshot({path:join(directory,'cursor-trace.png')})
}
