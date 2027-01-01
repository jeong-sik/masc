import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { FontFile, Listener, Pulse } from './player'
import type { ToPage } from './protocol'
import type { Instrument, Wish } from './song'
import type { Ear } from './test-support/ear'
import { meter, midiFile, note, said, smallFont, tempo, type Said } from './test-support/files'
import { Speakers } from './test-support/speakers'

const thread = vi.hoisted(() => ({ ears: [] as Ear[], broken: false }))
vi.mock('virtual:masc-sound', () => ({ default: { url: '/sound.wasm' } }))
vi.mock('./worklet.ts?worker&url', () => ({ default: '/worklet.js' }))
vi.mock('./arithmetic', async () => {
  const { Ear } = await import('./test-support/ear')
  return {
    arithmeticOf: () => {
      if (thread.broken) throw new Error('no arithmetic')
      const ear = new Ear()
      thread.ears.push(ear)
      return ear
    },
  }
})

/** Ticks of 50 frames each. */
const TICKS = 480
const FRAMES_IN_TICK = 50
const SECOND = 48_000
const GP_QUARTER = 960
const SMPTE_1000 = 0xe728 // 25 frames of 40 ticks
const SMPTE_2000 = 0xe750
const plain: Wish = { repeat: null, speed: 100, metronome: false, countIn: false }
const FONT = smallFont([0, 0], [0, 7], [128, 0])
const song = (...events: Said[][]) => midiFile(TICKS, 1920, events.flat())
const scale = song(note(0, 400, 60), note(480, 400, 62), note(960, 400, 64), note(1440, 400, 65))

class Heard implements Listener {
  readonly ticks: number[] = []
  readonly pulses: Pulse[] = []
  readonly passes: Array<readonly [speed: number, pass: number]> = []
  readonly loads: number[] = []
  readonly failures: Array<readonly [why: string, playing: boolean]> = []
  begins = 0
  ends = 0
  began() {
    this.begins += 1
  }
  place(tick: number) {
    this.ticks.push(tick)
  }
  pulse(value: Pulse) {
    this.pulses.push(value)
  }
  practice({ speed, pass }: { speed: number; pass: number }) {
    this.passes.push([speed, pass])
  }
  ended() {
    this.ends += 1
  }
  loading(count: number) {
    this.loads.push(count)
  }
  failed(error: Error, playing: boolean) {
    this.failures.push([error.message, playing])
  }
}

let speakers: Speakers
let MusicPlayer: typeof import('./player').MusicPlayer

function player(fontWith: (instrument: Instrument) => Promise<FontFile> = async () => ({ id: 'small', bytes: FONT })) {
  const heard = new Heard()
  return { heard, player: new MusicPlayer(heard, fontWith) }
}

function delayedInstrument() {
  let release = (_file: FontFile): void => undefined
  const waiting = new Promise<FontFile>(resolve => { release = resolve })
  const file = { id: 'small', bytes: FONT }
  return { ...player(({ program }) => program === 7 ? waiting : Promise.resolve(file)), arrive: () => release(file) }
}

const port = () => [...speakers.contexts[0]!.nodes][0]!.port

/** The keys that were struck, on the player that was made as the `which`th. */
const keys = (which = 0) => thread.ears[which]!.struck.map(({ key }) => key)

beforeEach(async () => {
  vi.resetModules()
  thread.ears.length = 0
  thread.broken = false
  vi.stubGlobal('fetch', vi.fn(async () => new Response(new ArrayBuffer(8))))
  speakers = new Speakers(() => import('./worklet'))
  ;({ MusicPlayer } = await import('./player'))
})
afterEach(() => vi.unstubAllGlobals())

const as = (midi: Uint8Array) => async () => midi
const inOrder = (ticks: readonly number[]) => [...ticks].sort((a, b) => a - b)
/** Files are read in their own time, which is not that of the speakers. */
const PATIENCE = { timeout: 15_000 }
const begun = (heard: Heard, times = 1) => vi.waitFor(() => expect(heard.begins).toBe(times), PATIENCE)
const failed = (heard: Heard) => vi.waitFor(() => expect(heard.failures).toHaveLength(1), PATIENCE)

describe('the player of a page', () => {
  it('prepares one suspended processor and lets the first player take it without another load', async () => {
    const preview = player(), transport = player()
    const load = vi.spyOn(speakers, 'load')
    preview.player.prepare()
    preview.player.prepare()
    transport.player.prepare()
    expect(speakers.contexts).toHaveLength(0)
    await vi.waitFor(() => expect(speakers.contexts[0]?.processors.size).toBe(1))
    const device = speakers.contexts[0]!
    expect(device.state).toBe('suspended')
    expect(device.nodes.size).toBe(0)
    expect(fetch).toHaveBeenCalledWith('/sound.wasm')
    expect(thread.ears).toHaveLength(0)
    const wake = vi.spyOn(device, 'resume')
    transport.player.play(as(scale), plain, 0)
    expect(wake).toHaveBeenCalledTimes(1)
    preview.player.close()
    await begun(transport.heard)
    await speakers.pass(6000)
    expect(keys()).toContain(60)
    expect(load).toHaveBeenCalledOnce()
    expect(fetch).toHaveBeenCalledOnce()
    transport.player.play(as(scale), plain, 480)
    await begun(transport.heard, 2)
    expect(wake).toHaveBeenCalledTimes(1)
    expect(speakers.contexts).toHaveLength(1)
    transport.player.close()
  })

  it('wakes inside the click even while the processor is loading and plays only the last note', async () => {
    const { load } = speakers
    let release!: () => void
    const gate = new Promise<void>(resolve => { release = resolve })
    const pending = vi.fn(async () => { await gate; return load() })
    speakers.load = pending
    const { player: one, heard } = player()
    one.prepare()
    await vi.waitFor(() => expect(pending).toHaveBeenCalledOnce())
    one.play(as(scale), plain, 0)
    expect(speakers.awake).toBe(true)
    one.play(as(scale), plain, 1440)
    expect(heard.begins).toBe(0)
    release()
    await begun(heard)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([65])
    expect(pending).toHaveBeenCalledOnce()
    expect(heard.failures).toEqual([])
    one.close()
  })

  it('discards a failed silent load and plays on the first click with a new context', async () => {
    const { load } = speakers
    speakers.load = () => Promise.reject(new Error('not yet available'))
    const report = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
    try {
      const { player: one, heard } = player()
      one.prepare()
      await vi.waitFor(() => expect(speakers.contexts[0]?.state).toBe('closed'))
      expect(heard.failures).toEqual([])
      expect(speakers.awake).toBe(false)
      speakers.load = load
      one.play(as(scale), plain, 1440)
      await begun(heard)
      await speakers.pass(SECOND)
      expect(keys()).toEqual([65])
      expect(speakers.contexts).toHaveLength(2)
      one.close()
    } finally { report.mockRestore() }
  })

  it('reports a failed load claimed by a click and retries when the musician plays again', async () => {
    const { load } = speakers
    let reject!: (error: Error) => void
    const pending = new Promise<void>((_, fail) => { reject = fail })
    const loading = vi.fn(() => pending)
    speakers.load = loading
    const { player: one, heard } = player()
    one.prepare()
    await vi.waitFor(() => expect(loading).toHaveBeenCalledOnce())
    one.play(as(scale), plain, 0)
    reject(new Error('load failed'))
    await failed(heard)
    expect(heard.failures).toEqual([['load failed', false]])
    expect(speakers.awake).toBe(false)
    speakers.load = load
    one.play(as(scale), plain, 1440)
    await begun(heard)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([65])
    one.close()
  })

  it('retries the program after an unavailable download without starting a second device', async () => {
    vi.mocked(fetch).mockResolvedValueOnce(new Response(null, { status: 503 }))
    const report = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
    try {
      const { player: one, heard } = player()
      one.prepare()
      await vi.waitFor(() => expect(report).toHaveBeenCalledOnce())
      expect(speakers.awake).toBe(false)
      expect(heard.failures).toEqual([])
      one.play(as(scale), plain, 0)
      await begun(heard)
      await speakers.pass(6000)
      expect(keys()).toEqual([60])
      expect(fetch).toHaveBeenCalledTimes(2)
      expect(speakers.contexts).toHaveLength(1)
      one.close()
    } finally { report.mockRestore() }
  })

  it('does not discard another player when a closed preparation fails late', async () => {
    const { load } = speakers
    let reject!: (error: Error) => void
    const pending = new Promise<void>((_, fail) => { reject = fail })
    const first = player(), next = player()
    const loading = vi.fn(() => pending)
    speakers.load = loading
    first.player.prepare()
    await vi.waitFor(() => expect(loading).toHaveBeenCalledOnce())
    first.player.close()
    speakers.load = load
    next.player.prepare()
    await vi.waitFor(() => expect(speakers.contexts[1]?.processors.size).toBe(1))
    reject(new Error('the old score was closed'))
    await vi.waitFor(() => expect(speakers.contexts[0]?.state).toBe('closed'))
    next.player.play(as(scale), plain, 1440)
    await begun(next.heard)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([65])
    expect(speakers.contexts).toHaveLength(2)
    expect(first.heard.failures).toEqual([])
    next.player.close()
  })

  it('drops preparation on close before or after creation, and a click can get there first', async () => {
    const pending = player().player
    pending.prepare()
    pending.close()
    const unused = player().player
    unused.prepare()
    // Keep the second context independent of the module cache for the
    // first one, as it is in separate AudioWorkletGlobalScopes.
    await vi.waitFor(() => expect(speakers.contexts[0]?.processors.size).toBe(1))
    unused.close()
    expect(speakers.contexts[0]!.state).toBe('closed')
    vi.resetModules()
    const immediate = player()
    immediate.player.prepare()
    immediate.player.play(as(scale), plain, 0)
    expect(speakers.awake).toBe(true)
    await begun(immediate.heard)
    expect(speakers.contexts).toHaveLength(2)
    immediate.player.close()
  })

  it('discards a context that could not be suspended and retries in the play gesture', async () => {
    const denied = vi.spyOn(AudioContext.prototype, 'suspend').mockRejectedValueOnce(new Error('unavailable'))
    const report = vi.spyOn(console, 'warn').mockImplementation(() => undefined)
    try {
      const { player: one, heard } = player()
      one.prepare()
      await vi.waitFor(() => expect(speakers.contexts[0]?.state).toBe('closed'))
      expect(report).toHaveBeenCalledOnce()
      expect(heard.failures).toEqual([])
      one.play(as(scale), plain, 0)
      await begun(heard)
      expect(speakers.contexts).toHaveLength(2)
      expect(speakers.awake).toBe(true)
      one.close()
    } finally {
      report.mockRestore()
      denied.mockRestore()
    }
  })

  it('keeps an active player when the earlier request to suspend settles late', async () => {
    let reject!: (reason: Error) => void
    const waiting = new Promise<void>((_, fail) => { reject = fail })
    const suspend = vi.spyOn(AudioContext.prototype, 'suspend').mockReturnValueOnce(waiting)
    try {
      const { player: one, heard } = player()
      one.prepare()
      await vi.waitFor(() => expect(suspend).toHaveBeenCalledOnce())
      one.play(as(scale), plain, 0)
      reject(new Error('superseded by playback'))
      await begun(heard)
      expect(speakers.contexts).toHaveLength(1)
      expect(speakers.awake).toBe(true)
      expect(heard.failures).toEqual([])
      one.close()
    } finally {
      suspend.mockRestore()
    }
  })

  it('shows a muted two-bar lead and a meter change only as each beat reaches the device', async () => {
    const { heard, player: one } = player()
    const file = song([meter(0, 2, 5), meter(120, 1, 5)], note(0, 10, 60))
    speakers.latency = 1024
    one.play(as(file), { ...plain, metronome: true, visualMetronome: true,
      countIn: true, countInBars: 2, clickVolume: 0 }, 0)
    await begun(heard)
    await speakers.pass(1024)
    speakers.picture()
    expect(heard.pulses).toEqual([])
    await speakers.pass(1024)
    speakers.picture()
    expect(heard.pulses).toEqual([{ counting: true, beat: 1, beats: 2, bar: 1, bars: 2 }])
    expect(heard.ticks).toEqual([])
    await speakers.pass(18_432)
    speakers.picture()
    expect(heard.pulses).toEqual([
      { counting: true, beat: 1, beats: 2, bar: 1, bars: 2 },
      { counting: true, beat: 2, beats: 2, bar: 1, bars: 2 },
      { counting: true, beat: 1, beats: 2, bar: 2, bars: 2 },
      { counting: true, beat: 2, beats: 2, bar: 2, bars: 2 },
      { counting: false, beat: 1, beats: 2 },
      { counting: false, beat: 2, beats: 2 },
      { counting: false, beat: 1, beats: 1 },
    ])
    expect(heard.loads).toEqual([1, 0])
    expect(keys()).toEqual([60])
    expect(heard.failures).toEqual([])
    one.close()
  })

  it('drops late visual beats after disabling, seeking and stopping, then shows the resumed beat', async () => {
    const { heard, player: one } = player()
    const file = as(song([])), visual = { ...plain, visualMetronome: true }
    speakers.hold()
    one.play(file, visual, 0)
    await begun(heard)
    await speakers.pass(3000)
    const sent = vi.spyOn(port(), 'postMessage')
    const changed = () => vi.waitFor(() => expect(sent).toHaveBeenCalledWith(expect.objectContaining({ kind: 'change' }), []), PATIENCE)
    one.change(file, plain)
    await changed()
    speakers.arrive()
    expect(heard.pulses).toEqual([])
    // Enable again before the audio thread applies the intervening change.
    sent.mockClear()
    one.change(file, visual)
    await changed()
    await speakers.pass(3000)
    expect(heard.pulses).toEqual([{ counting: false, beat: 1, beats: 4 }])
    speakers.hold()
    await speakers.pass(SECOND / 2)
    one.move(file, visual, 2 * TICKS + 50)
    await begun(heard, 2)
    speakers.arrive()
    await speakers.pass(3000)
    expect(heard.pulses.map(value => value.beat)).toEqual([1, 3])
    speakers.hold()
    await speakers.pass(SECOND / 2)
    one.stop()
    speakers.arrive()
    await speakers.pass(3000)
    expect(heard.pulses.map(value => value.beat)).toEqual([1, 3])
    one.play(file, visual, 3 * TICKS + 50)
    await begun(heard, 3)
    await speakers.pass(3000)
    expect(heard.pulses.map(value => value.beat)).toEqual([1, 3, 4])
    expect(heard.loads).toEqual([])
    expect(keys()).toEqual([])
    expect(heard.failures).toEqual([])
    one.close()
  })

  it.each([false, true])('finishes a short final beat without waiting for a hidden display (hidden: %s)', async hidden => {
    const { heard, player: one } = player()
    const visibility = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false)
    try {
      speakers.latency = 2048
      one.play(as(midiFile(TICKS, 8, [])), { ...plain, visualMetronome: true }, 0)
      await begun(heard)
      await speakers.pass(1024)
      expect(heard.pulses).toEqual([])
      expect(heard.ends).toBe(0)
      if (hidden) {
        visibility.mockReturnValue(true)
        document.dispatchEvent(new Event('visibilitychange'))
      } else await speakers.pass(3000)
      expect(heard.pulses).toEqual(hidden ? [] : [{ counting: false, beat: 1, beats: 4 }])
      expect(heard.ends).toBe(1)
      expect(speakers.awake).toBe(false)
    } finally {
      visibility.mockRestore()
      one.close()
    }
  })

  it('sets the master before startup and can bypass it while the sound thread is already running', async () => {
    const { heard, player: one } = player()
    const settings = { enabled: true, gain: -6, bass: 0, mid: 0, treble: 0, drive: 0, reverb: 0, compression: 0 }
    const channels = [new Float32Array(64).fill(0.25), new Float32Array(64).fill(-0.125)]
    one.setBacking({ clip: { sampleRate: 16, channels }, points: [{ tick: 0, seconds: 0 }] })
    one.setMastering(settings)
    settings.gain = -9
    let peak = 0
    speakers.hear = (output, level) => { peak = output[0]![0]! * level }
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    expect(peak).toBeCloseTo(0.25 * 10 ** (-6 / 20), 5)
    expect(() => one.setMastering({ ...settings, drive: -1 })).toThrow()
    one.setMastering(null)
    await speakers.pass(SECOND / 4)
    expect(peak).toBeCloseTo(0.25, 5)
    expect(heard.begins).toBe(1)
    expect(heard.failures).toEqual([])
    one.close()
  })

  it('transfers a copy of local audio, scales it separately and follows the audible score position', async () => {
    const { heard, player: one } = player()
    const channels = [new Float32Array(64).fill(0.5), new Float32Array(64).fill(-0.5)]
    const clip = { sampleRate: 16, channels }
    const points = [{ tick: 0, seconds: 0.25 }]
    const clock: Array<readonly [number, number | null]> = []
    vi.spyOn(heard, 'place').mockImplementation(tick => { clock.push([tick, one.backingTime]) })
    let samples: number[] = []
    speakers.latency = 60 * FRAMES_IN_TICK
    speakers.hear = (output, level) => { samples = output.map(channel => channel[0]! * level) }
    one.setBacking({ clip, points })
    one.setBackingVolume(0.5)
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    expect(channels.map(channel => channel.length)).toEqual([64, 64])
    expect(samples).toEqual([0.25, -0.25])
    expect(clock.length).toBeGreaterThan(0)
    for (const [tick, seconds] of clock) expect(seconds).toBeCloseTo(0.25 + tick * FRAMES_IN_TICK / SECOND, 2)
    expect(() => one.setBackingVolume(1.01)).toThrow()
    expect(() => one.setBacking({ clip, points: [{ tick: 0, seconds: 4 }] })).toThrow()
    one.setBackingVolume(0)
    await speakers.pass(6000)
    expect(samples).toEqual([0, 0])
    expect(one.backingTime).toBeGreaterThan(0.5)
    one.setBackingVolume(1)
    one.move(as(scale), plain, TICKS)
    expect(one.backingTime).toBeNull()
    await begun(heard, 2)
    await speakers.pass(6000)
    expect(samples).toEqual([0.5, -0.5])
    expect(one.backingTime).toBeGreaterThan(0.75)
    one.setBacking(null)
    expect(one.backingTime).toBeNull()
    await speakers.pass(6000)
    expect(samples).toEqual([0, 0])
    expect(heard.failures).toEqual([])
  })

  it('plays a solo backing against the original clock and restores notes when solo is turned off', async () => {
    const { heard, player: one } = player()
    const clip = { sampleRate: 16, channels: [new Float32Array(64).fill(0.25)] }
    const points = [{ tick: 0, seconds: 0 }]
    const original = scale.slice()
    let peak = 0
    speakers.hear = (output, level) => { peak = Math.max(peak, output[0]![0]! * level) }
    one.setBacking({ clip, points, solo: true })
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    expect(peak).toBeCloseTo(0.25)
    expect(one.backingTime).toBeGreaterThan(0.15)
    expect(thread.ears[0]!.struck).toHaveLength(0)
    one.setBacking({ clip, points, solo: false })
    one.move(as(scale), plain, TICKS)
    await begun(heard, 2)
    await speakers.pass(SECOND / 4)
    expect(thread.ears[0]!.struck.some(hit => hit.key === 62)).toBe(true)
    expect(one.backingTime).toBeGreaterThan(0.6)
    expect(scale).toEqual(original)
    expect(heard.failures).toHaveLength(0)
  })

  it('ignores reports sent before stop and restarts the recording at its revised offset', async () => {
    const { heard, player: one } = player()
    const clip = { sampleRate: 16, channels: [new Float32Array(64)] }
    one.setBacking({ clip, points: [{ tick: 0, seconds: 0 }] })
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(6000)
    expect(one.backingTime).toBeGreaterThan(0)
    speakers.hold()
    await speakers.pass(6000)
    one.stop()
    speakers.arrive()
    expect(one.backingTime).toBeNull()
    await speakers.pass(6000)
    one.setBacking({ clip, points: [{ tick: 0, seconds: 1 }] })
    one.play(as(scale), plain, 0)
    await begun(heard, 2)
    await speakers.pass(6000)
    expect(one.backingTime).toBeGreaterThan(1)
    expect(one.backingTime).toBeLessThan(1.2)
  })

  it.each([
    { setting: { speed: 250 }, beat: 9600, next: 19_200 },
    { setting: { fixedBpm: 160 }, beat: 18_000, next: 18_000 },
  ])('uses the practice clock for the count-in, meter clicks and notes at $setting', async ({ setting, beat, next }) => {
    const { heard, player: one } = player()
    const changed = song([tempo(0, 500_000), tempo(TICKS, 1_000_000)],
      ...[0, 1, 2, 3].map(i => note(i * TICKS, 30, 60)))
    const original = changed.slice()
    one.play(as(changed), { ...plain, ...setting, countIn: true, metronome: true }, 0)
    await begun(heard)
    await speakers.pass(3 * SECOND)
    const struck = thread.ears[0]!.struck
    const onsets = (key: number) => struck.filter(hit => hit.key === key).map(hit => hit.at - struck[0]!.at)
    const notes = [4 * beat, 5 * beat, 5 * beat + next, 5 * beat + 2 * next]
    expect(onsets(60)).toEqual(notes)
    expect(onsets(33)).toEqual([0, beat, 2 * beat, 3 * beat, ...notes])
    expect(changed).toEqual(original)
  })

  it('repositions at the audible tick on a clock switch and does not count in again', async () => {
    const { heard, player: one } = player()
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(12_000)
    speakers.picture()
    const first = heard.ticks.at(-1)!
    one.change(as(scale), { ...plain, speed: 200, countIn: true })
    await begun(heard, 2)
    await speakers.pass(6000)
    speakers.picture()
    // At 200% one tick takes 25 frames. It continues from the heard tick
    // even though the same frame in the new clock would be twice as far.
    const fast = heard.ticks.at(-1)!
    expect(fast - first).toBeGreaterThan(100)
    expect(fast - first).toBeLessThanOrEqual(245)
    one.change(as(scale), { ...plain, fixedBpm: 60 })
    await begun(heard, 3)
    await speakers.pass(6000)
    speakers.picture()
    const slow = heard.ticks.at(-1)!
    expect(slow - fast).toBeGreaterThan(20)
    expect(slow - fast).toBeLessThanOrEqual(62)
    one.change(as(scale), plain)
    await begun(heard, 4)
    await speakers.pass(6000)
    expect(heard.ticks.at(-1)!).toBeGreaterThan(slow)
    expect(keys()).not.toContain(33)
  })

  it.each([
    { edit: 'undo GP tempo', oldClock: GP_QUARTER, oldTempos: [tempo(0, 1_000_000)],
      newClock: GP_QUARTER, newTempos: [], tick: 960, from: 24_000 },
    { edit: 'move a tempo boundary', oldClock: TICKS, oldTempos: [tempo(480, 1_000_000)],
      newClock: TICKS, newTempos: [tempo(240, 1_000_000)], tick: 720, from: 60_000 },
    { edit: 'change PPQ', oldClock: TICKS, oldTempos: [],
      newClock: GP_QUARTER, newTempos: [], tick: 960, from: 24_000 },
    { edit: 'change SMPTE division', oldClock: SMPTE_1000, oldTempos: [],
      newClock: SMPTE_2000, newTempos: [], tick: 1000, from: 24_000 },
    { edit: 'switch to SMPTE', oldClock: TICKS, oldTempos: [],
      newClock: SMPTE_1000, newTempos: [], tick: 960, from: 46_080 },
  ])('keeps the tick audible at one second across $edit', async ({ oldClock, oldTempos, newClock, newTempos, tick, from }) => {
    const { heard, player: one } = player()
    const hit = note(tick + 80, 20, 60)
    one.play(as(midiFile(oldClock, 3840, [...oldTempos, ...hit])), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND)
    // The device has just reached one second. Its next report is queued
    // but not audible, and the page has yet to draw either report.
    const channel = port(), sent = vi.spyOn(channel, 'postMessage')
    for (const at of [SECOND, SECOND + 1024]) {
      channel.onmessage?.({ data: { kind: 'place', at, where: { song: 1, frame: at } } satisfies ToPage })
    }
    one.change(as(midiFile(newClock, 3840, [...newTempos, ...hit])), { ...plain, countIn: true })
    await begun(heard, 2)
    expect(sent).toHaveBeenCalledWith(expect.objectContaining({ kind: 'play', from }), [])
    await speakers.pass(SECOND / 4)
    expect(keys()).toEqual([60])
    expect(heard.ticks.at(-1)).toBeGreaterThan(tick)
    expect(heard.failures).toEqual([])
  })

  it.each([
    { edit: 'redundant tempo markers', clock: TICKS, wish: plain,
      changes: [tempo(80, 500_000), tempo(160, 750_000), tempo(160, 500_000)] },
    { edit: 'fixed BPM matching the previous tempo', clock: TICKS, wish: { ...plain, fixedBpm: 120 },
      changes: [tempo(0, 1_000_000), tempo(120, 250_000)] },
    { edit: 'tempo on a seconds clock', clock: SMPTE_1000, wish: plain,
      changes: [tempo(0, 1_000_000), tempo(120, 250_000)] },
  ])('changes notes in place for $edit', async ({ clock, wish, changes }) => {
    const { heard, player: one } = player()
    one.play(as(midiFile(clock, 1920, note(400, 20, 60))), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    const sent = vi.spyOn(port(), 'postMessage')
    one.change(as(midiFile(clock, 1920, [...changes, ...note(400, 20, 72)])), wish)
    await vi.waitFor(() => expect(sent).toHaveBeenCalledWith(expect.objectContaining({ kind: 'change' }), []), PATIENCE)
    await speakers.pass(SECOND / 2)
    expect(keys()).toEqual([72])
    expect(heard.begins).toBe(1)
    expect(heard.failures).toEqual([])
  })

  it('finishes counting while an instrument loads and reuses the backing clip with the new clock', async () => {
    const { heard, player: one, arrive } = delayedInstrument()
    const counted = { ...plain, countIn: true }
    const clip = { sampleRate: 16, channels: [new Float32Array(64).fill(0.25)] }
    one.setBacking({ clip, points: [{ tick: 0, seconds: 0 }] })
    one.play(as(song(note(0, 20, 60))), counted, 0)
    await begun(heard)
    await speakers.pass(SECOND / 2)
    const sent = vi.spyOn(port(), 'postMessage')
    one.change(as(song([tempo(0, 1_000_000), said(0, 0xc0, 7)], note(540, 20, 72))), counted)
    await vi.waitFor(() => expect(heard.loads.at(-1)).toBe(1), PATIENCE)
    speakers.hold()
    await speakers.pass(2 * SECOND)
    speakers.arrive()
    expect(heard.ticks).toEqual([])
    arrive()
    await begun(heard, 2)
    await speakers.pass(SECOND / 4)
    speakers.picture()
    expect(keys()).toEqual([33, 33, 33, 33, 60, 72])
    expect(sent).not.toHaveBeenCalledWith(expect.objectContaining({ kind: 'backing' }), expect.anything())
    expect(one.backingTime).toBeCloseTo(heard.ticks.at(-1)! * 100 / SECOND, 2)
    expect(heard.failures).toEqual([])
  })

  it('does not restart an audible count-in when replacing the tempo clock', async () => {
    const { heard, player: one } = player()
    const counted = { ...plain, countIn: true }
    one.play(as(song(note(0, 20, 60))), counted, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    expect(keys()).toEqual([33])
    one.change(as(song([tempo(0, 1_000_000)], note(0, 20, 72))), counted)
    await begun(heard, 2)
    await speakers.pass(SECOND / 4)
    expect(keys()).toEqual([33, 72])
    expect(heard.failures).toEqual([])
  })

  it('discards a slower clock still waiting for its instrument when the edit is undone', async () => {
    const { heard, player: one, arrive } = delayedInstrument()
    one.play(as(song(note(600, 20, 60))), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    const sent = vi.spyOn(port(), 'postMessage')
    one.change(as(song([tempo(0, 1_000_000), said(0, 0xc0, 7)], note(600, 20, 72))), plain)
    await vi.waitFor(() => expect(heard.loads.at(-1)).toBe(1), PATIENCE)
    one.change(as(song(note(600, 20, 71))), plain)
    await vi.waitFor(() => expect(sent).toHaveBeenCalledWith(expect.objectContaining({ kind: 'change' }), []), PATIENCE)
    arrive()
    await speakers.pass(SECOND)
    expect(keys()).toEqual([71])
    expect(heard.begins).toBe(1)
    expect(heard.failures).toEqual([])
  })

  it.each([
    { speed: 301 }, { fixedBpm: 9 }, { fixedBpm: 301 }, { fixedBpm: 90, speed: 90 },
    { speed: 110, practice: { target: 100, step: 5, repetitions: 2 } },
  ])('rejects invalid or conflicting playback clocks $0', async setting => {
    const { heard, player: one } = player()
    one.play(as(scale), { ...plain, ...setting, repeat: { startTick: 0, endTick: TICKS } }, 0)
    await failed(heard)
    expect(heard.begins).toBe(0)
  })

  it('advances practice with no page reports and starts over when the listener seeks', async () => {
    const { heard, player: one } = player()
    const make = as(song(note(0, 10, 60)))
    const wish = { ...plain, repeat: { startTick: 0, endTick: 80 }, speed: 50,
      practice: { target: 100, step: 50, repetitions: 2 } }
    one.play(make, wish, 0)
    await begun(heard)
    await speakers.pass(4000)
    expect(heard.passes).toEqual([[50, 1]])
    speakers.hold()
    await speakers.pass(18_000)
    const at = thread.ears[0]!.struck.map(hit => hit.at)
    expect(at.map(frame => frame - at[0]!)).toEqual([0, 8000, 16_000, 20_000])
    expect(heard.passes).toEqual([[50, 1]])
    one.move(make, wish, 0)
    await begun(heard, 2)
    speakers.arrive()
    await speakers.pass(12_000)
    expect(heard.passes).toEqual([[50, 1], [50, 1], [50, 2]])
    await speakers.pass(8000)
    expect(heard.passes.at(-1)).toEqual([100, 1])
    one.stop()
    const count = keys().length
    // The page queues its stop on the open line and the port delivers it
    // asynchronously. Let that message reach the worklet before producing
    // the next block, which starts precisely on a loop boundary.
    await new Promise<void>(resolve => queueMicrotask(resolve))
    await speakers.pass(8000)
    expect(keys()).toHaveLength(count)
    expect(thread.ears[0]!.held.size).toBe(0)
    expect(speakers.awake).toBe(false)
  })

  it.each([
    { target: 101, step: 5, repetitions: 1 },
    { target: 90, step: 0, repetitions: 1 },
    { target: 90, step: 5, repetitions: 0.5 },
  ])('refuses an invalid practice request before playback begins', async practice => {
    const { heard, player: one } = player()
    one.play(as(scale), { ...plain, repeat: { startTick: 0, endTick: 480 }, practice }, 0)
    await failed(heard)
    expect(heard.failures[0]![1]).toBe(false)
    expect(heard.begins).toBe(0)
  })

  it('plays from a tick to the end, says where it is, and lets the device rest', async () => {
    const { heard, player: one } = player()
    one.play(as(scale), plain, 480)
    await begun(heard)
    await speakers.pass(2 * SECOND)
    expect(keys()).toEqual([62, 64, 65])
    expect(heard.loads).toEqual([1, 0])
    expect(heard.ends).toBe(1)
    expect(heard.ticks.length).toBeGreaterThan(20)
    expect(heard.ticks).toEqual(inOrder(heard.ticks))
    expect(heard.ticks[0]).toBeLessThan(480 + 60)
    expect(heard.ticks.at(-1)).toBeGreaterThan(1920 - 60)
    expect(speakers.awake).toBe(false)
  })

  it.each([159, 162, 163])('keeps notes, cursor and beats moving on Linux Firefox %i with blocked device queries', async major => {
    vi.stubGlobal('navigator', {
      userAgent: `Mozilla/5.0 (X11; Linux x86_64; rv:${major}.0) Gecko/20100101 Firefox/${major}.0`,
    })
    const blocked = () => { throw new Error('output clock unavailable') }
    Object.defineProperty(AudioContext.prototype, 'outputLatency', { get: blocked })
    Object.defineProperty(AudioContext.prototype, 'getOutputTimestamp', { value: blocked })
    const { heard, player: one } = player()
    one.play(as(scale), { ...plain, visualMetronome: true }, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    speakers.picture()
    expect(heard.ticks.at(-1)).toBeGreaterThan(0)
    expect(heard.pulses.map(p => p.beat)).toEqual([1])
    const from = heard.ticks.at(-1)!
    await speakers.pass(SECOND / 2)
    speakers.picture()
    expect(heard.ticks.at(-1)).toBeGreaterThan(from)
    expect(heard.pulses.map(p => p.beat)).toEqual([1, 2])
    expect(keys()).toEqual([60, 62])
    one.stop()
    const shown = heard.ticks.length
    await speakers.pass(SECOND / 2)
    expect(heard.ticks).toHaveLength(shown)
    expect(heard.pulses.map(p => p.beat)).toEqual([1, 2])
    expect(heard.failures).toEqual([])
    one.close()
  })

  it.each([
    ['X11; Linux x86_64', 153],
    ['X11; Linux x86_64', 158],
    ['X11; Linux x86_64', 164],
    ['Macintosh; Intel Mac OS X 10.15', 162],
  ] as const)('shows the device position with %s on Firefox %i', async (platform, major) => {
    vi.stubGlobal('navigator', {
      userAgent: `Mozilla/5.0 (${platform}; rv:${major}.0) Gecko/20100101 Firefox/${major}.0`,
    })
    speakers.latency = 200 * FRAMES_IN_TICK
    const { heard, player: one } = player()
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND)
    const made = speakers.contexts[0]!.frame / FRAMES_IN_TICK
    expect(made - heard.ticks.at(-1)!).toBeGreaterThan(200)
    expect(made - heard.ticks.at(-1)!).toBeLessThan(260)
  })

  it('stops, and begins the next song where it is told to', async () => {
    const { heard, player: one } = player()
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    one.stop()
    const shown = heard.ticks.length
    await speakers.pass(SECOND / 4)
    expect(heard.ticks).toHaveLength(shown)
    expect(thread.ears[0]!.held.size).toBe(0)
    expect(speakers.awake).toBe(false)

    one.play(as(scale), plain, 1440)
    await begun(heard, 2)
    await speakers.pass(SECOND / 4)
    expect(keys()).toEqual([60, 65])
    expect(Math.min(...heard.ticks.slice(shown))).toBeGreaterThanOrEqual(1440)
    expect(heard.ends).toBe(0)
    expect(thread.ears).toHaveLength(1)
  })

  it('moves, and takes nothing that is still said of the place before', async () => {
    speakers.latency = 100 * FRAMES_IN_TICK
    const { heard, player: one } = player()
    one.play(as(scale), plain, 960)
    await begun(heard)
    speakers.hold()
    await speakers.pass(SECOND / 4)
    const shown = heard.ticks.length
    one.move(as(scale), plain, 0)
    await begun(heard, 2)
    speakers.arrive()
    await speakers.pass(SECOND / 4)
    expect(heard.ticks.length).toBeGreaterThan(shown)
    expect(Math.max(...heard.ticks.slice(shown))).toBeLessThan(480)
    expect(keys()).toEqual([64, 60])
  })

  it('plays on where it is moved to just as the song ends', async () => {
    const { heard, player: one } = player()
    one.play(as(scale), plain, 1900)
    await begun(heard)
    speakers.hold()
    await speakers.pass(SECOND / 4)
    one.move(as(scale), plain, 960)
    await begun(heard, 2)
    speakers.arrive()
    await speakers.pass(2 * SECOND)
    expect(keys()).toEqual([64, 65])
    expect(heard.ends).toBe(1)
  })

  it('counts a bar before the song, again where it is moved to meanwhile, and not once the song is heard', async () => {
    const counted = { ...plain, countIn: true }
    const { heard, player: one } = player()
    const clicks = () => keys().filter(key => key === 33).length
    one.play(as(scale), counted, 0)
    await begun(heard)
    await speakers.pass(SECOND)
    expect([clicks(), heard.ticks]).toEqual([2, []])
    one.move(as(scale), counted, 480)
    await begun(heard, 2)
    await speakers.pass(2.25 * SECOND)
    expect(clicks()).toBe(6)
    expect(keys().at(-1)).toBe(62)
    one.move(as(scale), counted, 1440)
    await begun(heard, 3)
    await speakers.pass(SECOND / 4)
    expect(clicks()).toBe(6)
    expect(keys().at(-1)).toBe(65)
  })

  it('goes on in a changed song, and brings only the instrument that is new', async () => {
    const asked: string[] = []
    const { heard, player: one } = player(async ({ bank, program }) => {
      asked.push(`${bank}:${program}`)
      return { id: `${bank}:${program}`, bytes: FONT }
    })
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    one.change(as(song([said(480, 0xc0, 7)], note(0, 400, 60), note(480, 400, 72), note(1440, 400, 77))), plain)
    await vi.waitFor(() => expect(asked).toEqual(['0:0', '0:7']), PATIENCE)
    await speakers.pass(2 * SECOND)
    expect(keys()).toEqual([60, 72, 77])
    expect(heard.ticks).toEqual(inOrder(heard.ticks))
    expect([heard.begins, heard.ends]).toEqual([1, 1])
  })

  it('uses fresh wishes on a seek and hears a changed key even if the maker edits the same buffer', async () => {
    const { heard, player: one } = player()
    const buffer = scale.slice()
    const make = as(buffer)
    one.play(make, plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    one.move(make, { ...plain, speed: 50 }, 480)
    await begun(heard, 2)
    await speakers.pass(SECOND * 3 / 4)
    expect(keys()).toEqual([60, 62])
    buffer.set(song(note(0, 400, 60), note(480, 400, 62), note(960, 400, 77), note(1440, 400, 65)))
    one.move(make, plain, 960)
    await begun(heard, 3)
    await speakers.pass(2 * SECOND)
    expect(keys()).toEqual([60, 62, 77, 65])
    expect(heard.ends).toBe(1)
    expect(heard.failures).toEqual([])
  })

  it.each(['end', 'stop'])('releases the file on %s and ignores a late replacement even before decoding', async how => {
    const smf = await import('./smf')
    const reader = smf.playingMidi()
    const factory = vi.spyOn(smf, 'playingMidi').mockReturnValueOnce(reader)
    const { heard, player: one } = player()
    factory.mockRestore()
    const read = vi.spyOn(reader, 'read')
    one.play(as(scale), plain, 1440)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    const first = read.mock.results[0]!.value
    let release = (_file: Uint8Array): void => undefined
    const pending = new Promise<Uint8Array>(resolve => { release = resolve })
    const changing = vi.fn(() => pending)
    one.change(changing, plain)
    await vi.waitFor(() => expect(changing).toHaveBeenCalledOnce(), PATIENCE)
    if (how === 'stop') one.stop()
    await speakers.pass(SECOND)
    expect(heard.ends).toBe(how === 'stop' ? 0 : 1)
    release(song([said(0, 0xc0, 7)], note(0, 480, 72)))
    await speakers.pass(SECOND / 4)
    expect(read).toHaveBeenCalledOnce()
    one.play(as(scale), plain, 960)
    await begun(heard, 2)
    expect(read.mock.results[1]!.value).not.toBe(first)
    await speakers.pass(SECOND / 4)
    expect(keys()).toEqual([65, 64])
    expect(heard.failures).toEqual([])
  })

  it('does not begin to play when a song is changed or moved that does not play', async () => {
    const make = vi.fn(as(scale))
    const { heard, player: one } = player()
    one.change(make, plain)
    one.move(make, plain, 480)
    one.play(as(scale), plain, 1440)
    await begun(heard)
    await speakers.pass(SECOND)
    expect(heard.ends).toBe(1)
    one.change(make, plain)
    one.move(make, plain, 480)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([65])
    expect(make).not.toHaveBeenCalled()
  })

  it('makes one song at a time, and of those that wait only the last, which it plays from where the first was to begin', async () => {
    const made: string[] = []
    let finish = (): void => undefined
    const make = (name: string, midi: Uint8Array) => () => {
      made.push(name)
      return new Promise<Uint8Array>(resolve => (finish = () => resolve(midi)))
    }
    const { heard, player: one } = player()
    one.play(make('first', scale), plain, 1440)
    await vi.waitFor(() => expect(made).toEqual(['first']), PATIENCE)
    one.change(make('second', scale), plain)
    one.change(make('third', song(note(0, 400, 40), note(1440, 400, 77))), plain)
    finish()
    await vi.waitFor(() => expect(made).toEqual(['first', 'third']), PATIENCE)
    finish()
    await begun(heard)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([77])
    expect(heard.begins).toBe(1)
  })

  it('stays silent when it is stopped while the instruments are on their way', async () => {
    let arrive = (_font: FontFile): void => undefined
    const { heard, player: one } = player(() => new Promise(resolve => (arrive = resolve)))
    one.play(as(scale), plain, 0)
    await vi.waitFor(() => expect(heard.loads).toEqual([1]), PATIENCE)
    one.stop()
    arrive({ id: 'small', bytes: FONT })
    await vi.waitFor(() => expect(heard.loads).toEqual([1, 0]), PATIENCE)
    await speakers.pass(SECOND / 2)
    expect(keys()).toEqual([])
    expect(heard.begins).toBe(0)
    expect(speakers.awake).toBe(false)
  })

  it('says why an instrument did not come, and plays once it does', async () => {
    let there = false
    const { heard, player: one } = player(async () => {
      if (!there) throw new Error('no such instrument')
      return { id: 'small', bytes: FONT }
    })
    one.play(as(scale), plain, 0)
    await failed(heard)
    await speakers.pass(SECOND / 10)
    expect(heard.failures).toEqual([['no such instrument', false]])
    expect(heard.loads).toEqual([1, 0])
    expect(speakers.awake).toBe(false)
    there = true
    one.play(as(scale), plain, 1440)
    await begun(heard)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([65])
  })

  it('goes on with what plays when a changed song cannot be heard', async () => {
    const { heard, player: one } = player()
    one.play(as(scale), plain, 0)
    await begun(heard)
    await speakers.pass(SECOND / 4)
    one.change(async () => {
      throw new Error('two parts on one channel')
    }, plain)
    await failed(heard)
    expect(heard.failures).toEqual([['two parts on one channel', true]])
    await speakers.pass(2 * SECOND)
    expect(keys()).toEqual([60, 62, 64, 65])
    expect(heard.ends).toBe(1)
  })

  it('says that the audio thread failed, and begins with a new one', async () => {
    thread.broken = true
    const { heard, player: one } = player()
    one.play(as(scale), plain, 0)
    await failed(heard)
    expect(heard.failures).toEqual([['no arithmetic', false]])
    expect(speakers.awake).toBe(false)
    thread.broken = false
    const begins = heard.begins
    one.play(as(scale), plain, 1440)
    await begun(heard, begins + 1)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([65])
  })

  it('says that the file of the audio thread cannot be read, and asks for it again', async () => {
    const { load } = speakers
    speakers.load = async () => {
      throw new Error('not found')
    }
    const { heard, player: one } = player()
    one.play(as(scale), plain, 0)
    await failed(heard)
    expect(heard.failures).toEqual([['not found', false]])
    expect(speakers.awake).toBe(false)
    speakers.load = load
    one.play(as(scale), plain, 1440)
    await begun(heard)
    await speakers.pass(SECOND)
    expect(keys()).toEqual([65])
  })

  it('lets the device rest only when no player needs it', async () => {
    const [long, short] = [player(), player()]
    long.player.play(as(scale), plain, 0)
    short.player.play(as(scale), plain, 1440)
    await Promise.all([begun(long.heard), begun(short.heard)])
    await speakers.pass(SECOND)
    expect([long.heard.ends, short.heard.ends]).toEqual([0, 1])
    expect(speakers.contexts).toHaveLength(1)
    expect(speakers.awake).toBe(true)
    long.player.close()
    expect(speakers.awake).toBe(false)
  })
})
