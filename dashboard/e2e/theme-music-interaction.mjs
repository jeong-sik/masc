import assert from 'node:assert/strict'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'

const tracks = 12, measures = 64
function project(title = 'Track scroll') {
  const reader = new engine.importer.AlphaTexImporter()
  const part = Array(measures).fill(':4 0.1 r 0.1 r').join(' | ')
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
// Temporary CI measurements for the main Studio selection fixture.
async function profilePicks(page) {
  const { SourceMap } = await import('node:module')
  const { readFileSync, existsSync } = await import('node:fs')
  const maps = new Map()
  const session = await page.context().newCDPSession(page)
  await session.send('Profiler.enable')
  await session.send('Profiler.setSamplingInterval', { interval: 200 })
  await session.send('Performance.enable')
  const metrics = async () => new Map((await session.send('Performance.getMetrics')).metrics.map(m => [m.name, m.value]))
  let before
  function location(frame) {
    const { url, functionName, lineNumber, columnNumber } = frame
    if (!url) return functionName || 'unknown'
    const source = url.split('/').at(-1).split('?')[0]
    if (!maps.has(source)) {
      const path = join(process.cwd(), '../assets/dashboard/assets', source + '.map')
      maps.set(source, existsSync(path) ? new SourceMap(JSON.parse(readFileSync(path, 'utf8'))) : null)
    }
    const entry = maps.get(source)?.findEntry(lineNumber, columnNumber)
    return entry?.originalSource ? entry.originalSource.split('/').at(-1) + ':' + (entry.originalLine + 1)
      : source.slice(-21) + ':' + lineNumber + ':' + functionName
  }
  return {
    async start() {
      before = await metrics()
      await session.send('Profiler.start')
    },
    async end(label) {
      const { profile } = await session.send('Profiler.stop')
      const after = await metrics()
      const counts = Object.create(null)
      const add = (name, value) => { counts[name] = (counts[name] || 0) + value }
      const walk = (id, caller) => {
        const node = profile.nodes[id - 1]
        const here = location(node.callFrame)
        if (node.hitCount) add(here + ' from ' + caller, node.hitCount)
        for (const i of node.children || []) walk(i, here)
      }
      if (profile.nodes.every((n, i) => n.id === i + 1)) walk(1, '')
      const elapsed = Object.fromEntries(['LayoutCount','RecalcStyleCount','ScriptDuration','LayoutDuration','RecalcStyleDuration','TaskDuration','JSHeapUsedSize'].map(k => [k, after.get(k) - before.get(k)]))
      const rows = Object.entries(counts).sort((a,b) => b[1] - a[1]).slice(0,26)
      console.info('MUSIC_PROFILE_' + label, JSON.stringify({ elapsed, rows }))
    },
    async close() { await session.detach() },
  }
}
async function sample(app, click) {
  const pending = await app.evaluateHandle(root => {
    const source = root.querySelector('[data-el=score]')
    const paper = root.querySelector('[data-el=paper]')
    const frames = { source: 0, paper: 0, lanes: 0 }
    const observer = new MutationObserver(changes => {
      for (const event of changes) for (const node of event.removedNodes)
        if (node.nodeName.toLowerCase() === 'svg') frames[event.target === source ? 'source' : 'paper']++
    })
    for (const el of [source, paper]) observer.observe(el, { childList: true })
    const contexts = [...root.querySelectorAll('.ms-track-lane canvas')].map(c => c.getContext('2d'))
    for (const ctx of contexts) {
      const clear = ctx.clearRect
      ctx.clearRect = function (...args) { frames.lanes++; return clear.apply(this, args) }
    }
    const writes = Object.create(null)
    const changes = new MutationObserver(records => {
      for (const record of records) {
        const el = record.target.nodeType === 1 ? record.target : record.target.parentElement
        const key = el?.getAttribute('data-el') || el?.getAttribute('data-tool') || el?.getAttribute('data-compose') ||
          String(el?.getAttribute('class') || el?.nodeName).split(' ')[0]
        const name = key + '/' + (record.attributeName || record.type)
        writes[name] = (writes[name] || 0) + 1
      }
    })
    let start
    const begin = () => {
      changes.observe(root, {attributes:true, childList:true, characterData:true, subtree:true})
      start = performance.now()
    }
    const end = () => {
      frames.event = performance.now() - start
    }
    root.addEventListener('pointerdown', begin, { capture: true, once: true })
    root.addEventListener('click', end, { once: true })
    return () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => {
      observer.disconnect()
      root.removeEventListener('pointerdown', begin, true)
      root.removeEventListener('click', end)
      for (const ctx of contexts) delete ctx.clearRect
      changes.disconnect()
      resolve({ ...frames, frames: performance.now() - start, writes: Object.entries(writes).sort((a,b) => b[1]-a[1]).slice(0,14) })
    })))
  })
  try {
    await click()
    const row = await pending.evaluate(end => end())
    assert(Number.isFinite(row.frames))
    return row
  } finally { await pending.dispose() }
}

async function wheel(page, target, amount) {
  await target.hover()
  await page.mouse.wheel(0, amount)
  return target.evaluate(element => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() =>
    resolve([element.scrollTop, element.clientHeight, element.scrollHeight])))))
}

export async function checkInteraction(page, app, directory) {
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
  await last.locator('.ms-track-info button').first().click()
  position.afterTrack = await rows.evaluate(element => element.scrollTop)
  assert.equal(position.afterTrack, position.down[0])
  const lane = lanes.last()
  const width = (await lane.boundingBox()).width
  const cpu = await profilePicks(page)
  await cpu.start()
  for (const fraction of [0.08, 0.22, 0.42])
    meter.push(await sample(app, () => lane.click({ position: { x: width * fraction, y: 16 } })))
  await cpu.end('LANES')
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
  const clicks = []
  await cpu.start()
  for (const index of [0, 1, 2, 3, 0]) {
    const note = notes.nth(index)
    const id = await note.getAttribute('data-note-id')
    clicks.push(await sample(app, () => note.click()))
    assert.equal(await el('paper').locator('[data-part=staff].is-picked').first().getAttribute('data-note-id'), id)
  }
  await page.keyboard.press('Escape')
  await cpu.end('NOTES')
  await cpu.close()
  position.afterEscape = {
    notes: await el('paper').locator('.is-picked').count(),
    range: await el('paper').locator('[data-bar].is-selected').count(),
    canPick: await app.locator('[data-tool=pick]').isEnabled(),
  }
  console.info('MUSIC_INTERACTION', JSON.stringify({ tracks, measures, position, meter, clicks }))
  assert.deepEqual(position.afterEscape, { notes: 0, range: 0, canPick: false })
  for (const sample of [...meter, ...clicks])
    assert.deepEqual([sample.source, sample.paper, sample.lanes], [0, 0, 0])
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
}
