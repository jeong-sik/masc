import { useSignal } from '@preact/signals-react'
import { html } from '../../lib/html'
import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { getObserverSseInstanceId, observerSseInstanceId, subscribeObserverFrames } from '../../core/observer'
import { apiGet, apiMutate } from '../../core/transport'
import { formatTimeHms } from '../../lib/format-time'
import { isObserverInstance, OBSERVER_INSTANCE_HEADER, readObserverIdleTimeout } from '../../lib/observer-protocol'
import { isSseResponse, readSse, scheduleSseRetry } from '../../lib/sse-reader'
import { isJsonRecord } from '../../lib/wire-decode'
import {
  decodeActionFeed, decodeSeat, isSeatChange, screenFit, seatLine, SHOWN_ACTIONS, type ActionFeed, type Seat,
} from './machine-spectator-facts'

export const machineStreamSources = [
  { id: 'dos', label: 'DOS', addonId: 'dos-machine', captureKind: 'dos_capture' },
  { id: 'msx', label: 'MSX', addonId: 'msx-machine', captureKind: 'msx_capture' },
] as const

export type MachineStreamSource = typeof machineStreamSources[number]

type DisplayedFrame = 'empty' | 'live' | 'retained'

type Frame =
  | { readonly kind: 'no_machine'; readonly feed: ActionFeed }
  | { readonly kind: 'changed'; readonly feed: ActionFeed }

// A frame event names the screen's PNG blob and size; it carries no pixels.
function decodeFrame(value: unknown, source: MachineStreamSource): Frame {
  if (isJsonRecord(value) && value.source_kind === source.captureKind) {
    // The feed outlives an eject, so the watcher still sees who ejected.
    if (value.state === 'no_machine') return { kind: value.state, feed: decodeActionFeed(value.activity) }
    const { state, change_count: count, incarnation, screen } = value
    if (state === 'changed' && typeof count === 'number' && Number.isSafeInteger(count) && count >= 0
      && typeof incarnation === 'string' && incarnation.length > 0 && isJsonRecord(screen)
      && screen.format === 'png' && isJsonRecord(screen.png)) {
      return { kind: state, feed: decodeActionFeed(value.activity) }
    }
  }
  throw new Error('머신 화면 응답을 읽을 수 없습니다.')
}

const machineScreenPath = '/api/v1/lane-addons/live/screen.png?source_kind='

// The screen route answers the machine's current screen as image/png (#49804).
// It can be newer than the frame event that prompted the read; that picture
// is drawn as it is, and its own event follows.
async function readPicture(source: MachineStreamSource, signal: AbortSignal): Promise<ImageBitmap> {
  const response = await fetch(resolveWorkspaceUrl(machineScreenPath + source.captureKind), {
    signal, credentials: 'same-origin', cache: 'no-store',
  })
  if (!response.ok) throw new Error('머신 화면 그림을 받지 못했습니다.')
  const picture = await response.blob()
  if (picture.type !== 'image/png') throw new Error('머신 화면 그림이 PNG가 아닙니다.')
  return createImageBitmap(picture)
}

function drawFrame(canvas: HTMLCanvasElement, bitmap: ImageBitmap) {
  const { width, height } = bitmap
  const context = canvas.getContext('2d')
  if (!context) throw new Error('화면을 그릴 수 없습니다.')
  if (canvas.width !== width) canvas.width = width
  if (canvas.height !== height) canvas.height = height
  context.drawImage(bitmap, 0, 0)
}

// Key names the shared machines accept. `return` is the one both take.
const namedKeys: Record<string, string> = {
  ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right',
  Enter: 'return', Escape: 'esc', ' ': 'space', Backspace: 'backspace',
  F1: 'f1', F2: 'f2', F3: 'f3', F4: 'f4', F5: 'f5',
}
const padKeys = [['↑', 'up'], ['↓', 'down'], ['←', 'left'], ['→', 'right'],
  ['Enter', 'return'], ['Esc', 'esc'], ['Space', 'space']] as const

const UNAVAILABLE_STATUS = '현재 화면을 받아올 수 없습니다.'

// The server says why a screen cannot be shown. A stream it retired sends no
// reason, and that gets the plain sentence.
function unavailableStatus(data: string): string {
  let reason: unknown
  try {
    reason = JSON.parse(data)
  } catch {
    return UNAVAILABLE_STATUS
  }
  if (typeof reason === 'object' && reason !== null && 'detail' in reason
    && typeof reason.detail === 'string' && reason.detail !== '') {
    return UNAVAILABLE_STATUS + ' ' + reason.detail
  }
  return UNAVAILABLE_STATUS
}

export function machineKey(event: Pick<KeyboardEvent, 'key' | 'ctrlKey' | 'metaKey' | 'altKey'>): string | null {
  if (event.ctrlKey || event.metaKey || event.altKey) return null
  return namedKeys[event.key] ?? (/^[!-~]$/.test(event.key) ? event.key : null)
}

export function MachineSpectator({ source, epoch }: { source: MachineStreamSource; epoch: number }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [status, setStatus] = useState('화면 연결 중…')
  const displayedFrame = useSignal<DisplayedFrame>('empty')
  const [inputStatus, setInputStatus] = useState('')
  const [sending, setSending] = useState(false)
  const [feed, setFeed] = useState<ActionFeed>({ kind: 'none' })
  const [seat, setSeat] = useState<Seat>({ kind: 'unread' })
  const [frameWidth, setFrameWidth] = useState<number | null>(null)
  const [available, setAvailable] = useState<number | null>(null)
  const [fullscreen, setFullscreen] = useState(false)
  const stage = useRef<HTMLDivElement>(null)
  const seatReads = useRef(0)
  const seatReading = useRef(false)
  const seatAgain = useRef(false)
  const mounted = useRef(true)
  // The width the frame is drawn at now; see [screenFit].
  const shownWidth = useRef(0)
  const inFlight = useRef<string | null>(null)
  const unsent = useRef<string[]>([])
  const reportInput = (line: string) => setInputStatus(unsent.current.length === 0
    ? line
    : line + ' · 앞 입력 처리 중이라 보내지 않음: ' + unsent.current.join(' '))

  // One input at a time: a machine call runs until the guest waits for the next key.
  // An input made meanwhile is not queued, because it would reach a screen the
  // person has not seen; it is named in the status line instead.
  const sendInput = async (path: string, body: unknown, sent: string) => {
    if (!isEpochCurrent(epoch)) return
    if (inFlight.current !== null) {
      unsent.current.push(sent)
      reportInput(inFlight.current + ' 보내는 중…')
      return
    }
    inFlight.current = sent
    unsent.current = []
    setSending(true)
    reportInput(sent + ' 보내는 중…')
    try {
      const result = await apiMutate('POST', path, body, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
      if (!isEpochCurrent(epoch)) return
      reportInput(result.ok ? sent + ' 전달됨' : sent + ' 실패: ' + result.error.message)
    } catch (error) {
      if (isEpochCurrent(epoch)) {
        reportInput(sent + ' 실패: ' + (error instanceof Error ? error.message : String(error)))
      }
    } finally {
      inFlight.current = null
      setSending(false)
    }
  }
  const press = (key: string) => {
    if (displayedFrame.peek() !== 'live') return
    void sendInput('/api/v1/' + source.id + '/press', { keys: [key] }, key)
  }

  // Only DOS has a controller. Its holder is read again whenever the screen
  // moves, when the server says the controller may have changed hands, and
  // after this page lets the controller go. One read runs at a time: a GET
  // in flight answers any other GET of the same path, so a read asked for
  // meanwhile starts when it ends. A frame cleared since drops the answer.
  const readSeat = async (): Promise<void> => {
    if (source.id !== 'dos') return
    if (seatReading.current) {
      seatAgain.current = true
      return
    }
    seatReading.current = true
    const read = ++seatReads.current
    const result = await apiGet<unknown>('/api/v1/play/seat')
    seatReading.current = false
    if (!mounted.current || !isEpochCurrent(epoch)) return
    if (read === seatReads.current) setSeat(result.ok ? decodeSeat(result.value) : { kind: 'unreadable' })
    if (seatAgain.current) {
      seatAgain.current = false
      void readSeat()
    }
  }

  const releaseController = () => {
    if (displayedFrame.peek() !== 'empty') {
      void sendInput('/api/v1/dos/pass', {}, '컨트롤러 놓기').then(() => readSeat())
    }
  }

  useEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  useEffect(() => {
    if (source.id !== 'dos') return
    return subscribeObserverFrames((frame) => {
      if (isSeatChange(frame.data) && displayedFrame.peek() !== 'empty') void readSeat()
    })
  }, [source, epoch])

  useEffect(() => {
    const element = stage.current
    if (!element || typeof ResizeObserver !== 'function') return
    const observer = new ResizeObserver(([entry]) => {
      if (entry) setAvailable(Math.floor(entry.contentRect.width))
    })
    observer.observe(element)
    return () => observer.disconnect()
  }, [])

  useEffect(() => {
    const document = canvas.current?.ownerDocument
    if (!document) return
    const follow = () => setFullscreen(document.fullscreenElement === canvas.current)
    document.addEventListener('fullscreenchange', follow)
    return () => document.removeEventListener('fullscreenchange', follow)
  }, [])

  useEffect(() => {
    if (!canAccessMemberWorkspace(authSession.peek())) {
      setStatus('실시간 화면을 보려면 워크스페이스 멤버로 로그인하세요.')
      return
    }
    const controller = new AbortController()
    const { signal } = controller
    const current = () => !signal.aborted && isEpochCurrent(epoch)
    const sharedInstance = getObserverSseInstanceId()
    let instance = isObserverInstance(sharedInstance) ? sharedInstance : null
    let retry: (() => void) | undefined
    // Reading and decoding the picture are asynchronous: only the newest
    // publication may draw.
    let publication = 0
    const clearFrame = () => {
      publication += 1
      const screen = canvas.current
      if (screen) {
        screen.width = 0
        const { ownerDocument } = screen
        if (ownerDocument.fullscreenElement === screen) void ownerDocument.exitFullscreen?.().catch(() => {})
      }
      displayedFrame.value = 'empty'
      setFeed({ kind: 'none' })
      seatReads.current += 1
      setSeat({ kind: 'unread' })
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
      const headers: Record<string, string> = { Accept: 'text/event-stream' }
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
            setStatus(unavailableStatus(data))
            return
          }
          if (event !== 'machine_frame') return
          const frame = decodeFrame(JSON.parse(data), source)
          retryAttempt = 0
          if (frame.kind === 'no_machine') {
            clearFrame()
            setFeed(frame.feed)
            setStatus('현재 실행 중인 머신이 없습니다.')
          } else {
            const turn = ++publication
            const newest = () => current() && turn === publication
            void readPicture(source, signal).then((bitmap) => {
              try {
                if (!newest() || !canvas.current) return
                drawFrame(canvas.current, bitmap)
                displayedFrame.value = 'live'
                setStatus('실시간 관전')
                setFrameWidth(bitmap.width)
                setFeed(frame.feed)
                void readSeat()
              } finally {
                bitmap.close()
              }
            }).catch(() => {
              if (!newest()) return
              clearFrame()
              setStatus('화면을 읽지 못했습니다.')
            })
          }
        }, { signal, idleTimeoutMs: readObserverIdleTimeout(response.headers) })
      } catch {
        if (!current()) return
      }
      if (!current()) return
      publication += 1
      if (displayedFrame.peek() === 'live') displayedFrame.value = 'retained'
      setStatus('관전 연결이 끊겼습니다. 다시 연결하는 중…')
      retry = scheduleSseRetry(retryAttempt, null, () => { void connect(retryAttempt) })
    }

    void connect(0)
    return () => { unsubscribe(); controller.abort(); retry?.() }
  }, [source, epoch])

  const hasFrame = displayedFrame.value !== 'empty'
  const canPress = displayedFrame.value === 'live'
  const fit = available !== null && available > 0 && frameWidth !== null && frameWidth > 0
    ? screenFit(available, frameWidth, shownWidth.current) : null
  const fitWidth = fit !== null && fit.crisp ? fit.width : 0
  useEffect(() => { shownWidth.current = fitWidth }, [fitWidth])
  const holder = seatLine(seat)
  const shownFeed = feed.kind === 'unreadable' || (feed.kind === 'entries' && feed.entries.length > 0)
  return html`
    <div style=${{ display: 'grid', gap: 'var(--sp-2)' }}>
      <div className="wka-h">
        <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)' }}>
          <span aria-hidden="true" style=${{
            width: '8px', height: '8px', flex: 'none', borderRadius: 'var(--radius-circle)',
            background: canPress ? 'var(--ok)' : hasFrame ? 'var(--warn)' : 'var(--fg-3)',
          }} />
          <span role="status" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>${status}</span>
        </span>
        ${hasFrame && typeof canvas.current?.requestFullscreen === 'function' && html`
          <button type="button" className="btn-ghost" onClick=${() => {
            void canvas.current?.requestFullscreen().catch(() => {
              setStatus('전체 화면을 열지 못했습니다.')
            })
          }}>전체 화면</button>
        `}
      </div>
      <div ref=${stage} hidden=${!hasFrame}
        style=${{ background: 'black', borderRadius: 'var(--radius-sm)', overflow: 'hidden' }}>
        <canvas ref=${canvas} hidden=${!hasFrame} tabIndex=${0}
          aria-label=${source.label + ' 실시간 화면'}
          onKeyDown=${(event: ReactKeyboardEvent) => {
            if (displayedFrame.peek() !== 'live') return
            const key = machineKey(event)
            if (key === null) return
            event.preventDefault()
            if (!event.repeat) press(key)
          }}
          style=${{
            display: 'block', margin: '0 auto', height: 'auto', background: 'black',
            width: fit === null || !fit.crisp ? '100%' : fit.width + 'px',
            imageRendering: fit !== null && !fit.crisp && !fullscreen ? 'auto' : 'pixelated',
          }} />
      </div>
      ${hasFrame && holder !== null && html`
        <div style=${{ fontSize: 'var(--fs-12)' }}>${holder}</div>
      `}
      ${hasFrame && html`
        <div role="group" aria-label=${source.label + ' 키 입력'} style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
          ${padKeys.map(([label, key]) => html`
            <button key=${key} type="button" className="btn-ghost" disabled=${sending || !canPress} onClick=${() => press(key)}>${label}</button>
          `)}
          ${source.id === 'dos' && html`<button type="button" className="btn-ghost" disabled=${sending}
            onClick=${releaseController}>컨트롤러 놓기</button>`}
        </div>
        ${canPress && html`
          <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
            화면을 클릭하면 키보드로도 입력합니다.${source.id === 'dos' ? ' 누르면 DOS 컨트롤러를 쥐게 됩니다.' : ''}
          </div>
        `}
      `}
      <div aria-live="polite" style=${{ fontSize: 'var(--fs-12)' }}>${inputStatus}</div>
      ${shownFeed && html`
        <section aria-label=${source.label + ' 최근 기록'} style=${{ display: 'grid', gap: 'var(--sp-1)' }}>
          <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>최근 기록</div>
          ${feed.kind === 'entries'
            ? html`
              <ol style=${{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: '2px', fontSize: 'var(--fs-12)' }}>
                ${feed.entries.slice(0, SHOWN_ACTIONS).map((entry, index) => html`
                  <li key=${index}>
                    <time dateTime=${new Date(entry.at * 1000).toISOString()}
                      style=${{ color: 'var(--fg-3)', fontVariantNumeric: 'tabular-nums' }}>${formatTimeHms(entry.at)}</time>
                    ${' ' + entry.who + ' · ' + entry.action}
                  </li>
                `)}
              </ol>
            `
            : html`<div style=${{ fontSize: 'var(--fs-12)' }}>최근 기록을 읽지 못했습니다.</div>`}
        </section>
      `}
    </div>
  `
}
