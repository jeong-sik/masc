import { expect, it, onTestFinished, vi } from 'vitest'
import { scoreFretboard } from '../../../../tools/alphatex/studio-web/score-fingering.mjs'
import { scoreLayout, xAt } from '../../../../tools/alphatex/studio-web/score-layout.mjs'
import { scoreSurface } from '../../../../tools/alphatex/studio-web/score-surface.mjs'

const meter = { tick: 0, numerator: 4, denominator: 4 }
const bars = [
  { bar: 1, startTick: 0, endTick: 1920 },
  { bar: 2, startTick: 1920, endTick: 3840 },
]
const sections = [
  { ...bars[0], tonic: 'Eb', scale: 'major', chord: null },
  { ...bars[1], tonic: 'A', scale: 'minor', chord: null },
]
const note = (id, pitch, tick = 0, duration = 240) => ({ id, pitch, tick, duration, velocity: 90 })

function edit(profile, notes, overrides = {}) {
  const { channel = 0, ...options } = overrides
  const track = { id: 'part', notes, channel, program: 24 }
  const fretboard = scoreFretboard(undefined, track)
  const state = {
    song: { id: 'piece', ppq: 480, meters: [meter] }, track, fretboard, instrument: fretboard.instrument,
    bars, sections, profile, tick: 0, step: 240, scale: 1, picked: new Set(), writable: true, ...options,
  }
  const actions = {
    move: vi.fn(), select: vi.fn(), selectRange: vi.fn(), seek: vi.fn(), place: vi.fn(),
    pickAt: vi.fn(), clearSelection: vi.fn(),
    insert: vi.fn(), preview: vi.fn(), message: vi.fn(), command: vi.fn(),
  }
  const host = document.createElement('div')
  Object.defineProperties(host, {
    clientWidth: { value: 900 }, clientHeight: { value: 500 }, setPointerCapture: { value() {} },
  })
  document.body.append(host)
  const surface = scoreSurface(host, actions)
  onTestFinished(() => {
    surface.destroy()
    host.remove()
  })
  surface.draw(state)
  const press = key => host.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  const pointer = (target, type, x, y, extra = {}) => {
    target.dispatchEvent(new PointerEvent(type, { bubbles: true, button: 0, pointerId: 1, clientX: x, clientY: y, ...extra }))
  }
  return { host, actions, press, pointer, row: scoreLayout(state, 900).rows[0] }
}

it('places the numbered chord members separately with an accidental and dots above and below their own octaves', () => {
  const notes = [note('sharp', 64), note('high', 75), note('low', 51), note('tie', 63, 1440, 960)]
  const { host } = edit('numbered', notes)
  const head = id => host.querySelector('[data-note-id="' + id + '"]')
  const y = target => Number(target.querySelector('.ms-sheet-degree').getAttribute('y'))
  expect(head('sharp').querySelector('.ms-sheet-alter').textContent).toBe('♯')
  expect(head('sharp').querySelector('.ms-sheet-degree').textContent).toBe('1')
  expect(y(head('high'))).toBeLessThan(y(head('sharp')))
  expect(y(head('low'))).toBeGreaterThan(y(head('sharp')))
  expect(Number(head('high').querySelector('circle').getAttribute('cy'))).toBeLessThan(y(head('high')))
  expect(Number(head('low').querySelector('circle').getAttribute('cy'))).toBeGreaterThan(y(head('low')))
  const tied = host.querySelectorAll('[data-note-id=tie]')
  expect(tied[0].querySelector('path')).not.toBeNull()
  expect(tied[1].querySelector('path')).not.toBeNull()
  expect(host.querySelector('.ms-sheet-dynamic')).not.toBeNull()
  expect([...host.querySelectorAll('.ms-sheet-degree')].some(n => n.textContent === '0')).toBe(true)
})

it('uses the selected key, octave and alterations for keyboard entry and blocks invalid degrees', () => {
  const { press, actions } = edit('numbered', [], { entry: { tick: 0, pitch: 63 } })
  press('2')
  expect(actions.preview).toHaveBeenLastCalledWith({ tick: 0, pitch: 65 })
  press(']')
  press('-')
  press('Enter')
  expect(actions.insert).toHaveBeenCalledWith(expect.objectContaining({ tick: 0, pitch: 76 }))
  press('0')
  expect(actions.command).toHaveBeenCalledWith('rest')
  press('9')
  press('Enter')
  expect(actions.insert).toHaveBeenCalledOnce()
  expect(actions.message).toHaveBeenCalledOnce()
})

it('marks a sixteenth twice below the digit and a whole rest on all four quarter beats', () => {
  const { host, row } = edit('numbered', [note('short', 63, 0, 120)])
  const [one, two] = row.bars
  const lines = [...host.querySelectorAll('line')].filter(el => el.getAttribute('y1') === el.getAttribute('y2'))
  const across = x => lines.filter(el => Number(el.getAttribute('x1')) < x && Number(el.getAttribute('x2')) > x)
  const under = across(xAt(one, 0))
  expect(under).toHaveLength(2)
  expect(under.every(el => Number(el.getAttribute('y1')) > row.bottomLine)).toBe(true)
  for (const tick of [2400, 2880, 3360]) expect(across(xAt(two, tick))).toHaveLength(1)
})

it('a slash addresses its chord, horizontal drag moves all attacks and vertical movement keeps their pitches', () => {
  const notes = [note('a', 64, 0, 480), note('b', 67, 0, 480)]
  const { actions, row, host, pointer, press } = edit('slash', notes)
  const hit = host.querySelector('[data-part=slash] .ms-sheet-hit')
  const x = xAt(row.bars[0], 0), y = row.bottomLine
  pointer(hit, 'pointerdown', x, y)
  pointer(host, 'pointerup', x, y)
  expect(actions.pickAt).toHaveBeenCalledWith({ ids: ['a', 'b'], startTick: 0, tick: 0 })
  expect(actions.select).not.toHaveBeenCalled()
  expect(actions.selectRange).not.toHaveBeenCalled()
  expect(actions.seek).not.toHaveBeenCalled()
  pointer(hit, 'pointerdown', x, y)
  const next = xAt(row.bars[0], 240)
  pointer(host, 'pointermove', next, y - 25)
  pointer(host, 'pointerup', next, y - 25)
  expect(actions.move).toHaveBeenCalledWith(['a', 'b'], { tick: 240, pitch: 0 })
  press('ArrowUp')
  expect(actions.move).toHaveBeenCalledOnce()
  expect(actions.place).not.toHaveBeenCalled()
})

it('clicking above or below the slash line reuses the musician’s pitch, including double-click entry', () => {
  const { actions, pointer, host, row } = edit('slash', [], { entry: { tick: 0, pitch: 43 } })
  const x = xAt(row.bars[0], 480)
  for (const y of [row.bottomLine - 20, row.bottomLine + 20]) {
    pointer(host, 'pointerdown', x, y)
    pointer(host, 'pointerup', x, y)
    expect(actions.place).toHaveBeenLastCalledWith({ tick: 480, pitch: 43 })
    host.dispatchEvent(new MouseEvent('dblclick', { bubbles: true }))
    expect(actions.insert).toHaveBeenLastCalledWith({ tick: 480, pitch: 43 })
  }
})

it.each(['numbered', 'slash'])('a drum track stays on the percussion staff when switching from %s', profile => {
  const { host } = edit(profile, [note('kick', 36)], { channel: 9 })
  expect(host.querySelector('[data-part=staff][data-note-id=kick]')).not.toBeNull()
})
