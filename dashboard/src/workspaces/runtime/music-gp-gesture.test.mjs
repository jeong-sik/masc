// @vitest-environment jsdom
import { expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { beatPositions } from '../../../../tools/alphatex/studio-web/gp-playhead.mjs'
import { findSymbol, scoreGesture, stringCursor } from '../../../../tools/alphatex/studio-web/gp-gesture.mjs'
import { adjacentBeat, beatSpan, fromPlayedBeats, performedBeat, withBeatAnchor } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { playedSelection } from '../../../../tools/alphatex/studio-web/gp-selection.mjs'

const at = { track: 0, staff: 0, bar: 0, anchor: 0, voice: 0, beat: 0, note: 0 }
const open = () => openGpArchive(':4 0.1 r 0.1 r | :8 0.2 r r r r r r r', { engine, zip })

it('addresses a vacant string or a note without treating the standard staff as a second TAB', () => {
  const bar = open().current.score.tracks[0].staves[0].bars[0]
  const masterBarBounds = { bars: [] }
  function stave(y) {
    const visualBounds = { x: 5, y, w: 80, h: 50 }
    const line = { bar, masterBarBounds, visualBounds }
    line.beats = bar.voices[0].beats.map((beat, i) => ({
      beat, barBounds: line, onNotesX: 10 + i * 20, realBounds: { x: 5 + i * 20, y, w: 20, h: 50 },
    }))
    masterBarBounds.bars.push(line)
    return line.beats
  }
  const standard = stave(0), tab = stave(80)
  const hit = (x, y) => findSymbol([...standard, ...tab], new Map(), x, y, 'score-tab', 0)
  expect(hit(10, 20)).not.toHaveProperty('inputString')
  expect(hit(10, 80)).toMatchObject({ note: 0, beat: 0, inputString: 1 })
  expect(hit(10, 90)).toMatchObject({ note: -1, beat: 0, inputString: 2 })
  expect(hit(30, 130)).toMatchObject({ note: 0, beat: 1, inputString: 6 })
  expect(stringCursor(standard[0], 'score-tab', 1)).toBeUndefined()
  const box = stringCursor(tab[0], 'score-tab', 3)
  expect([box.x + box.w / 2, box.y + box.h / 2]).toEqual([10, 100])
})

it('makes a string move only on release over the same beat and cancels lost capture', () => {
  const host = document.createElement('div')
  host.setPointerCapture = vi.fn()
  const select = vi.fn(), moveString = vi.fn(), hover = vi.fn()
  const gesture = scoreGesture(host, {
    hit: e => e.to, mode: () => 'string', position: () => at, select, moveString, hover,
  })
  const down = { pointerId: 1, isPrimary: true, button: 0, preventDefault() {}, to: { ...at, inputString: 1 } }
  const next = { ...down, to: { ...at, note: -1, inputString: 2 } }
  host.onpointerdown(down)
  host.onpointermove(next)
  expect(hover).toHaveBeenCalledWith(next.to)
  host.onlostpointercapture(down)
  host.onpointerup(next)
  host.onpointerdown(down)
  host.onpointerup({ ...next, to: { ...next.to, beat: 1 } })
  expect(moveString).not.toHaveBeenCalled()
  host.onpointerdown(down)
  host.onpointerup(next)
  expect(moveString).toHaveBeenCalledExactlyOnceWith(at, 2)
  gesture.destroy()
  expect(host.onpointerdown).toBeNull()
})

it('selects all written bars of the clicked track on a third click without moving a string', () => {
  const host = document.createElement('div'), select = vi.fn()
  const gesture = scoreGesture(host, { hit: () => ({ ...at, track: 3, staff: 1, bar: 4 }),
    position: () => at, select, mode: () => 'beats', lastBar: () => 90, hover() {} })
  host.dispatchEvent(new MouseEvent('click', { detail: 3 }))
  expect(select).toHaveBeenCalledExactlyOnceWith({
    track: 3, staff: 1, bar: 90, anchor: 0, voice: 0, beat: 0, note: 0, unit: 'bars',
  })
  gesture.destroy()
})

it('maps repeated visits and backwards seeks to the same printed beat with and without movement', () => {
  const a = openGpArchive('\\ro :4 0.1 0.1 r r | \\rc 2 :1 0.1', { engine, zip })
  const { bars, lookup } = a.performance()
  const [bar, next, again] = bars
  expect(bars.map(item => item.index)).toEqual([0, 1, 0, 1])
  const box = { x: 0, y: 22, w: 360, h: 72 }
  const bounds = a.current.score.tracks[0].staves[0].bars.flatMap(({ voices }) =>
    voices[0].beats.map((beat, i) => ({ beat, onNotesX: 20 + i * 80 })))
  const locate = beatPositions(bounds)
  const place = (visit, tick, mode = 'smooth') => locate(mode, box, visit.index, 0, visit.tick + tick, lookup)
  for (const visit of [bar, again, bar]) {
    expect(place(visit, 0)).toEqual({ x: 19, y: 22, h: 72, w: 2 })
    expect(place(visit, 480).x).toBeCloseTo(59)
    expect(place(visit, 480, 'beat').x).toBe(19)
    expect(place(visit, 960).x).toBe(99)
    expect(place(visit, 960, 'none')).toBeUndefined()
    expect(place(visit, 960, 'bar')).toBeUndefined()
  }
  expect(place(next, 1920).x).toBeCloseTo(189)
})

it('uses the whole performed beat on each visit even when a different track subdivides it', () => {
  const archive = openGpArchive(String.raw`\track "Lead" \instrument 25 :8 0.1 0.2 r r r r r r | :1 r
    \track "Pulse" \instrument 25 :16 r 0.1 r r :4 r r r | :1 r`, { engine, zip })
  archive.edit(setMeasure(at, { feel: 'Triplet8th', start: true }))
  archive.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  const played = archive.performance({ part: 0 })
  expect(played.bars.map(row => row.index)).toEqual([0, 1, 0, 1])
  for (const [visit, tick] of [[0, 0], [2, 7680]]) {
    expect(performedBeat(played, at, visit)).toEqual({ startTick: tick, endTick: tick + 640 })
    expect(performedBeat(played, { ...at, beat: 1 }, visit)).toEqual({ startTick: tick + 640, endTick: tick + 960 })
  }
  expect(() => performedBeat(played, at, 1)).toThrow()
  expect(() => performedBeat(played, { ...at, beat: 9 }, 0)).toThrow()
})

it('orders reverse drags and loops only the inclusive beat range across unlike rhythms', () => {
  const a = open()
  const { score } = a.current
  const { bars } = a.performance()
  const pos = { ...at, anchor: 1, anchorBeat: 2, beat: 2 }
  const { start, end } = beatSpan(pos)
  expect([start.bar, start.beat, end.bar, end.beat]).toEqual([0, 2, 1, 2])
  const span = playedSelection({ first: 0, last: 1 }, bars)
  expect(fromPlayedBeats(score, pos, bars, span)).toEqual({ startTick: 1920, endTick: 5280 })
  expect(adjacentBeat(score, { ...pos, beat: 3 }, 1)).toMatchObject({ bar: 1, beat: 0, anchorBeat: 2 })
  expect(adjacentBeat(score, at, -1)).toBeUndefined()
  expect(withBeatAnchor(score, at, pos, { bar: 0 }, 'beats')).toMatchObject({ anchor: 0, anchorBeat: 0 })
  expect(withBeatAnchor(score, at, pos, {}, 'bars')).not.toHaveProperty('anchorBeat')
})
