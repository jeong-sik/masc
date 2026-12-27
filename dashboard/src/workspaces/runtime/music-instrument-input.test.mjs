import { afterEach, expect, it, vi } from 'vitest'
import { instrumentInput } from '../../../../tools/alphatex/studio-web/instrument-input.mjs'
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'
import { midiSourceFromTracks } from '../../../../tools/alphatex/midi-source.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'

let close
afterEach(() => {
  close?.()
  close = undefined
  document.body.replaceChildren()
  vi.useRealTimers()
  vi.unstubAllGlobals()
})

const find = selector => {
  const el = document.querySelector(selector)
  if (!el) throw new Error('Missing ' + selector)
  return el
}
const control = name => find('[data-input="' + name + '"]')
const midi = name => find('[data-midi="' + name + '"]')
const field = name => find('[data-el="' + name + '"]')
const key = pitch => find('[data-key-pitch="' + pitch + '"]')
const choose = (el, value) => {
  el.value = value
  el.dispatchEvent(new Event('change'))
}

function panel() {
  const host = document.createElement('details')
  document.body.append(host)
  const preview = vi.fn(), previewChord = vi.fn(), insertChord = vi.fn()
  const api = instrumentInput(host, { preview, previewChord, insertChord })
  close = api.destroy
  const state = {
    song: { id: 'song', ppq: 480 }, track: { id: 'guitar', channel: 0, program: 27, notes: [] },
    tick: 960, picked: new Set(), step: 240, writable: true, busy: false, view: 'score',
  }
  api.update(state)
  host.open = true
  return { host, state, preview, previewChord, insertChord, update: api.update }
}

function keyboard() {
  const input = Object.assign(new EventTarget(), {
    id: 'keys', name: 'Keys', state: 'connected',
    open: vi.fn(async () => {}), close: vi.fn(async () => {}),
  })
  const access = Object.assign(new EventTarget(), { inputs: new Map([[input.id, input]]) })
  const requestMIDIAccess = vi.fn(async () => access)
  vi.stubGlobal('navigator', { requestMIDIAccess })
  const send = (...data) => input.dispatchEvent(Object.assign(new Event('midimessage'), { data: Uint8Array.from(data) }))
  async function connect() {
    expect(requestMIDIAccess).not.toHaveBeenCalled()
    midi('find').click()
    await vi.waitFor(() => expect(midi('port').parentElement.hidden).toBe(false))
    expect(input.open).not.toHaveBeenCalled()
    choose(midi('port'), input.id)
    await vi.waitFor(() => expect(midi('route').parentElement.hidden).toBe(false))
    expect(requestMIDIAccess).toHaveBeenCalledWith({ sysex: false })
  }
  return { input, access, send, connect, requestMIDIAccess }
}

it('listens without writing, then places a drum pad or a single manually stacked chord at the cursor', () => {
  const { preview, previewChord, insertChord, state, update } = panel()
  key(60).click()
  expect(preview).toHaveBeenCalledWith({ pitch: 60, tick: 960, velocity: 96 })
  expect(insertChord).not.toHaveBeenCalled()
  control('stack').click()
  key(60).click()
  key(62).click()
  key(62).click()
  key(65).click()
  control('audition').click()
  expect(previewChord).toHaveBeenCalledTimes(1)
  expect(insertChord).not.toHaveBeenCalled()
  control('commit').click()
  expect(insertChord).toHaveBeenCalledWith({ tick: 960, duration: 240, notes: [
    { pitch: 60, velocity: 96 }, { pitch: 65, velocity: 96 },
  ] })
  expect(previewChord.mock.calls[0]).toEqual(insertChord.mock.calls[0])
  update({ ...state, track: { id: 'kit', channel: 9, notes: [] }, entry: { tick: 1440, pitch: 42 } })
  key(42).click()
  expect(insertChord).toHaveBeenCalledTimes(1)
  control('step').click()
  key(38).click()
  expect(insertChord).toHaveBeenLastCalledWith({ tick: 1440, duration: 240, notes: [{ pitch: 38, velocity: 96 }] })
})

it('uses the last selected note, follows low pitches and drops a pending chord on a different selection', () => {
  const { state, insertChord, update } = panel()
  const track = { ...state.track, notes: [{ id: 'low', pitch: 40, tick: 240 }, { id: 'high', pitch: 74, tick: 480 }] }
  update({ ...state, track, picked: new Set(['high', 'low']) })
  control('stack').click()
  key(40).focus()
  key(40).dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
  expect(document.activeElement).toBe(key(41))
  key(41).click()
  update({ ...state, track, picked: new Set(['low', 'high']) })
  expect(control('commit').disabled).toBe(true)
  control('step').click()
  key(75).click()
  expect(insertChord).toHaveBeenCalledWith({ tick: 480, duration: 240, notes: [{ pitch: 75, velocity: 96 }] })
  update({ ...state, track, playing: true })
  key(75).click()
  expect(insertChord).toHaveBeenCalledTimes(1)
})

it('cancels held keys on editing context changes, channel resets, unplug and panel close', async () => {
  const { host, state, update, insertChord } = panel()
  const { connect, send, input, access } = keyboard()
  await connect()
  control('step').click()
  send(0x90, 67, 98)
  update({ ...state, tick: 1920 })
  send(0x90, 67, 0)
  send(0x90, 60, 88)
  send(0xb0, 123, 0)
  send(0x80, 60, 0)
  send(0x90, 69, 80)
  input.state = 'disconnected'
  access.dispatchEvent(new Event('statechange'))
  send(0x80, 69, 0)
  expect(input.close).toHaveBeenCalledTimes(1)
  input.state = 'connected'
  access.dispatchEvent(new Event('statechange'))
  send(0x90, 61, 80)
  send(0x80, 61, 0)
  expect(input.open).toHaveBeenCalledTimes(1)
  choose(midi('port'), input.id)
  await vi.waitFor(() => expect(midi('route').parentElement.hidden).toBe(false))
  host.open = false
  host.dispatchEvent(new Event('toggle'))
  expect(input.close).toHaveBeenCalledTimes(2)
  expect(insertChord).not.toHaveBeenCalled()
})

it('groups nearby attacks without a release, discards stale timers and never commits a partial chord', async () => {
  const { state, update, insertChord } = panel()
  const { connect, send } = keyboard()
  await connect()
  vi.useFakeTimers()
  control('step').click()
  midi('interval').value = '80'
  midi('interval').dispatchEvent(new Event('input'))
  send(0x90, 60, 110)
  send(0x90, 60, 0)
  send(0x90, 64, 70)
  vi.advanceTimersByTime(79)
  expect(insertChord).not.toHaveBeenCalled()
  vi.advanceTimersByTime(1)
  expect(insertChord).toHaveBeenCalledWith({ tick: 960, duration: 240, notes: [
    { pitch: 60, velocity: 110 }, { pitch: 64, velocity: 70 },
  ] })
  send(0x90, 65, 100)
  update({ ...state, step: 120 })
  vi.advanceTimersByTime(80)
  choose(midi('route'), 'high')
  send(0x91, 59, 91)
  send(0x90, 50, 90)
  vi.advanceTimersByTime(80)
  expect(insertChord).toHaveBeenCalledTimes(1)
  send(0x90, 65, 100)
  close()
  vi.advanceTimersByTime(80)
  expect(insertChord).toHaveBeenCalledTimes(1)
})

it('requires a fresh string assignment when a controller gains or loses strings', async () => {
  const { state, update, preview, insertChord } = panel()
  const { connect, send } = keyboard()
  const selectStrings = tuning => update({ ...state, fretboard: {
    stringed: true, instrument: { tuning, capo: 0, frets: 24 }, positions: () => new Map(),
  } })
  await connect()
  control('step').click()
  choose(midi('route'), 'high')
  choose(midi('first'), '11')
  send(0x9a, 64, 92)
  expect(preview).toHaveBeenCalledOnce()
  selectStrings([43, 38, 33, 28])
  send(0x8a, 64, 0)
  send(0x90, 45, 95)
  send(0x80, 45, 0)
  expect(midi('route').value).toBe('')
  expect(insertChord).not.toHaveBeenCalled()
  expect(preview).toHaveBeenCalledOnce()
  choose(midi('route'), 'low')
  choose(midi('first'), '13')
  send(0x9c, 28, 93)
  send(0x8c, 28, 0)
  expect(insertChord).toHaveBeenCalledWith({ tick: 960, duration: 240, notes: [{ pitch: 28, velocity: 93, string: 4 }] })
  selectStrings([64, 59, 55, 50, 45, 40])
  expect(midi('route').value).toBe('')
  expect(midi('first').parentElement.hidden).toBe(true)
  send(0x90, 64, 88)
  send(0x80, 64, 0)
  expect(insertChord).toHaveBeenCalledOnce()
})

it('drops a MIDI permission reply that arrives after the editor has closed', async () => {
  const { insertChord } = panel()
  const { requestMIDIAccess, input, access, send } = keyboard()
  const late = Promise.withResolvers()
  requestMIDIAccess.mockReturnValueOnce(late.promise)
  midi('find').click()
  close()
  late.resolve(access)
  await late.promise
  access.dispatchEvent(new Event('statechange'))
  send(0x90, 60, 100)
  send(0x80, 60, 0)
  expect(input.open).not.toHaveBeenCalled()
  expect(insertChord).not.toHaveBeenCalled()
})

it('keeps a late MIDI port opening from taking over the newly selected device', async () => {
  const { preview } = panel()
  const { input, send, access } = keyboard()
  const next = Object.assign(new EventTarget(), {
    id: 'second', name: input.name, state: 'connected', open: vi.fn(async () => {}), close: vi.fn(async () => {}),
  })
  access.inputs.set(next.id, next)
  const opening = Promise.withResolvers()
  input.open.mockReturnValueOnce(opening.promise)
  midi('find').click()
  await vi.waitFor(() => expect(midi('port').parentElement.hidden).toBe(false))
  choose(midi('port'), input.id)
  choose(midi('port'), next.id)
  await vi.waitFor(() => expect(midi('route').parentElement.hidden).toBe(false))
  opening.resolve(input)
  await opening.promise
  send(0x90, 60, 90)
  next.dispatchEvent(Object.assign(new Event('midimessage'), { data: Uint8Array.of(0x90, 68, 81) }))
  expect(preview).toHaveBeenCalledTimes(1)
  expect(preview).toHaveBeenCalledWith({ pitch: 68, tick: 960, velocity: 81 })
  expect(input.close).toHaveBeenCalled()
  expect(next.close).not.toHaveBeenCalled()
})

function microphone() {
  const track = Object.assign(new EventTarget(), { stop: vi.fn() })
  const stream = { getTracks: () => [track], getAudioTracks: () => [track] }
  const getUserMedia = vi.fn(async () => stream)
  vi.stubGlobal('navigator', { mediaDevices: { getUserMedia } })
  const end = vi.fn(async () => {})
  const source = { connect: vi.fn(), disconnect: vi.fn() }
  const cancel = vi.fn()
  vi.stubGlobal('cancelAnimationFrame', cancel)
  vi.stubGlobal('requestAnimationFrame', () => 42)
  vi.stubGlobal('AudioContext', class {
    sampleRate = 48000
    close = end
    resume = async () => {}
    createMediaStreamSource() { return source }
    createAnalyser() {
      return {
        frequencyBinCount: 16384,
        getFloatFrequencyData: bins => bins.fill(-120),
        getFloatTimeDomainData: samples => samples.fill(0),
      }
    }
  })
  return { track, stream, getUserMedia, end, source, cancel }
}

it('can retry a denied microphone request and releases a grant that outlives the editor', async () => {
  panel()
  const { track, getUserMedia, source, stream } = microphone()
  const mic = find('[data-tuner=mic]')
  const late = Promise.withResolvers()
  getUserMedia.mockRejectedValueOnce(new DOMException('Denied', 'NotAllowedError')).mockReturnValueOnce(late.promise)
  expect(getUserMedia).not.toHaveBeenCalled()
  mic.click()
  await vi.waitFor(() => expect(find('[data-tuner=status]').textContent).toContain('Denied'))
  mic.click()
  close()
  late.resolve(stream)
  await vi.waitFor(() => expect(track.stop).toHaveBeenCalledTimes(1))
  expect(source.connect).not.toHaveBeenCalled()
})

it('disconnects the mic, meter and analyser when the song leaves the editor', async () => {
  const { update } = panel()
  const { source, end, cancel, track } = microphone()
  find('[data-tuner=mic]').click()
  await vi.waitFor(() => expect(source.connect).toHaveBeenCalledTimes(1))
  update(null)
  expect(track.stop).toHaveBeenCalledTimes(1)
  expect(source.disconnect).toHaveBeenCalledTimes(1)
  expect(cancel).toHaveBeenCalledWith(42)
  expect(end).toHaveBeenCalledTimes(1)
})

async function editor(notes = [], events, sheet) {
  vi.stubGlobal('Option', function (text, value) {
    const option = document.createElement('option')
    option.text = text
    option.value = value
    return option
  })
  const source = midiSourceFromTracks([events ?? [{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const kind = events ? 'midi' : 'phrase'
  const song = {
    id: 'sketch', kind, title: 'Sketch', revision: 'r1', midi: source,
    ...describePerformance({ kind }, source),
    ...(sheet && { sheet }),
    parts: events ? [] : [{ id: 'lead', name: 'Guitar', channel: 0, program: 27, notes }],
  }
  const main = document.createElement('main')
  document.body.append(main)
  const writes = []
  close = mountStudio(main, {
    signal: new AbortController().signal, project: song.id,
    createPlayer: () => ({ stop() {}, close() {}, play() {}, move() {}, change() {} }),
    recall() {}, remember() {}, recordDiagnostic() {},
    async command(request) {
      if (request.op === 'list') return { projects: [song] }
      if (request.op === 'open') return song
      if (request.op === 'save') {
        writes.push(request)
        return { ...song, parts: request.parts, sheet: request.sheet, revision: 'r2' }
      }
      throw new Error('Unexpected command ' + request.op)
    },
  })
  await vi.waitFor(() => expect(field('inputTools').hidden || control('step').disabled).toBe(false))
  field('inputTools').open = true
  choose(field('snap'), '4')
  return async () => {
    field('save').click()
    await vi.waitFor(() => expect(writes).toHaveLength(1))
    return writes[0]
  }
}

it('rejects a string collision and reopens the saved diagram on its chosen strings alongside the held note', async () => {
  const instrument = { tuning: [64, 59, 55, 50, 45, 40], capo: 0, frets: 24, clef: 'treble8' }
  const held = { id: 'held', tick: 0, pitch: 40, duration: 480, velocity: 70 }
  const save = await editor([held], undefined, {
    staves: [{ id: 'lead', instrument, positions: [{ id: held.id, string: 6 }] }],
    sections: [], endTick: 0, clock: null,
  })
  const diagram = () => {
    control('diagram').open = true
    control('diagram').dispatchEvent(new Event('toggle'))
  }
  const tool = name => find('[data-chord="' + name + '"]')
  const fret = position => find('[data-location="' + position + '"]')
  diagram()
  expect(tool('put').disabled).toBe(true)
  choose(tool('span'), '5')
  fret('4:2').click()
  fret('6:3').click()
  tool('put').click()
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  expect(Number(field('tick').value)).toBe(0)
  fret('6:0').click()
  fret('2:5').click()
  fret('3:0').click()
  tool('play').click()
  expect(field('save').disabled).toBe(true)
  tool('put').click()
  expect(Number(field('tick').value)).toBe(1)
  const { parts, sheet } = await save()
  const notes = parts[0].notes
  expect(notes).toHaveLength(4)
  expect(notes).toContainEqual(expect.objectContaining(held))
  expect(sheet.staves[0].positions.find(p => p.string === 2).id).toBe(notes.find(n => n.pitch === 64).id)
  close()
  document.body.replaceChildren()
  await editor(notes, undefined, sheet)
  diagram()
  tool('read').click()
  for (const location of ['2:5', '3:0', '4:2', '6:0']) expect(fret(location).getAttribute('aria-pressed')).toBe('true')
  expect(fret('1:0').getAttribute('aria-pressed')).toBe('false')
  expect(field('save').disabled).toBe(true)
})

it('commits a MIDI guitar chord as one undoable edit with its strings and advances just once', async () => {
  const save = await editor()
  const { connect, send } = keyboard()
  await connect()
  choose(midi('route'), 'high')
  choose(midi('first'), '2')
  control('step').click()
  send(0x90, 60, 81)
  send(0x91, 64, 89)
  send(0x92, 59, 66)
  send(0x82, 59, 0)
  expect(field('save').disabled).toBe(true)
  send(0x91, 64, 0)
  expect(Number(field('tick').value)).toBe(1)
  field('undo').click()
  expect(field('save').disabled).toBe(true)
  field('redo').click()
  const { parts, sheet } = await save()
  const entered = parts[0].notes
  expect(entered).toHaveLength(2)
  expect(entered).toEqual(expect.arrayContaining([
    expect.objectContaining({ tick: 0, pitch: 64, velocity: 89, duration: 480 }),
    expect.objectContaining({ tick: 0, pitch: 59, velocity: 66, duration: 480 }),
  ]))
  const strings = sheet.staves[0].positions.map(p => [entered.find(n => n.id === p.id).pitch, p.string])
  expect(strings).toEqual(expect.arrayContaining([[64, 1], [59, 2]]))
})

it('refuses a chord colliding with one existing note without advancing or saving its other note', async () => {
  const save = await editor([{ id: 'held', tick: 0, pitch: 64, duration: 480, velocity: 70 }])
  control('stack').click()
  key(60).click()
  key(64).click()
  control('commit').click()
  expect(Number(field('tick').value)).toBe(0)
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  key(64).click()
  control('commit').click()
  const { parts } = await save()
  expect(parts[0].notes.map(n => [n.pitch, n.velocity]).sort()).toEqual([[60, 96], [64, 70]])
})

it('blocks a step whose release crosses a source port and accepts the same pitch at a shorter length', async () => {
  const save = await editor([], [
    { tick: 0, kind: 'channel', bytes: [0xc0, 27] },
    { tick: 240, kind: 'meta', type: 0x21, data: [3] },
    { tick: 960, kind: 'channel', bytes: [0x90, 58, 93] },
    { tick: 1200, kind: 'channel', bytes: [0x80, 58, 0] },
    { tick: 1920, kind: 'meta', type: 0x2f, data: [] },
  ])
  control('step').click()
  key(60).click()
  expect(field('save').disabled).toBe(true)
  expect(Number(field('tick').value)).toBe(0)
  choose(field('snap'), '16')
  key(60).click()
  expect((await save()).edits).toEqual([
    expect.objectContaining({ kind: 'insert', pitch: 60, tick: 0, duration: 120 }),
  ])
})
