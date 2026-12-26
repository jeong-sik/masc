import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { expect, it } from 'vitest'
// @ts-expect-error The installed score editor ships as browser ES modules.
import { scoreFretboard } from '../../../../tools/alphatex/studio-web/score-fingering.mjs'
// @ts-expect-error The same layout is used in Music Studio.
import { scoreLayout } from '../../../../tools/alphatex/studio-web/score-layout.mjs'
// @ts-expect-error This is the shipped SVG renderer.
import { paintScore } from '../../../../tools/alphatex/studio-web/score-engraving.mjs'

const scoreCss = readFileSync(resolve(import.meta.dirname, '../../../../tools/alphatex/studio-web/score-surface.css'), 'utf8')

// Define the tokens on the same root as Dashboard. Named colors let us
// check the real stylesheet without relying on OKLCH conversion in the DOM.
const palettes = [
  { preset: 'dark', page: 'navy', ink: 'ivory', rule: 'silver', focus: 'cyan', range: 'slateblue', selected: 'indigo', cursor: 'orange' },
  { preset: 'light', page: 'ivory', ink: 'black', rule: 'gray', focus: 'maroon', range: 'beige', selected: 'wheat', cursor: 'brown' },
]

it('changes the staff, TAB, selection and entry cursor together on an already engraved score', () => {
  const style = document.createElement('style')
  style.textContent = palettes.map(p => `
    :root[data-theme-preset="${p.preset}"] {
      --bg-0: ${p.page}; --bg-1: ${p.page}; --fg-1: ${p.ink}; --fg-3: ${p.rule};
      --selection-bg: ${p.selected}; --selection-bg-inactive: ${p.range};
      --focus: ${p.focus}; --brass-1: ${p.focus}; --warn-fg: ${p.cursor};
    }
  `).join('\n') + scoreCss
  document.head.append(style)
  const host = document.createElement('main')
  host.className = 'music-studio'
  const paper = document.createElement('div')
  paper.className = 'ms-score-surface'
  host.append(paper)
  document.body.append(host)
  const root = document.documentElement
  const before = root.dataset.contrast
  const originalPreset = root.dataset.themePreset
  try {
    const note = { id: 'open', tick: 0, pitch: 64, velocity: 90, duration: 480 }
    const track = { id: 'lead', notes: [note], channel: 0, program: 27 }
    const fretboard = scoreFretboard(undefined, track)
    const range = { bar: 1, startTick: 0, endTick: 1920 }
    const state = {
      song: { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] },
      track, fretboard, instrument: fretboard.instrument, bars: [range], range, sections: [],
      scale: 1, profile: 'score-tab', picked: new Set([note.id]),
    }
    const drawing = paintScore(paper, scoreLayout(state, 900), state)
    drawing.showEntry({ tick: 480, pitch: 65 }, 1)
    const find = (selector: string) => {
      const element = paper.querySelector(selector)
      if (!element) throw new Error('No rendered element for ' + selector)
      return element
    }
    const selected = find('.is-selected .ms-sheet-range')
    const fret = find('[data-part=tab] .ms-sheet-number')
    const head = find('[data-part=staff] .ms-sheet-hit')
    const rules = find('.ms-sheet-rules')
    const cursor = find('.ms-sheet-cell')
    const line = find('.ms-sheet-markers')
    for (const { preset, page, ink, rule, focus, range, selected: fill, cursor: entry } of palettes) {
      root.dataset.themePreset = preset
      root.dataset.contrast = 'normal'
      expect(getComputedStyle(paper).backgroundColor).toBe(page)
      expect(getComputedStyle(paper).color).toBe(ink)
      expect(getComputedStyle(rules).color).toBe(rule)
      expect(getComputedStyle(head).fill).toBe(fill)
      expect(getComputedStyle(head).stroke).toBe(focus)
      expect(getComputedStyle(fret).stroke).toBe(fill)
      expect(getComputedStyle(fret).color).toBe(ink)
      expect(getComputedStyle(selected).fill).toBe(range)
      expect(getComputedStyle(line).color).toBe(focus)
      expect(getComputedStyle(cursor).stroke).toBe(entry)
      expect(getComputedStyle(selected).stroke).toBe('none')
      root.dataset.contrast = 'high'
      expect(getComputedStyle(selected).stroke).toBe(ink)
      expect(getComputedStyle(paper).backgroundColor).toBe(page)
      root.dataset.contrast = 'normal'
      expect(getComputedStyle(selected).stroke).toBe('none')
    }
    drawing.highlight(null)
    expect(getComputedStyle(selected).fill).toBe('transparent')
    expect(getComputedStyle(head).fill).toBe('wheat')
  } finally {
    if (originalPreset === undefined) delete root.dataset.themePreset
    else root.dataset.themePreset = originalPreset
    if (before === undefined) delete root.dataset.contrast
    else root.dataset.contrast = before
    style.remove()
    host.remove()
  }
})
