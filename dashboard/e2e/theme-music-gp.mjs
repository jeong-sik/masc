import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'

// Exercise real archive editing, renderer bounds and playback expansion with
// an in-memory project. No library, hardware access or Keeper is involved.
async function openGp({ base, repeats = false }) {
  const engine = await import(base + 'alphaTab.mjs')
  const zip = await import(base + 'fflate.mjs')
  const { mountStudio } = await import(base + 'studio-web/studio.mjs')
  const { describePerformance } = await import(base + 'studio-performance.mjs')
  const { scorePerformance } = await import(base + 'score-performance.mjs')
  const { importMidiSource, midiSourcePattern } = await import(base + 'midi-source.mjs')
  const tex = new engine.importer.AlphaTexImporter()
  const study = repeats
    ? String.raw`\track "Guitar" \instrument 25 :4 (0.1 3.2) r r r | :1 r | :1 2.1 | :1 r | :1 r`
    : String.raw`\track "Guitar" \instrument 25 :4 0.1 0.1 r r | 0.1 r r r`
  tex.initFromString(study, new engine.Settings())
  const original = tex.readScore()
  if (repeats) {
    const measures = original.tracks[0].staves[0].bars
    const { Simple, FirstOfDouble, SecondOfDouble } = engine.model.SimileMark
    measures[1].simileMark = Simple
    measures[3].simileMark = FirstOfDouble
    measures[4].simileMark = SecondOfDouble
  }
  const bytes = new engine.exporter.Gp7Exporter().export(original)
  const encode = data => btoa(Array.from(data, x => String.fromCharCode(x)).join(''))
  const load = data => engine.importer.ScoreLoader.loadScoreFromBytes(data, new engine.Settings())
  const performance = scorePerformance(engine, { score: load(bytes), settings: new engine.Settings() })
  const { midi, bars } = performance
  const source = { name: 'Study.gp', data: encode(bytes) }
  const song = { id: 'original', revision: 'a', kind: 'gp', title: 'Study', parts: [], midi, source,
    ...describePerformance({ kind: 'gp', trackNames: ['Guitar'], bars }, midi) }
  const host = document.createElement('div')
  host.className = 'gp-test-host'
  host.style.cssText = 'position:fixed;inset:0;z-index:var(--z-overlay);overflow:auto'
  document.body.append(host)
  const results = { imports: 0 }
  const close = mountStudio(host, {
    project: song.id, signal: new AbortController().signal, notationEngine: engine,
    loadScoreArchive: async () => zip, scoreFontUrl: base + 'Bravura.woff2',
    score: load, encode, remember() {}, recall() {},
    createPlayer(listener) {
      return {
        async play(make, wish) {
          const output = midiSourcePattern(importMidiSource(await make()))
          results.attacks = output.notes.length
          if (wish.repeat) results.loop = wish.repeat
          listener.began()
        },
        stop() {}, change() {}, move() {}, close() {},
      }
    },
    drawScore(target, score, index, profile, visit, fragment) {
      const settings = new engine.Settings()
      settings.core.engine = 'svg'
      settings.core.useWorkers = false
      settings.core.includeNoteBounds = Boolean(visit)
      settings.display.staveProfile = profile === 'tab' ? engine.StaveProfile.Tab :
        profile === 'score' ? engine.StaveProfile.Score : engine.StaveProfile.ScoreTab
      settings.display.scale = 0.9
      settings.display.stretchForce = 0.9
      if (visit) settings.display.justifyLastSystem = true
      const palette = getComputedStyle(target)
      const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true })
      for (const [role, variable] of Object.entries({
        mainGlyphColor: '--fg-1', secondaryGlyphColor: '--fg-2', staffLineColor: '--fg-3',
        barSeparatorColor: '--fg-3', barNumberColor: '--brass-1', scoreInfoColor: '--fg-2',
      })) {
        ctx.fillStyle = palette.getPropertyValue(variable)
        ctx.fillRect(0, 0, 1, 1)
        settings.display.resources[role] = new engine.model.Color(...ctx.getImageData(0, 0, 1, 1).data)
      }
      const renderer = new engine.rendering.ScoreRenderer(settings)
      renderer.width = Math.max(target.clientWidth, 360)
      target.replaceChildren()
      const boxes = new Map()
      const draw = event => {
        if (typeof event.renderResult !== 'string' || !event.renderResult.trim()) return
        const parsed = new DOMParser().parseFromString(event.renderResult, 'text/html')
        for (const svg of parsed.querySelectorAll('svg')) {
          fragment(event.x, event.y)
          target.append(svg)
        }
      }
      renderer.partialLayoutFinished.on(event => { if (event.id) renderer.renderResult(event.id) })
      renderer.partialRenderFinished.on(draw)
      renderer.renderFinished.on(draw)
      try {
        renderer.renderScore(score, [index])
        for (const bar of score.masterBars) {
          const bounds = renderer.boundsLookup.findMasterBarByIndex(bar.index)
          if (!bounds) continue
          boxes.set(bar.index, bounds.visualBounds)
          if (visit) for (const staff of bounds.bars) for (const beat of staff.beats) visit(beat)
        }
        return boxes
      } finally { renderer.destroy() }
    },
    async command(request) {
      if (request.op === 'list') return { projects: [song] }
      if (request.op === 'open') return song
      if (request.op !== 'import') throw new Error('Unexpected command ' + request.op)
      if (request.gpCopy !== true) throw new Error('Missing project copy title')
      const saved = load(Uint8Array.from(atob(request.data), ch => ch.charCodeAt(0)))
      results.imports++
      const first = score => score.tracks[0].staves[0].bars[0].voices[0].beats
      results.palmMute = first(saved).map(beat => !!beat.notes[0]?.isPalmMute)
      results.repeat = saved.masterBars[1].repeatCount
      results.sourceUnchanged = !first(load(bytes))[0].notes[0].isPalmMute && song.source.data === encode(bytes)
      return { id: 'copy', title: 'Copy' }
    },
  })
  return { host, close, results, blackHead: String.fromCodePoint(engine.model.MusicFontSymbol.NoteheadBlack) }
}

async function download(page, button, extension) {
  const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
  assert.equal(await file.failure(), null)
  assert(file.suggestedFilename().endsWith('.' + extension))
  return readFile(await file.path())
}

async function checkPublication(page, studio, directory, size) {
  const pick = name => studio.locator('[data-gp="' + name + '"]')
  await pick('play').click()
  for (const ext of ['musicxml', 'mxl']) {
    await pick('format').selectOption(ext)
    const file = await download(page, pick('download'), ext)
    const score = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(file))
    assert.equal(score.masterBars.length, 2)
    assert.equal(score.masterBars[1].repeatCount, 2)
    const first = score.tracks[0].staves[0].bars[0].voices[0].beats[0]
    assert.equal(first.notes[0].isPalmMute, true)
    assert.equal(first.notes[0].realValue, 64)
  }
  await studio.locator('[data-panel=track]').click()
  await studio.locator('[data-gp-field=copyName]').fill('Study part')
  await studio.locator('[data-gp-action=duplicateTrack]').click()
  assert.equal(await pick('track').inputValue(), '1')
  await pick('print').click()
  const panel = studio.locator('.ms-gp-print[open]')
  const output = key => panel.locator('[data-gp-print="' + key + '"]')
  await output('preview').locator('svg[data-tracks="1"]').waitFor()
  const toggle = output('toggle')
  if (!(await output('all').isVisible())) await toggle.click()
  await output('all').click()
  if (await toggle.isVisible() && (await toggle.getAttribute('aria-pressed')) === 'true') await toggle.click()
  const sheet = output('preview').locator('svg[data-tracks="0 1"]')
  await sheet.waitFor()
  assert.equal(await sheet.locator('g[data-first-bar]').first().getAttribute('data-first-bar'), '1')
  assert.equal(await sheet.locator('g[data-last-bar]').last().getAttribute('data-last-bar'), '2')
  await panel.screenshot({ path: join(directory, size + '-gp-parts.png') })
  const image = await download(page, output('png'), 'png')
  assert.equal(image.readUInt32BE(0), 0x89504e47)
  const svg = await download(page, output('svg'), 'svg')
  const bounds = await page.evaluate(text => {
    const doc = new DOMParser().parseFromString(text, 'image/svg+xml')
    return [doc.documentElement.localName, doc.documentElement.dataset.tracks,
      doc.documentElement.viewBox.baseVal.width, doc.documentElement.viewBox.baseVal.height]
  }, svg.toString('utf8'))
  assert.deepEqual(bounds.slice(0, 2), ['svg', '0 1'])
  assert(bounds[2] > 0 && bounds[3] > 0)
  if (size === 'desktop') {
    // Hold the system print dialog while Chromium prints the actual batch
    // into a PDF using the app's print-media styles.
    const print = await page.evaluateHandle(() => {
      const original = window.print
      window.print = () => {}
      return original
    })
    try {
      await output('print').click()
      await page.locator('body > .ms-print-batch > svg[data-tracks="0 1"]').first().waitFor({ state: 'attached' })
      const pdf = await page.pdf({ path: join(directory, 'gp-parts.pdf'), preferCSSPageSize: true })
      assert.equal(pdf.subarray(0, 5).toString(), '%PDF-')
    } finally {
      await print.evaluate(original => { window.print = original; window.dispatchEvent(new Event('afterprint')) })
      await print.dispose()
    }
  }
  await output('close').click()
  await pick('undo').click()
  assert.equal(await pick('track').locator('option').count(), 1)
  console.info(size, 'MusicXML and MXL reopened, GP part copy, written score pagination and SVG/PNG export passed')
}

async function checkBarSelection(page, app, dialog, pick, action, control, directory, size) {
  if (size === 'desktop') {
    const [start, end] = await app.evaluate(({ host, blackHead }) => {
      const glyphs = [...host.querySelectorAll('[data-gp=paper] g.at > text')].filter(el => el.textContent === blackHead)
      return [glyphs[0], glyphs.at(-1)].map(el => {
        const x = el.getAttribute('text-anchor') === 'middle' ? 0 : el.getComputedTextLength() / 2
        const p = new DOMPoint(x, 0).matrixTransform(el.getScreenCTM())
        return { x: p.x, y: p.y }
      })
    })
    await page.mouse.move(start.x, start.y)
    await page.mouse.down()
    await page.mouse.move(end.x, end.y, { steps: 10 })
    await page.mouse.up()
  } else {
    await pick('span').tap()
    await control('toBar').fill('2')
    await action('chooseBars').tap()
  }
  assert.deepEqual([await control('fromBar').inputValue(), await control('toBar').inputValue()], ['1', '2'])
  assert.equal(await dialog.locator('.ms-gp-range-bar:visible').count(), 1)
  await pick('repeat').click()
  await page.waitForFunction(({ results }) => results.loop, app)
  assert.deepEqual(await app.evaluate(({ results }) => results.loop), { startTick: 0, endTick: 7680 })
  await pick('repeat').click()
  await action('copyBars').click()
  await action('pasteBars').click()
  assert.equal(await pick('bar').getAttribute('max'), '4')
  assert.deepEqual([await control('fromBar').inputValue(), await control('toBar').inputValue()], ['3', '4'])
  await dialog.screenshot({ path: join(directory, size + '-gp-selection.png') })
  await pick('undo').click()
  assert.equal(await pick('bar').getAttribute('max'), '2')
}

async function checkWriting(page, studio, dialog, pick, action, control, directory, size) {
  await pick('bar').fill('1')
  await pick('bar').press('Tab')
  await dialog.locator('[data-panel=effects]').click()
  await pick('paper').focus()
  await page.keyboard.type('12')
  assert.match(await pick('entry').textContent(), /12프렛/)
  await page.keyboard.press('Control+z')
  assert.match(await pick('entry').textContent(), /0프렛/)
  await page.keyboard.press('Control+e')
  const commands = studio.locator('.ms-gp-command[open]')
  const search = commands.getByRole('combobox', { name: '명령 검색' })
  await search.fill('palm mute')
  await commands.locator('[data-command=binding]').selectOption('p')
  await commands.screenshot({ path: join(directory, size + '-gp-commands.png') })
  await search.press('Enter')
  assert.equal(await action('PalmMuted').getAttribute('aria-pressed'), 'true')
  await page.keyboard.press('p')
  assert.equal(await action('PalmMuted').getAttribute('aria-pressed'), 'false')
  for (let i = 0; i < 2; i++) await pick('undo').click()
  await dialog.locator('[data-panel=transpose]').click()
  await control('semitones').fill('2')
  await action('transposePreview').click()
  assert.match(await pick('entry').textContent(), /0프렛/)
  await action('transpose').click()
  assert.match(await pick('entry').textContent(), /2프렛/)
  await dialog.screenshot({ path: join(directory, size + '-gp-writing.png') })
  await pick('undo').click()
  const harmony = name => dialog.locator('[data-compose="' + name + '"]')
  await dialog.locator('[data-panel=compose]').click()
  await harmony('tonic').selectOption('C')
  await harmony('scale').selectOption('major')
  await harmony('chord').fill('C')
  await harmony('apply').click()
  const avoid = dialog.locator('[data-string="2"][data-fret="6"]')
  assert.equal(await avoid.getAttribute('data-tone'), 'tension')
  await harmony('genre').selectOption('funk')
  await dialog.locator('button[data-idea]').first().click()
  await harmony('ahead').click()
  assert.equal(await dialog.locator('.ms-picked-pitch').count() > 0, true)
  await dialog.screenshot({ path: join(directory, size + '-gp-compose.png') })
  await dialog.locator('button[data-insert-idea]').first().click()
  assert.equal(await pick('bar').inputValue(), '2')
  assert.equal(await pick('note').locator('option').count(), 2)
  await pick('undo').click()
  await pick('undo').click()
  await dialog.locator('[data-panel=track]').click()
  await control('newTrackKind').selectOption('piano')
  await action('addTrack').click()
  assert.equal(await pick('staff').locator('option').count(), 2)
  assert.equal(await pick('entry').isVisible(), false)
  await action('moveTrack').click()
  assert.equal(await pick('track').inputValue(), '0')
  await action('removeTrack').click()
  assert.equal(await pick('track').locator('option').count(), 2)
  await action('confirmRemoveTrack').click()
  assert.equal(await pick('track').locator('option').count(), 1)
  for (let i = 0; i < 3; i++) await pick('undo').click()
  assert.equal(await pick('undo').isDisabled(), true)
  console.info(size, 'GP fret entry, custom command, transpose, piano, track move and deletion passed')
}

export async function checkGpEditor(page, url, directory, size) {
  const app = await page.evaluateHandle(openGp, { base: url })
  const studio = page.locator('.gp-test-host')
  const pick = name => studio.locator('[data-gp="' + name + '"]')
  const action = name => studio.locator('[data-gp-action="' + name + '"]')
  const control = name => studio.locator('[data-gp-field="' + name + '"]')
  try {
    await studio.locator('[data-el=gpEditor]').click()
    const dialog = studio.locator('.ms-gp-editor[open]')
    await dialog.locator('[data-gp=paper] svg').first().waitFor()
    await dialog.locator('.ms-gp-selected-note').waitFor()
    for (const key of ['save', 'close']) {
      const button = await pick(key).boundingBox()
      assert(button.x >= 0 && button.x + button.width <= page.viewportSize().width)
      const title = await dialog.locator('header strong').boundingBox()
      assert(title.y >= button.y && title.y < button.y + button.height)
    }
    for (const index of [1, 0]) {
      // Read the painted symbol, independently of the editor's hit boxes.
      const target = await app.evaluate(({ blackHead, host }, i) => {
        const paper = host.querySelector('[data-gp=paper]')
        const glyph = [...paper.querySelectorAll('g.at > text')].filter(el => el.textContent === blackHead)[i]
        glyph.scrollIntoView({ block: 'nearest', inline: 'nearest' })
        const x = glyph.getAttribute('text-anchor') === 'middle' ? 0 : glyph.getComputedTextLength() / 2
        const point = new DOMPoint(x, 0).matrixTransform(glyph.getScreenCTM())
        return { x: point.x, y: point.y }
      }, index)
      await page.mouse.click(target.x, target.y)
      assert.equal(await pick('beat').inputValue(), String(index))
      const selected = await dialog.locator('.ms-gp-selected-note').boundingBox()
      const painted = await app.evaluate(({ blackHead, host }, i) => {
        const text = [...host.querySelectorAll('[data-gp=paper] g.at > text')].filter(el => el.textContent === blackHead)[i]
        return text.getScreenCTM().f
      }, index)
      assert(painted >= selected.y && painted <= selected.y + selected.height)
    }
    await action('PalmMuted').click()
    assert.equal(await action('PalmMuted').getAttribute('aria-pressed'), 'true')
    await pick('undo').click()
    assert.equal(await action('PalmMuted').getAttribute('aria-pressed'), 'false')
    await pick('redo').click()
    assert.equal(await action('PalmMuted').getAttribute('aria-pressed'), 'true')
    await dialog.screenshot({ path: join(directory, size + '-gp-effects.png') })
    await dialog.locator('[data-panel=measures]').click()
    await control('start').check()
    await action('repeat').click()
    await pick('after').click()
    await control('times').fill('2')
    await action('repeat').click()
    assert.equal(await control('times').inputValue(), '2')
    await pick('play').click()
    await page.waitForFunction(({ results }) => results.attacks !== undefined, app)
    await dialog.screenshot({ path: join(directory, size + '-gp-repeat.png') })
    await pick('save').click()
    await page.waitForFunction(({ results }) => results.imports === 1, app)
    assert.deepEqual(await app.evaluate(({ results }) => results),
      { imports: 1, attacks: 6, palmMute: [true, false, false, false], repeat: 2, sourceUnchanged: true })
    await checkPublication(page, studio, directory, size)
    await pick('close').click()
    await dialog.waitFor({ state: 'detached' })
    await studio.locator('[data-el=gpEditor]').click()
    await dialog.evaluate(openEditor => openEditor.close())
    await studio.locator('.ms-gp-editor').waitFor({ state: 'detached' })
    await studio.locator('[data-el=gpEditor]').click()
    await dialog.locator('[data-gp=paper] svg').first().waitFor()
    await checkBarSelection(page, app, dialog, pick, action, control, directory, size)
    await checkWriting(page, studio, dialog, pick, action, control, directory, size)
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'detached' })
    await studio.locator('[data-print=open]').click()
    await studio.locator('[data-print=preview] svg').first().waitFor()
    await studio.locator('dialog[open]').screenshot({ path: join(directory, size + '-score-printing.png') })
    for (const type of ['svg', 'png']) await download(page, studio.locator('[data-print=' + type + ']'), type)
    await studio.locator('[data-print=close]').click()
    console.info(size, 'GP marks, undo, repeat playback, independent GP copy and SVG/PNG downloads passed')
  } finally {
    await app.evaluate(({ host, close }) => { close(); host.remove() })
    await app.dispose()
  }
  if (size === 'desktop') await checkMeasureRepeats(page, url)
}

async function checkMeasureRepeats(page, base) {
  const app = await page.evaluateHandle(openGp, { base, repeats: true })
  const studio = page.locator('.gp-test-host')
  const gp = name => studio.locator('[data-gp="' + name + '"]')
  const { model } = await import('@coderline/alphatab')
  const { unzipSync } = await import('fflate')
  const { None, Simple, FirstOfDouble, SecondOfDouble } = model.SimileMark
  try {
    await studio.locator('[data-el=gpEditor]').click()
    await gp('paper').locator('svg').first().waitFor()
    await gp('format').selectOption('gp')
    const original = await download(page, gp('download'), 'gp')
    for (const extension of ['musicxml', 'mxl']) {
      await gp('format').selectOption(extension)
      const file = await download(page, gp('download'), extension)
      const bars = importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(file)).tracks[0].staves[0].bars
      assert.deepEqual(bars.map(bar => bar.simileMark), [None, Simple, None, FirstOfDouble, SecondOfDouble])
      // Read the actual download as an application that ignores repeat marks.
      const bytes = extension === 'mxl' ? unzipSync(new Uint8Array(file))['score.musicxml'] : file
      const literal = await page.evaluate(xml => {
        const doc = new DOMParser().parseFromString(xml, 'application/xml')
        for (const style of doc.querySelectorAll('measure-style')) style.remove()
        return new XMLSerializer().serializeToString(doc)
      }, new TextDecoder().decode(bytes))
      const staves = importer.ScoreLoader.loadScoreFromBytes(new TextEncoder().encode(literal)).tracks[0].staves
      const notes = staves[0].bars.map(bar => bar.voices[0].beats.flatMap(beat =>
        beat.notes.map(note => [beat.displayStart, beat.displayDuration, note.string, note.fret])))
      const chord = [[0, 960, 6, 0], [0, 960, 5, 3]]
      const whole = [[0, 3840, 6, 2]]
      assert.deepEqual(notes, [chord, chord, whole, chord, whole])
    }
    await gp('format').selectOption('gp')
    assert((await download(page, gp('download'), 'gp')).equals(original))
    assert(await gp('undo').isDisabled())
    assert.equal(await app.evaluate(({ results }) => results.imports), 0)
    console.info('GP repeat marks, expanded MusicXML and MXL notes, and unchanged GP bytes passed')
  } finally {
    await app.evaluate(({ host, close }) => { close(); host.remove() })
    await app.dispose()
  }
}
