import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { arithmeticOf } from './arithmetic'
import { exportWave } from './export-wave'
import { fontWith as workspaceFont } from './instruments'
import { arithmeticProgram, type FontFile } from './player'
import type { Instrument } from './song'
import { Ear } from './test-support/ear'
import { midiFile, note, said, smallFont, tempo } from './test-support/files'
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
