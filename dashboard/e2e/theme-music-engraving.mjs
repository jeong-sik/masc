import assert from 'node:assert/strict'
import { join } from 'node:path'
import { importer, model } from '@coderline/alphatab'
import { strFromU8, unzipSync } from 'fflate'
import { checkInstrumentEntry } from './theme-music-instruments.mjs'
import { checkTrackNotation } from './theme-music-notation.mjs'
import { checkTransposition, checkTuning } from './theme-music-transpose.mjs'
import { scalePath } from '../../tools/alphatex/studio-web/gp-scale-data.mjs'
import { checkReferences } from './theme-music-comparison.mjs'
import { checkDesign } from './theme-music-design.mjs'
import { checkConcert } from './theme-music-concert.mjs'
import { checkStylesheet } from './theme-music-style.mjs'

async function checkScaleFinder(dialog, compose, directory, size) {
  const finder = compose('find')
  const field = name => finder.locator('[data-find="' + name + '"]')
  const question = await compose('draft').textContent()
  const previous = await compose('detected').textContent()
  await finder.locator('summary').click()
  await field('matches').locator('option').first().waitFor({ state: 'attached' })
  await field('part').selectOption('track')
  await field('tonic').selectOption('F')
  await field('search').fill('major pentatonic')
  assert.equal(await field('matches').locator('option').count(), 1)
  assert.match(await compose('detected').textContent(), /F major pentatonic/)
  assert.equal(await compose('apply').isDisabled(), true)
  assert.equal(await compose('write').isDisabled(), true)
  const minorThird = finder.locator('[data-degree=b3]')
  await minorThird.click()
  assert.equal(await minorThird.getAttribute('aria-pressed'), 'true')
  assert.match(await field('summary').textContent(), /F 1 2 b3 3 5 6/)
  assert.match(await field('gaps').textContent(), /2 → 1 → 1 → 3 → 2 → 3/)
  assert.equal(await compose('draft').textContent(), question)
  assert(await finder.evaluate(el => el.scrollWidth <= el.clientWidth))
  await field('summary').scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-scale-finder.png') })
  await field('close').click()
  await dialog.locator('[data-compose=apply]:enabled').waitFor({ state: 'attached' })
  assert.equal(await compose('detected').textContent(), previous)
}

// Sample the pixels inside the TAB cursor. An opaque focus token used to
// hide the entire digit. A string line by itself only spans a row or two.
async function visibleFret(page, dialog) {
  const target = dialog.locator('.ms-gp-string:not(.is-target)')
  const png = await target.screenshot()
  const visible = await page.evaluate(async encoded => {
    const bitmap = await createImageBitmap(new Blob([Uint8Array.from(atob(encoded), c => c.charCodeAt(0))],
      { type: 'image/png' }))
    const canvas = document.createElement('canvas')
    canvas.width = bitmap.width
    canvas.height = bitmap.height
    const ctx = canvas.getContext('2d')
    ctx.drawImage(bitmap, 0, 0)
    bitmap.close()
    const { data, width, height } = ctx.getImageData(0, 0, canvas.width, canvas.height)
    let rows = 0
    for (let y = 0; y < height; y++) {
      let min = 255, max = 0
      for (let x = 1; x < width - 1; x++) {
        const i = (y * width + x) * 4
        const light = (data[i] + data[i + 1] + data[i + 2]) / 3
        min = Math.min(min, light)
        max = Math.max(max, light)
      }
      if (max - min > 55) rows++
    }
    return { rows, height }
  }, png.toString('base64'))
  assert(visible.rows >= visible.height / 3, 'TAB digit under the cursor ' + JSON.stringify(visible))
}

async function checkGroupedRests(page, pick, view, directory, size) {
  if (await pick('bar').inputValue() !== '1') await pick('before').click()
  const paper = pick('paper')
  const symbol = paper.locator('svg text').filter({ hasText: String.fromCodePoint(model.MusicFontSymbol.RestHBarLeft) })
  await view('partRests').click()
  assert.equal(await view('partRests').isChecked(), true)
  assert.equal(await view('ensembleRests').isChecked(), false)
  await symbol.first().waitFor({ state: 'visible' })
  // The selected first measure occupies the left half of a two-bar rest.
  // Pan its right half into view before pressing it on narrow screens.
  const point = await paper.evaluate(el => {
    const cursor = el.querySelector('.ms-gp-selected-bar')
    const x = cursor.offsetLeft + cursor.offsetWidth * 1.5
    const y = cursor.offsetTop + cursor.offsetHeight / 2
    el.scrollLeft = x - el.clientWidth / 2
    el.scrollTop = y - el.clientHeight / 2
    const rect = el.getBoundingClientRect()
    return { x: rect.x + el.clientLeft + x - el.scrollLeft, y: rect.y + el.clientTop + y - el.scrollTop }
  })
  if (size === 'desktop') await page.mouse.click(point.x, point.y)
  else await page.touchscreen.tap(point.x, point.y)
  assert.equal(await pick('bar').inputValue(), '2')
  await paper.screenshot({ path: join(directory, size + '-gp-grouped-rest.png') })
  await view('expandRests').click()
  assert.equal(await symbol.count(), 0)
  assert.equal(await pick('bar').inputValue(), '2')
  await view('expandRests').click()
  await symbol.first().waitFor({ state: 'visible' })
  await view('flow').selectOption('row')
  assert.equal(await view('partRests').isChecked(), true)
  assert.equal(await view('expandRests').isDisabled(), true)
  assert.equal(await symbol.count(), 0)
  assert.equal(await pick('bar').inputValue(), '2')
  await view('flow').selectOption('page')
  await symbol.first().waitFor({ state: 'visible' })
  assert.equal(await pick('bar').inputValue(), '2')
  await pick('undo').click()
  assert.equal(await view('partRests').isChecked(), false)
  assert.equal(await symbol.count(), 0)
  console.info(size, 'GP grouped keyboard rest, second bar, temporary expansion and undo passed')
}

async function ensemble(page, app, dialog, pick, action, control, directory, size) {
  const view = key => dialog.locator('[data-view="' + key + '"]')
  await dialog.locator('[data-panel=track]').click()
  await control('newTrackKind').selectOption({ value: 'piano' })
  await action('addTrack').click()
  await dialog.locator('[data-panel=view]').click()
  assert.equal(await view('track-0').isChecked(), false)
  await checkGroupedRests(page, pick, view, directory, size)
  await view('track-0').click()
  assert.equal(await view('track-0').isChecked(), true)
  await pick('profile').selectOption('tab')
  assert.equal(await pick('track').inputValue(), '1')
  await view('track-0').click()
  assert.equal(await pick('profile').inputValue(), 'score-tab')
  assert.equal(await pick('profile').locator('[value=tab]').isDisabled(), true)
  await view('all').click()
  await pick('profile').selectOption('tab')
  await view('flow').selectOption('row')
  await pick('zoom').selectOption({ value: '150' })
  assert.equal(await view('layout').isDisabled(), true)
  await pick('profile').selectOption('score-tab')
  await view('flow').selectOption('page')
  const head = await app.evaluate(({ blackHead }) => blackHead)
  const note = pick('paper').locator('g.at > text').filter({ hasText: head }).first()
  await note.scrollIntoViewIfNeeded()
  const mark = await note.evaluate(el => {
    const x = el.getAttribute('text-anchor') === 'middle' ? 0 : el.getComputedTextLength() / 2
    const cursor = new DOMPoint(x, 0).matrixTransform(el.getScreenCTM())
    return { x: cursor.x, y: cursor.y }
  })
  if (size === 'desktop') await page.mouse.click(mark.x, mark.y)
  else await page.touchscreen.tap(mark.x, mark.y)
  assert.equal(await pick('track').inputValue(), '0')
  assert.equal(await pick('bar').inputValue(), '1')
  assert.equal(await pick('note').locator('option').count(), 1)
  assert.equal(await view('track-1').isChecked(), true)
  await dialog.locator('[data-panel=text]').click()
  await control('lyricText').fill('가 나')
  await pick('track').selectOption({ value: '1' })
  assert.equal(await control('lyricText').inputValue(), '')
  await pick('track').selectOption({ value: '0' })
  assert.equal(await control('lyricText').inputValue(), '가 나')
  await action('resetLyrics').click()
  await dialog.locator('[data-panel=view]').click()
  await pick('focus').click()
  assert.equal(await pick('tools').isVisible(), false)
  await page.keyboard.press('Escape')
  assert.equal(await pick('focus').getAttribute('aria-pressed'), 'false')
  await dialog.screenshot({ path: join(directory, size + '-gp-ensemble.png') })
  await view('reset').click()
  await pick('undo').click()
  assert.equal(await pick('track').locator('option').count(), 1)
  assert.equal(await pick('undo').isDisabled(), true)
}

async function appendix(page, studio, pick, download, directory, size) {
  await pick('print').click()
  const panel = studio.locator('.ms-gp-print[open]')
  const output = key => panel.locator('[data-gp-print="' + key + '"]')
  const preview = output('preview'), toggle = output('toggle')
  if (!(await output('all').isVisible())) await toggle.click()
  await output('scales').check()
  if (await toggle.isVisible() && await toggle.getAttribute('aria-pressed') === 'true') await toggle.click()
  await preview.locator('svg').first().waitFor()
  await output('view').selectOption('grid')
  const sheets = preview.locator('button[data-sheet]')
  assert((await sheets.count()) >= 2)
  await sheets.last().click()
  await output('view').selectOption('page')
  await preview.locator('svg[data-appendix=scales] [data-scale-beat="1"]').first().waitFor()
  await panel.screenshot({ path: join(directory, size + '-gp-appendix.png') })
  const file = await download(page, output('svg'), 'svg')
  const label = await page.evaluate(text => {
    const doc = new DOMParser().parseFromString(text, 'image/svg+xml')
    return doc.querySelector('[data-scale-track="1"][data-scale-bar="1"] [role=img]')?.getAttribute('aria-label')
  }, file.toString('utf8'))
  assert.equal(label, 'F major')
  await output('close').click()
}

export async function checkEngraving(page, app, studio, dialog, pick, action, control, download, directory, size) {
  await pick('profile').selectOption('score-tab')
  await pick('voice').selectOption({ value: '0' })
  await pick('beat').selectOption({ value: '0' })
  await visibleFret(page, dialog)
  await checkTrackNotation(page, app, studio, dialog, pick, action, control, download, directory, size)
  await checkDesign(page, studio, dialog, pick, download, directory, size)
  await checkConcert(page, studio, dialog, pick, action, control, download, directory, size)
  await checkTuning(page, app, dialog, pick, action, control, download, directory, size)
  await checkStylesheet(page, studio, dialog, pick, download, directory, size)
  await ensemble(page, app, dialog, pick, action, control, directory, size)
  await checkInstrumentEntry(page, dialog, pick, download, directory, size)
  const tab = name => dialog.locator('[data-panel="' + name + '"]')
  const chord = name => dialog.locator('[data-gp-chord="' + name + '"]')
  const scale = name => dialog.locator('[data-scale="' + name + '"]')
  await tab('chord').click()
  await chord('name').fill('C7/E')
  await chord('degrees').locator('summary').click()
  const ninth = chord('degrees').locator('[data-chord-degree="9"]')
  await ninth.selectOption({ value: 'b' })
  assert.equal(await chord('name').inputValue(), 'C7(b9)/E')
  await app.evaluate(({ transport }) => { transport.previewPitches = [] })
  await chord('preview').click()
  await page.waitForFunction(({ transport }) => transport.previewPitches.length, app)
  const voicing = await app.evaluate(({ transport }) => transport.previewPitches)
  assert.equal(Math.min(...voicing) % 12, 4)
  assert.deepEqual([...new Set(voicing.map(n => n % 12))].sort((a, b) => a - b), [0, 1, 4, 7, 10])
  await ninth.scrollIntoViewIfNeeded()
  assert(await chord('degrees').evaluate(el => el.scrollWidth <= el.clientWidth))
  await dialog.screenshot({ path: join(directory, size + '-gp-chord-degrees.png') })
  await chord('degrees').locator('summary').click()
  await chord('name').fill('C')
  await chord('search').click()
  await chord('bass').selectOption({ value: 'E' })
  await chord('choices').selectOption({ value: '1' })
  await chord('showDiagram').check()
  await pick('beat').selectOption({ value: '1' })
  assert.equal(await chord('name').inputValue(), '')
  await pick('beat').selectOption({ value: '0' })
  assert.equal(await chord('name').inputValue(), 'C/E')
  assert.equal(await chord('showDiagram').isChecked(), true)
  await chord('save').click()
  assert.equal(await chord('name').inputValue(), 'C/E')
  // Keep the GP chord and concert key separate from a Studio assignment.
  // A partial-bar selection must not expand when switching to Compose.
  await tab('measures').click()
  await control('key').fill('-1')
  await action('meter').click()
  await pick('unit').selectOption('beats')
  await pick('paper').press('Shift+ArrowRight')
  await tab('compose').click()
  const compose = key => dialog.locator('[data-compose="' + key + '"]')
  assert.match(await compose('scope').textContent(), /1번째 박.*2번째 박/)
  assert.match(await compose('passage').textContent(), /1마디 전체/)
  assert.match(await compose('detected').textContent(), /F major \(GP 조표\).*C\/E \(GP 코드\)/)
  await compose('detected').scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-passage-advice.png') })
  await checkScaleFinder(dialog, compose, directory, size)
  await checkReferences(app, dialog, compose, directory, size)
  await pick('paper').press('Shift+ArrowLeft')
  assert.equal(await compose('scope').textContent(), '1마디 1번째 박')
  assert.equal(await dialog.locator('[data-continuation]').count(), 0)
  assert(await dialog.locator('[data-compare=there]').isHidden())
  await pick('unit').selectOption('bars')
  await checkTransposition(page, dialog, pick, action, control, download, directory, size)
  await pick('undo').click()
  await tab('chord').click()
  assert.equal(await chord('name').inputValue(), 'C/E')
  await tab('text').click()
  await control('lyricText').fill('가 나 다')
  await action('applyLyrics').click()
  assert.equal(await control('lyric').inputValue(), '가')
  await tab('notation').click()
  await action('timer').click()
  assert.equal(await action('removeTimer').isEnabled(), true)
  await tab('scale').click()
  await scale('tonic').selectOption({ value: 'F' })
  await scale('scale').selectOption({ value: 'major' })
  await scale('populate').click()
  const marker = scale('preview').locator('[data-point="1:6"]')
  assert.equal(await marker.getAttribute('aria-pressed'), 'true')
  await marker.press('Enter')
  await scale('text').fill('4')
  await pick('beat').selectOption({ value: '1' })
  await pick('beat').selectOption({ value: '0' })
  assert.equal(await scale('text').inputValue(), '4')
  await scale('save').click()
  await pick('scales').locator('button[aria-current=true]').waitFor()
  await tab('notes').click()
  await pick('scales').locator('button').click()
  assert.equal(await scale('name').inputValue(), 'F major')
  await dialog.screenshot({ path: join(directory, size + '-gp-scale.png') })
  await pick('format').selectOption('gp')
  const bytes = new Uint8Array(await download(page, pick('download'), 'gp'))
  const score = importer.ScoreLoader.loadScoreFromBytes(bytes)
  const beats = score.tracks[0].staves[0].bars[0].voices[0].beats
  assert.equal(beats[0].chord.name, 'C/E')
  assert.equal(beats[0].chord.strings.filter(f => f >= 0).length >= 3, true)
  assert.equal(beats[0].showTimer, true)
  assert.equal(beats[0].timer, 0)
  assert.deepEqual(beats.slice(0, 2).map(b => b.lyrics[0]), ['가', '나'])
  assert.equal(score.tracks[0].staves[0].bars[1].voices[0].beats[0].lyrics[0], '다')
  const [{ diagram }] = JSON.parse(strFromU8(unzipSync(bytes)[scalePath]))
  assert.equal(diagram.points.find(p => p.string === 1 && p.fret === 6).text, '4')
  assert.deepEqual(beats.flatMap(b => b.notes.map(n => n.realValue)), [64, 64])
  await appendix(page, studio, pick, download, directory, size)
  for (let i = 0; i < 4; i++) await pick('undo').click()
  assert.equal(await pick('undo').isDisabled(), true)
  assert.equal(await pick('scales').isVisible(), false)
  console.info(size, 'GP visible TAB, ensemble hit test, chord, timer, lyrics, printed scale and reopened GP passed')
}
