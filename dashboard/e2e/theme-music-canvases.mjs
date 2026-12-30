import assert from 'node:assert/strict'
import { join } from 'node:path'
import { resizeDashboard } from './theme-inspection.mjs'
import { observeGesture } from './studio-gesture.mjs'
import { takeOut } from './theme-music-buttons.mjs'

async function openStudio(base) {
  const { mountStudio } = await import(base + 'studio-web/studio.mjs')
  const { midiSourceFromTracks } = await import(base + 'midi-source.mjs')
  const { describePerformance } = await import(base + 'studio-performance.mjs')
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const note = { id: 'open', tick: 0, pitch: 64, velocity: 90, duration: 480 }
  const guitar = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [note] }
  const projects = [
    { id: 'study', title: 'Study', kind: 'phrase', revision: 'r1', midi,
      ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [guitar] },
    { id: 'clip', title: 'Clip', kind: 'audio', revision: 'r1', source: { name: 'clip.wav' },
      audio: { sampleRate: 8000, channels: 1, frames: 2, peaks: [[-0.5, 0.5], [0, 0]],
        edit: { startFrame: 0, endFrame: 2, gainDb: 0, fadeInFrames: 0, fadeOutFrames: 0 } } },
  ]
  const host = document.createElement('div')
  host.className = 'studio-canvas-host'
  host.style.cssText = 'position:fixed; inset:0; overflow:auto; z-index:var(--z-overlay)'
  document.body.append(host)
  const close = mountStudio(host, {
    project: 'study', signal: new AbortController().signal,
    createPlayer: () => ({ play() {}, stop() {}, move() {}, change() {}, close() {} }),
    recall() {}, remember() {},
    async command(request) {
      if (request.op === 'list') return { projects }
      if (request.op === 'open') return projects.find(song => song.id === request.id)
      throw new Error('Unexpected project command ' + request.op)
    },
  })
  return { host, close }
}

export const palettes = [
  { id: 'a', background: '#071320', panel: '#102030', text: '#a0ecff', accent: '#ffea96', action: '#efdeda' },
  { id: 'b', background: '#120b13', panel: '#251425', text: '#fff0df', accent: '#eeffb7', action: '#c0e6ff' },
  { id: 'b', background: '#08180c', panel: '#102514', text: '#d5efda', accent: '#c1faff', action: '#f6ffc8' },
]

// Sample the ruler panel, the first grid line and the edited signal
// crossing the center of the waveform. Its selection is a separate layer.
async function cycle({ host }, { selectors, palettes }) {
  const root = document.documentElement
  const canvases = selectors.map(selector => host.querySelector(selector))
  const read = () => canvases.map(canvas => {
    const y = canvas.closest('.ms-wave-plot') ? Math.floor(canvas.height / 2) : 0
    const pixel = canvas.getContext('2d').getImageData(0, y, 1, 1).data
    return '#' + Array.from(pixel, byte => byte.toString(16).padStart(2, '0')).join('')
  })
  const before = read(), samples = []
  try {
    for (const { id, ...colors } of palettes) {
      if (root.dataset.localPalette !== id) root.dataset.localPalette = id
      for (const [key, value] of Object.entries(colors)) root.style.setProperty('--palette-' + key, value)
      await new Promise(requestAnimationFrame)
      samples.push(read())
    }
  } finally {
    delete root.dataset.localPalette
    for (const key of ['background', 'panel', 'text', 'accent', 'action']) root.style.removeProperty('--palette-' + key)
  }
  await new Promise(requestAnimationFrame)
  return { before, samples, restored: read(), preset: root.dataset.themePreset }
}

// A music glyph can intercept the row above even when the two rectangles
// are disjoint. Check the actual targets after loading the notation font.
async function checkScoreControls(studio) {
  const toolbar = studio.locator('[data-el=scoreTools]')
  await toolbar.locator('[data-tool=palette] button').first().waitFor()
  await toolbar.scrollIntoViewIfNeeded()
  const hits = await toolbar.evaluate(async node => {
    await document.fonts.ready
    const controls = node.querySelectorAll('[data-tool=pick], [data-tool=palette] button')
    const blocked = [...controls].filter(control => {
      // On a phone the row slides sideways.
      control.scrollIntoView({ block: 'nearest', inline: 'nearest' })
      const { left, top, width, height } = control.getBoundingClientRect()
      return !control.contains(document.elementFromPoint(left + width / 2, top + height / 2))
    })
    return { width: innerWidth, controls: controls.length, blocked: blocked.map(button => button.title || button.dataset.tool) }
  })
  console.info('Score controls', JSON.stringify(hits))
  assert.deepEqual(hits.blocked, [], 'Reach the score controls at ' + hits.width + 'px')
}

// The fixture opens with one selected note. Read the rendered outline to
// drag its body, independently of zoom and the number of keys in the roll.
async function moveNote(page, studio) {
  const roll = studio.locator('.ms-roll canvas')
  await roll.scrollIntoViewIfNeeded()
  const start = await roll.evaluate(canvas => {
    const box = canvas.getBoundingClientRect()
    const context = canvas.getContext('2d')
    const stroke = context.strokeRect
    let point
    context.strokeRect = function (x, y, width, height) {
      point ??= { x: box.x + x + width / 3, y: box.y + y + height / 2, height }
      return stroke.apply(this, arguments)
    }
    try {
      canvas.closest('.music-studio').querySelector('[data-el=zoom]').dispatchEvent(new Event('change'))
    } finally { delete context.strokeRect }
    return point
  })
  assert(start)
  const pitch = studio.locator('[data-el=pitch]')
  const before = Number(await pitch.inputValue())
  const hint = studio.locator('.ms-roll-pitch')
  const selected = await hint.innerText()
  let preview
  await page.mouse.move(start.x, start.y)
  const finish = await observeGesture(studio)
  try {
    await page.mouse.down()
    await page.mouse.move(start.x, start.y - 3 * start.height, { steps: 24 })
    await hint.evaluate(() => new Promise(requestAnimationFrame))
    preview = await hint.innerText()
    assert.notEqual(preview, selected)
    assert.equal(Number(await pitch.inputValue()), before, 'A preview cannot replace the numeric edit')
  } finally {
    await page.mouse.up()
    console.info('MUSIC_ROLL', JSON.stringify(await finish()))
  }
  assert(Number(await pitch.inputValue()) > before, 'The dropped note must sound higher')
  assert.equal(await hint.innerText(), preview)
  await studio.locator('[data-el=undo]').click()
  assert.equal(Number(await pitch.inputValue()), before)
  assert.equal(await hint.innerText(), selected)
}

export async function checkStudioCanvases(page, url, size, directory) {
  // Use distinct solid colours at the add-on boundary so that a real
  // canvas pixel can be compared to the supplied colour without rounding.
  const style = await page.addStyleTag({ content: `
    :root[data-local-palette] .studio-canvas-host {
      --bg-2: var(--palette-panel);
      --line-1: var(--palette-text);
      --brass-1: var(--palette-accent);
    }` })
  const app = await page.evaluateHandle(openStudio, url)
  try {
    const studio = page.locator('.studio-canvas-host')
    await studio.locator('.ms-track-lane canvas').waitFor()
    await studio.locator('[data-el=scoreView]').click()
    await takeOut(studio, 'pick')
    await checkScoreControls(studio)
    if (size === 'phone') {
      const viewport = page.viewportSize()
      await resizeDashboard(page, { width: 320, height: 568 })
      await checkScoreControls(studio)
      const palette = studio.locator('[data-tool=palette]')
      const initial = await palette.locator('[aria-pressed=true]').getAttribute('aria-label')
      assert(initial)
      const eighth = palette.getByRole('button', { name: '8분음표', exact: true })
      assert.equal(await eighth.getAttribute('aria-pressed'), 'false')
      await eighth.tap()
      assert.equal(await eighth.getAttribute('aria-pressed'), 'true')
      await page.screenshot({ path: join(directory, 'small-score-controls.png') })
      await palette.getByRole('button', { name: initial, exact: true }).tap()
      assert.equal(await palette.locator('[aria-pressed=true]').getAttribute('aria-label'), initial)
      await resizeDashboard(page, viewport)
      await checkScoreControls(studio)
    }
    await studio.locator('[data-tool=pick]').click()
    const picked = studio.locator('[data-part=staff].is-picked')
    assert.equal(await picked.getAttribute('data-note-id'), 'open')
    await page.screenshot({ path: join(directory, size + '-score-controls.png') })
    await studio.locator('[data-el=rollView]').click()
    const roll = await app.evaluate(cycle, { selectors: ['.ms-roll canvas', '.ms-track-lane canvas'], palettes })
    assert.equal(roll.preset, 'dark')
    assert.deepEqual(roll.samples, palettes.map(p => [p.panel + 'ff', p.text + 'ff']))
    assert.deepEqual(roll.restored, roll.before)
    if (size === 'desktop') {
      await moveNote(page, studio)
      // The selected outline and the pointer must agree after a resize.
      // Wait for the backing store to follow the new box before dragging.
      const viewport = page.viewportSize()
      const before = await studio.locator('.ms-roll canvas').evaluate(canvas => canvas.width)
      try {
        await resizeDashboard(page, { width: 970, height: 760 })
        await page.waitForFunction(previous => {
          const canvas = document.querySelector('.studio-canvas-host .ms-roll canvas')
          const box = canvas.getBoundingClientRect()
          return canvas.width !== previous && canvas.width === Math.round(box.width * devicePixelRatio)
            && canvas.height === Math.round(box.height * devicePixelRatio)
        }, before)
        await moveNote(page, studio)
      } finally { await resizeDashboard(page, viewport) }
    }
    await studio.locator('[data-el=scoreView]').click()
    assert.equal(await studio.locator('.ms-roll-readout').isVisible(), false)
    assert.equal(await picked.getAttribute('data-note-id'), 'open')
    await studio.locator('[data-el=libraryMenu] summary').click()
    await studio.locator('[data-el=library]').selectOption('clip')
    const end = studio.locator('[data-a=to]')
    await end.fill('1')
    await end.blur()
    const wave = await app.evaluate(cycle, { selectors: ['.ms-wave-plot canvas'], palettes })
    assert.deepEqual(wave.samples, palettes.map(p => [p.accent + 'ff']))
    assert.deepEqual(wave.restored, wave.before)
    assert.equal(await end.inputValue(), '1')
    console.info(size, 'Music Studio roll, track and waveform pixels follow A, B, replacement B and default')
  } finally {
    await app.evaluate(({ host, close }) => { close(); host.remove() })
    await app.dispose()
    await style.evaluate(el => el.remove())
  }
}
