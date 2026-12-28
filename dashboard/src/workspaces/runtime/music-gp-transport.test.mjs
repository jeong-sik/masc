// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { fromPlayedBeats } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { shell } from '../../../../tools/alphatex/studio-web/gp-editor-ui.mjs'
import { setAutomation, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { performanceSelection } from '../../../../tools/alphatex/studio-web/gp-performance-edit.mjs'
import { scorePlayback } from '../../../../tools/alphatex/studio-web/gp-playback.mjs'

const at = { track: 0, staff: 0, bar: 0, anchor: 0, voice: 0, beat: 0, note: 0 }
const tempo = (bar, bpm, where = 0) => setAutomation({ ...at, bar }, 'Tempo', where, bpm, false, '2')
const twoBars = ':4 0.1 r r r | :4 0.1 r r r'

// Exercise the same shell, score archive, repeat expansion and player
// callbacks as the editor. Only the device and font fetch are replaced.
function setup(body = twoBars) {
  const archive = openGpArchive(String.raw`\track "Guide" \instrument 25 ` + body, { engine, zip })
  archive.edit(tempo(0, 120))
  const prepare = vi.spyOn(archive, 'performance')
  const { dialog, ui } = shell(document.body)
  const device = { play: vi.fn(), change: vi.fn(), stop: vi.fn(), close: vi.fn() }
  const commit = vi.fn(() => true), highlight = vi.fn()
  let listener, pos = at, closed = false
  const bridge = { createPlayer: vi.fn(events => { listener = events; return device }) }
  const fail = vi.fn(() => playback.stop())
  const playback = scorePlayback(ui, {
    archive, bridge, commit, fail, active: () => !closed, highlight,
    stopPreview() {}, mastering: () => ({ enabled: false }), repeatLabel: () => '마디 반복',
    rangeOf: performance => fromPlayedBeats(performance, pos),
  })
  const move = (change = pos) => {
    pos = { ...at, ...change, anchor: change.anchor ?? change.bar ?? 0 }
    playback.update(archive.current, pos)
  }
  const field = key => ui.transport.querySelector('[data-transport="' + key + '"]')
  const seek = field('seek')
  const drag = value => {
    seek.value = String(value)
    seek.dispatchEvent(new Event('input', { bubbles: true }))
  }
  const release = () => seek.dispatchEvent(new Event('change', { bubbles: true }))
  const key = (key, shiftKey = false) => seek.dispatchEvent(
    new KeyboardEvent('keydown', { key, shiftKey, cancelable: true, bubbles: true }))
  const close = () => {
    if (closed) return
    closed = true
    playback.destroy()
    dialog.remove()
  }
  onTestFinished(close)
  move()
  return {
    archive, prepare, ui, field, seek, move, drag, release, key, commit, fail, bridge, device, playback, highlight, close,
    play: id => field(id).click(), heard: tick => listener.place(tick), ended: () => listener.ended(),
    last: () => device.play.mock.calls.at(-1)?.[2],
    repeat: () => device.play.mock.calls.at(-1)?.[1].repeat,
  }
}

it('shows the written cursor before making MIDI, then tracks original time across meter, tempo and speed changes', () => {
  const t = setup(String.raw`:4 0.1 r r r | \ts 3 4 :4 0.1 r r`)
  const labels = ['bar', 'time', 'meter', 'tempo'].map(key => t.field(key).firstChild)
  t.archive.edit(tempo(1, 60))
  t.move({ bar: 1 })
  expect(t.prepare).not.toHaveBeenCalled()
  expect(t.field('bar').textContent).toBe('2/2')
  expect(t.field('meter').textContent).toBe('3/4')
  expect(t.field('tempo').textContent).toBe('♩60')
  t.play('selection')
  expect(t.last()).toBe(3840)
  expect(t.repeat()).toBeNull()
  expect(t.seek.valueAsNumber).toBe(2000)
  expect(Number(t.seek.max)).toBe(5000)
  const speed = t.ui.practice.querySelector('[data-practice=speed]')
  speed.value = '0.5'
  speed.dispatchEvent(new Event('change'))
  expect(t.device.change.mock.calls.at(-1)[1].speed).toBe(50)
  t.heard(4800)
  t.move({ bar: 0 })
  expect(t.field('time').textContent).toBe('00:03 / 00:05')
  expect(labels.map(text => text.data)).toEqual(['2/2', '00:03 / 00:05', '3/4', '♩60'])
  expect(labels.every(text => text.isConnected)).toBe(true)
  expect(t.field('bar').textContent).toBe('2/2')
  expect(t.field('meter').textContent).toBe('3/4')
  t.ended()
  expect(t.field('bar').textContent).toBe('1/2')
  expect(t.seek.valueAsNumber).toBe(0)
  expect(t.field('pause').disabled).toBe(true)
  expect(t.prepare).toHaveBeenCalledTimes(1)
  expect(t.fail).not.toHaveBeenCalled()
})

it('seeks before playback by elapsed proportion through a tempo change inside one bar', () => {
  const t = setup(':4 0.1 r r r')
  t.archive.edit(tempo(0, 60, 0.5))
  t.move({ beat: 3 })
  expect(t.field('tempo').textContent).toBe('♩60')
  t.drag(Number(t.seek.max) / 2)
  expect(t.prepare).not.toHaveBeenCalled()
  t.release()
  // Two quarters at 120 take one second, then half a quarter at 60.
  expect(t.last()).toBe(2400)
  expect(t.seek.valueAsNumber).toBe(1500)
  expect(Number(t.seek.max)).toBe(3000)
  t.key('ArrowRight')
  expect(t.last()).toBe(3360)
  t.key('ArrowLeft', true)
  expect(t.last()).toBe(3264)
  t.play('first')
  expect(t.last()).toBe(0)
  expect(t.seek.valueAsNumber).toBe(0)
  expect(t.field('tempo').textContent).toBe('♩120')
})

it('includes the last sustained sound in elapsed time and stops displaying time after its release', () => {
  const t = setup(':1 0.1')
  const edit = performanceSelection({ ...t.archive.current, pos: at, engine }, 'note')
  t.archive.edit(edit.change({ duration: 200 }))
  t.move()
  t.play('first')
  t.heard(5760)
  expect(t.field('time').textContent).toBe('00:03 / 00:04')
  expect(t.field('bar').textContent).toBe('1/1')
  t.heard(8000)
  expect(t.seek.valueAsNumber).toBe(4000)
  t.ended()
  expect(t.seek.valueAsNumber).toBe(0)
})

it('moves between performed visits rather than skipping a repeat or changing the edit cursor', () => {
  const t = setup()
  t.archive.edit(setMeasure(at, { start: true }))
  t.archive.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  t.move({ bar: 1 })
  t.play('selection')
  expect(t.last()).toBe(3840)
  t.play('next')
  expect(t.last()).toBe(7680)
  expect(t.field('bar').textContent).toBe('1/2')
  expect(t.seek.getAttribute('aria-valuetext')).toContain('3/4')
  expect(t.highlight.mock.calls.at(-1).slice(0, 2)).toEqual([0, 7680])
  t.play('next')
  expect(t.last()).toBe(11520)
  expect(t.field('next').disabled).toBe(true)
  t.play('previous')
  expect(t.last()).toBe(7680)
  t.play('stop')
  expect(t.field('bar').textContent).toBe('2/2')
  expect(t.bridge.createPlayer).toHaveBeenCalledTimes(1)
})

it.each([
  ['Triplet8th', 640, 960], ['Dotted8th', 720, 960], ['Scottish8th', 240, 960],
  ['Triplet16th', 320, 480], ['Dotted16th', 360, 480], ['Scottish16th', 120, 480],
])('loops each %s beat at its MIDI attack and seeks to the identical tick', (feel, second, end) => {
  const t = setup(end === 960 ? ':8 0.1 0.2 :4 r r r' : ':16 0.1 0.2 r r :4 r r r')
  t.archive.edit(setMeasure(at, { feel }))
  const before = t.archive.current.bytes.slice()
  t.move({ anchorBeat: 0 })
  expect(t.prepare).not.toHaveBeenCalled()
  t.playback.toggle(true)
  expect(t.repeat()).toEqual({ startTick: 0, endTick: second })
  const [make] = t.device.play.mock.calls[0]
  const { notes } = midiSourcePattern(importMidiSource(make()))
  expect(notes.map(note => note.start)).toEqual([0, second])
  t.play('stop')
  t.move({ beat: 1, anchorBeat: 1 })
  t.play('selection')
  expect(t.last()).toBe(second)
  expect(t.repeat()).toBeNull()
  t.playback.toggle(true)
  expect(t.last()).toBe(second)
  expect(t.repeat()).toEqual({ startTick: second, endTick: end })
  expect(t.prepare).toHaveBeenCalledTimes(1)
  expect(t.archive.current.bytes).toEqual(before)
  expect(t.fail).not.toHaveBeenCalled()
})

it('keeps a grace before the first downbeat and reuses the shifted clock for the main beat', () => {
  const t = setup(':4 0.1{gr} 0.2 r r r')
  t.move({ anchorBeat: 0 })
  t.playback.toggle(true)
  const [make] = t.device.play.mock.calls[0]
  const { notes } = midiSourcePattern(importMidiSource(make()))
  const attack = notes[1].start
  expect(attack).toBeGreaterThan(0)
  expect(t.repeat()).toEqual({ startTick: 0, endTick: attack })
  t.play('stop')
  t.move({ beat: 1, anchorBeat: 1 })
  t.playback.toggle(true)
  expect(t.repeat()).toEqual({ startTick: attack, endTick: attack + 960 })
  expect(t.prepare).toHaveBeenCalledTimes(1)
})

it('stops on an unmapped beat instead of playing the written eighth in straight time', () => {
  const t = setup(':8 0.1 0.2 :4 r r r')
  t.archive.edit(setMeasure(at, { feel: 'Scottish8th' }))
  t.move({ beat: 1, anchorBeat: 1 })
  const { bars, bytes } = t.archive.performance()
  t.prepare.mockReturnValueOnce({ bars, bytes })
  t.play('selection')
  expect(t.device.play).not.toHaveBeenCalled()
  expect(t.fail).toHaveBeenCalledTimes(1)
  expect(t.ui.transport.dataset.state).toBe('stopped')
})

it('resumes an exact tick inside a reverse beat selection, then exits the loop on a deliberate seek', () => {
  const t = setup()
  t.move({ bar: 0, beat: 2, anchor: 1, anchorBeat: 0 })
  t.ui.practice.querySelector('[data-practice=countIn]').click()
  t.ui.practice.querySelector('[data-practice=countBetween]').click()
  t.play('selection')
  expect(t.last()).toBe(1920)
  expect(t.repeat()).toBeNull()
  t.playback.toggle(true)
  const range = { startTick: 1920, endTick: 4800 }
  expect(t.repeat()).toEqual(range)
  expect(t.device.play.mock.calls.at(-1)[1].countIn).toBe(true)
  t.heard(2723)
  t.play('pause')
  t.heard(3000)
  expect(t.ui.transport.dataset.tick).toBe('2723')
  expect(t.field('pause').getAttribute('aria-label')).toBe('이어서 재생')
  t.play('pause')
  expect(t.last()).toBe(2723)
  expect(t.repeat()).toEqual(range)
  expect(t.device.play.mock.calls.at(-1)[1].countIn).toBe(false)
  expect(t.device.play.mock.calls.at(-1)[1].countBetween).toBe(true)
  const count = t.device.play.mock.calls.length
  t.drag(3200)
  t.heard(3930)
  expect(t.seek.valueAsNumber).toBe(3200)
  expect(t.device.play).toHaveBeenCalledTimes(count)
  t.release()
  expect(t.repeat()).toBeNull()
  expect(t.last()).toBe(6144)
  expect(t.device.play.mock.calls.at(-1)[1].countIn).toBe(true)
  expect(t.device.play.mock.calls.at(-1)[1].countBetween).toBeUndefined()
  expect(t.device.play).toHaveBeenCalledTimes(count + 1)
  t.play('stop')
  t.playback.space()
  expect(t.last()).toBe(0)
})

it('preserves a running live change but discards an old pause and an old drag after an edit', () => {
  const t = setup()
  t.play('first')
  t.heard(1920)
  t.archive.edit(tempo(0, 60))
  t.move()
  t.playback.change()
  expect(t.device.change).toHaveBeenCalledTimes(1)
  expect(t.ui.transport.dataset.tick).toBe('1920')
  expect(t.seek.valueAsNumber).toBe(2000)
  t.play('pause')
  t.drag(3200)
  t.archive.undo()
  t.move()
  t.release()
  expect(t.device.play).toHaveBeenCalledTimes(1)
  expect(t.field('pause').disabled).toBe(true)
  t.playback.space()
  expect(t.last()).toBe(0)
  expect(Number(t.seek.max)).toBe(4000)
})

it('cancels preview on Escape and pointer cancellation and rejects late release events', () => {
  const t = setup()
  t.play('first')
  for (const cancel of [() => t.key('Escape'), () => t.seek.dispatchEvent(new Event('pointercancel'))]) {
    t.heard(960)
    t.drag(3200)
    expect(t.field('bar').textContent).toBe('2/2')
    t.heard(1920)
    cancel()
    expect(t.field('bar').textContent).toBe('1/2')
    expect(t.seek.valueAsNumber).toBe(1000)
    t.release()
    expect(t.device.play).toHaveBeenCalledTimes(1)
  }
})

it('refuses unreadable MIDI and a map whose end is outside the file', () => {
  const t = setup()
  const intact = t.archive.performance()
  t.prepare.mockReturnValueOnce({ ...intact, bytes: new Uint8Array([1]) })
  t.play('first')
  expect(t.fail).toHaveBeenCalledTimes(1)
  expect(t.device.play).not.toHaveBeenCalled()
  t.archive.edit(tempo(0, 90))
  t.move()
  t.prepare.mockReturnValueOnce({ ...intact, bars: [{ index: 0, tick: 0, end: 8000 }] })
  t.play('first')
  expect(t.fail).toHaveBeenCalledTimes(2)
  expect(t.device.play).not.toHaveBeenCalled()
  expect(t.field('pause').disabled).toBe(true)
})

it('blocks failed fret commits and busy edits, reports preparation failures and releases all actions on close', () => {
  const t = setup()
  t.commit.mockReturnValueOnce(false)
  t.play('selection')
  t.ui.transport.setAttribute('aria-busy', 'true')
  t.play('first')
  expect(t.prepare).not.toHaveBeenCalled()
  expect(t.bridge.createPlayer).not.toHaveBeenCalled()
  t.ui.transport.removeAttribute('aria-busy')
  const error = new Error('음소거')
  t.prepare.mockImplementationOnce(() => { throw error })
  t.play('next')
  expect(t.fail).toHaveBeenCalledWith(error)
  expect(t.device.play).not.toHaveBeenCalled()
  t.play('next')
  expect(t.last()).toBe(3840)
  const start = t.field('first')
  t.close()
  start.click()
  t.key('ArrowRight')
  expect(t.device.close).toHaveBeenCalledTimes(1)
  expect(t.device.play).toHaveBeenCalledTimes(1)
})
