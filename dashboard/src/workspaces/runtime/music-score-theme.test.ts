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

// Use named colors for the host tokens so the DOM environment does not
// need to convert Dashboard OKLCH values to RGB. Apply the real score CSS.
it('changes the staff, TAB, selection and entry cursor together on an already engraved score', () => {
  const style = document.createElement('style')
  style.textContent = scoreCss
  document.head.append(style)
  const host = document.createElement('main')
  host.className = 'music-studio'
  const paper = document.createElement('div')
  paper.className = 'ms-score-surface'
  host.append(paper)
  document.body.append(host)
  const root = document.documentElement
  const before = root.dataset.contrast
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
    for (const palette of [
      { page: 'navy', ink: 'ivory', rule: 'silver', focus: 'cyan', range: 'slateblue', selected: 'indigo', cursor: 'orange' },
      { page: 'ivory', ink: 'black', rule: 'gray', focus: 'maroon', range: 'beige', selected: 'wheat', cursor: 'brown' },
    ]) {
      const { page, ink, rule, focus, range, selected: fill, cursor: entry } = palette
      host.style.cssText = `--bg-1:${page};--fg-1:${ink};--fg-3:${rule};--focus:${focus};--selection-bg:${fill};
        --selection-bg-inactive:${range};--warn-fg:${entry};--brass-1:${focus};--bg-0:${page}`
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
      expect(getComputedStyle(selected).stroke).not.toBe(ink)
      root.dataset.contrast = 'high'
      expect(getComputedStyle(selected).stroke).toBe(ink)
      expect(getComputedStyle(paper).backgroundColor).toBe(page)
    }
    drawing.highlight(null)
    expect(getComputedStyle(selected).fill).toBe('transparent')
    expect(getComputedStyle(head).fill).toBe('wheat')
  } finally {
    if (before === undefined) delete root.dataset.contrast
    else root.dataset.contrast = before
    style.remove()
    host.remove()
  }
})
