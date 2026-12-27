import assert from 'node:assert/strict'
import { join } from 'node:path'

// Exercise real archive editing, renderer bounds and playback expansion with
// an in-memory project. No library, hardware access or Keeper is involved.
async function openGp(base) {
  const engine = await import(base + 'alphaTab.mjs')
  const zip = await import(base + 'fflate.mjs')
  const { mountStudio } = await import(base + 'studio-web/studio.mjs')
  const { describePerformance } = await import(base + 'studio-performance.mjs')
  const { scorePerformance } = await import(base + 'score-performance.mjs')
  const { importMidiSource, midiSourcePattern } = await import(base + 'midi-source.mjs')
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
        async play(make) {
          const output = midiSourcePattern(importMidiSource(await make()))
          results.attacks = output.notes.length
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

export async function checkGpEditor(page, url, directory, size) {
  const app = await page.evaluateHandle(openGp, url)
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
    await pick('close').click()
    await dialog.waitFor({ state: 'detached' })
    await studio.locator('[data-el=gpEditor]').click()
    await dialog.evaluate(openEditor => openEditor.close())
    await studio.locator('.ms-gp-editor').waitFor({ state: 'detached' })
    await studio.locator('[data-el=gpEditor]').click()
    await dialog.locator('[data-gp=paper] svg').first().waitFor()
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'detached' })
    await studio.locator('[data-print=open]').click()
    await studio.locator('[data-print=preview] svg').first().waitFor()
    await studio.locator('dialog[open]').screenshot({ path: join(directory, size + '-score-printing.png') })
    for (const type of ['svg', 'png']) {
      const [file] = await Promise.all([page.waitForEvent('download'), studio.locator('[data-print=' + type + ']').click()])
      assert.equal(await file.failure(), null)
      assert(file.suggestedFilename().endsWith('.' + type))
    }
    await studio.locator('[data-print=close]').click()
    console.info(size, 'GP marks, undo, repeat playback, independent GP copy and SVG/PNG downloads passed')
  } finally {
    await app.evaluate(({ host, close }) => { close(); host.remove() })
    await app.dispose()
  }
}
