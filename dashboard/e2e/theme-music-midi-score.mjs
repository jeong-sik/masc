import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import * as engine from '@coderline/alphatab'
import { exportMidiSource, midiSourceFromTracks, midiSourcePattern } from '../../tools/alphatex/midi-source.mjs'
import { scorePerformance } from '../../tools/alphatex/score-performance.mjs'

function take(secondPitch = 55) {
  const part = (channel, key, start) => [
    { kind: 'channel', tick: start, bytes: [0xc0 + channel, 25] },
    { kind: 'channel', tick: start, bytes: [0x90 + channel, key, 80] },
    { kind: 'channel', tick: start + 480, bytes: [0x80 + channel, key, 0] },
    { kind: 'meta', type: 0x2f, tick: 1920, data: [] },
  ]
  return Buffer.from(exportMidiSource(midiSourceFromTracks([part(0, 64, 17), part(1, secondPitch, 0)], { ppq: 480 })))
}

async function save(page, button, filename) {
  const [download] = await Promise.all([page.waitForEvent('download'), button.click()])
  assert.equal(await download.failure(), null)
  if (filename) assert.equal(download.suggestedFilename(), filename)
  return readFile(await download.path())
}

function readPart(bytes) {
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(bytes))
  assert.equal(score.tracks.length, 1)
  const output = scorePerformance(engine, { score, settings: new engine.Settings() })
  const notes = midiSourcePattern(output.midi).notes.map(n => [n.pitch, n.start, n.duration])
    .sort((a, b) => a[0] - b[0])
  return { tuning: score.tracks[0].staves[0].tuning, notes }
}

async function firstMeasure(page, stage, directory, label) {
  // Measure the rendered heads in the scrollport, including after the
  // desktop layout has reduced its entire scroll range to zero.
  try {
    const measure = await page.waitForFunction(glyph => {
      const paper = document.querySelector('.ms-midi-score[open] [data-midi=paper]')
      const frame = paper.getBoundingClientRect()
      const notes = [...paper.querySelectorAll('g.at > text')].filter(el => el.textContent === glyph)
      const heads = notes.map(el => {
        const { e, f } = el.getScreenCTM()
        return { x: e - frame.left, y: f - frame.top }
      })
      const { scrollTop: top, clientHeight: height, clientWidth: width } = paper
      const visible = heads.length >= 2 && heads.every(({ x, y }) => x >= 0 && x < width && y >= 0 && y < height)
      return visible && { top, limit: paper.scrollHeight - height, height, width, heads }
    }, String.fromCodePoint(engine.model.MusicFontSymbol.NoteheadBlack))
    const position = await measure.jsonValue()
    await measure.dispose()
    console.info('MIDI opening measure', label, position)
    return position
  } catch (error) {
    await stage.screenshot({ path: join(directory, label + '-measure-failure.png') })
    throw error
  }
}

async function resizePaper(page, paper, height) {
  await page.setViewportSize({ width: 390, height })
  // Observe the laid-out score after the dialog's own resize observer.
  return paper.evaluate(el => new Promise(resolve => {
    new ResizeObserver((_, observer) => {
      observer.disconnect()
      resolve({ top: el.scrollTop, height: el.clientHeight })
    }).observe(el)
  }))
}

export async function checkMidiScore(page, app, directory) {
  const stage = app.locator('.ms-midi-score[open]')
  const ui = key => stage.locator('[data-midi="' + key + '"]')
  const panel = app.locator('.ms-gp-editor[open]')
  const gp = key => panel.locator('[data-gp="' + key + '"]')
  const prior = page.viewportSize()
  await app.locator('[data-el=startMidiScore]').click()
  await ui('file').setInputFiles({ name: 'Signal.mid', mimeType: 'audio/midi', buffer: take() })
  // 17 ticks at 480 PPQ cannot be represented by the score's available
  // note values. A stale preview must not remain usable on failure.
  await stage.locator('[data-midi=status][role=alert]').waitFor()
  assert.equal(await stage.locator('[data-midi-choose][aria-pressed=true]').getAttribute('data-midi-choose'), 'track-0-0')
  assert(await ui('download').isDisabled())
  await ui('grid').selectOption('16')
  await ui('paper').locator('svg').first().waitFor()
  const destination = stage.locator('[data-midi-destination="track-1-1"]')
  await destination.selectOption('track-0-0')
  await ui('staff').selectOption('tab')
  await ui('tuning').selectOption('Drop D')
  await ui('paper').locator('svg').first().waitFor()
  await ui('summary').click()
  assert.match(await ui('changed').innerText(), /17 \+ 480 → 0 \+ 960/)
  // Regenerate and open the GP copy after a failed replacement, without
  // picking the original file again or reapplying any track settings.
  const selected = stage.locator('[data-midi-choose][aria-pressed=true]')
  const input = await selected.getAttribute('data-midi-choose')
  await ui('file').setInputFiles({ name: 'Broken.mid', mimeType: 'audio/midi', buffer: Buffer.from('MThd') })
  await stage.locator('[data-midi=status][role=alert]').waitFor()
  for (const key of ['original', 'converted', 'edit', 'download']) assert(await ui(key).isDisabled())
  assert.equal(await ui('paper').locator('svg').count(), 0)
  assert(await ui('settings').isVisible())
  assert.equal(await selected.getAttribute('data-midi-choose'), input)
  assert.equal(await destination.inputValue(), 'track-0-0')
  assert.equal(await ui('grid').inputValue(), '16')
  assert.equal(await ui('tuning').inputValue(), 'Drop D')
  await selected.scrollIntoViewIfNeeded()
  const alert = await ui('status').boundingBox()
  const download = await ui('download').boundingBox()
  assert(alert && download && (alert.x + alert.width <= download.x || alert.y + alert.height <= download.y))
  console.info('Rejected MIDI replacement with retained track', { input, alert, download })
  await ui('rebuild').waitFor()
  await stage.screenshot({ path: join(directory, 'desktop-midi-score-rejected-file.png') })
  try {
    await page.setViewportSize({ width: 390, height: 844 })
    await ui('reason').locator('summary').click()
    assert(await ui('cause').isVisible())
    assert(await stage.evaluate(el => el.scrollWidth <= el.clientWidth + 1))
    await ui('rebuild').focus()
    await stage.screenshot({ path: join(directory, 'phone-midi-score-recovery.png') })
    await ui('rebuild').press('Enter')
    await ui('paper').locator('svg').first().waitFor()
    assert(await ui('paper').evaluate(el => el.matches(':focus')))
    assert(await ui('recovery').isHidden())
    await firstMeasure(page, stage, directory, 'phone-rebuilt')
  } finally { await page.setViewportSize(prior) }
  await ui('paper').locator('svg').first().waitFor()
  const bytes = await save(page, ui('download'), 'Signal.gp')
  const merged = readPart(bytes)
  assert.equal(merged.tuning.at(-1), 38)
  assert.deepEqual(merged.notes, [[55, 0, 960], [64, 0, 960]])
  await stage.screenshot({ path: join(directory, 'desktop-midi-score.png') })
  const wide = await firstMeasure(page, stage, directory, 'desktop-rebuilt')
  assert.equal(wide.limit, 0)
  try {
    await page.setViewportSize({ width: 390, height: 844 })
    await ui('paper').locator('svg').first().waitFor()
    assert(await stage.evaluate(el => el.scrollWidth <= el.clientWidth + 1))
    const narrow = await firstMeasure(page, stage, directory, 'phone-again')
    await stage.screenshot({ path: join(directory, 'phone-midi-score.png') })
    assert(narrow.top > 0)
    const moved = await ui('paper').evaluate(el => {
      el.scrollTop -= 1
      return el.scrollTop
    })
    assert.equal(moved, narrow.top - 1)
    const resized = await resizePaper(page, ui('paper'), 822)
    assert(resized.height < narrow.height)
    assert.equal(resized.top, moved)
    console.info('MIDI kept a one-pixel scroll', { moved, resized })
    await ui('paper').press('Home')
    await page.waitForFunction(() => document.querySelector('.ms-midi-score[open] [data-midi=paper]').scrollTop === 0)
    const manual = await resizePaper(page, ui('paper'), 800)
    assert(manual.height < resized.height)
    assert.equal(manual.top, 0)
    console.info('MIDI kept the reader’s position after Home', manual)
    const before = await ui('paper').boundingBox()
    await ui('focus').click()
    assert(await ui('settings').isHidden())
    assert((await ui('paper').boundingBox()).height > before.height)
    await ui('focus').click()
    assert(await ui('settings').isVisible())
    assert.equal(await ui('tuning').inputValue(), 'Drop D')
  } finally { await page.setViewportSize(prior) }
  await ui('edit').click()
  await gp('paper').locator('svg').first().waitFor()
  await gp('format').selectOption('gp')
  const opened = await save(page, gp('download'))
  assert(opened.equals(bytes))
  await gp('close').click()
  await panel.waitFor({ state: 'detached' })
  assert.equal(await ui('tuning').inputValue(), 'Drop D')
  // Selecting a format-2 file only presents a menu. Rebuild the first
  // song with its own settings before committing to a different pattern.
  const patterns = take(60)
  patterns.writeUInt16BE(2, 8) // SMF format field, independent sequences
  await ui('file').setInputFiles({ name: 'Parts.mid', mimeType: 'audio/midi', buffer: patterns })
  await ui('pattern').waitFor()
  assert.equal(await ui('pattern').inputValue(), '')
  assert(await ui('settings').isVisible())
  assert(await ui('reason').isHidden())
  for (const key of ['edit', 'download', 'converted']) assert(await ui(key).isDisabled())
  try {
    await page.setViewportSize({ width: 390, height: 844 })
    await ui('rebuild').scrollIntoViewIfNeeded()
    assert(await stage.evaluate(el => el.scrollWidth <= el.clientWidth + 1))
    await stage.screenshot({ path: join(directory, 'phone-midi-score-pattern-choice.png') })
    await ui('rebuild').click()
    await ui('paper').locator('svg').first().waitFor()
    assert.deepEqual(readPart(await save(page, ui('download'), 'Signal.gp')), merged)
  } finally { await page.setViewportSize(prior) }
  await ui('grid').selectOption('0')
  await stage.locator('[data-midi=status][role=alert]').waitFor()
  for (const key of ['edit', 'download', 'converted']) assert(await ui(key).isDisabled())
  assert.equal(await ui('paper').locator('svg').count(), 0)
  await ui('pattern').selectOption('1')
  await ui('paper').locator('svg').first().waitFor()
  const replacement = readPart(await save(page, ui('download'), 'Parts.gp'))
  assert.deepEqual(replacement.notes, [[60, 0, 960]])
  console.info('Independent MIDI pattern replaced the retained song', { before: merged.notes, after: replacement.notes })
  await ui('close').click()
  await stage.waitFor({ state: 'detached' })
  console.info('MIDI transcription, merged tracks, mobile preview and exact GP handoff', { bytes: bytes.length })
}
