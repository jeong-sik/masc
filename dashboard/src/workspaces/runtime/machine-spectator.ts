import { html } from 'htm/preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { getSingleUserToken, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { getObserverSseInstanceId, observerSseInstanceId } from '../../core/observer'
import { isObserverInstance, OBSERVER_INSTANCE_HEADER, readObserverIdleTimeout } from '../../lib/observer-protocol'
import { isSseResponse, readSse, scheduleSseRetry } from '../../lib/sse-reader'
import { isJsonRecord } from '../../lib/wire-decode'

export const machineStreamSources = [
  { id: 'dos', label: 'DOS', addonId: 'dos-machine', captureKind: 'dos_capture' },
  { id: 'msx', label: 'MSX', addonId: 'msx-machine', captureKind: 'msx_capture' },
] as const

export type MachineStreamSource = typeof machineStreamSources[number]

type Frame =
  | { readonly kind: 'no_machine' }
  | { readonly kind: 'changed'; readonly width: number; readonly height: number; readonly rgb: string }

function decodeFrame(value: unknown, source: MachineStreamSource): Frame {
  if (isJsonRecord(value) && value.source_kind === source.captureKind) {
    if (value.state === 'no_machine') return { kind: value.state }
    const { state, change_count: count, incarnation, screen } = value
    if (state === 'changed' && typeof count === 'number' && Number.isSafeInteger(count) && count >= 0
      && typeof incarnation === 'string' && incarnation.length > 0 && isJsonRecord(screen)
      && screen.format === 'rgb8' && typeof screen.rgb_base64 === 'string'
      && typeof screen.width === 'number' && Number.isSafeInteger(screen.width) && screen.width > 0
      && typeof screen.height === 'number' && Number.isSafeInteger(screen.height) && screen.height > 0) {
      return { kind: state, width: screen.width, height: screen.height, rgb: screen.rgb_base64 }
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
    const controller = new AbortController()
    const { signal } = controller
    const current = () => !signal.aborted && isEpochCurrent(epoch)
    const sharedInstance = getObserverSseInstanceId()
    let instance = isObserverInstance(sharedInstance) ? sharedInstance : null
    let retry: (() => void) | undefined
    const clearFrame = () => {
      const screen = canvas.current
      if (screen) {
        screen.width = 0
        const { ownerDocument } = screen
        if (ownerDocument.fullscreenElement === screen) void ownerDocument.exitFullscreen?.().catch(() => {})
      }
      setHasFrame(false)
    }
    const stopForScopeChange = () => {
      clearFrame()
      setStatus('워크스페이스 연결을 확인할 수 없습니다. 관전을 다시 여세요.')
      controller.abort()
      retry?.()
    }
    const unsubscribe = observerSseInstanceId.subscribe((observed) => {
      // A transport gap clears the shared signal temporarily. It does not
      // release this viewer's pin or authorize a replacement workspace.
      if (!current() || !isObserverInstance(observed)) return
      if (instance !== null && instance !== observed) stopForScopeChange()
      else instance = observed
    })

    const connect = async (attempt: number) => {
      if (!current()) return
      let retryAttempt = attempt + 1
      const headers: Record<string, string> = { Accept: 'text/event-stream', Authorization: 'Bearer ' + token }
      if (instance !== null) headers[OBSERVER_INSTANCE_HEADER] = instance
      try {
        const response = await fetch(resolveWorkspaceUrl('/api/v1/machines/stream?machine=' + source.id), {
          signal, credentials: 'same-origin', cache: 'no-store', headers,
        })
        const isStream = isSseResponse(response)
        if (!current()) {
          if (isStream) void response.body.cancel().catch(() => {})
          return
        }
        if (response.status === 401 || response.status === 403) {
          clearFrame()
          setStatus('머신 관전 권한을 확인하세요.')
          return
        }
        if (response.status === 409) {
          stopForScopeChange()
          return
        }
        if (!isStream) throw new Error('Machine stream unavailable')
        const responseInstance = response.headers.get(OBSERVER_INSTANCE_HEADER)
        if (!isObserverInstance(responseInstance) || (instance !== null && responseInstance !== instance)) {
          void response.body.cancel().catch(() => {})
          stopForScopeChange()
          return
        }
        instance = responseInstance
        await readSse(response.body, (event, data) => {
          if (!current()) return
          if (event === 'unavailable') {
            clearFrame()
            setStatus('현재 화면을 받아올 수 없습니다.')
            return
          }
          if (event !== 'machine_frame') return
          const frame = decodeFrame(JSON.parse(data), source)
          retryAttempt = 0
          if (frame.kind === 'no_machine') {
            clearFrame()
            setStatus('현재 실행 중인 머신이 없습니다.')
          } else if (canvas.current) {
            drawFrame(canvas.current, frame)
            setHasFrame(true)
            setStatus('실시간 관전')
          }
        }, { signal, idleTimeoutMs: readObserverIdleTimeout(response.headers) })
      } catch {
        if (!current()) return
      }
      if (!current()) return
      setStatus('관전 연결이 끊겼습니다. 다시 연결하는 중…')
      retry = scheduleSseRetry(retryAttempt, null, () => { void connect(retryAttempt) })
    }

    void connect(0)
    return () => { unsubscribe(); controller.abort(); retry?.() }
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
