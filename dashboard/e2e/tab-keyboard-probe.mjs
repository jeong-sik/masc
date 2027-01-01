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
      const rules=await page.evaluateHandle(()=>{
        const list=[],errors=[]
        function get(sheet,source){
          try{
            for(const rule of sheet.cssRules) {
              if(rule.styleSheet)get(rule.styleSheet,rule.styleSheet.href)
              if(rule.cssRules?.length)get(rule,source)
              if(rule.selectorText?.includes(':has('))list.push({rule,source,selector:rule.selectorText})
            }
          }catch{errors.push(source?.split('/').at(-1))}
        }
        for(const s of document.styleSheets)get(s,s.href)
        return {list,errors}
      })
      console.log('RULE_LIST',JSON.stringify(await rules.evaluate(({list,errors})=>[errors,list.length,list.filter(s=>s.selector.includes('.ms-')).length])))
      const selectors=await rules.evaluate(({list})=>list.map(s=>s.selector).filter(s=>s.includes('.ms-')||s.includes('.music-studio')))
      for(const [i,selector] of selectors.entries()) console.log('INDEXED_RULE '+i+' '+selector.slice(0,137))
      await app.evaluate(root=>{
        const coach=root.querySelector('[data-el=coach]')
        const notice=root.querySelector('[data-el=notice]')
        const panel=coach.parentElement
        const {get,set}=Object.getOwnPropertyDescriptor(HTMLDetailsElement.prototype,'open')
        Object.defineProperty(coach,'open',{get,configurable:true,set(open){
          set.call(this,open)
          const mode=globalThis.ruleGroup
          if(mode.startsWith('reflect'))this.classList.toggle('is-expanded',open)
          if(mode.startsWith('single')||mode.startsWith('sync'))notice.classList.toggle('is-question',open)
          if(mode.startsWith('sync'))panel.classList.toggle('is-expanded',open)
        }})
      })
      for(const name of ['base','direct','directDoc','directCollab','directBack','reflect','reflectTwo','single','sync','syncTwo','syncDirect','baseAgain']){
        const count=await rules.evaluate(({list},name)=>{
          globalThis.ruleGroup=name
          let applied=0,index=0
          for(const {rule,selector:s} of list){
            const notice=s.includes('.ms-score-coach'),collab=s.includes('.ms-collaboration')
            const music=s.includes('.ms-')||s.includes('.music-studio')
            const t=music?index++:-1
            const which=music && (name.startsWith('only') ? name !== 'only'+t : name.startsWith('except') ? name === 'except'+t :
              {base:false,baseAgain:false,open:s.includes('[open'),hidden:s.includes('[hidden'),allExceptHidden:!s.includes('[hidden'),
              empty:s.includes(':empty'),focus:s.includes(':focus'),noGP:s.includes('.ms-gp-'),change:s.includes(':focus')||s.includes('[open'),musicHas:true}[name])
            const convert=name==='pseudoAll'||name==='pseudoThree'&&(notice||collab||s.includes('.ms-backing'))||
              name==='pseudoTwo'&&(notice||collab)||name==='pseudoDoc'&&notice||name==='pseudoBack'&&s.includes('.ms-backing')||name==='pseudoCollab'&&collab
            let next=which?':not(*)':convert&&music?s.replaceAll('[open]',':open')
              :name==='narrow'&&notice?s.replace(':has(.ms-score-coach',':has(> .ms-collaboration > .ms-score-coach')
              :name==='hideAll'&&music?s.replaceAll(':not([hidden])','')
              :name==='gridOnly'&&(collab||notice)?':not(*)'
              :name==='classOnly'&&(collab||notice||s.includes('.ms-backing'))?s.replaceAll('[open]','.is-open')
              :s
            const back=s.includes('.ms-backing')
            if(name==='direct'||name==='directBack'||name==='syncDirect'){
              if(back)next=s.replace(':has(.ms-backing',':has(> .ms-backing')
            }
            if(name==='direct'||name==='directCollab'){
              if(collab)next=s.replace(':has(details[open]:not([hidden]))',':has(> details[open]:not([hidden]), > div > details[open]:not([hidden]))')
            }
            if(name==='direct'||name==='directDoc'){
              if(notice)next=s.replace(':has(.ms-score-coach',':has(> .ms-collaboration > .ms-score-coach')
            }
            if(name.startsWith('reflect')&&(notice||collab||name==='reflect'&&back))next=s.replaceAll('[open]','.is-expanded')
            if(name.startsWith('sync')||name==='single'){
              if(notice)next='.ms-notice.is-question'+s.split('+ .ms-notice')[1]
              if(name!=='single'&&collab&&s.includes('[open]'))next='.ms-collaboration:not(.is-expanded)'
              if(name==='sync'&&back)next=s.replaceAll('[open]','.is-expanded')
            }
            if(next!==s)applied++
            if(rule.selectorText!==next)rule.selectorText=next
          }
          return applied
        },name)
        const group=[]
        for(let i=0;i<6;i++){
          await page.keyboard.press('Control+c')
          await settle()
          const a=await read()
          await measure('ask-'+name,'k')
          const b=await read()
          if(i===2)console.log('SCOPE_BOX '+name+' '+JSON.stringify(await app.evaluate(el=>{
            const get=s=>el.querySelector(s).getBoundingClientRect()
            const input=get('[data-coach=input]'),notice=get('[data-el=notice] > div')
            return [input.y,input.bottom,notice.y,notice.height,get('.ms-collaboration').height]
          })))
          group.push([samples.at(-1).dispatch,1000*(b.LayoutDuration-a.LayoutDuration),1000*(b.RecalcStyleDuration-a.RecalcStyleDuration)].map(n=>Math.round(10*n)/10))
          await page.keyboard.press('Escape')
        }
        console.log('RULE_COST '+JSON.stringify([name,count,group]))
      }
      await app.locator('[data-el=coach]').evaluate(el=>{delete el.open})
      await rules.dispose()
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
