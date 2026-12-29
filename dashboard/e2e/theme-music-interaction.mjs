import assert from 'node:assert/strict'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { focusTransfers, observeGesture } from './studio-gesture.mjs'

const tracks = 26, measures = 16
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

export async function checkInteraction(page, app, directory, fonts, revised,mode) {
  const el = key => app.locator('[data-el="' + key + '"]')
  const rows=el('tracks'), lanes=rows.locator('.ms-track-lane canvas'), grip=el('trackSize')
  const afterLayout=()=>page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>done()))))
  await app.waitFor()
  if(revised==='bounded')await page.addStyleTag({content:'.wk-music > div:last-child{flex:1!important}'})
  if(revised==='contain')await page.addStyleTag({content:'.ms-document{contain:size!important}'})
  await el('file').setInputFiles(project('Track growth'))
  await lanes.nth(tracks-1).waitFor({state:'attached'})
  await el('score').locator('svg').first().waitFor()
  const showTracks=()=>el('toggleTracks').click()
  if(mode!=='source') await el(mode+'View').click()
  const geometry=async stage=>{
    const dims=await rows.evaluate(node=>({screen:[innerWidth,innerHeight],shell:node.closest('.wk-music').clientHeight,host:getComputedStyle(node.closest('.music-studio').parentNode).flex,area:node.closest('[data-el=document]').clientHeight,studio:node.closest('.music-studio').clientHeight,height:node.clientHeight, scroll:node.scrollHeight,top:node.scrollTop,css:node.style.maxHeight,grip:node.closest('section').querySelector('[data-el=trackSize]')?.getAttribute('aria-valuemax')}))
    console.info('RESIZE_GEOMETRY '+JSON.stringify({mode,revised,stage,...dims}))
  }
  await page.setViewportSize({ width: 1440, height: 1800 })
  await afterLayout()
  await geometry('wide')
  await grip.press('End')
  await afterLayout()
  await geometry('large')
  const tall = await rows.evaluate(node => node.clientHeight)
  await showTracks(false)
  await page.setViewportSize({ width: 1440, height: 640 })
  await afterLayout()
  await geometry('short')
  await el('addMenu').locator('summary').click()
  await el('addTrack').click()
  await afterLayout()
  await geometry('initial')
  await afterLayout()
  await afterLayout()
  await afterLayout()
  assert.equal(await lanes.count(), tracks + 1)
  await geometry('added')
  const positionResult=await rows.evaluate(node=>({top:node.scrollTop,height:node.clientHeight,total:node.scrollHeight,missing:node.scrollHeight-node.scrollTop-node.clientHeight}))
  console.info('RESIZE_LAST '+ JSON.stringify({mode,revised,tall,...positionResult}))
  const end=await rows.evaluate(node=>{const last=[...node.querySelectorAll('.ms-track-row')].at(-1).getBoundingClientRect();const box=node.getBoundingClientRect();const hit=document.elementFromPoint(last.x+last.width/2,last.y+last.height/2);return {hit:!!hit?.closest('.ms-track-row.is-selected'),ancestorTop:node.closest('[data-el=document]').scrollTop,last:last.bottom,list:box.bottom,window:innerHeight,visible:last.bottom<=box.bottom+1}})
  console.info('RESIZE_END '+JSON.stringify({mode,revised,...end}))
  if(revised)assert(end.hit&&end.visible&&Math.abs(positionResult.missing)<1&&positionResult.height<tall)
}
