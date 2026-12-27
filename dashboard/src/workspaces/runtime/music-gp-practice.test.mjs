import { afterEach, expect, it, vi } from 'vitest'
import { writtenPractice } from '../../../../tools/alphatex/studio-web/gp-practice.mjs'
import { playedSelection, selectedBars } from '../../../../tools/alphatex/studio-web/gp-selection.mjs'
import { PlayerCore } from '../../lib/music-player/core'
import { readSmf } from '../../lib/music-player/smf'
import { playbackTiming, songOf } from '../../lib/music-player/song'
import { Ear } from '../../lib/music-player/test-support/ear'
import { midiFile, tempo } from '../../lib/music-player/test-support/files'

const rate = 48_000, quarter = 480
const multi = { startTick: 5760, endTick: 11520 }
let trainer
afterEach(() => {
  trainer?.destroy()
  document.body.replaceChildren()
})

function panel(range = multi) {
  const host = document.createElement('section')
  document.body.append(host)
  const heard = [], fail = vi.fn()
  const adjust = vi.fn(() => heard.push({ how: 'change', wish: trainer.wish(range) }))
  const start = vi.fn(() => {
    // GP stops the previous player before starting the requested repeat.
    trainer.stopped()
    heard.push({ how: 'play', wish: trainer.wish(range) })
  })
  trainer = writtenPractice(host, { start, adjust, fail })
  const field = key => host.querySelector('[data-practice="' + key + '"]')
  const submit = (button, values) => {
    for (const [id, value] of Object.entries(values)) field(id).value = String(value)
    field(button).form.requestSubmit()
  }
  return { host, heard, fail, adjust, start, field, submit }
}

it('loops the selected written passage and keeps the heard pass when a live click setting changes', () => {
  // The first occurrence of bar 2 jumps back to bar 1 before reaching 4.
  const bars = [0, 1, 0, 1, 2, 3].map((index, i) => ({ index, tick: i * 1920, end: (i + 1) * 1920 }))
  const range = playedSelection(selectedBars({ bar: 1, anchor: 3 }), bars)
  const { field, heard, submit, start } = panel(range)
  expect(trainer.wish(null)).toEqual({ repeat: null, speed: 100, metronome: false, countIn: false })
  submit('apply', { rate: 83 })
  field('countIn').click()
  submit('run', { from: 72, target: 93, step: 10, times: 3 })
  const wish = { speed: 72, repeat: multi, practice: { target: 93, step: 10, repetitions: 3 },
    countIn: true, metronome: false }
  expect(heard.at(-1)).toEqual({ how: 'play', wish })
  trainer.progress({ speed: 82, pass: 2 })
  expect(Number(field('speed').value)).toBe(0.82)
  expect(field('progress').value).toBeCloseTo(4 / 9)
  field('metronome').click()
  expect(heard.at(-1)).toEqual({ how: 'change', wish: { ...wish, metronome: true } })
  expect(start).toHaveBeenCalledTimes(1)
  expect(field('progress').value).toBeCloseTo(4 / 9)
  trainer.stopped()
  trainer.progress({ speed: 93, pass: 1 })
  expect(field('completion').hidden).toBe(true)
  expect(Number(field('speed').value)).toBe(0.72)
  expect(trainer.wish(range)).toEqual({ ...wish, metronome: true })
  expect(field('progress').value).toBe(0)
  field('cancel').click()
  expect(heard.at(-1)).toEqual({ how: 'change', wish: {
    speed: 83, repeat: multi, metronome: true, countIn: true,
  } })
})

it('shows only complete passes reported by the player, including a partial seek and a short final step', () => {
  const range = { startTick: 20, endTick: 56 }
  const { field, heard, submit } = panel(range)
  submit('run', { from: 50, target: 90, step: 25, times: 2 })
  const { wish } = heard.at(-1)
  const source = readSmf(midiFile(quarter, 100, []))
  const { map } = playbackTiming(source, rate, wish)
  const engine = new PlayerCore(new Ear(), rate)
  const tick = 38
  engine.tell({ kind: 'play', song: songOf(1, source, map, wish, tick), from: map.frameAt(tick) })
  const left = new Float32Array(128), right = new Float32Array(left.length)
  const seen = []
  // Half a pass at 50%, then two at 50% and two at 75% reach the target
  // after 13,800 output frames. Continue inside the goal-speed repeat.
  for (let frame = 0; frame < 16_000; frame += left.length) {
    engine.render(left, right, true)
    const progress = engine.where()?.practice
    if (!progress || seen.at(-1)?.[0] === progress.speed && seen.at(-1)[1] === progress.pass) continue
    trainer.progress(progress)
    seen.push([progress.speed, progress.pass, field('progress').value])
  }
  expect(seen).toEqual([
    [50, 0, 0], [50, 1, 0], [50, 2, 0.25],
    [75, 1, 0.5], [75, 2, 0.75], [90, 1, 1],
  ])
  expect(Number(field('speed').value)).toBe(0.9)
})

it('applies percentage and fixed BPM to the playback clock and a one-bar count-in without changing the file', () => {
  const { submit, field } = panel(null)
  const input = readSmf(midiFile(quarter, 3840, [tempo(0, 500_000), tempo(quarter, 1_000_000)]))
  const original = structuredClone(input)
  submit('apply', { rate: 250 })
  const fast = playbackTiming(input, rate, trainer.wish(null))
  expect(fast.map.frameAt(quarter)).toBe(9600)
  expect(fast.map.frameAt(quarter * 2) - fast.map.frameAt(quarter)).toBe(19_200)
  submit('fix', { bpm: 160 })
  field('countIn').click()
  const wish = trainer.wish(null)
  expect(wish).toEqual({ repeat: null, speed: 100, fixedBpm: 160, metronome: false, countIn: true })
  const fixed = playbackTiming(input, rate, wish)
  expect(fixed.map.frameAt(quarter)).toBe(18_000)
  expect(fixed.map.frameAt(quarter * 2)).toBe(36_000)
  const counted = songOf(1, input, fixed.map, wish, 0)
  expect(counted.countIn.end).toBe(72_000)
  expect(counted.line.messages).toHaveLength(0)
  field('metronome').click()
  field('countIn').click()
  const clicked = songOf(2, input, fixed.map, trainer.wish(null), 0)
  expect(clicked.line.messages.length).toBeGreaterThan(0)
  expect(clicked.countIn.end).toBe(0)
  expect(input).toEqual(original)
})

it('restarts descending practice and restores the fixed tempo on a range change or an explicit reset', () => {
  const { field, submit, heard } = panel()
  submit('fix', { bpm: 126 })
  field('metronome').click()
  const fixed = trainer.wish(null)
  const run = () => submit('run', { from: 98, target: 63, step: 7, times: 2 })
  run()
  trainer.progress({ speed: 84, pass: 2 })
  expect(field('progress').value).toBe(0.5)
  run()
  expect(field('progress').value).toBe(0)
  expect(heard.at(-1).wish.fixedBpm).toBeUndefined()
  const next = { startTick: 0, endTick: 1920 }
  expect(trainer.wish(next)).toEqual({ ...fixed, repeat: next })
  expect(field('cancel').disabled).toBe(true)
  run()
  trainer.reset()
  trainer.progress({ speed: 63, pass: 1 })
  expect(trainer.wish(multi)).toEqual({ ...fixed, repeat: multi })
  expect(field('completion').hidden).toBe(true)
  field('speed').value = '0.75'
  field('speed').dispatchEvent(new Event('change'))
  expect(heard.at(-1)).toEqual({ how: 'change', wish: {
    repeat: multi, speed: 75, metronome: true, countIn: false,
  } })
})

it('does not replace a valid plan with invalid entries or start while GP is busy', () => {
  const { host, field, submit, start, adjust } = panel()
  host.setAttribute('aria-busy', 'true')
  submit('run', { from: 80, target: 95 })
  expect(start).not.toHaveBeenCalled()
  host.removeAttribute('aria-busy')
  submit('run', {})
  const wish = trainer.wish(multi)
  trainer.progress({ speed: 85, pass: 1 })
  for (const [button, values] of [
    ['fix', { bpm: 9 }], ['apply', { rate: 301 }], ['run', { from: 95, target: 95 }],
    ['run', { target: 75, step: 0 }], ['run', { step: 5, times: 1.5 }],
  ]) submit(button, values)
  expect(start).toHaveBeenCalledTimes(1)
  expect(adjust).not.toHaveBeenCalled()
  expect(trainer.wish(multi)).toEqual(wish)
  expect(field('progress').value).toBeCloseTo(1 / 3)
})

it('reports callback errors, allows a retry and drops callbacks after closing', () => {
  const { start, fail, adjust, submit, field } = panel()
  const error = new Error('Unavailable selection')
  start.mockImplementationOnce(() => { throw error })
  submit('run', {})
  expect(fail).toHaveBeenCalledWith(error)
  expect(field('cancel').disabled).toBe(true)
  expect(trainer.wish(multi).practice).toBeUndefined()
  submit('run', {})
  expect(trainer.wish(multi).practice).toBeDefined()
  const retry = new Error('Unavailable player')
  adjust.mockImplementationOnce(() => { throw retry })
  const click = field('metronome')
  click.click()
  expect(fail).toHaveBeenCalledWith(retry)
  trainer.destroy()
  trainer.progress({ speed: 100, pass: 1 })
  click.click()
  expect(adjust).toHaveBeenCalledTimes(1)
})
