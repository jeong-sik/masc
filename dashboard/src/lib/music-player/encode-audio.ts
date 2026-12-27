import type { AudioTarget, EncodeJob, EncodeReply } from './audio-codec'

/** Keep the original WAV available to the caller. A retry has its own
 * codec instance and can never receive a previous worker's output. */
export function encodeAudio(wave: Blob, format: AudioTarget, signal: AbortSignal, progress: (ratio: number) => void): Promise<Blob> {
  return new Promise((resolve, reject) => {
    let worker: Worker | null = null
    function close() {
      signal.removeEventListener('abort', abort)
      worker?.terminate()
      worker = null
    }
    function fail(reason: unknown) {
      close()
      reject(reason instanceof Error ? reason : new Error(String(reason)))
    }
    function abort() {
      close()
      reject(new DOMException('오디오 변환을 취소했습니다.', 'AbortError'))
    }
    if (signal.aborted) return abort()
    try {
      if (typeof Worker === 'undefined') throw new Error('이 브라우저에서 오디오 변환을 시작할 수 없습니다.')
      worker = new Worker(new URL('./audio-codec-worker.ts', import.meta.url), { type: 'module' })
      signal.addEventListener('abort', abort, { once: true })
      worker.onerror = event => {
        event.preventDefault()
        fail(new Error(event.message || '오디오 변환을 시작할 수 없습니다.'))
      }
      worker.onmessageerror = () => fail(new Error('오디오 파일을 읽지 못했습니다.'))
      worker.onmessage = ({ data }: MessageEvent<EncodeReply>) => {
        if (!worker) return
        try {
          switch (data.kind) {
            case 'progress':
              progress(data.ratio)
              return
            case 'failed':
              fail(new Error(data.message))
              return
            case 'complete':
              if (!data.blob.size) throw new Error('오디오 변환 결과가 비었습니다.')
              progress(1)
              close()
              resolve(data.blob)
              return
            default:
              return data satisfies never
          }
        } catch (error) { fail(error) }
      }
      progress(0)
      if (!signal.aborted) worker.postMessage({ wave, format } satisfies EncodeJob)
    } catch (error) { fail(error) }
  })
}
