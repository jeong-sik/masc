import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { apiGet } from '../../core'
import { getSingleUserToken, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { readObserverIdleTimeout } from '../../lib/observer-protocol'
import { isSseResponse, readSse, scheduleSseRetry } from '../../lib/sse-reader'
import { isJsonRecord } from '../../lib/wire-decode'

export const machineStreamSources = [
  { id: 'dos', label: 'DOS', addonId: 'dos-machine', captureKind: 'dos_capture' },
  { id: 'msx', label: 'MSX', addonId: 'msx-machine', captureKind: 'msx_capture' },
] as const

export type MachineStreamSource = typeof machineStreamSources[number]

interface Cursor {
  readonly count: number
  readonly incarnation: string
}

type Frame =
  | { readonly kind: 'no_machine' | 'unchanged' }
  | { readonly kind: 'changed'; readonly cursor: Cursor; readonly width: number; readonly height: number; readonly rgb: string }

function decodeFrame(value: unknown): Frame {
  if (isJsonRecord(value)) {
    if (value.state === 'no_machine' || value.state === 'unchanged') return { kind: value.state }
    const { state, change_count: count, incarnation, screen } = value
    if (state === 'changed' && typeof count === 'number' && Number.isSafeInteger(count) && count >= 0
      && typeof incarnation === 'string' && incarnation.length > 0 && isJsonRecord(screen)
      && screen.format === 'rgb8' && typeof screen.rgb_base64 === 'string'
      && typeof screen.width === 'number' && Number.isSafeInteger(screen.width) && screen.width > 0
      && typeof screen.height === 'number' && Number.isSafeInteger(screen.height) && screen.height > 0) {
      return { kind: state, cursor: { count, incarnation }, width: screen.width, height: screen.height, rgb: screen.rgb_base64 }
    }
  }
  throw new Error('머신 화면 응답을 읽을 수 없습니다.')
}

function drawFrame(canvas: HTMLCanvasElement, frame: Extract<Frame, { kind: 'changed' }>) {
  const raw = atob(frame.rgb)
  const { width, height } = frame
  if (raw.length !== width * height * 3) throw new Error('화면 크기와 픽셀 수가 일치하지 않습니다.')
  const context = canvas.getContext('2d')
  if (!context) throw new Error('화면을 그릴 수 없습니다.')
  const image = context.createImageData(width, height)
  for (let src = 0, dst = 0; src < raw.length; src += 3, dst += 4) {
    image.data[dst] = raw.charCodeAt(src)
    image.data[dst + 1] = raw.charCodeAt(src + 1)
    image.data[dst + 2] = raw.charCodeAt(src + 2)
    image.data[dst + 3] = 255
  }
  if (canvas.width !== width) canvas.width = width
  if (canvas.height !== height) canvas.height = height
  context.putImageData(image, 0, 0)
}

export function MachineSpectator({ source, epoch }: { source: MachineStreamSource; epoch: number }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [status, setStatus] = useState('화면 연결 중…')
  const [hasFrame, setHasFrame] = useState(false)

  useEffect(() => {
    const token = getSingleUserToken()
    if (!token) {
      setStatus('실시간 화면을 보려면 운영자 토큰으로 로그인하세요.')
      return
    }
    const worker = new AbortController()
    const { signal } = worker
    const current = () => !signal.aborted && isEpochCurrent(epoch)
    let cursor: Cursor | null = null
    let streamReady = false
    let reading = false
    let pending = false
    let retry: (() => void) | undefined

    const refresh = async () => {
      pending = true
      if (reading) return
      reading = true
      try {
        while (current() && pending) {
          pending = false
          const query = new URLSearchParams({ source_kind: source.captureKind })
          if (cursor) {
            query.set('since', String(cursor.count))
            query.set('incarnation', cursor.incarnation)
          }
          const result = await apiGet('/api/v1/lane-addons/live?' + query, { signal, cache: 'no-store', decode: decodeFrame })
          if (!current()) return
          if (!streamReady) continue
          if (!result.ok) {
            setStatus('화면 갱신에 실패했습니다. 최근 화면을 표시합니다.')
            continue
          }
          const frame = result.value
          if (frame.kind === 'no_machine') {
            cursor = null
            setHasFrame(false)
            setStatus('현재 실행 중인 머신이 없습니다.')
          } else if (frame.kind === 'changed' && canvas.current) {
            drawFrame(canvas.current, frame)
            cursor = frame.cursor
            setHasFrame(true)
            if (streamReady) setStatus('실시간 관전')
          } else if (frame.kind === 'unchanged' && cursor) {
            if (streamReady) setStatus('실시간 관전')
          }
        }
      } catch {
        if (current() && streamReady) setStatus('화면을 읽지 못했습니다. 최근 화면을 표시합니다.')
      } finally {
        reading = false
      }
    }

    const connect = async (attempt: number) => {
      if (!current()) return
      let retryAttempt = attempt + 1
      try {
        const response = await fetch(resolveWorkspaceUrl('/api/v1/play/events?machine=' + source.id), {
          signal, credentials: 'same-origin', cache: 'no-store',
          headers: { Accept: 'text/event-stream', Authorization: 'Bearer ' + token },
        })
        if (!current()) return
        if (response.status === 401 || response.status === 403) {
          setHasFrame(false)
          setStatus('머신 관전 권한을 확인하세요.')
          return
        }
        if (!isSseResponse(response)) throw new Error('Play stream unavailable')
        await readSse(response.body, (event, data) => {
          if (!current()) return
          if (event === 'unavailable') throw new Error('Machine observation unavailable')
          if (event !== 'play') return
          const value: unknown = JSON.parse(data)
          if (isJsonRecord(value) && (value.change === 'snapshot' || value.change === 'machine')) {
            streamReady = true
            retryAttempt = 0
            void refresh()
          }
        }, { signal, idleTimeoutMs: readObserverIdleTimeout(response.headers) })
      } catch {
        if (!current()) return
      }
      if (!current()) return
      streamReady = false
      setStatus('관전 연결이 끊겼습니다. 다시 연결하는 중…')
      retry = scheduleSseRetry(retryAttempt, null, () => { void connect(retryAttempt) })
    }

    void connect(0)
    return () => { worker.abort(); retry?.() }
  }, [source, epoch])

  return html`
    <div>
      <div class="wka-h">
        <span role="status" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>${status}</span>
        ${hasFrame && typeof canvas.current?.requestFullscreen === 'function' && html`
          <button type="button" class="btn-ghost" onClick=${() => {
            void canvas.current?.requestFullscreen().catch(() => {
              setStatus('전체 화면을 열지 못했습니다.')
            })
          }}>전체 화면</button>
        `}
      </div>
      <canvas ref=${canvas} hidden=${!hasFrame}
        aria-label=${source.label + ' 실시간 화면'}
        style=${{ width: '100%', height: 'auto', objectFit: 'contain', imageRendering: 'pixelated', background: 'black' }} />
    </div>
  `
}
