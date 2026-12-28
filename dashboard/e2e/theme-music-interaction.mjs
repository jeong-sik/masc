import assert from 'node:assert/strict'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { observeGesture } from './studio-gesture.mjs'

const tracks = 12, measures = 64
function project(title = 'Track scroll') {
  const reader = new engine.importer.AlphaTexImporter()
  // Two pitches give the scale finder and next-bar choices actual work.
  const part = Array(measures).fill(':4 0.1 r 3.1 r').join(' | ')
  reader.initFromString(Array.from({ length: tracks }, (_, i) =>
    '\\track "Part ' + (i + 1) + '" \\instrument 25 ' + part).join(' '), new engine.Settings())
  const score = reader.readScore()
  score.title = title
  return { name: title + '.gp', mimeType: 'application/octet-stream',
    buffer: Buffer.from(new engine.exporter.Gp7Exporter().export(score)) }
}

// Compare a real pointer's dispatch and two frame callbacks in the same
// browser. Durations are diagnostic. Count replaced staff pages and lane
// repaints separately so slow or busy CI hosts don't decide correctness.
async function sample(app, click) {
  const pending = await app.evaluateHandle(root => {
    const source = root.querySelector('[data-el=score]')
    const paper = root.querySelector('[data-el=paper]')
    const frames = { source: 0, paper: 0, lanes: 0, labels: 0 }
    const scope = root.querySelector('[data-el=scoreTools] [data-tool=scope]')
    const harmony = root.querySelector('[data-el=composition] [data-compose=scope]')
    const panel = harmony.closest('details')
    const changes = { elements: 0, labels: 0 }
    const details = new MutationObserver(events => {
      for (const event of events) for (const node of event.removedNodes) {
        if (node.nodeType === Node.TEXT_NODE) changes.labels++
        if (node.nodeType === Node.ELEMENT_NODE) changes.elements++
      }
    })
    if (panel.open) details.observe(panel, { subtree: true, childList: true })
    const labels = [scope, harmony, ...root.querySelectorAll('[data-el=coach] [data-coach=scope], [data-el=coach] [data-coach=status], [data-k=range]')]
    const observer = new MutationObserver(changes => {
      for (const event of changes) {
        if (labels.includes(event.target)) frames.labels += event.removedNodes.length
        else for (const node of event.removedNodes)
          if (node.nodeName.toLowerCase() === 'svg') frames[event.target === source ? 'source' : 'paper']++
      }
    })
    for (const el of [source, paper, ...labels]) observer.observe(el, { childList: true })
    const contexts = [...root.querySelectorAll('.ms-track-lane canvas')].map(c => c.getContext('2d'))
    for (const ctx of contexts) {
      const clear = ctx.clearRect
      ctx.clearRect = function (...args) { frames.lanes++; return clear.apply(this, args) }
    }
    let start
    const begin = () => { start = performance.now() }
    const end = () => {
      frames.event = performance.now() - start
    }
    root.addEventListener('pointerdown', begin, { capture: true, once: true })
    root.addEventListener('click', end, { once: true })
    return () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => {
      observer.disconnect()
      details.disconnect()
      root.removeEventListener('pointerdown', begin, true)
      root.removeEventListener('click', end)
      for (const ctx of contexts) delete ctx.clearRect
      frames.scope = scope.textContent
      frames.harmony = harmony.textContent
      if (panel.open) frames.composer = changes
      resolve({ ...frames, frames: performance.now() - start })
    })))
  })
  const finish = await observeGesture(app)
  try {
    await click()
    const row = await pending.evaluate(end => end())
    assert(Number.isFinite(row.frames))
    return row
  } finally {
    await pending.dispose()
    console.info('MUSIC_GESTURE', JSON.stringify(await finish()))
  }
}

async function wheel(page, target, amount) {
  await target.hover()
  // Ignore scrolling caused by hover. A fractional distance to the edge
  // can already round to zero while this wheel is still moving the list.
  const view = await target.evaluateHandle((node, delta) => {
    const controller = new AbortController()
    const { signal } = controller
    const motion = { node, from: node.scrollTop, settled: false, controller }
    node.addEventListener('wheel', event => {
      if (event.deltaY * delta <= 0) return
      const edge = delta < 0 ? 0 : node.scrollHeight - node.clientHeight
      // Scrolling outward at the edge produces no scrollend event.
      if (motion.from === edge) motion.settled = true
      else node.addEventListener('scrollend', () => {
        motion.settled = (node.scrollTop - motion.from) * delta > 0
      }, { signal })
    }, { signal, capture: true, passive: true, once: true })
    return motion
  }, amount)
  try {
    await page.mouse.wheel(0, amount)
    const reached = await page.waitForFunction(({ view: { node, from, settled }, amount }) => {
      if (!node.isConnected) throw new Error('The scroller was replaced while scrolling')
      if (!settled) return false
      const { scrollTop: top, clientHeight: height, scrollHeight: length } = node
      const end = length - height
      if (from + amount <= 0) return top === 0
      if (from + amount >= end) return Math.abs(end - top) < 1
      return amount > 0 ? top > from : top < from
    }, { view, amount })
    await reached.dispose()
    return await view.evaluate(({ node }) => [node.scrollTop, node.clientHeight, node.scrollHeight])
  } finally {
    try {
      if (!page.isClosed()) await view.evaluate(({ controller }) => controller.abort())
    } finally {
      await view.dispose()
    }
  }
}

async function checkSourceRest(page, app, directory) {
  const reader = new engine.importer.AlphaTexImporter()
  reader.initFromString(String.raw`\track "Guitar" \instrument 25 :1 0.1 | r | r | r | r | 1.1`, new engine.Settings())
  const score = reader.readScore()
  score.title = 'Four silent measures'
  score.stylesheet.perTrackMultiBarRest = new Set([0])
  const file = { name: 'Silence.gp', mimeType: 'application/octet-stream',
    buffer: Buffer.from(new engine.exporter.Gp7Exporter().export(score)) }
  const source = app.locator('[data-el=score]')
  const tool = name => app.locator('[data-el=scoreTools] [data-tool="' + name + '"]')
  await app.locator('[data-el=file]').setInputFiles(file)
  await app.locator('[data-el=name]').filter({ hasText: score.title }).waitFor()
  const glyph = String.fromCodePoint(engine.model.MusicFontSymbol.RestHBarLeft)
  await source.locator('svg text').filter({ hasText: glyph }).first().waitFor()
  await tool('next').click()
  assert.equal(await tool('scope').textContent(), '2마디')
  const cursor = source.locator('.ms-bar-highlight')
  const first = await cursor.boundingBox()
  assert(first && first.width > 0)
  const y = first.y + first.height / 2
  await page.mouse.click(first.x + 3.5 * first.width, y)
  assert.equal(await tool('scope').textContent(), '5마디')
  assert.equal(await app.locator('[data-el=time]').textContent(), '005.01')
  const last = await cursor.boundingBox()
  assert(last && Math.abs(last.x - first.x - first.width * 3) < 1)
  await page.keyboard.down('Shift')
  try {
    await page.mouse.click(first.x + 1.5 * first.width, y)
  } finally { await page.keyboard.up('Shift') }
  assert.equal(await tool('scope').textContent(), '3–5마디')
  assert.equal(await tool('loop').getAttribute('aria-pressed'), 'true')
  await app.screenshot({ path: join(directory, 'desktop-music-source-rest.png') })
  await page.keyboard.press('Escape')
  assert.equal(await cursor.isVisible(), false)
  assert.equal(await tool('clear').isEnabled(), false)
  console.info('MUSIC_REST', JSON.stringify({ first, last, selected: [3, 5] }))
}

export async function checkInteraction(page, app, directory, fonts) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const meter = []
  const rows = el('tracks'), source = el('score')
  const lanes = rows.locator('.ms-track-lane canvas')
  await el('file').setInputFiles(project())
  await lanes.nth(tracks - 1).waitFor({ state: 'attached' })
  await source.locator('svg').first().waitFor()
  assert.equal(await lanes.count(), tracks)
  const position = {
    source: await wheel(page, source, 610),
    down: await wheel(page, rows, 1200),
  }
  const last = rows.locator('.ms-track-row').last()
  assert(position.source[0] > 0 && position.down[0] > 0)
  const track = await last.locator('.ms-track-info button').first().evaluate(button => {
    const box = button.getBoundingClientRect()
    const x = box.left + box.width / 2, y = box.top + box.height / 2
    return { x, y, visible: button.contains(document.elementFromPoint(x, y)) }
  })
  assert(track.visible, 'The wheel must bring the last track under the pointer')
  await page.mouse.click(track.x, track.y)
  assert.equal(await el('trackName').innerText(), 'Part ' + tracks)
  position.afterTrack = await rows.evaluate(element => element.scrollTop)
  assert.equal(position.afterTrack, position.down[0])
  const lane = lanes.last()
  const width = (await lane.boundingBox()).width
  for (const fraction of [0.08, 0.22, 0.42]) {
    meter.push(await sample(app, () => lane.click({ position: { x: width * fraction, y: 16 } })))
    const playing = await lane.evaluate(canvas => {
      const box = canvas.getBoundingClientRect()
      const y = box.top + box.height / 2
      const head = [...canvas.closest('[data-el=tracks]').querySelectorAll('.ms-lane-head')]
        .map(node => node.getBoundingClientRect()).find(rect => rect.top <= y && rect.bottom > y)
      return head && head.left - box.left
    })
    assert(Math.abs(playing - width * fraction) < 2, 'The playhead must cross the clicked point on the scrolled lane')
  }
  assert.equal(new Set(meter.map(row => row.scope)).size, meter.length)
  const marker = await app.locator('.ms-arr-head').evaluate(head => {
    const arrow = getComputedStyle(head, '::before')
    return { width: parseFloat(arrow.width), height: parseFloat(arrow.borderTopWidth) }
  })
  assert(marker.width < 12 && marker.height > 0, 'The ruler arrow must mark one position without covering later bars')
  assert.equal(await app.locator('[data-tool=clear]').isEnabled(), true)
  await app.screenshot({ path: join(directory, 'desktop-music-scroll.png') })
  const height = () => source.evaluate(element => element.clientHeight)
  const initial = await height()
  await el('toggleTracks').click()
  assert.equal(await rows.isVisible(), false)
  assert(await height() > initial)
  await el('toggleTracks').click()
  assert.equal(await height(), initial)
  assert.equal(await rows.evaluate(node => node.scrollTop), position.afterTrack)
  position.up = await wheel(page, rows, -1200)
  assert.equal(position.up[0], 0)
  const grip = el('trackSize')
  await grip.press('Home')
  assert(await height() > initial)
  await grip.press('Enter')
  assert.equal(await height(), initial)
  const box = await grip.boundingBox()
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width / 2, box.y + 80)
  await page.mouse.up()
  assert(await height() > initial)
  await grip.dblclick()
  assert.equal(await height(), initial)
  await page.keyboard.press('Escape')
  assert.equal(await source.locator('.ms-bar-highlight').isVisible(), false)
  assert.equal(await rows.locator('.ms-lane-selection:visible').count(), 0)
  await el('scoreView').click()
  const paper = el('paper')
  await paper.press('Home')
  const notes = paper.locator('[data-part=staff][data-note-id]')
  await page.evaluate(()=>{
    window.marks = []
    window.stamp = (name)=>window.marks.push([name,performance.now()])
    for (const name of ['pointerdown','pointerup','click']) {
      window.addEventListener(name,()=>window.stamp('in_'+name),true)
      window.addEventListener(name,()=>window.stamp('out_'+name))
    }
    const resume=AudioContext.prototype.resume
    AudioContext.prototype.resume = function() {
      window.stamp('resume_'+this.state)
      const p = resume.call(this)
      window.stamp('resumed')
      return p
    }
  })
  const record=async (mode,i)=>{
    const data=await page.evaluate(()=>window.marks.splice(0))
    const picked=data.map(([name,time],k)=>[name,+((time-(data[k-1]?.[1]??time)).toFixed(3))])
    console.info('FOCUS_COST',JSON.stringify({mode,i,picked}))
  }
  assert.equal(fonts.length, 0, 'Opening a score and moving through tracks must not request an instrument')
  const clicks = []
  for (const index of [0, 1, 2, 3, 0]) {
    const note = notes.nth(index)
    const id = await note.getAttribute('data-note-id')
    clicks.push(await sample(app, () => note.click()))
    await record('cold',clicks.length)
    assert.equal(await el('paper').locator('[data-part=staff].is-picked').first().getAttribute('data-note-id'), id)
  }
  assert.equal(await el('copyNotes').isEnabled(), true)
  const panel = el('composition').locator('.ms-composition')
  const summary = panel.locator(':scope > summary')
  await summary.click()
  await panel.locator('[data-idea]').first().waitFor()
  const compose = []
  for (const index of [1, 2, 3, 0, 1, 2, 3, 0]) {
    const note = notes.nth(index)
    const id = await note.getAttribute('data-note-id')
    const result = await sample(app, () => note.click())
    await record('first',compose.length)
    assert.equal(await paper.locator('[data-part=staff].is-picked').first().getAttribute('data-note-id'), id)
    assert.equal(result.harmony, result.scope)
    assert.equal(await panel.locator('[data-compose=next]').textContent(), (index < 2 ? '2' : '3') + '마디 첫 음')
    const pitch = index % 2 === 0 ? 64 : 67
    assert(await panel.locator('.ms-picked-pitch[data-pitch="' + pitch + '"]').count() > 0)
    compose.push(result)
  }
  console.info('MUSIC_COMPOSER', JSON.stringify({ tracks, measures, compose }))
  const switches=await page.evaluate(async()=>{
    const el=s=>document.querySelector(s)
    const root=el('.music-studio'), paper=el('[data-el=paper]'), summary=el('.ms-composition>summary')
    const shell=el('[data-el=score]'), lines=el('.ms-arrangement'), composition=el('[data-el=composition]')
    const node=()=>{const d=document.createElement('div');d.tabIndex=0;d.style='position:fixed;top:0;left:0;width:2px;height:2px;pointer-events:none;';document.body.append(d);return d}
    const a=node(),b=node()
    const raf=()=>new Promise(requestAnimationFrame)
    const results=[]
    const change=async (name,from=summary,to=paper) => {
      await raf();await raf()
      const force=node=>{node.focus({preventScroll:true});if(document.activeElement!==node)throw Error(name+' '+node.tagName)}
      const measurements=[]
      for(let j=0;j<6;j++) {
        await raf()
        const t=performance.now()
        force(from)
        const leave=performance.now()-t
        await raf()
        const start=performance.now()
        force(to)
        measurements.push([leave,performance.now()-start])
      }
      results.push({name,n:document.querySelectorAll('*').length,measurements})
    }
    const without=async(name,target,fn,detach=false)=>{
      const children=detach?[target]:Array.from(target.childNodes)
      const parent=children[0]?.parentNode,next=children.at(-1)?.nextSibling
      children.forEach(x=>x.remove())
      try {await fn(name)}
      finally {for(const n of children)parent.insertBefore(n,next)}
    }
    const simple=name=>change(name,a,b)
    const both=async name=>{await change(name);await simple(name+'Simple')}
    await both('regular')
    await without('source',shell,both)
    await without('tracks',lines,both)
    await without('notes',paper,both)
    await without('composer',composition,async name=>{await change(name,a,paper);await simple(name+'Simple')})
    const styles=Array.from(document.styleSheets)
    const rules=[]
    function findRules(style) {for(const rule of style.cssRules??[]) {
      if(rule.selectorText&&rule.selectorText.includes('focus'))rules.push([rule,rule.selectorText])
      if(rule.cssRules)findRules(rule)
      if(rule.styleSheet)findRules(rule.styleSheet)
    }}
    for(const style of styles)try{findRules(style)}catch{}
    for(const [rule] of rules)rule.selectorText='.unlikely-focus-selector-benchmark'
    await both('noFocusRules')
    for(const [rule,selector] of rules)rule.selectorText=selector
    await both('restoreRules')
    const style=document.createElement('style')
    document.head.append(style)
    style.textContent='.music-studio,.music-studio *{-webkit-user-select:none!important;user-select:none!important}'
    await both('noSelection')
    style.textContent='.music-studio{content-visibility:hidden!important}'
    await simple('invisible')
    style.textContent='.music-studio{display:none!important}'
    await simple('hidden')
    style.remove()
    await without('studio',root,simple,true)
    await both('final')
    a.remove();b.remove()
    return results
  })
  for(const data of switches)console.info('FOCUS_SWITCH',JSON.stringify(data))
  return
  for(let round=0;round<3;round++) {
    const modes=['standard','settled','prefocused','skip','surface','layout','paint','noEffects','choices','standard']
    if (round===1) modes.reverse()
    for(const mode of modes) {
      await summary.click()
      await panel.locator('[data-idea]').first().waitFor({state:'hidden'})
      await page.evaluate(mode=>{
        window.variant=mode
        let style=document.getElementById('measure-style')
        if(!style) {
          style=document.createElement('style')
          style.id='measure-style'
          document.head.append(style)
        }
        style.textContent=({
          surface:'.ms-score-surface {contain:strict!important}',
          layout:'.music-studio .ms-composition {contain:layout style!important}',
          paint:'.music-studio .ms-composition {contain:content!important}',
          noEffects:'.music-studio * {transition:none!important;animation:none!important;box-shadow:none!important;filter:none!important}',
          choices:'.ms-fretboard {contain:layout paint style!important}',
        })[mode]??''
      },mode)
      await summary.click()
      await panel.locator('[data-idea]').first().waitFor()
      await page.evaluate(async()=>{
        window.marks=[]
        if(window.variant==='settled') for(let j=0;j<9;j++)await new Promise(requestAnimationFrame)
        if(window.variant==='prefocused') {
          window.stamp('beforeFocus')
          document.querySelector('.ms-score-surface').focus({preventScroll:true})
          window.stamp('preFocused')
        }
      })
      const note=notes.nth((round+1)%4)
      await sample(app,()=>note.click())
      await record(mode,round)
    }
  }
  await page.evaluate(()=>{window.variant='standard';document.getElementById('measure-style')?.remove()})
  await notes.first().click()
  for (const row of compose) {
    assert.deepEqual(row.composer, { elements: 0, labels: 0 })
    assert.deepEqual([row.source, row.paper, row.lanes], [0, 0, 0])
  }
  const chart = panel.locator('[data-compose=measures]')
  const cells = chart.locator('[data-measure-tick]')
  assert.equal(await cells.count(), 0)
  await chart.locator('summary').click()
  await cells.nth(1).waitFor()
  assert.equal(await cells.count(), 2)
  assert.equal(await el('copyNotes').isEnabled(), true)
  await cells.nth(1).click()
  assert.equal(await chart.evaluate(node => node.open), false)
  assert.equal(await panel.locator('[data-compose=scope]').textContent(), '2마디')
  assert.equal(await panel.locator('[data-compose=next]').textContent(), '3마디 첫 음')
  assert.equal(await el('copyNotes').isEnabled(), false)
  assert.equal(await app.locator('[data-tool=clear]').isEnabled(), true)
  console.info('MUSIC_BAR_MAP first visit selected the second measure without copying a note')
  await summary.click()
  await paper.focus()
  await page.keyboard.press('Escape')
  assert.equal(await el('copyNotes').isEnabled(), false)
  assert.equal(await app.locator('[data-tool=clear]').isEnabled(), false)
  position.afterEscape = {
    notes: await el('paper').locator('.is-picked').count(),
    range: await el('paper').locator('[data-bar].is-selected').count(),
    canPick: await app.locator('[data-tool=pick]').isEnabled(),
  }
  console.info('MUSIC_INTERACTION', JSON.stringify({ tracks, measures, position, meter, clicks }))
  assert.deepEqual(position.afterEscape, { notes: 0, range: 0, canPick: false })
  for (const sample of [...meter, ...clicks]) {
    assert.deepEqual([sample.source, sample.paper, sample.lanes, sample.labels], [0, 0, 0, 0])
    assert.equal(sample.harmony, sample.scope)
  }
  const firstId = await notes.first().getAttribute('data-note-id')
  const [top, visible, length] = await wheel(page, paper, 100000)
  assert(top > 0 && top + visible >= length - 1)
  const end = paper.locator('[data-bar="' + measures + '"]')
  await end.waitFor()
  // A locator click would scroll the page on its own. Check the actual
  // position and the hit target before giving Playwright that chance.
  const lastHit = () => notes.last().evaluate(node => {
    const view = node.closest('[data-el=paper]')
    const bounds = node.getBoundingClientRect()
    const x = bounds.x + bounds.width / 2, y = bounds.y + bounds.height / 2
    const target = document.elementFromPoint(x, y)
    return { visible: node.contains(target), id: node.dataset.noteId, x, y,
      top: view.scrollTop, height: view.clientHeight, total: view.scrollHeight,
      document: node.closest('[data-el=document]').scrollTop }
  })
  const hit = await lastHit()
  assert(hit.visible)
  assert.notEqual(firstId, hit.id)
  await page.mouse.click(hit.x, hit.y)
  assert.equal(await end.evaluate(node => node.classList.contains('is-selected')), true)
  const picked = await lastHit()
  console.info('MUSIC_END', JSON.stringify({ hit, picked, top, length, visible }))
  assert.equal(picked.id, hit.id)
  assert.equal(hit.top, top)
  assert.equal(picked.top, top)
  assert.equal(picked.y, hit.y)
  await app.locator('[data-tool=clear]').click()
  assert.equal(await paper.locator('.is-picked, [data-bar].is-selected').count(), 0)
  assert.equal((await wheel(page, paper, -100000))[0], 0)
  await notes.first().click()
  assert.equal(await paper.locator('.is-picked[data-part=staff]').first().getAttribute('data-note-id'), firstId)
  await page.setViewportSize({ width: 390, height: 844 })
  await el('sourceView').click()
  assert((await wheel(page, source, 670))[0] > 0)
  assert((await wheel(page, rows, 1200))[0] > 0)
  await el('toggleTracks').click()
  assert.equal(await rows.isVisible(), false)
  const compact = await app.locator('.ms-collaboration').evaluate(panel => {
    const items = Array.from(panel.querySelectorAll(':scope > details > summary, :scope > div > details > summary'))
      .filter(el => el.clientHeight)
    return { available: panel.clientWidth, items: items.map(el => ({
      width: el.clientWidth, content: el.scrollWidth, height: el.clientHeight,
    })) }
  })
  assert(compact.items.length >= 2)
  for (const item of compact.items) {
    assert(item.width >= compact.available * 0.9)
    assert(item.content <= item.width + 1)
    assert(item.height < 64)
  }
  const toggleInput = el('inputTools').locator(':scope > summary')
  await toggleInput.click()
  assert(await el('inputTools').evaluate(el => el.open))
  await toggleInput.click()
  await page.screenshot({ path: join(directory, 'phone-music-scroll.png') })
  await el('file').setInputFiles(project('Another score'))
  await el('name').filter({ hasText: 'Another score' }).waitFor()
  await source.locator('svg').first().waitFor()
  assert.equal(await source.evaluate(node => node.scrollTop), 0)
  await el('toggleTracks').click()
  assert.equal(await rows.isVisible(), true)
  assert.equal(await rows.evaluate(node => node.scrollTop), 0)
  assert.equal(await el('trackName').innerText(), 'Part 1')
  console.info('MUSIC_SCROLL', JSON.stringify({ top, visible, length, initial, measures, tracks, compact }))
  await page.setViewportSize({ width: 1440, height: 900 })
  await checkSourceRest(page, app, directory)
}
