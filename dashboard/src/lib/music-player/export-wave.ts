import { arithmeticProgram, type FontFile } from './player'
import type { Instrument, TickRange } from './song'
import type { WaveReply, WaveRequest } from './wave-render'
import type { Mastering } from './mastering'

export interface WaveOptions {
  /** Once, in the original MIDI ticks. B is the first excluded tick. */
  readonly range?: TickRange | null
  readonly mastering?: Mastering | null
  readonly normalize?: boolean
  /** Includes the 44-byte header and any release tail. */
  readonly maxBytes?: number
  readonly onProgress?: (ratio: number) => void
}

type FontWith = (instrument: Instrument, signal: AbortSignal) => Promise<FontFile>

/** The source is the editor's current MIDI mix. No practice audio, click or
 * loop state enters the worker. Its only instrument source is the player's. */
export function exportWave(bytes: Uint8Array, fontWith: FontWith, signal: AbortSignal,
  { range, maxBytes, onProgress, mastering, normalize }: WaveOptions = {}): Promise<Blob> {
  return new Promise((resolve, reject) => {
    let worker: Worker | null = null
    const close = () => {
      signal.removeEventListener('abort', abort)
      worker?.terminate()
      worker = null
    }
    const fail = (error: unknown) => {
      close()
      reject(error instanceof Error ? error : new Error(String(error)))
    }
    function abort() {
      close()
      reject(new DOMException('WAV 내보내기를 취소했습니다.', 'AbortError'))
    }
    function send(request: WaveRequest, transfer: Transferable[]) {
      worker?.postMessage(request, transfer)
    }
    async function prepare(instruments: readonly Instrument[]) {
      const program = await arithmeticProgram()
      if (!worker) return
      const fonts = new Map<string, Uint8Array>(), ids: string[] = []
      const transfer: Transferable[] = []
      for (const instrument of instruments) {
        const font = await fontWith(instrument, signal)
        // The live player may still be using the same cached bytes.
        if (!worker) return
        if (!font.id || !font.bytes.byteLength) throw new Error('비어 있는 악기 음원은 사용할 수 없습니다.')
        if (!fonts.has(font.id)) {
          const copy = new Uint8Array(font.bytes)
          fonts.set(font.id, copy)
          transfer.push(copy.buffer)
        }
        ids.push(font.id)
      }
      send({ kind: 'render', program, fonts, ids }, transfer)
    }
    if (signal.aborted) return abort()
    try {
      if (typeof Worker === 'undefined') throw new Error('이 브라우저에서는 WAV 변환 작업을 시작할 수 없습니다.')
      worker = new Worker(new URL('./export-wave-worker.ts', import.meta.url), { type: 'module' })
      signal.addEventListener('abort', abort, { once: true })
      worker.onerror = event => {
        event.preventDefault()
        fail(new Error(event.message || 'WAV를 만드는 작업을 시작할 수 없습니다.'))
      }
      worker.onmessageerror = () => fail(new Error('WAV 데이터를 읽지 못했습니다.'))
      worker.onmessage = ({ data }: MessageEvent<WaveReply>) => {
        if (!worker) return
        try {
          switch (data.kind) {
            case 'instruments':
              void prepare(data.instruments).catch(fail)
              return
            case 'progress':
              onProgress?.(data.ratio)
              return
            case 'complete':
              onProgress?.(1)
              close()
              resolve(data.blob)
              return
            case 'failed':
              fail(new Error(data.message))
              return
            default:
              return data satisfies never
          }
        } catch (error) { fail(error) }
      }
      onProgress?.(0)
      if (signal.aborted) return
      const copy = new Uint8Array(bytes)
      send({ kind: 'score', bytes: copy, range, maxBytes, mastering, normalize }, [copy.buffer])
    } catch (error) { fail(error) }
  })
}
