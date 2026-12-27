import assert from 'node:assert/strict'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'

const tracks = 12, measures = 64
function project() {
  const reader = new engine.importer.AlphaTexImporter()
  const part = Array(measures).fill(':4 0.1 r 0.1 r').join(' | ')
  reader.initFromString(Array.from({ length: tracks }, (_, i) =>
    '\\track "Part ' + (i + 1) + '" \\instrument 25 ' + part).join(' '), new engine.Settings())
  const score = reader.readScore()
  score.title = 'Track scroll'
  return { name: 'Scroll.gp', mimeType: 'application/octet-stream',
    buffer: Buffer.from(new engine.exporter.Gp7Exporter().export(score)) }
}

// Compare a real pointer's dispatch and two frame callbacks in the same
// browser. Durations are diagnostic. Count replaced staff pages and lane
// repaints separately so slow or busy CI hosts don't decide correctness.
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
    let start
    const begin = () => { start = performance.now() }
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
      resolve({ ...frames, frames: performance.now() - start })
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
  await last.locator('.ms-track-info button').first().click()
  position.afterTrack = await rows.evaluate(element => element.scrollTop)
  const lane = lanes.last()
  const width = (await lane.boundingBox()).width
  for (const fraction of [0.08, 0.22, 0.42])
    meter.push(await sample(app, () => lane.click({ position: { x: width * fraction, y: 16 } })))
  await app.screenshot({ path: join(directory, 'desktop-music-scroll.png') })
  position.up = await wheel(page, rows, -1200)
  await el('scoreView').click()
  const notes = el('paper').locator('[data-part=staff][data-note-id]')
  const clicks = []
  for (const index of [0, 1, 2, 3, 0]) {
    const note = notes.nth(index)
    const id = await note.getAttribute('data-note-id')
    clicks.push(await sample(app, () => note.click()))
    assert.equal(await el('paper').locator('[data-part=staff].is-picked').first().getAttribute('data-note-id'), id)
  }
  await page.keyboard.press('Escape')
  position.afterEscape = {
    notes: await el('paper').locator('.is-picked').count(),
    range: await el('paper').locator('[data-bar].is-selected').count(),
    canPick: await app.locator('[data-tool=pick]').isEnabled(),
  }
  console.info('MUSIC_INTERACTION', JSON.stringify({ tracks, measures, position, meter, clicks }))
}
