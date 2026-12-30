import assert from 'node:assert/strict'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { THEME_PRESETS } from '../src/lib/appearance-names.ts'
import { ACCENT_IDS } from '../src/lib/user-prefs.ts'
import { checkStudioCanvases } from './theme-music-canvases.mjs'
import { checkGpEditor } from './theme-music-gp.mjs'
import { checkStudioPage } from './theme-music-page.mjs'
import { setContrast } from './theme-inspection.mjs'

// The gallery has no running Music lane. Give its page the same editor
// modules and styles without a project, player or model connection.
const base = '/music-score-preview/'
const assets = new URL('../../', import.meta.url)
const font = import.meta.resolve('@coderline/alphatab/font/Bravura.woff2')
const engine = import.meta.resolve('@coderline/alphatab')
const browserModules = new Map([
  ['tools/alphatex/alphaTab.mjs', engine],
  ['tools/alphatex/alphaTab.core.mjs', new URL('alphaTab.core.mjs', engine)],
  ['tools/alphatex/fflate.mjs', import.meta.resolve('fflate/browser')],
])
async function serveScore(route) {
  const path = new URL(route.request().url()).pathname.slice(base.length)
  if (browserModules.has(path)) return route.fulfill({ path: fileURLToPath(browserModules.get(path)), contentType: 'text/javascript' })
  if (path === 'tools/alphatex/Bravura.woff2') return route.fulfill({ path: fileURLToPath(font), contentType: 'font/woff2' })
  if (path !== 'dashboard/src/lib/sse-wire.mjs' && !/^tools\/alphatex\/(studio-web\/)?[a-z-]+\.(css|mjs)$/.test(path)) return route.abort()
  return route.fulfill({ path: fileURLToPath(new URL(path, assets)),
    contentType: path.endsWith('.css') ? 'text/css' : 'text/javascript' })
}

async function mount(base) {
  const { scoreSurface } = await import(base + 'studio-web/score-surface.mjs')
  const { scoreFretboard } = await import(base + 'studio-web/score-fingering.mjs')
  const face = new FontFace('MASC Bravura', 'url(' + base + 'Bravura.woff2)')
  document.fonts.add(await face.load())
  const host = document.createElement('aside')
  host.className = 'music-studio'
  host.inert = true
  host.style.cssText = 'position:fixed; z-index:var(--z-dropdown); inset:auto 0 0; margin:auto; width:min(100%,900px); min-height:0; height:320px'
  const paper = document.createElement('div')
  host.append(paper)
  document.body.append(host)
  const surface = scoreSurface(paper, {})
  const note = { id: 'open', tick: 0, pitch: 64, velocity: 90, duration: 480 }
  const track = { id: 'guitar', channel: 0, program: 27, notes: [note] }
  const fretboard = scoreFretboard(undefined, track)
  const range = { bar: 1, startTick: 0, endTick: 1920 }
  surface.draw({
    song: { id: 'sample', ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] },
    track, fretboard, instrument: fretboard.instrument, bars: [range], range, sections: [],
    tick: 240, step: 480, scale: 1, profile: 'score-tab', picked: new Set([note.id]),
    entry: { tick: 480, pitch: 65, string: 1 },
  })
  const selected = paper.querySelector('[data-part=staff].is-picked')
  return { host, paper, selected, surface, face }
}

function sample({ paper, selected }) {
  // A new inherited colour can replace a child's transition. Its old
  // finished promise rejects even if the replacement paints correctly.
  // Sample the first frame with no pending or running transitions.
  if (paper.getAnimations({ subtree: true }).some(effect => effect instanceof CSSTransition &&
      (effect.pending || effect.playState === 'running'))) return false
  const style = selector => getComputedStyle(paper.querySelector(selector))
  const bar = style('.is-selected .ms-sheet-range')
  const head = style('[data-part=staff].is-picked .ms-sheet-hit')
  const tab = style('[data-part=tab].is-picked .ms-sheet-number')
  const cursor = style('.ms-sheet-cell')
  const palette = getComputedStyle(document.documentElement)
  const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true })
  const rgba = value => {
    if (!CSS.supports('color', value)) throw new Error('Invalid colour ' + value)
    ctx.clearRect(0, 0, 1, 1)
    ctx.fillStyle = value
    ctx.fillRect(0, 0, 1, 1)
    return Array.from(ctx.getImageData(0, 0, 1, 1).data)
  }
  const roles = {
    page: [getComputedStyle(paper).backgroundColor, '--bg-1'],
    ink: [getComputedStyle(paper).color, '--fg-1'],
    staff: [style('.ms-sheet-rules line').stroke, '--fg-3'],
    barNumber: [style('.is-selected .ms-sheet-bar-number').fill, '--brass-1'],
    notehead: [style('[data-part=staff].is-picked .ms-sheet-glyph').fill, '--brass-1'],
    note: [head.fill, '--selection-bg'],
    ring: [head.stroke, '--focus'],
    halo: [tab.stroke, '--selection-bg'],
    fret: [tab.fill, '--fg-1'],
    range: [bar.fill, '--selection-bg-inactive'],
    cursor: [cursor.stroke, '--warn-fg'],
    playhead: [style('.ms-sheet-markers line').stroke, '--focus'],
  }
  const actual = {}, expected = {}
  for (const [name, [value, token]] of Object.entries(roles)) {
    actual[name] = rgba(value)
    expected[name] = rgba(palette.getPropertyValue(token))
  }
  return { actual, expected, preset: document.documentElement.dataset.themePreset,
    accent: document.documentElement.dataset.accent,
    system: matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark',
    selected: selected.isConnected && selected.classList.contains('is-picked'),
    stroke: bar.stroke === 'none' ? null : rgba(bar.stroke), widths: [bar, head, cursor].map(item => item.strokeWidth) }
}

export async function checkMusicScore(page, choose, directory, size, journey) {
  const prefix = new URL(base, page.url()).href
  const url = prefix + 'tools/alphatex/'
  await page.route(prefix + '**', serveScore)
  const sheet = await page.addStyleTag({ url: url + 'studio-web/studio.css' })
  const score = await page.evaluateHandle(mount, url)
  const read = async () => {
    const frame = await page.waitForFunction(sample, score)
    try { return await frame.jsonValue() }
    finally { await frame.dispose() }
  }
  const capture = name => page.locator('.ms-score-surface').screenshot({
    path: join(directory, size + '-score-' + name + '.png'), animations: 'disabled',
  })
  const checkAccents = async initial => {
    const appearance = page.getByTestId('account-appearance')
    const accents = ACCENT_IDS.filter(id => id !== initial.accent).concat(initial.accent)
    let previous = initial
    for (const accent of accents) {
      await appearance.locator(`[data-accent-option="${accent}"]`).click()
      await page.locator(`html[data-accent="${accent}"]`).waitFor()
      const result = await read()
      const name = initial.preset + '-' + accent
      await capture(name)
      assert.equal(result.preset, initial.preset)
      assert.equal(result.accent, accent)
      assert(result.selected, 'Keep the same picked note on ' + name)
      assert.deepEqual(result.actual, result.expected, 'Match the Dashboard accent on ' + name)
      assert.notDeepEqual(result.actual.notehead, previous.actual.notehead)
      assert.notDeepEqual(result.actual.playhead, previous.actual.playhead)
      previous = result
    }
    assert.deepEqual(previous.actual, initial.actual)
    console.info(size, initial.preset, 'Music Studio bar number, notehead and playhead follow account accents', accents)
  }
  try {
    if (journey === 'editor') return await checkGpEditor(page, url, directory, size, { prefix, serveScore })
    for (const id of THEME_PRESETS) {
      await choose(id)
      const result = await read()
      await capture(id)
      assert.equal(result.preset, id === 'system' ? result.system : id)
      assert(result.selected, 'Preserve the picked note on ' + id)
      assert.notDeepEqual(result.actual.page, result.actual.ink)
      assert.deepEqual(result.actual, result.expected, 'Match the Dashboard palette on ' + id)
      assert.equal(result.stroke, null)
      if (id === 'dark' || id === 'light') await checkAccents(result)
    }
    await setContrast(page, 'more')
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    const high = await read()
    await capture('high-contrast')
    assert.deepEqual(high.actual, high.expected)
    assert.deepEqual(high.stroke, high.expected.ink)
    await page.emulateMedia({ forcedColors: 'active', contrast: 'more' })
    const forced = await read()
    await capture('forced-colors')
    assert(forced.selected)
    assert(forced.stroke)
    assert.notDeepEqual(forced.stroke, forced.actual.range)
    assert.deepEqual(forced.widths, ['2px', '2px', '2px'])
    await page.emulateMedia({ forcedColors: 'none' })
    await setContrast(page, 'no-preference')
    await page.waitForFunction(() => document.documentElement.hasAttribute('data-dashboard-look'))
    const restored = await read()
    assert(restored.selected)
    assert.equal(restored.stroke, null)
    assert.deepEqual(restored.actual, restored.expected)
    console.info(size, 'Music Studio staff, TAB, selected bar and entry cursor', THEME_PRESETS)
    await choose('dark')
    await checkStudioCanvases(page, url, size, directory)
    if (size === 'desktop') {
      const { checkStudioPage: checkPackaged } = await import('./daw-page.mjs')
      const errors = []
      console.info('Supplemental current Firefox input and loop timing; full GP, playback and export suite in a separate run')
      for (const run of [checkPackaged]) {
        try { await run(page, { prefix, url, serveScore, directory }) }
        catch (error) { errors.push(error); console.error('DAW_SUITE_FAILED', run.name, error) }
      }
      if (errors.length) throw new AggregateError(errors, 'Studio suite failed')
    }
  } finally {
    await score.evaluate(({ host, surface, face }) => {
      surface.destroy()
      host.remove()
      document.fonts.delete(face)
    })
    await score.dispose()
    await sheet.evaluate(el => el.remove())
    await page.unroute(prefix + '**', serveScore)
  }
}
