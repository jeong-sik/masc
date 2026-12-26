import assert from 'node:assert/strict'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { THEME_PRESETS } from '../src/lib/appearance-names.ts'

// The gallery has no running Music lane. Give its page the same editor
// modules and styles without a project, player or model connection.
const base = '/music-score-preview/'
const assets = new URL('../../tools/alphatex/', import.meta.url)
const font = import.meta.resolve('@coderline/alphatab/font/Bravura.woff2')
async function serveScore(route) {
  const path = new URL(route.request().url()).pathname.slice(base.length)
  if (path === 'Bravura.woff2') return route.fulfill({ path: fileURLToPath(font), contentType: 'font/woff2' })
  if (!/^(studio-web\/)?[a-z-]+\.(css|mjs)$/.test(path)) return route.abort()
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
  const style = selector => getComputedStyle(paper.querySelector(selector))
  const bar = style('.is-selected .ms-sheet-range')
  const head = style('[data-part=staff].is-picked .ms-sheet-hit')
  const tab = style('[data-part=tab].is-picked .ms-sheet-number')
  const cursor = style('.ms-sheet-cell')
  const probe = document.createElement('span')
  document.body.append(probe)
  const color = name => {
    probe.style.color = 'var(--' + name + ')'
    return getComputedStyle(probe).color
  }
  const actual = {
    page: getComputedStyle(paper).backgroundColor, ink: getComputedStyle(paper).color,
    staff: style('.ms-sheet-rules line').stroke, note: head.fill, ring: head.stroke,
    halo: tab.stroke, fret: tab.fill, range: bar.fill, cursor: cursor.stroke, playhead: style('.ms-sheet-markers line').stroke,
  }
  const expected = {
    page: color('bg-1'), ink: color('fg-1'), staff: color('fg-3'), note: color('selection-bg'), ring: color('focus'),
    halo: color('selection-bg'), fret: color('fg-1'), range: color('selection-bg-inactive'), cursor: color('warn-fg'), playhead: color('focus'),
  }
  probe.remove()
  return { actual, expected, preset: document.documentElement.dataset.themePreset,
    system: matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark',
    selected: selected.isConnected && selected.classList.contains('is-picked'),
    stroke: bar.stroke, widths: [bar, head, cursor].map(item => item.strokeWidth) }
}

export async function checkMusicScore(page, choose, directory, size) {
  const url = new URL(base, page.url()).href
  await page.route(url + '**', serveScore)
  const sheet = await page.addStyleTag({ url: url + 'studio-web/studio.css' })
  const score = await page.evaluateHandle(mount, url)
  const capture = name => page.locator('.ms-score-surface').screenshot({
    path: join(directory, size + '-score-' + name + '.png'), animations: 'disabled',
  })
  try {
    for (const id of THEME_PRESETS) {
      await choose(id)
      const result = await score.evaluate(sample)
      await capture(id)
      assert.equal(result.preset, id === 'system' ? result.system : id)
      assert(result.selected, 'Preserve the picked note on ' + id)
      assert.notEqual(result.actual.page, result.actual.ink)
      assert.deepEqual(result.actual, result.expected, 'Match the Dashboard palette on ' + id)
      assert.equal(result.stroke, 'none')
    }
    await page.emulateMedia({ contrast: 'more' })
    await page.waitForFunction(() => !document.documentElement.hasAttribute('data-dashboard-look'))
    const high = await score.evaluate(sample)
    await capture('high-contrast')
    assert.deepEqual(high.actual, high.expected)
    assert.equal(high.stroke, high.expected.ink)
    await page.emulateMedia({ forcedColors: 'active', contrast: 'more' })
    const forced = await score.evaluate(sample)
    await capture('forced-colors')
    assert(forced.selected)
    assert.notEqual(forced.stroke, forced.actual.range)
    assert.deepEqual(forced.widths, ['2px', '2px', '2px'])
    await page.emulateMedia({ forcedColors: 'none', contrast: 'no-preference' })
    await page.waitForFunction(() => document.documentElement.hasAttribute('data-dashboard-look'))
    const restored = await score.evaluate(sample)
    assert(restored.selected)
    assert.equal(restored.stroke, 'none')
    assert.deepEqual(restored.actual, restored.expected)
    console.info(size, 'Music Studio staff, TAB, selected bar and entry cursor', THEME_PRESETS)
  } finally {
    await score.evaluate(({ host, surface, face }) => {
      surface.destroy()
      host.remove()
      document.fonts.delete(face)
    })
    await score.dispose()
    await sheet.evaluate(el => el.remove())
    await page.unroute(url + '**', serveScore)
  }
  await choose('dark')
}
