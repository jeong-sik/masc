import { afterEach, expect, it, vi } from 'vitest'
import { instrumentInput } from '../../../../tools/alphatex/studio-web/instrument-input.mjs'
import { tunings } from '../../../../tools/alphatex/studio-sheet.mjs'

let editor
afterEach(() => {
  editor?.destroy()
  editor = undefined
  document.body.replaceChildren()
})

const find = selector => {
  const el = document.querySelector(selector)
  if (!el) throw new Error('Missing ' + selector)
  return el
}
const control = name => find('[data-chord="' + name + '"]')
const input = name => find('[data-input="' + name + '"]')
const fret = (string, position) => find('[data-location="' + string + ':' + position + '"]')
const pressed = button => button.getAttribute('aria-pressed') === 'true'
const select = (name, value) => {
  const el = control(name)
  el.value = value
  el.dispatchEvent(new Event('change'))
}
const submit = symbol => {
  control('symbol').value = symbol
  control('symbol').dispatchEvent(new Event('input'))
  control('form').dispatchEvent(new Event('submit', { cancelable: true }))
}

function open(update = {}) {
  const host = document.createElement('details')
  document.body.append(host)
  const preview = vi.fn(), previewChord = vi.fn(), insertChord = vi.fn()
  editor = instrumentInput(host, { preview, previewChord, insertChord })
  const state = {
    song: { id: 'song', ppq: 480 }, track: { id: 'lead', channel: 0, program: 27, notes: [] },
    tick: 960, entry: { tick: 1440, pitch: 60 }, picked: new Set(), step: 240,
    writable: true, busy: false, playing: false, view: 'score', ...update,
  }
  editor.update(state)
  host.open = true
  input('diagram').open = true
  input('diagram').dispatchEvent(new Event('toggle'))
  return { host, state, preview, previewChord, insertChord }
}

it('keeps 6/9 intact when choosing the bass and adjusting the ninth', () => {
  const { previewChord, insertChord } = open()
  submit('C6/9')
  expect(control('quality').value).toBe('6/9')
  select('bass', 'E')
  expect(control('symbol').value).toBe('C6/9/E')
  const ninth = control('degrees').querySelector('[data-chord-degree="9"]')
  ninth.value = 'b'
  ninth.dispatchEvent(new Event('change'))
  expect(control('symbol').value).toBe('C6/9(b9)/E')
  select('root', 'D')
  expect(control('symbol').value).toBe('D6/9(b9)')
  select('root', 'C')
  select('bass', 'E')
  ninth.value = 'base'
  ninth.dispatchEvent(new Event('change'))
  control('play').click()
  const [{ notes }] = previewChord.mock.calls.at(-1)
  expect(Math.min(...notes.map(n => n.pitch)) % 12).toBe(4)
  expect(new Set(notes.map(n => n.pitch % 12))).toEqual(new Set([0, 4, 7, 9, 2]))
  expect(insertChord).not.toHaveBeenCalled()
})

it('auditions the chosen inversion, then submits the exact string layout at the entry cursor', () => {
  const { previewChord, insertChord } = open()
  input('velocity').value = '82'
  submit('Cmaj7/E')
  const choices = control('choices').children
  expect(choices.length).toBeGreaterThan(1)
  choices[1].click()
  expect(pressed(choices[1])).toBe(true)
  expect(pressed(choices[0])).toBe(false)
  control('play').click()
  expect(insertChord).not.toHaveBeenCalled()
  expect(previewChord).toHaveBeenCalledTimes(1)
  const [order] = previewChord.mock.calls[0]
  expect(order).toMatchObject({ tick: 1440, duration: 240 })
  expect(Math.min(...order.notes.map(n => n.pitch)) % 12).toBe(4)
  expect(new Set(order.notes.map(n => n.pitch % 12))).toEqual(new Set([0, 4, 7, 11]))
  for (const { string, pitch, velocity } of order.notes) {
    expect(velocity).toBe(82)
    expect(pressed(fret(string, pitch - tunings.Guitar[string - 1]))).toBe(true)
  }
  control('put').click()
  expect(insertChord).toHaveBeenCalledExactlyOnceWith(order)
})

it('auditions all voices but adds only new notes on a populated beat, then inserts the whole shape at an empty beat', () => {
  const bass = { id: 'root', pitch: 40, velocity: 73, duration: 480, tick: 1440 }
  const { state, previewChord, insertChord } = open({ track: { id: 'lead', channel: 0, program: 27, notes: [bass] } })
  expect(pressed(fret(6, 0))).toBe(true)
  expect(control('put').disabled).toBe(true)
  fret(4, 2).click()
  fret(3, 0).click()
  control('play').click()
  control('put').click()
  expect(previewChord.mock.calls[0][0].notes.map(n => n.pitch)).toEqual([55, 52, 40])
  expect(insertChord.mock.calls[0][0].notes.map(n => n.pitch)).toEqual([55, 52])
  editor.update({ ...state, entry: { tick: 1920, pitch: 60 } })
  control('put').click()
  expect(insertChord).toHaveBeenLastCalledWith({ ...previewChord.mock.calls[0][0], tick: 1920 })
})

it('recomputes an edited voicing, keeps the chosen frets across views and lets each string sound once', () => {
  const { preview, insertChord } = open()
  control('empty').click()
  select('first', '1')
  fret(6, 3).click()
  fret(5, 2).click()
  fret(4, 0).click()
  control('adopt').click()
  expect(control('root').value).toBe('G')
  expect(control('quality').value).toBe('')
  fret(5, 1).click()
  expect(pressed(fret(5, 2))).toBe(false)
  expect(preview).toHaveBeenLastCalledWith({ pitch: 46, tick: 1440, velocity: 96 })
  control('adopt').click()
  expect(control('quality').value).toBe('m')
  control('scale').click()
  select('root', 'C')
  select('family', 'major')
  fret(3, 1).click()
  expect(fret(3, 1).classList.contains('is-outside')).toBe(true)
  expect(pressed(fret(3, 1))).toBe(true)
  control('chord').click()
  expect(control('root').value).toBe('G')
  expect(insertChord).not.toHaveBeenCalled()
  control('put').click()
  expect(insertChord).toHaveBeenCalledExactlyOnceWith({ tick: 1440, duration: 240, notes: [
    { pitch: 50, string: 4, velocity: 96 },
    { pitch: 46, string: 5, velocity: 96 },
    { pitch: 43, string: 6, velocity: 96 },
  ] })
  control('scale').click()
  expect(pressed(fret(3, 1))).toBe(true)
})

it('loads selected score pins relative to the capo and follows the next section in scale view', () => {
  const instrument = { tuning: tunings.Guitar, capo: 2, frets: 24, clef: 'treble8' }
  const note = { id: 'one', pitch: 59, tick: 240, duration: 480, velocity: 90 }
  const sheet = {
    sections: [
      { startTick: 0, endTick: 960, chord: 'G7', tonic: 'D', scale: 'dorian' },
      { startTick: 960, endTick: 1920, chord: 'B7', tonic: 'E', scale: 'minor' },
    ],
    staves: [{ id: 'lead', instrument, positions: [{ id: note.id, string: 3 }] }],
  }
  const { state, preview, insertChord } = open({
    track: { id: 'lead', program: 27, channel: 0, notes: [note] },
    song: { id: 'song', ppq: 480, sheet }, picked: new Set([note.id]),
  })
  control('scale').click()
  expect(control('root').value).toBe('D')
  expect(control('family').value).toBe('dorian')
  control('read').click()
  expect(control('board').querySelectorAll('[aria-pressed=true]')).toHaveLength(1)
  expect(pressed(fret(3, 2))).toBe(true)
  control('sideways').click()
  const button = fret(3, 2)
  expect(pressed(button)).toBe(true)
  button.focus()
  button.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
  expect(document.activeElement).toBe(fret(3, 3))
  editor.update({ ...state, picked: new Set() })
  expect(pressed(control('scale'))).toBe(true)
  expect(control('family').value).toBe('minor')
  expect(control('root').value).toBe('E')
  expect(control('board').querySelectorAll('[aria-pressed=true]').length).toBeGreaterThan(1)
  expect(insertChord).not.toHaveBeenCalled()
  expect(preview).not.toHaveBeenCalled()
})

it('suspends the prior chord during invalid edits and rejects unisons, invalid velocity and read-only writes', () => {
  const { state, previewChord, insertChord } = open()
  submit('F???')
  expect(control('put').disabled).toBe(true)
  expect(control('play').disabled).toBe(true)
  submit('F')
  expect(control('put').disabled).toBe(false)
  control('empty').click()
  select('first', '1')
  select('span', '5')
  fret(6, 5).click()
  fret(5, 0).click()
  expect(control('put').disabled).toBe(true)
  fret(6, 5).click()
  expect(control('put').disabled).toBe(false)
  input('velocity').value = '0'
  control('put').click()
  control('play').click()
  expect(previewChord).not.toHaveBeenCalled()
  input('velocity').value = '96'
  for (const condition of [{ playing: true }, { writable: false }, { view: 'source' }]) {
    editor.update({ ...state, ...condition })
    expect(control('put').disabled).toBe(true)
    control('put').click()
  }
  editor.update({ ...state, track: { id: 'kit', channel: 9, notes: [] } })
  expect(input('diagram').open).toBe(false)
  expect(input('diagram').hidden).toBe(true)
  expect(insertChord).not.toHaveBeenCalled()
})
