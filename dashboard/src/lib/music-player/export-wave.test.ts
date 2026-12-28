import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { arithmeticOf } from './arithmetic'
import { exportWave } from './export-wave'
import { fontWith as workspaceFont } from './instruments'
import { arithmeticProgram, type FontFile } from './player'
import { readSmf } from './smf'
import { songOf, TempoMap, type Instrument } from './song'
import { Ear } from './test-support/ear'
import { meter, midiFile, note, said, smallFont, tempo } from './test-support/files'
import { waveRenderer, type WaveReply, type WaveRequest } from './wave-render'

// Vitest omits the compiled arithmetic. Keep the actual MIDI reader, rules,
// SoundFont parser, player core and encoder and make their samples measurable.
vi.mock('./arithmetic', () => ({ arithmeticOf: vi.fn() }))
vi.mock('./player', () => ({ arithmeticProgram: vi.fn() }))

const RATE = 44_100
const DIVISION = RATE / 2 // one frame per tick at 120 BPM
const TAIL = 256
const HEADER = 44
const BYTES = 4
const MAXIMUM = 32767 * 10 ** (-1 / 20)
const source = () => midiFile(DIVISION, DIVISION, note(2205, 11025, 60))
const file = () => ({ id: 'shared', bytes: smallFont([0, 0], [0, 7]) })
const signal = () => new AbortController().signal

class Samples extends Ear {
  private remaining = 0
  constructor(readonly level = 2) { super() }

  override render(left: Float32Array, right: Float32Array, at: number, frames: number): void {
    super.render(left, right, at, frames)
    if (this.held.size) this.remaining = TAIL
    for (let i = 0; i < frames; i++) {
      const amplitude = this.held.size ? this.level : this.remaining-- > 0 ? this.level / 2 : 0
      left[at + i] = amplitude
      right[at + i] = -amplitude / 2
    }
  }
}

// Cross a task boundary and actually transfer the buffers in both requests.
// The renderer and the browser host communicate with their production messages.
class LocalWorker {
  static readonly jobs: LocalWorker[] = []
  readonly receive = waveRenderer(data => {
    queueMicrotask(() => this.onmessage?.({ data }))
  })
  readonly commands: WaveRequest[] = []
  onmessage: ((event: { data: WaveReply }) => void) | null = null
  terminated = 0
  constructor() { LocalWorker.jobs.push(this) }
  postMessage(request: WaveRequest, transfer: Transferable[]) {
    const sent = structuredClone(request, { transfer })
    this.commands.push(sent)
    queueMicrotask(() => { if (!this.terminated) this.receive(sent) })
  }
  terminate() { this.terminated++ }
}

const passes: Samples[] = []
beforeEach(() => {
  LocalWorker.jobs.length = passes.length = 0
  vi.stubGlobal('Worker', LocalWorker)
  vi.mocked(arithmeticProgram).mockResolvedValue(new ArrayBuffer(8))
  vi.mocked(arithmeticOf).mockImplementation(() => {
    const samples = new Samples()
    passes.push(samples)
    return samples
  })
})
afterEach(() => {
  vi.unstubAllGlobals()
  vi.resetAllMocks()
})

async function audio(blob: Blob) {
  const raw = await blob.arrayBuffer()
  const view = new DataView(raw)
  const text = (offset: number, length: number) => new TextDecoder().decode(new Uint8Array(raw, offset, length))
  expect(blob.type).toBe('audio/wav')
  expect([text(0, 4), text(8, 8), text(36, 4)]).toEqual(['RIFF', 'WAVEfmt ', 'data'])
  expect(view.getUint32(4, true)).toBe(blob.size - 8)
  expect(view.getUint32(40, true)).toBe(blob.size - HEADER)
  expect(view.getUint32(24, true)).toBe(RATE)
  expect(view.getUint32(28, true)).toBe(RATE * BYTES)
  expect([20, 22, 32, 34].map(at => view.getUint16(at, true))).toEqual([1, 2, BYTES, 16])
  return {
    frames: (blob.size - HEADER) / BYTES,
    sample: (at: number) => [0, 2].map(channel => view.getInt16(HEADER + BYTES * at + channel, true)),
    rmsDb() {
      let energy = 0
      for (let i = HEADER; i < view.byteLength; i += 2) energy += (view.getInt16(i, true) / 32767) ** 2
      return 10 * Math.log10(energy / ((view.byteLength - HEADER) / 2))
    },
  }
}

it('prints a quiet mix at playback level and applies the same output trim in the worker', async () => {
  vi.mocked(arithmeticOf).mockImplementation(() => new Samples(0.0625))
  const render = async (gain: number, enabled = true) => audio(await exportWave(source(), async () => file(), signal(), {
    normalize: false,
    mastering: { enabled, drive: 0, compression: 0, reverb: 0, bass: 0, mid: 0, treble: 0, gain },
  }))
  const dry = await render(-6, false)
  const quiet = await render(-6)
  expect(dry.sample(2205)).toEqual([8192, -4096])
  expect(quiet.sample(2205)[0]! / dry.sample(2205)[0]!).toBeCloseTo(10 ** (-6 / 20), 3)
  expect(quiet.sample(2205)[1]! / dry.sample(2205)[1]!).toBeCloseTo(10 ** (-6 / 20), 3)
  await expect(render(Infinity)).rejects.toThrow()
})

it('preserves a processed tail in both worker passes and attenuates an unnormalized peak that would clip', async () => {
  const input = midiFile(DIVISION, 5000, note(0, 4900, 60))
  const loud = await audio(await exportWave(input, async () => file(), signal(), { normalize: false }))
  expect(loud.sample(0)[0]).toBe(32767)
  vi.mocked(arithmeticOf).mockImplementation(() => new Samples(0.1))
  const wet = await audio(await exportWave(input, async () => file(), signal(), {
    mastering: { enabled: true, drive: 0, compression: 0, reverb: 70, bass: 0, mid: 0, treble: 0, gain: 0 },
  }))
  expect(wet.frames).toBeGreaterThan(loud.frames)
  const samples = Array.from({ length: wet.frames - loud.frames }, (_, i) => wet.sample(loud.frames + i)[0]!)
  expect(samples.some(value => Math.abs(value) > 2)).toBe(true)
})

it('renders the complete performance with a measured common stereo gain, preserving both source buffers and rests', async () => {
  const midi = source(), font = file(), original = midi.slice(), cached = font.bytes.slice()
  const fontWith = vi.fn(async (_instrument: Instrument, _signal: AbortSignal) => font)
  const caller = signal()
  const progress: number[] = []
  const blob = await exportWave(midi, fontWith, caller, { onProgress: ratio => progress.push(ratio) })
  const { frames, sample } = await audio(blob)
  expect(frames).toBe(DIVISION)
  expect(sample(2204)).toEqual([0, 0])
  expect(sample(2205)).toEqual([Math.round(MAXIMUM), Math.round(-MAXIMUM / 2)])
  expect(sample(frames - 1)).toEqual([0, 0])
  expect(fontWith).toHaveBeenCalledWith({ bank: 0, program: 0 }, caller)
  expect(passes.map(pass => pass.struck.map(hit => hit.at))).toEqual([[2205], [2205]])
  expect(passes.map(pass => pass.samples)).toEqual([[256], [256]])
  expect(progress[0]).toBe(0)
  expect(progress.at(-1)).toBe(1)
  expect(progress.every((value, i) => i === 0 || value > progress[i - 1]!)).toBe(true)
  expect(LocalWorker.jobs[0]!.terminated).toBe(1)
  expect(midi).toEqual(original)
  expect(font.bytes).toEqual(cached)
})

it('prints A–B once with the note already ringing at A and a release after B, excluding an attack at B', async () => {
  const range = { startTick: 4097, endTick: 8195 }
  const midi = midiFile(DIVISION, 12_000, [
    ...note(0, range.endTick, 60), said(range.endTick, 0xc0, 7), ...note(range.endTick, 100, 60),
  ])
  const fontWith = vi.fn(async () => file())
  const result = await audio(await exportWave(midi, fontWith, signal(), { range }))
  const written = range.endTick - range.startTick
  expect(result.frames).toBe(written + TAIL)
  expect(result.sample(0)[0]).toBe(Math.round(MAXIMUM))
  expect(result.sample(written)[0]).toBeGreaterThan(0)
  expect(result.sample(result.frames - 1)).toEqual([0, 0])
  expect(fontWith).toHaveBeenCalledTimes(1)
  expect(passes.every(pass => pass.struck.length === 1 && pass.struck[0]!.at === 0)).toBe(true)
})

it('maps tempo changes to frames and spends only spare file space on the tail', async () => {
  const midi = midiFile(DIVISION, 10_000, [tempo(2000, 1_000_000), ...note(0, 10_000, 60)])
  const range = { startTick: 1000, endTick: 4000 }
  const written = 1000 + 2 * 2000
  const maxBytes = HEADER + (written + 100) * BYTES + 1
  const blob = await exportWave(midi, async () => file(), signal(), { maxBytes, range })
  const result = await audio(blob)
  expect(result.frames).toBe(written + 100)
  expect(result.sample(written)[0]).toBeGreaterThan(0)
  expect(result.sample(result.frames - 1)).toEqual([0, 0])
  expect(blob.size).toBeLessThanOrEqual(maxBytes)
})

it('keeps the held note at A after a full count-in bar at the new tempo, even inside a beat', async () => {
  const midi = midiFile(DIVISION, 4 * DIVISION, [
    ...note(0, 4 * DIVISION, 60), meter(DIVISION, 3, 3), tempo(DIVISION, 1_000_000),
  ])
  const range = { startTick: DIVISION + 2205, endTick: 2 * DIVISION + 2205 }
  const fontWith = vi.fn(async (_instrument: Instrument) => ({ id: 'both', bytes: smallFont([0, 0], [128, 0]) }))
  const printed = await audio(await exportWave(midi, fontWith, signal(), { range, countIn: true, stems: true }))
  // In 3/8 at 60 BPM each click is half a second apart.
  const lead = 3 * DIVISION
  expect(printed.frames).toBe(lead + RATE)
  expect(printed.sample(lead - 1)).toEqual([0, 0])
  expect(printed.sample(lead)[0]).toBe(Math.round(MAXIMUM))
  expect(printed.sample(printed.frames - 1)[0]).toBe(Math.round(MAXIMUM))
  expect(fontWith.mock.calls.map(([part]) => part.bank).sort()).toEqual([0, 128])
  // The warm-up and the count-in have independent clocks in both passes.
  const clocks = [[[60, 0]], [[33, 0], [33, DIVISION], [33, 2 * DIVISION]]]
  expect(passes.map(pass => pass.struck.map(hit => [hit.key, hit.at]))).toEqual([...clocks, ...clocks])
  // Live practice still shortens its last beat to reach the seek point.
  const smf = readSmf(midi)
  const live = songOf(1, smf, new TempoMap(smf.clock, smf.tempos, RATE),
    { speed: 100, metronome: false, countIn: true, repeat: null }, range.startTick)
  expect(live.countIn.end).toBe(2 * DIVISION + 4410)
})

it('lets the last click release across A without printing the omitted warm-up', async () => {
  const midi = midiFile(DIVISION, 8192, [meter(0, 1, 7), tempo(0, 250_000)])
  const drums = async () => ({ id: 'click', bytes: smallFont([128, 0]) })
  const printed = await audio(await exportWave(midi, drums, signal(), {
    range: { startTick: 4096, endTick: 8192 }, stems: true, countIn: true,
  }))
  // One 128th at 240 BPM. Its release is still ringing at the end of the count.
  const join = Math.round(RATE / 4 / 32)
  expect(printed.frames).toBe(join + 2048)
  expect(printed.sample(join - 1)[0]).toBe(Math.round(MAXIMUM / 2))
  expect(printed.sample(join)).toEqual(printed.sample(join - 1))
  expect(printed.sample(join + TAIL)).toEqual([0, 0])
})

it.each([false, true])('prints only metronome beats inside A–B through meter and tempo changes (count-in %s)', async countIn => {
  const midi = midiFile(DIVISION, 6 * DIVISION, [
    meter(2 * DIVISION, 3, 3), tempo(3 * DIVISION, 1_000_000), meter(5 * DIVISION, 5, 2),
  ])
  const range = { startTick: DIVISION / 2, endTick: 4 * DIVISION }
  const drums = async () => ({ id: 'click', bytes: smallFont([128, 0]) })
  const printed = await audio(await exportWave(midi, drums, signal(), { range, metronome: true, countIn }))
  const lead = countIn ? 4 * DIVISION : 0
  const beats = [22_050, 44_100, 55_125, 66_150, 88_200]
  const prefix = countIn ? [0, DIVISION, 2 * DIVISION, 3 * DIVISION] : []
  expect(printed.frames).toBe(lead + 110_250 - range.startTick)
  const clocks = countIn ? [beats, prefix] : [beats]
  expect(passes.map(pass => pass.struck.map(hit => hit.at))).toEqual([...clocks, ...clocks])
  for (const at of beats) {
    const frame = lead + at - range.startTick
    expect(printed.sample(frame - 1)).toEqual([0, 0])
    expect(printed.sample(frame)[0]).toBe(Math.round(MAXIMUM))
  }
})

it('aligns silent and delayed stems to the same frames and cuts only the tail beyond B', async () => {
  const range = { startTick: 2_000, endTick: 14_600 }
  const options = { range, stems: true, normalize: false, rmsDb: -18 }
  const fontWith = vi.fn(async () => file())
  const quiet = await audio(await exportWave(midiFile(DIVISION, 20_000, []), fontWith, signal(), options))
  expect(fontWith).not.toHaveBeenCalled()
  const late = midiFile(DIVISION, 20_000, note(4_097, 15_000, 60))
  const sounding = await audio(await exportWave(late, fontWith, signal(), options))
  expect(quiet.frames).toBe(12_600)
  expect(quiet.rmsDb()).toBe(-Infinity)
  expect(sounding.frames).toBe(quiet.frames)
  expect(sounding.sample(2_096)).toEqual([0, 0])
  expect(sounding.sample(2_097)[0]).toBeGreaterThan(0)
  expect(sounding.sample(quiet.frames - 1)).toEqual(sounding.sample(2_097))
  expect(sounding.rmsDb()).toBeCloseTo(-18, 2)
})

it.each([true, false])('does not raise a previous release to the peak or RMS target (peak %s)', async normalize => {
  const range = { startTick: 1000, endTick: 3000 }
  const settings = { range, stems: true, normalize, rmsDb: normalize ? undefined : -18 }
  const print = async (level: number, until: number) => {
    vi.mocked(arithmeticOf).mockImplementation(() => new Samples(level))
    const midi = midiFile(DIVISION, 4000, [
      said(0, 0x90, 60, 96), said(until, 0x90, 60, 0), ...note(range.endTick, 100, 62),
    ])
    return audio(await exportWave(midi, async () => file(), signal(), settings))
  }
  // A held sample is twice its release. The held part is outside the file.
  const residual = await print(1 / 32768, range.startTick - 1)
  expect(residual.frames).toBe(range.endTick - range.startTick)
  expect(residual.rmsDb()).toBe(-Infinity)
  const audible = await print(1 / 32, range.startTick)
  expect(audible.sample(0)).toEqual([2048, -1024])
  expect(audible.sample(TAIL)).toEqual([0, 0])
  const held = await print(1 / 32, range.endTick)
  if (normalize) expect(held.sample(0)[0]).toBe(Math.round(MAXIMUM))
  else expect(held.rmsDb()).toBeCloseTo(-18, 2)
})

it('retains the count-in and every frame of an otherwise silent stem at the file size limit', async () => {
  const midi = midiFile(DIVISION, DIVISION, [meter(0, 3, 3)])
  const drums = async () => ({ id: 'click', bytes: smallFont([128, 0]) })
  const printed = await audio(await exportWave(midi, drums, signal(), {
    range: { startTick: DIVISION / 2, endTick: DIVISION }, stems: true, countIn: true,
    maxBytes: HEADER + RATE * BYTES,
  }))
  expect(printed.frames).toBe(RATE)
  expect(printed.sample(0)[0]).toBe(Math.round(MAXIMUM))
  expect(printed.sample(3 * DIVISION / 2)).toEqual([0, 0])
  expect(printed.sample(RATE - 1)).toEqual([0, 0])
})

it('measures stereo RMS on the retained body and faded tail including leading silence', async () => {
  const end = 65_001
  const midi = midiFile(DIVISION, end, note(5_000, end - 5_000, 60))
  const printed = await audio(await exportWave(midi, async () => file(), signal(), { normalize: false, rmsDb: -18 }))
  expect(printed.frames).toBe(end + TAIL)
  expect(printed.rmsDb()).toBeCloseTo(-18, 2)
  const [left, right] = printed.sample(5_000)
  expect(right! / left!).toBeCloseTo(-0.5, 3)
  expect(printed.sample(printed.frames - 1)).toEqual([0, 0])
  expect(passes).toHaveLength(2)
})

it('uses one gain for both sides and limits peak when the requested RMS cannot fit', async () => {
  const midi = midiFile(DIVISION, RATE, note(1_000, 100, 60))
  const make = async (rmsDb: number) =>
    audio(await exportWave(midi, async () => file(), signal(), { normalize: false, rmsDb }))
  const loud = await make(0)
  expect(loud.sample(1_000)).toEqual([32767, Math.round(-32767 / 2)])
  expect(loud.rmsDb()).toBeLessThan(0)
  expect((await make(-60)).rmsDb()).toBeCloseTo(-60, 1)
})

it('rejects conflicting level modes, missing beat clocks and an oversized count-in before fetching fonts', async () => {
  const fontWith = vi.fn(async () => file())
  for (const options of [
    { rmsDb: -12 }, { normalize: true, rmsDb: -12 }, { normalize: false, rmsDb: NaN },
    { normalize: false, rmsDb: -60.1 }, { normalize: false, rmsDb: 0.1 },
    { countIn: true, maxBytes: HEADER + 5 * DIVISION * BYTES - 1 },
  ]) await expect(exportWave(source(), fontWith, signal(), options)).rejects.toThrow()
  const smpte = midiFile(0xe728, 1_000, note(0, 100, 60))
  const tinyBeat = midiFile(1, 100, [tempo(0, 1), meter(0, 255, 7)])
  for (const options of [{ metronome: true }, { countIn: true }]) {
    await expect(exportWave(smpte, fontWith, signal(), options)).rejects.toThrow()
    await expect(exportWave(tinyBeat, fontWith, signal(), options)).rejects.toThrow()
  }
  expect(fontWith).not.toHaveBeenCalled()
  expect(arithmeticProgram).not.toHaveBeenCalled()
})

it('loads a shared font only once per pass even when the same key switches instruments', async () => {
  const midi = midiFile(DIVISION, DIVISION, [
    ...note(0, 4000, 60), said(6000, 0xc0, 7), ...note(6000, 4000, 60),
  ])
  const font = file()
  const fontWith = vi.fn(async () => font)
  await exportWave(midi, fontWith, signal())
  expect(fontWith).toHaveBeenCalledTimes(2)
  expect(passes.map(pass => pass.samples)).toEqual([[256], [256]])
  expect(passes.map(pass => pass.struck.map(hit => hit.at))).toEqual([[0, 6000], [0, 6000]])
})

it('rejects malformed, silent and oversized inputs before loading any sound assets', async () => {
  const fontWith = vi.fn(async () => file())
  for (const bytes of [new Uint8Array(2), midiFile(1, 0x0fff_ffff, note(0, 1, 60)), midiFile(DIVISION, 2000, [])]) {
    await expect(exportWave(bytes, fontWith, signal())).rejects.toThrow()
  }
  for (const range of [
    { startTick: -1, endTick: 5 }, { startTick: 10, endTick: 10 }, { startTick: 2, endTick: DIVISION + 1 },
    { startTick: 1.5, endTick: 400 }, { startTick: 0, endTick: 2205 },
  ]) await expect(exportWave(source(), fontWith, signal(), { range })).rejects.toThrow()
  const maxBytes = HEADER + DIVISION * BYTES - 1
  await expect(exportWave(source(), fontWith, signal(), { maxBytes })).rejects.toThrow()
  expect(arithmeticProgram).not.toHaveBeenCalled()
  expect(fontWith).not.toHaveBeenCalled()
  expect(LocalWorker.jobs.every(job => job.terminated === 1)).toBe(true)
})

it('does not publish a broken, silent or inconsistent synthesis as a WAV', async () => {
  const run = () => exportWave(source(), async () => file(), signal())
  vi.mocked(arithmeticOf).mockReturnValueOnce(new Samples(NaN))
  await expect(run()).rejects.toThrow()
  vi.mocked(arithmeticOf).mockReturnValueOnce(new Samples(0))
  await expect(run()).rejects.toThrow()
  vi.mocked(arithmeticOf).mockReturnValueOnce(new Samples(1)).mockReturnValueOnce(new Samples(4))
  await expect(run()).rejects.toThrow()
  await expect(exportWave(source(), async () => ({ id: 'invalid', bytes: new Uint8Array(4) }), signal())).rejects.toThrow()
  vi.mocked(arithmeticProgram).mockRejectedValueOnce(new Error('no player'))
  await expect(run()).rejects.toThrow('no player')
  expect(LocalWorker.jobs.every(job => job.terminated === 1)).toBe(true)
})

it('aborts before startup and during instrument loading without transferring a late font', async () => {
  const early = new AbortController()
  early.abort()
  await expect(exportWave(source(), async () => file(), early.signal)).rejects.toMatchObject({ name: 'AbortError' })
  expect(LocalWorker.jobs).toHaveLength(0)
  let finish: (font: FontFile) => void = () => { throw new Error('not loading') }
  const wait = new Promise<FontFile>(resolve => { finish = resolve })
  const controller = new AbortController()
  const fontWith = vi.fn(() => wait)
  const job = exportWave(source(), fontWith, controller.signal)
  await vi.waitFor(() => expect(fontWith).toHaveBeenCalled())
  controller.abort()
  await expect(job).rejects.toMatchObject({ name: 'AbortError' })
  finish(file())
  await wait
  const worker = LocalWorker.jobs[0]!
  expect(worker.terminated).toBe(1)
  expect(worker.commands.map(request => request.kind)).toEqual(['score'])
  expect(arithmeticOf).not.toHaveBeenCalled()
})

it('cancels only the export request while live playback is also loading an instrument', async () => {
  const controller = new AbortController()
  const respond: Array<(answer: Response) => void> = []
  const request = vi.fn((_url: string, init: RequestInit) => new Promise<Response>((resolve, reject) => {
    respond.push(resolve)
    init.signal?.addEventListener('abort', () => reject(new DOMException('cancelled', 'AbortError')), { once: true })
  }))
  vi.stubGlobal('fetch', request)
  const playing = workspaceFont({ bank: 0, program: 7 })
  const job = exportWave(source(), workspaceFont, controller.signal)
  await vi.waitFor(() => expect(request).toHaveBeenCalledTimes(2))
  const [url, init] = request.mock.calls[1]!
  expect(url).toBe('/api/v1/music/instruments/0/0')
  expect(init.signal?.aborted).toBe(false)
  controller.abort()
  await expect(job).rejects.toMatchObject({ name: 'AbortError' })
  expect(init.signal?.aborted).toBe(true)
  expect(LocalWorker.jobs[0]!.terminated).toBe(1)
  expect(request.mock.calls[0]![1].signal?.aborted).toBe(false)
  const cached = file().bytes
  respond[0]!(new Response(new Uint8Array(cached)))
  await expect(playing).resolves.toEqual({ id: '0:7', bytes: cached })
})

it('ignores queued progress and the finished file after cancellation', async () => {
  const controller = new AbortController()
  const progress: number[] = []
  const job = exportWave(source(), async () => file(), controller.signal, {
    onProgress(ratio) {
      progress.push(ratio)
      if (ratio > 0) controller.abort()
    },
  })
  await expect(job).rejects.toMatchObject({ name: 'AbortError' })
  expect(progress).toHaveLength(2)
  expect(progress.at(-1)).toBeLessThan(1)
  expect(LocalWorker.jobs[0]!.terminated).toBe(1)
})
