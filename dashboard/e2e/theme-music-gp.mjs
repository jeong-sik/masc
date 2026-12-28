import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { importer } from '@coderline/alphatab'
import { resizeDashboard } from './theme-inspection.mjs'
import { checkWorkspace } from './theme-music-workspace.mjs'
import { checkPassages } from './theme-music-passage.mjs'
import { checkVoiceWindows } from './theme-music-voice.mjs'
import { checkEngraving } from './theme-music-engraving.mjs'
import { checkPerformance } from './theme-music-performance.mjs'

// Exercise real archive editing, renderer bounds and playback expansion with
// an in-memory project. No library, hardware access or Keeper is involved.
async function gpModules(base) {
  const engine = await import(base + 'alphaTab.mjs')
  const zip = await import(base + 'fflate.mjs')
  const { mountStudio } = await import(base + 'studio-web/studio.mjs')
  const { describePerformance } = await import(base + 'studio-performance.mjs')
  const { scorePerformance } = await import(base + 'score-performance.mjs')
  const { importMidiSource, midiSourcePattern } = await import(base + 'midi-source.mjs')
  return { base, engine, zip, mountStudio, describePerformance, scorePerformance, importMidiSource, midiSourcePattern }
}

// Keep a handle to the host before mounting. The editor returns its cleanup
// synchronously, but opens the initial project in a separate operation.
function openGp(modules) {
  const { base, engine, zip, mountStudio, describePerformance, scorePerformance, importMidiSource, midiSourcePattern } = modules
  const tex = new engine.importer.AlphaTexImporter()
  tex.initFromString(String.raw`\track "Guitar" \instrument 25 :4 0.1 0.1 r r | 0.1 r r r`, new engine.Settings())
  const bytes = new engine.exporter.Gp7Exporter().export(tex.readScore())
  const encode = data => btoa(Array.from(data, x => String.fromCharCode(x)).join(''))
  const load = data => engine.importer.ScoreLoader.loadScoreFromBytes(data, new engine.Settings())
  const performance = scorePerformance(engine, { score: load(bytes), settings: new engine.Settings() })
  const { midi, bars } = performance
  const source = { name: 'Study.gp', data: encode(bytes) }
  const song = { id: 'original', revision: 'a', kind: 'gp', title: 'Study', parts: [], midi, source,
    ...describePerformance({ kind: 'gp', trackNames: ['Guitar'], bars }, midi) }
  const host = document.createElement('div')
  modules.host = host
  host.className = 'gp-test-host'
  host.style.cssText = 'position:fixed;inset:0;z-index:var(--z-overlay);overflow:auto'
  document.body.append(host)
  const results = { imports: 0 }
  const drawnWidths = new WeakMap()
  const transport = {}
  const comparisons = { projects: [], opened: [] }
  const close = mountStudio(host, {
    project: song.id, signal: new AbortController().signal, notationEngine: engine,
    loadScoreArchive: async () => zip, scoreFontUrl: base + 'Bravura.woff2',
    score: load, encode, remember(id) { modules.opened = id }, recall() {},
    createPlayer(listener) {
      return {
        setMastering(settings) { results.master = settings },
        async play(make, wish, tick) {
          transport.place = listener.place
          transport.tick = tick
          transport.loop = wish.repeat
          transport.countIn = wish.countIn
          const output = midiSourcePattern(importMidiSource(await make()))
          transport.previewPitches = output.notes.map(note => note.pitch)
          results.attacks = output.notes.length
          if (wish.repeat) results.loop = wish.repeat
          if (wish.practice) results.training = { from: wish.speed, ...wish.practice, repeat: wish.repeat }
          listener.began()
        },
        stop() {}, change() {}, move() {}, close() {},
      }
    },
    drawScore(target, score, index, profile, visit, fragment, view) {
      const settings = new engine.Settings()
      settings.core.engine = 'svg'
      settings.core.useWorkers = false
      settings.core.includeNoteBounds = Boolean(visit)
      settings.display.staveProfile = profile === 'tab' ? engine.StaveProfile.Tab :
        profile === 'score' ? engine.StaveProfile.Score : engine.StaveProfile.ScoreTab
      settings.display.scale = 0.9
      settings.display.stretchForce = 0.9
      if (visit) settings.display.lastSystemFillThreshold = 0
      view?.configure(settings)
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
      const width = target.clientWidth
      renderer.width = Math.max(width, 360)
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
        renderer.renderScore(score, view?.tracks ?? [index])
        for (const bar of score.masterBars) {
          const bounds = renderer.boundsLookup.findMasterBarByIndex(bar.index)
          if (!bounds) continue
          boxes.set(bar.index, bounds.visualBounds)
          if (visit) for (const staff of bounds.bars) for (const beat of staff.beats) visit(beat)
        }
        drawnWidths.set(target, width)
        return boxes
      } finally { renderer.destroy() }
    },
    async command(request) {
      if (request.op === 'list') return { projects: [song, ...comparisons.projects.map(({ id, title, kind }) => ({ id, title, kind }))] }
      if (request.op === 'open') {
        const match = comparisons.projects.find(item => item.id === request.id)
        if (!match) return song
        comparisons.opened.push(match.id)
        return match
      }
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
  return { host, close, results, drawnWidths, transport, comparisons, blackHead: String.fromCodePoint(engine.model.MusicFontSymbol.NoteheadBlack) }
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
    // Keep the batch mounted while checking the print stylesheet. Playwright
    // also exposes the generated PDF in headless Chromium.
    const print = await page.evaluateHandle(() => {
      const original = window.print
      window.print = () => {}
      return original
    })
    try {
      await output('print').click()
      const printed = page.locator('body > .ms-print-batch > svg[data-tracks="0 1"]').first()
      await printed.waitFor({ state: 'attached' })
      assert.equal(await printed.isVisible(), false)
      await page.emulateMedia({ media: 'print' })
      await printed.waitFor()
      assert.equal(await panel.isVisible(), false)
      if (page.context().browser().browserType().name() === 'chromium') {
        const pdf = await page.pdf({ path: join(directory, 'gp-parts.pdf'), preferCSSPageSize: true })
        assert.equal(pdf.subarray(0, 5).toString(), '%PDF-')
      }
    } finally {
      await page.emulateMedia({ media: 'screen' })
      await print.evaluate(original => { window.print = original; window.dispatchEvent(new Event('afterprint')) })
      await print.dispose()
    }
    await panel.waitFor()
    await page.locator('body > .ms-print-batch').waitFor({ state: 'detached' })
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
  const chart = harmony('measures')
  await chart.locator('summary').click()
  const choices = chart.locator('[data-measure-tick]')
  await choices.nth(1).waitFor()
  assert.equal(await choices.count(), 2)
  assert.match(await choices.first().innerText(), /F → E/)
  assert.match(await choices.nth(1).innerText(), /다음 2마디/)
  const sizes = await choices.evaluateAll(nodes => nodes.map(node =>
    [node.clientWidth, node.scrollWidth, node.clientHeight, node.scrollHeight]))
  for (const [width, line, height, body] of sizes)
    assert(width > 0 && height > 0 && line <= width + 1 && body <= height + 1, JSON.stringify(sizes))
  await choices.first().scrollIntoViewIfNeeded()
  await dialog.screenshot({ path: join(directory, size + '-gp-bar-map.png') })
  await choices.nth(1).click()
  assert.equal(await pick('bar').inputValue(), '2')
  assert.equal(await harmony('scope').textContent(), '2마디')
  assert.equal(await chart.evaluate(node => node.open), false)
  await pick('before').click()
  assert.equal(await avoid.getAttribute('data-tone'), 'tension')
  console.info('GP_BAR_MAP', size, JSON.stringify(sizes))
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

async function checkSheetResize(page, app, selector) {
  const original = page.viewportSize()
  const widths = []
  // Exercise both surfaces through their real layout. The scrollbar can
  // change the usable width again when the renderer replaces its SVG.
  for (const viewport of [null, { ...original, width: original.width < 800 ? 1280 : 800 }, original]) {
    if (viewport) await resizeDashboard(page, viewport)
    const frame = await page.waitForFunction(({ app, selector, previous }) => {
      const sheet = app.host.querySelector(selector)
      const width = sheet.clientWidth
      return width && width !== previous && app.drawnWidths.get(sheet) === width
        && sheet.querySelector('svg') && width
    }, { app, selector, previous: widths.at(-1) })
    try { widths.push(await frame.jsonValue()) }
    finally { await frame.dispose() }
  }
  console.info('GP sheet widths', selector, widths)
}

// Send a constant half-scale signal through the browser's Web Audio graph.
// Only the device provider is replaced. No real capture request is made.
async function checkLineInput(page, dialog, path) {
  const input = await page.evaluateHandle(() => {
    const prior = Object.getOwnPropertyDescriptor(navigator, 'mediaDevices')
    const context = new AudioContext()
    const out = context.createMediaStreamDestination()
    const signal = context.createConstantSource()
    signal.offset.value = 0.5
    signal.connect(out)
    signal.start()
    const devices = Object.assign(new EventTarget(), {
      enumerateDevices: async () => [],
      async getUserMedia() {
        await context.resume()
        return out.stream
      },
    })
    Object.defineProperty(navigator, 'mediaDevices', { configurable: true, value: devices })
    const track = out.stream.getAudioTracks()[0]
    return { track, async close() {
      if (prior) Object.defineProperty(navigator, 'mediaDevices', prior)
      else delete navigator.mediaDevices
      signal.stop()
      track.stop()
      await context.close()
    } }
  })
  try {
    await dialog.locator('[data-mix-mode=input]').click()
    await dialog.locator('[data-line=connect]').click()
    await page.waitForFunction(() => {
      const level = document.querySelector('.ms-gp-editor [data-line=level]')
      return level && Math.abs(level.value - 20 * Math.log10(0.5)) < 0.1
    }, undefined, { timeout: 8000 })
    assert.equal(await dialog.locator('[data-line=monitor]').getAttribute('aria-pressed'), 'false')
    await dialog.locator('[data-line=freeze]').click()
    await dialog.screenshot({ path })
    await dialog.locator('[data-mix-mode=automation]').click()
    assert.equal(await input.evaluate(({ track }) => track.readyState), 'ended')
    assert.equal(await dialog.locator('[data-line=monitor]').count(), 0)
  } finally {
    await input.evaluate(handle => handle.close())
    await input.dispose()
  }
}

async function checkMixer(page, app, dialog, pick, directory, size) {
  const curve = key => dialog.locator('[data-curve="' + key + '"]')
  await dialog.locator('[data-panel=mix]').click()
  const handle = pick('divider')
  await handle.focus()
  await page.waitForFunction(() => document.querySelector('.ms-gp-editor [data-gp=divider]').hasAttribute('aria-valuenow'))
  const height = Number(await handle.getAttribute('aria-valuenow'))
  const panelHeight = (await pick('mix').boundingBox()).height
  const scoreHeight = (await pick('paper').boundingBox()).height
  await handle.press('Shift+ArrowUp')
  assert(Number(await handle.getAttribute('aria-valuenow')) > height)
  assert((await pick('mix').boundingBox()).height > panelHeight)
  assert((await pick('paper').boundingBox()).height < scoreHeight)
  await curve('value').fill('32')
  await curve('linear').selectOption('ramp')
  await curve('apply').click()
  await curve('point').selectOption('')
  await curve('value').fill('112')
  await curve('position').fill('75')
  await curve('apply').click()
  const dot = curve('graph').locator('[data-mix-point="1"]')
  assert.equal(await curve('point').locator('option').count(), 3)
  await dot.scrollIntoViewIfNeeded()
  const hit = await dot.evaluate(node => {
    const pane = node.closest('[data-mix=automation]')
    const tabs = pane.parentElement.querySelector('.ms-mix-modes')
    const box = node.getBoundingClientRect()
    const x = box.x + box.width / 2, y = box.y + box.height / 2
    const pixel = value => Math.round(value * devicePixelRatio)
    return { x, y, point: document.elementFromPoint(x, y) === node,
      top: pixel(pane.getBoundingClientRect().top), edge: pixel(tabs.getBoundingClientRect().bottom) }
  })
  assert(hit.top >= hit.edge && hit.point, JSON.stringify(hit))
  if (size === 'desktop') {
    const chart = await curve('graph').boundingBox()
    await page.mouse.move(hit.x, hit.y)
    await page.mouse.down()
    await page.mouse.move(chart.x + chart.width / 2, chart.y + chart.height / 2, { steps: 6 })
    await page.mouse.up()
    assert(Math.abs(Number(await curve('position').inputValue()) - 50) < 1)
    assert(Math.abs(Number(await curve('value').inputValue()) - 64) < 2)
  }
  console.info(size, 'GP unobstructed mixer point', hit, 'position', await curve('position').inputValue())
  await dialog.screenshot({ path: join(directory, size + '-gp-mixer.png') })
  await curve('kind').selectOption('sound')
  await curve('position').fill('50')
  await curve('program').selectOption('27')
  await curve('apply').click()
  assert.equal(await curve('point').locator('option').count(), 2)
  await curve('kind').selectOption('pan')
  await curve('position').fill('25')
  await curve('value').fill('32')
  await curve('apply').click()
  await checkLineInput(page, dialog, join(directory, size + '-gp-input.png'))
  const edits = size === 'desktop' ? 5 : 4
  for (let i = 0; i < edits; i++) await pick('undo').click()
  assert.equal(await pick('undo').isDisabled(), true)
  await dialog.locator('[data-panel=practice]').click()
  const practice = key => pick('practice').locator('[data-practice="' + key + '"]')
  await pick('paper').press('Control+a')
  await practice('from').fill('45')
  await practice('target').fill('95')
  await practice('step').fill('10')
  await practice('times').fill('3')
  await practice('run').click()
  await page.waitForFunction(({ results }) => !!results.training, app)
  assert.deepEqual(await app.evaluate(({ results }) => results.training), {
    from: 45, target: 95, step: 10, repetitions: 3, repeat: { startTick: 0, endTick: 7680 },
  })
  await dialog.screenshot({ path: join(directory, size + '-gp-practice.png') })
  await pick('repeat').click()
  console.info(size, 'GP splitter, control points, instrument change, line input dismissal and speed training passed')
}

async function openStudy(page, url) {
  const modules = await page.evaluateHandle(gpModules, url)
  let app
  async function close() {
    try {
      if (app) await app.evaluate(({ close }) => close())
    } finally {
      await modules.evaluate(({ host }) => host?.remove())
      await app?.dispose()
      await modules.dispose()
    }
  }
  try {
    app = await modules.evaluateHandle(openGp)
    const ready = await page.waitForFunction(({ host, opened }) => {
      const message = host.querySelector('[data-el=message]').textContent
      if (opened === 'original' && host.querySelector('[data-el=score] svg')) return true
      if (message) throw new Error('Opening Study.gp: ' + message)
      return false
    }, modules)
    await ready.dispose()
    return { app, close }
  } catch (error) {
    await close()
    throw error
  }
}

export async function checkGpEditor(page, url, directory, size, { prefix, serveScore }) {
  const { app, close } = await openStudy(page, url)
  const studio = page.locator('.gp-test-host')
  const pick = name => studio.locator('[data-gp="' + name + '"]')
  const action = name => studio.locator('[data-gp-action="' + name + '"]')
  const control = name => studio.locator('[data-gp-field="' + name + '"]')
  try {
    await checkSheetResize(page, app, '[data-el=score]')
    await studio.locator('[data-el=gpEditor]').click()
    const dialog = studio.locator('.ms-gp-editor[open]')
    await dialog.locator('[data-gp=paper] svg').first().waitFor()
    await dialog.locator('.ms-gp-selected-note').waitFor()
    await checkSheetResize(page, app, '[data-gp=paper]')
    for (const key of ['save', 'close']) {
      const button = await pick(key).boundingBox()
      assert(button.x >= 0 && button.x + button.width <= page.viewportSize().width)
      const title = await dialog.locator('header strong').boundingBox()
      assert(title.y >= button.y && title.y < button.y + button.height)
    }
    await checkVoiceWindows(page, { url, prefix, serveScore, openStudy, download, directory, size })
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
    await checkPassages(page, app, dialog, pick, action, control, directory, size,
      async () => importer.ScoreLoader.loadScoreFromBytes(new Uint8Array(await download(page, pick('download'), 'gp'))))
    await checkEngraving(page, app, studio, dialog, pick, action, control, download, directory, size)
    await checkPerformance(page, url, dialog, pick, action, control, download, directory, size)
    await checkMixer(page, app, dialog, pick, directory, size)
    await checkWorkspace(page, app, dialog, pick, action, control, download, directory, size)
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'detached' })
    await studio.locator('[data-print=open]').click()
    await studio.locator('[data-print=preview] svg').first().waitFor()
    await studio.locator('dialog[open]').screenshot({ path: join(directory, size + '-score-printing.png') })
    for (const type of ['svg', 'png']) await download(page, studio.locator('[data-print=' + type + ']'), type)
    await studio.locator('[data-print=close]').click()
    console.info(size, 'GP marks, undo, repeat playback, independent GP copy and SVG/PNG downloads passed')
  } finally { await close() }
}
