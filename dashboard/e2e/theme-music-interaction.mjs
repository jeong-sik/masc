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
  assert(position.source[0] > 0 && position.down[0] > 0)
  await last.locator('.ms-track-info button').first().click()
  position.afterTrack = await rows.evaluate(element => element.scrollTop)
  assert.equal(position.afterTrack, position.down[0])
  const lane = lanes.last()
  const width = (await lane.boundingBox()).width
  for (const fraction of [0.08, 0.22, 0.42])
    meter.push(await sample(app, () => lane.click({ position: { x: width * fraction, y: 16 } })))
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
  await page.setViewportSize({ width: 1440, height: 900 })
  await largeGp(page, app, directory)
}

// Observe the real GP editor on the same project as the main view.
// A click travels through gesture tracking, selection, inspector and grid.
async function largeGp(page, app, directory) {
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
  const samples = []
  async function use(target, expected) {
    const pulse = await editor.evaluateHandle(root => {
      const page = root.querySelector('[data-gp=paper]')
      const tools = root.querySelector('[data-gp=tools]')
      const palette = root.querySelector('[data-gp=palette]')
      const grid = root.querySelector('[data-gp=overview]')
      let start, end
      const counts = { page: 0, tools: 0, palette: 0, grid: 0, replaced: 0 }
      const observer = new MutationObserver(records => {
        for (const record of records) {
          if (page.contains(record.target)) counts.page++
          if (tools?.contains(record.target)) counts.tools++
          if (palette.contains(record.target)) counts.palette++
          if (grid.contains(record.target)) counts.grid++
          if (record.target === page) for (const node of record.removedNodes)
            if (node.nodeName.toLowerCase() === 'svg') counts.replaced++
        }
      })
      observer.observe(root, { subtree: true, childList: true, attributes: true })
      const timeline = {}
      const begin = () => { start = performance.now(); let last = start; window.__mscStage = key => { const now = performance.now(); timeline[key] = +(now - last).toFixed(2); last = now } }
      const finish = () => { end = performance.now() }
      root.addEventListener('pointerdown', begin, { capture: true, once: true })
      root.addEventListener('pointerup', finish, { once: true })
      return () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => {
        observer.disconnect()
        root.removeEventListener('pointerdown', begin, true)
        root.removeEventListener('pointerup', finish)
        delete window.__mscStage
        resolve({ timeline, ...counts, event: end - start, frames: performance.now() - start })
      })))
    })
    try {
      await target()
      const row = await pulse.evaluate(end => end())
      samples.push(row)
      assert.equal(await pick('bar').inputValue(), String(expected + 1))
    } finally { await pulse.dispose() }
  }
  const dev = await page.context().newCDPSession(page)
  await dev.send('Performance.enable')
  const stats = async () => Object.fromEntries((await dev.send('Performance.getMetrics')).metrics.map(item => [item.name, item.value]))
  const delay = () => editor.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))))
  const baseline = '.ms-gp-editor'
  const conditions = {
    mounted: '',
    paper: baseline + ' [data-gp="paper"]{contain:strict !important}',
    separated: baseline + ', ' + baseline + ' [data-gp="paper"], ' + baseline + ' [data-overview=scroll], ' +
      baseline + ' [data-gp=tools]{contain:strict !important}',
    outside: '.music-studio > :not(dialog,script,style,link){content-visibility:hidden !important}',
    panel: baseline + '{container-type:normal !important}',
    viewport: 'body * {transition:none !important;animation:none !important}',
    again: ''
  }
  try {
    for (const [label, content] of Object.entries(conditions)) {
      const style = content ? await page.addStyleTag({ content }) : null
      try {
        await delay()
        const geometry = await editor.evaluate(root => ['paper','tools','overview'].map(key => {
          const item = root.querySelector('[data-gp=' + key + ']')
          return [item.clientWidth, item.clientHeight, item.childElementCount, item.getElementsByTagName('*').length]
        }))
        samples.length = 0
        const initialStats = await stats()
        for (const bar of [1, 3, 2, 4, 0]) await use(() => cell(bar).click(), bar)
        await pick('paper').press('Home')
        await pick('paper').evaluate(node => { node.scrollTop = 0 })
        for (const [index, bar] of [[1, 0], [2, 1], [3, 1], [0, 0], [1, 0]]) {
          const point = await pick('paper').evaluate((paper, { index, black }) => {
            const glyph = [...paper.querySelectorAll('g.at > text')].filter(el => el.textContent === black)[index]
            glyph.scrollIntoView({ block: 'nearest', inline: 'nearest' })
            const x = glyph.getAttribute('text-anchor') === 'middle' ? 0 : glyph.getComputedTextLength() / 2
            const point = new DOMPoint(x, 0).matrixTransform(glyph.getScreenCTM())
            return { x: point.x, y: point.y }
          }, { index, black: String.fromCodePoint(engine.model.MusicFontSymbol.NoteheadBlack) })
          await use(() => page.mouse.click(point.x, point.y), bar)
          assert.equal(await pick('beat').inputValue(), index % 2 === 0 ? '0' : '2')
        }
        console.info('COST_' + label, JSON.stringify({ tracks, measures, samples }))
        const after = await stats()
        const spent = Object.fromEntries(['LayoutCount','LayoutDuration','RecalcStyleDuration','RecalcStyleCount','TaskDuration','ScriptDuration'].map(k=>[k, after[k]-initialStats[k]]))
        console.info('VIEW_' + label, JSON.stringify({ geometry, spent }))
      } finally { await style?.evaluate(el => el.remove()); await style?.dispose() }
    }
  } finally { await dev.detach() }
  await editor.screenshot({ path: join(directory, 'desktop-gp-latency.png') })
  await pick('paper').press('Escape')
  assert.equal(await pick('paper').getAttribute('data-selected'), 'false')
  assert(await pick('undo').isDisabled())
  await pick('close').click()
  await editor.waitFor({ state: 'detached' })
}
