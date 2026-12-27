import { afterEach, beforeEach, expect, vi } from 'vitest'
import { arithmeticOf } from '../arithmetic'
import { arithmeticProgram } from '../player'
import { waveRenderer, type WaveReply, type WaveRequest } from '../wave-render'
import { Ear } from './ear'
import { midiFile, note, smallFont } from './files'

export const RATE = 44_100
export const DIVISION = RATE / 2 // one frame per tick at 120 BPM
export const TAIL = 256
export const HEADER = 44
export const BYTES = 4
export const MAXIMUM = 32767 * 10 ** (-1 / 20)
export const source = () => midiFile(DIVISION, DIVISION, note(2205, 11025, 60))
export const file = () => ({ id: 'shared', bytes: smallFont([0, 0], [0, 7]) })
export const signal = () => new AbortController().signal

export class Samples extends Ear {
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
export class LocalWorker {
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

export function useWaveWorker() {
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
  return passes
}

export async function audio(blob: Blob) {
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
