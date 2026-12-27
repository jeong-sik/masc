// @vitest-environment jsdom
import { afterEach, expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern, tempoEvent } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as quarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { instrumentTools } from '../../../../tools/alphatex/studio-web/gp-instrument-panel.mjs'
import { setMeasure, setAutomation } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0, anchor: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = (body = ':4 r r r r') => open(String.raw`\track "Lead" \instrument 25 ` + body)
const beat = (archive, pos = at) =>
  archive.current.score.tracks[pos.track].staves[pos.staff].bars[pos.bar].voices[pos.voice].beats[pos.beat]
const heard = bytes => midiSourcePattern(importMidiSource(bytes))
const choose = (field, value) => {
  field.value = String(value)
  field.dispatchEvent(new Event('change'))
}

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
})

function panel(archive = guitar(), position = at) {
  const host = document.createElement('div')
  document.body.append(host)
  const lifetime = new AbortController()
  const player = { play: vi.fn(), stop: vi.fn(), close: vi.fn() }
  const bridge = { signal: lifetime.signal, notationEngine: engine, createPlayer: vi.fn(() => player) }
  const report = vi.fn(), fail = vi.fn()
  let point = { position, visible: true, busy: false, playing: false }
  function update(change = {}) {
    point = { ...point, ...change }
    tools.update(point)
  }
  // The real transport calls stopPreview during both pause and commit.
  const pause = vi.fn(() => {
    tools.stop()
    update({ playing: false })
  })
  const apply = vi.fn((change, move) => {
    tools.stop()
    archive.edit(change)
    update({ position: { ...point.position, ...move, anchor: move.bar } })
    return true
  })
  const tools = instrumentTools(host, { bridge, archive, active: () => !lifetime.signal.aborted, apply, pause, report, fail })
  onTestFinished(() => {
    tools.destroy()
    host.remove()
  })
  update()
  const get = selector => {
    const found = host.querySelector(selector)
    if (!found) throw new Error(selector + ' · ' + host.querySelector('[data-gp-instrument="point"]')?.textContent)
    return found
  }
  const input = id => get('[data-input="' + id + '"]')
  const key = pitch => get('[data-key-pitch="' + pitch + '"]')
  const chord = id => get('[data-chord="' + id + '"]')
  const midi = id => get('[data-midi="' + id + '"]')
  const sample = async () => heard(await player.play.mock.calls.at(-1)[0]())
  return { host, controls: get('[data-gp-instrument="controls"]'), get, input, key, chord, midi, update,
    archive, apply, player, report, fail, sample, tools, lifetime, position: () => point.position }
}

function keyboard() {
  const device = Object.assign(new EventTarget(), {
    id: 'synthetic', state: 'connected', name: 'Synthetic', open: vi.fn(async () => {}), close: vi.fn(async () => {}),
  })
  const access = Object.assign(new EventTarget(), { inputs: new Map([[device.id, device]]) })
  const requestMIDIAccess = vi.fn(async () => access)
  vi.stubGlobal('navigator', { requestMIDIAccess })
  const send = (...data) => device.dispatchEvent(Object.assign(new Event('midimessage'), { data: Uint8Array.from(data) }))
  async function connect({ midi }) {
    expect(requestMIDIAccess).not.toHaveBeenCalled()
    await midi('find').onclick()
    expect(device.open).not.toHaveBeenCalled()
    midi('port').value = device.id
    await midi('port').onchange()
    expect(device.open).toHaveBeenCalledOnce()
  }
  return { device, connect, send }
}

it('opens the keyboard and neck together, plays a swung beat with the GP sound and leaves the source intact', async () => {
  const archive = guitar(':8 0.1 0.2 r r r r r r')
  archive.edit(setTrack(at, { program: 27, volume: 12, balance: 4 }))
  archive.edit(setMeasure(at, { feel: 'Triplet8th' }))
  archive.edit(setAutomation(at, 'Tempo', 0, 75))
  const before = archive.current, original = before.bytes.slice()
  const { controls, input, key, sample, apply, player, update } = panel(archive)
  expect(controls.open).toBe(true)
  expect(input('diagram').open).toBe(true)
  expect(key(64).classList.contains('ms-in-picked')).toBe(true)
  input('velocity').value = '51'
  key(67).click()
  const midi = await sample()
  expect(midi.notes).toMatchObject([{ pitch: 67, velocity: 51, duration: 640, start: 0 }])
  expect(midi.events.map(tempoEvent).find(Boolean).micros).toBe(800000)
  expect(midi.events.filter(e => e.kind === 'channel').map(e => e.bytes))
    .toEqual(expect.arrayContaining([[0xc0, 27], [0xb0, 7, 96], [0xb0, 10, 32]]))
  expect(apply).not.toHaveBeenCalled()
  expect(archive.current).toBe(before)
  expect(archive.current.bytes).toEqual(original)
  const delayed = player.play.mock.calls.at(-1)[0]
  update({ position: { ...at, beat: 1 } })
  expect(player.stop).toHaveBeenCalled()
  await expect(delayed()).rejects.toThrow()
})

it('previews a stack with individual velocities and advances in one undo without changing written dynamics', async () => {
  const { input, key, sample, archive, position, apply } = panel()
  const before = beat(archive)
  input('stack').click()
  input('velocity').value = '32'
  key(60).click()
  input('velocity').value = '106'
  key(64).click()
  input('audition').click()
  expect((await sample()).notes.map(n => [n.pitch, n.velocity, n.start, n.duration]))
    .toEqual([[60, 32, 0, quarter], [64, 106, 0, quarter]])
  expect(archive.canUndo).toBe(false)
  input('commit').click()
  expect(apply).toHaveBeenCalledOnce()
  expect(position().beat).toBe(1)
  expect(input('commit').disabled).toBe(true)
  const saved = open(archive.current.bytes)
  expect(beat(saved).notes.map(n => n.realValue)).toEqual([60, 64])
  expect(beat(saved).dynamics).toBe(before.dynamics)
  archive.undo()
  expect(archive.canUndo).toBe(false)
  expect(beat(archive).isRest).toBe(true)
  archive.redo()
  expect(beat(archive).notes).toHaveLength(2)
})

it('retains the exact diagram strings when adding to a populated GP beat', async () => {
  const { get, chord, sample, archive, apply } = panel(guitar(':4 0.6 r r r'))
  expect(get('[data-location="6:0"]').getAttribute('aria-pressed')).toBe('true')
  get('[data-location="4:2"]').click()
  get('[data-location="3:0"]').click()
  chord('play').click()
  expect((await sample()).notes.map(n => n.pitch).sort((a, b) => a - b)).toEqual([40, 52, 55])
  chord('put').click()
  expect(apply).toHaveBeenCalledOnce()
  const saved = open(archive.current.bytes)
  expect(beat(saved).notes.map(n => [7 - n.string, n.fret]).sort(([a], [b]) => a - b))
    .toEqual([[3, 0], [4, 2], [6, 0]])
  expect(beat(saved).chord).toBeNull()
})

it('never commits part of an impossible stack and clears it when switching beats', () => {
  const { input, key, apply, archive, update } = panel()
  const before = archive.current
  input('stack').click()
  for (let pitch = 60; pitch <= 66; pitch++) key(pitch).click()
  input('commit').click()
  expect(apply).not.toHaveBeenCalled()
  expect(archive.current).toBe(before)
  expect(archive.canUndo).toBe(false)
  expect(input('commit').disabled).toBe(false)
  expect(input('result').textContent).toContain('줄')
  update({ position: { ...at, beat: 1 } })
  expect(input('commit').disabled).toBe(true)
})

it('keeps step mode on piano, samples the input before moving, then reports the end of the score', async () => {
  const archive = open(String.raw`\track "Keys" \staff{score} \tuning piano \instrument acousticgrandpiano :2 r r`)
  const { input, key, sample, position, report } = panel(archive)
  expect(input('diagram').hidden).toBe(true)
  input('step').click()
  key(60).click()
  expect((await sample()).notes).toMatchObject([{ pitch: 60, duration: 2 * quarter }])
  expect(position().beat).toBe(1)
  expect(input('step').getAttribute('aria-pressed')).toBe('true')
  key(67).click()
  expect(position().beat).toBe(1)
  expect(report.mock.calls.some(([text]) => text.includes('마지막 박'))).toBe(true)
  const saved = open(archive.current.bytes)
  expect(beat(saved).notes[0].realValue).toBe(60)
  expect(beat(saved, position()).notes[0].realValue).toBe(67)
})

it('lists mapped drum sounds and uses channel ten for pad previews and GP hits', async () => {
  const archive = open(String.raw`\track "Kit" \instrument percussion :4 36 38 r r`)
  const pos = { ...at, beat: 2 }
  const { input, key, sample, controls } = panel(archive, pos)
  expect(input('diagram').hidden).toBe(true)
  const mapped = new Set(archive.current.score.tracks[0].percussionArticulations.map(a => a.outputMidiNumber))
  for (const pad of controls.querySelectorAll('[data-key-pitch]')) expect(mapped.has(Number(pad.dataset.keyPitch))).toBe(true)
  input('velocity').value = '88'
  key(38).click()
  expect((await sample()).notes).toMatchObject([{ channel: 9, pitch: 38, velocity: 88 }])
  input('step').click()
  const pad = key(38)
  pad.focus()
  pad.click()
  expect(document.activeElement).toBe(pad)
  const saved = open(archive.current.bytes)
  expect(heard(saved.performance().bytes).notes.some(n =>
    n.channel === 9 && n.start === 2 * quarter && n.pitch === 38)).toBe(true)
})

it('rejects a whole external drum chord containing a key outside the GP kit', async () => {
  const device = keyboard()
  const view = panel(open(String.raw`\track "Kit" \instrument percussion :4 r 36 38 42`))
  await device.connect(view)
  view.input('step').click()
  device.send(0x99, 36, 90)
  device.send(0x99, 127, 90)
  device.send(0x89, 127, 0)
  device.send(0x89, 36, 0)
  expect(view.player.play).toHaveBeenCalledOnce()
  expect(view.apply).not.toHaveBeenCalled()
  expect(view.input('result').textContent).toContain('127')
  expect(view.archive.canUndo).toBe(false)
})

it('maps MIDI guitar channels to the top two strings only after all releases', async () => {
  const device = keyboard(), view = panel()
  await device.connect(view)
  view.input('step').click()
  choose(view.midi('route'), 'high')
  device.send(0x90, 64, 45)
  expect((await view.sample()).notes).toMatchObject([{ pitch: 64, velocity: 45 }])
  device.send(0x91, 59, 72)
  device.send(0x80, 64, 0)
  expect(view.apply).not.toHaveBeenCalled()
  device.send(0x81, 59, 0)
  expect(view.apply).toHaveBeenCalledOnce()
  const saved = open(view.archive.current.bytes)
  expect(beat(saved).notes.map(n => [7 - n.string, n.fret])).toEqual([[1, 0], [2, 0]])
  expect(view.position().beat).toBe(1)
  view.update({ visible: false })
  expect(device.device.close).toHaveBeenCalledOnce()
  device.send(0x90, 67, 99)
  device.send(0x80, 67, 0)
  expect(view.apply).toHaveBeenCalledOnce()
})

it('keeps a channel filter across GP tracks and stops receiving when the next staff has no strings', async () => {
  const device = keyboard()
  const view = panel(guitar(String.raw`:4 r r r r \track "Keys" \staff{score} \tuning piano \instrument acousticgrandpiano :4 r r r r`))
  await device.connect(view)
  const channel = view.midi('route')
  const piano = { ...at, track: 1 }
  const press = (ch, pitch) => {
    device.send(0x90 | ch, pitch, 75)
    device.send(0x80 | ch, pitch, 0)
  }
  choose(channel, '3')
  view.update({ position: piano })
  expect(channel.value).toBe('3')
  view.input('step').click()
  press(0, 62)
  expect(view.player.play).not.toHaveBeenCalled()
  press(2, 64)
  expect(beat(view.archive, piano).notes.map(n => n.realValue)).toEqual([64])
  view.update({ position: at })
  expect(channel.value).toBe('3')
  choose(channel, 'high')
  view.update({ position: { ...piano, beat: 1 } })
  expect(channel.value).toBe('')
  expect(view.midi('status').textContent).toContain('다시 고르세요')
  view.input('step').click()
  press(0, 67)
  press(2, 69)
  expect(view.apply).toHaveBeenCalledOnce()
  expect(view.player.play).toHaveBeenCalledOnce()
  choose(channel, '0')
  press(0, 67)
  expect(beat(view.archive, { ...piano, beat: 1 }).notes.map(n => n.realValue)).toEqual([67])
  expect(device.device.open).toHaveBeenCalledOnce()
})

it('cancels pending MIDI attacks on cursor, revision, track, transport, busy and visibility changes', async () => {
  const device = keyboard()
  const view = panel(guitar(String.raw`:4 r r r r \track "Second" \instrument 25 :4 r r r r`))
  await device.connect(view)
  vi.useFakeTimers()
  const interval = view.midi('interval')
  interval.value = '80'
  interval.dispatchEvent(new Event('input'))
  const start = () => {
    view.input('step').click()
    const count = view.player.play.mock.calls.length
    device.send(0x90, 64, 88)
    expect(view.player.play).toHaveBeenCalledTimes(count + 1)
    vi.advanceTimersByTime(79)
  }
  start()
  view.update({ position: { ...at } })
  vi.advanceTimersByTime(1)
  expect(view.apply).toHaveBeenCalledOnce()
  view.archive.undo()
  view.update({ position: at })
  view.apply.mockClear()
  for (const change of [
    () => view.update({ position: { ...at, beat: 1 } }),
    () => { view.archive.edit(setMeasure(at, { key: 2 })); view.update() },
    () => view.update({ position: { ...at, track: 1 } }),
    () => view.update({ playing: true }),
    () => view.update({ busy: true }),
    () => view.tools.stop(),
    () => view.update({ visible: false }),
  ]) {
    start()
    change()
    vi.advanceTimersByTime(1)
    expect(view.apply).not.toHaveBeenCalled()
    view.update({ busy: false, playing: false })
  }
  expect(device.device.close).toHaveBeenCalledOnce()
  view.update({ visible: true })
  expect(view.input('listen').getAttribute('aria-pressed')).toBe('true')
  expect(beat(view.archive).isRest).toBe(true)
})

it('releases a late microphone grant after hiding the tool and closes the player when the editor exits', async () => {
  const grant = Promise.withResolvers()
  const getUserMedia = vi.fn(() => grant.promise)
  vi.stubGlobal('navigator', { mediaDevices: { getUserMedia } })
  vi.stubGlobal('AudioContext', class {})
  const { get, key, update, player, lifetime, host } = panel()
  key(64).click()
  expect(getUserMedia).not.toHaveBeenCalled()
  const request = get('[data-tuner="mic"]').onclick()
  expect(getUserMedia).toHaveBeenCalledOnce()
  update({ visible: false })
  const track = { stop: vi.fn() }
  grant.resolve({ getTracks: () => [track] })
  await request
  expect(track.stop).toHaveBeenCalledOnce()
  lifetime.abort()
  expect(player.close).toHaveBeenCalledOnce()
  expect(host.children).toHaveLength(0)
})
