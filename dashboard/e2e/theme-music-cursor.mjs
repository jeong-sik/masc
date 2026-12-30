import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { openTab } from './theme-music-tabs.mjs'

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
  await palm.waitFor({ state: 'attached' })
  const controls = await palm.elementHandle()
  const samples = []
  async function use(target, expected) {
    const pulse = await editor.evaluateHandle(root => {
      const page = root.querySelector('[data-gp=paper]')
      const tools = root.querySelector('[data-gp=tools]')
      const palette = root.querySelector('[data-gp=palette]')
      const grid = root.querySelector('[data-gp=overview]')
      let start, end
      const counts = { page: 0, tools: 0, palette: 0, grid: 0, replaced: 0, labelReplacements: 0, structural: 0 }
      const observer = new MutationObserver(records => {
        for (const record of records) {
          if (record.type === 'childList') {
            counts.structural++
            if (record.target.matches('[data-gp=entry],[data-gp=meter],[data-gp=repeat],[data-gp=play],.ms-gp-readout span'))
              counts.labelReplacements++
          }
          if (page.contains(record.target)) counts.page++
          if (tools.contains(record.target)) counts.tools++
          if (palette.contains(record.target)) counts.palette++
          if (grid.contains(record.target)) counts.grid++
          if (record.target === page) for (const node of record.removedNodes)
            if (node.localName === 'svg' || node.querySelector?.('svg')) counts.replaced++
        }
      })
      observer.observe(root, { subtree: true, childList: true, attributes: true })
      const begin = () => { start = performance.now() }
      const finish = () => { end = performance.now() }
      root.addEventListener('pointerdown', begin, { capture: true, once: true })
      root.addEventListener('pointerup', finish, { once: true })
      return () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => {
        observer.disconnect()
        root.removeEventListener('pointerdown', begin, true)
        root.removeEventListener('pointerup', finish)
        resolve({ ...counts, event: end - start, frames: performance.now() - start })
      })))
    })
    try {
      await target()
      const row = await pulse.evaluate(end => end())
      samples.push(row)
      assert(Number.isFinite(row.frames) && row.frames > 0)
      assert.equal(await pick('bar').inputValue(), String(expected + 1))
      assert.equal(await editor.locator('[data-transport=bar]').innerText(), (expected + 1) + '/' + measures)
      assert.equal(row.labelReplacements, 0)
    } finally { await pulse.dispose() }
  }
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
  console.info('LARGE_GP', JSON.stringify({ tracks, measures, samples }))
  await editor.screenshot({ path: join(directory, 'desktop-gp-latency.png') })
  assert(samples.every(item => item.replaced === 0))
  try { assert(await controls.evaluate(el => el.isConnected && !el.closest('[hidden]'))) }
  finally { await controls.dispose() }
  await checkTrackScroll(page, pick, directory)
  await checkTabJump(editor, pick, directory)
  await pick('paper').press('Escape')
  assert.equal(await pick('paper').getAttribute('data-selected'), 'false')
  assert(await pick('undo').isDisabled())
  await pick('format').selectOption('gp')
  const [file] = await Promise.all([page.waitForEvent('download'), pick('download').click()])
  assert((await readFile(await file.path())).equals(original.buffer))
  await pick('close').click()
  await editor.waitFor({ state: 'detached' })
}

// Use the dashboard bridge, including its sanitizer. A distant measure must
// be selectable before the browser has any glyphs for its row.
async function checkTabJump(editor, pick, directory) {
  const paper = pick('paper')
  await openTab(editor, 'view')
  await editor.locator('[data-view=layout]').selectOption('2')
  await pick('profile').selectOption('tab')
  const start = await paper.evaluate(root => {
    const frames = [...root.querySelectorAll(':scope > svg')]
    return { systems: frames.length, painted: frames.filter(el => el.childElementCount).length,
      height: root.scrollHeight, viewport: root.clientHeight }
  })
  assert(start.painted > 0 && start.painted < start.systems, JSON.stringify(start))
  const first = await paper.locator('svg text').first().elementHandle()
  try {
    for (const bar of [measures, 1]) {
      await pick('bar').fill(String(bar))
      await pick('bar').press('Tab')
      const reading = await paper.evaluate(async root => {
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
        const area = root.getBoundingClientRect()
        const selected = root.querySelector('.ms-gp-selected-bar').getBoundingClientRect()
        const visible = [...root.querySelectorAll('svg text')].some(text => {
          const digit = text.getBoundingClientRect()
          const x = digit.x + digit.width / 2, y = digit.y + digit.height / 2
          return text.textContent === '0' && x >= area.left && x <= area.right && y >= area.top && y <= area.bottom &&
            x >= selected.left && x <= selected.right && y >= selected.top && y <= selected.bottom
        })
        return { visible, top: root.scrollTop, height: root.scrollHeight }
      })
      console.info('TAB_JUMP', JSON.stringify({ ...start, bar, reading }))
      assert.equal(await editor.locator('[data-transport=bar]').innerText(), bar + '/' + measures)
      assert(reading.visible)
      assert.equal(reading.height, start.height)
      if (bar === measures) await paper.screenshot({ path: join(directory, 'desktop-gp-tab-end.png') })
    }
    assert(await first.evaluate(node => node.isConnected))
  } finally { await first.dispose() }
}

async function checkTrackScroll(page, pick, directory) {
  const scroll = pick('overview').locator('[data-overview=scroll]')
  const viewport = await scroll.elementHandle()
  try {
    const last = scroll.locator('[data-overview=cell][data-track="' + (tracks - 1) + '"][data-bar="1"]')
    await scroll.hover()
    const length = await scroll.evaluate(el => el.scrollHeight - el.clientHeight)
    assert(length > 0)
    await page.mouse.wheel(0, length + 1)
    // WebKit glides on for the last pixel after the end is in sight.
    await page.waitForFunction(el => new Promise(resolve => {
      const { scrollTop } = el
      requestAnimationFrame(() => requestAnimationFrame(() =>
        resolve(scrollTop === el.scrollTop && scrollTop + el.clientHeight >= el.scrollHeight - 1)))
    }), viewport)
    await last.waitFor({ state: 'attached' })
    const hit = () => last.evaluate(el => {
      const bounds = el.getBoundingClientRect()
      const x = bounds.x + bounds.width / 2, y = bounds.y + bounds.height / 2
      const over = document.elementFromPoint(x, y)
      return { x, y, top: el.closest('[data-overview=scroll]').scrollTop, over: over?.dataset.overview ?? over?.className }
    })
    let before = await hit()
    for (let tries = 0; before.over !== 'cell' && tries < 20; tries++) {
      await page.waitForTimeout(50)
      before = await hit()
    }
    assert.equal(before.over, 'cell', JSON.stringify(before))
    await page.mouse.click(before.x, before.y)
    assert.equal(await pick('track').inputValue(), String(tracks - 1))
    assert.equal(await pick('bar').inputValue(), '2')
    assert.equal(await last.getAttribute('aria-current'), 'true')
    const after = await hit()
    assert.deepEqual(after, before)
    await scroll.screenshot({ path: join(directory, 'desktop-gp-track-end.png') })
    await page.mouse.wheel(0, -length - 1)
    await page.waitForFunction(el => el.scrollTop < 1, viewport)
    console.info('GP last track', { tracks, before, after, home: await scroll.evaluate(el => el.scrollTop) })
  } finally { await viewport.dispose() }
}
