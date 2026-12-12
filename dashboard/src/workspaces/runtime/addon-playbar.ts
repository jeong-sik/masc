import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { bindMedia, type MediaSession, type MediaView } from './addon-media'
import type { LaneAddonInstanceRow } from './types'
import './addon-playbar.css'

interface Props {
  readonly instance: LaneAddonInstanceRow
  readonly epoch: number
}

interface Connection {
  readonly session: MediaSession
  readonly refresh: () => void
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : '플레이어의 응답을 확인할 수 없습니다.'
}

/** Mounted only for the chosen live instance, keyed by session and incarnation. */
export function AddonPlaybar({ instance, epoch }: Props) {
  const [view, setView] = useState<MediaView | null>(null)
  const [connection, setConnection] = useState<Connection | null>(null)
  const [readError, setReadError] = useState<string | null>(null)
  const [attempt, setAttempt] = useState(0)
  const latest = useRef<MediaView | null>(null)
  useLayoutEffect(() => {
    const lifetime = new AbortController()
    const session = bindMedia(instance, epoch, lifetime.signal)
    if (!session) return
    let effects = false
    let generation = 0
    let timer: ReturnType<typeof setTimeout> | undefined
    const refresh = async () => {
      clearTimeout(timer)
      if (!session.current() || document.hidden) return
      const turn = ++generation
      try {
        const fresh = await session.read()
        if (!session.current() || generation !== turn) return
        latest.current = fresh
        setView(fresh)
        setReadError(null)
        // Lane observations omit private playback details. Refresh only the
        // visible, selected live player and never overlap periodic reads.
        if (effects && fresh.passive && fresh.active && !document.hidden) timer = setTimeout(() => void refresh(), 2000)
      } catch (error) {
        if (session.current() && generation === turn) setReadError(errorMessage(error))
      }
    }
    const visible = () => {
      if (document.hidden) clearTimeout(timer)
      else if (effects && (latest.current === null || latest.current.passive)) void refresh()
    }
    void session.describe().then(supported => {
      if (!session.current() || !supported) return
      effects = supported.effects
      setConnection({ session, refresh })
      document.addEventListener('visibilitychange', visible)
      if (effects && !document.hidden) void refresh()
    }).catch(error => {
      if (session.current()) setReadError(errorMessage(error))
    })
    return () => {
      lifetime.abort()
      clearTimeout(timer)
      document.removeEventListener('visibilitychange', visible)
    }
  }, [epoch, instance.instance_id, instance.incarnation, attempt])

  if (!connection && !readError) return null
  return html`
    <section className="addon-playbar" aria-label="PlayBar">
      <div className="addon-playbar-row">
        <strong>PlayBar</strong>
        <span role="status" className=${view?.active && !readError ? 'addon-playbar-live' : ''}>
          ${readError ? '연결 확인 필요' : view?.label ?? '새로고침으로 방송 상태 확인'}
        </span>
        <button type="button" className="btn-ghost" onClick=${() => {
          if (connection) connection.refresh()
          else { setReadError(null); setAttempt(value => value + 1) }
        }}>새로고침</button>
      </div>
      ${readError && html`<p role="alert">${readError}</p>`}
      ${view && connection && html`
        <${Episode} key=${view.request}
          view=${view} connection=${connection} stale=${readError !== null}
          current=${() => latest.current?.request === view.request && connection.session.current()} />
      `}
    </section>
  `
}

interface EpisodeProps {
  readonly view: MediaView
  readonly connection: Connection
  readonly stale: boolean
  readonly current: () => boolean
}

function Episode({ view, connection, stale, current }: EpisodeProps) {
  const [busy, setBusy] = useState(false)
  const [link, setLink] = useState<string | null>(null)
  const [issue, setIssue] = useState<string | null>(null)
  const inFlight = useRef(false)
  const perform = async (action: 'link' | 'skip' | 'stop') => {
    if (inFlight.current || !current() || !view.active || !view.request) return
    inFlight.current = true
    setBusy(true)
    setIssue(null)
    try {
      if (action === 'link') {
        const url = await connection.session.link(view.request)
        if (current()) setLink(url)
      } else {
        await connection.session.control(view.request, action, view.position)
      }
    } catch (error) {
      if (current()) setIssue(errorMessage(error))
    } finally {
      if (current()) {
        inFlight.current = false
        setBusy(false)
        connection.refresh()
      }
    }
  }
  const stopping = view.pending === 'stop' || view.pending === 'interrupt'
  return html`
    ${view.title && html`<h3>${view.title}</h3>`}
    ${view.phase === 'idle' && html`<p>방송을 시작한 뒤 새로고침해 주세요.</p>`}
    ${view.current && html`<div className="addon-playbar-now">
      <strong>${view.current.label}</strong>
      ${view.next && html`<span>다음 · ${view.next.label}</span>`}
    </div>`}
    ${view.progress && html`<div className="addon-playbar-meter">
      <progress aria-label="완료한 방송 순서" max=${view.progress.total} value=${view.progress.done} />
      <span>${view.progress.done} / ${view.progress.total}</span>
    </div>`}
    ${view.active && html`
      <div className="addon-playbar-row">
        ${!stale && !stopping && view.phase !== 'receipt_unavailable' && (link
          ? html`<a className="btn-primary" href=${link} target="_blank" rel="noreferrer noopener">청취 페이지 열기 ↗</a>`
          : html`<button type="button" className="btn-primary" disabled=${busy}
              onClick=${() => void perform('link')}>청취 링크 받기</button>`)}
        ${view.current?.kind === 'music' && html`
          <button type="button" className="btn-ghost" disabled=${stale || busy || view.pending !== null}
            onClick=${() => void perform('skip')}>곡 건너뛰기</button>`}
        <button type="button" className="btn-ghost" disabled=${busy || stopping}
          onClick=${() => void perform('stop')}>${stopping ? '중지 요청됨' : '방송 중지'}</button>
      </div>
      ${view.phase === 'awaiting_listener' && html`<p>방송을 진행하는 Mac에서 청취 페이지를 열어 재생해 주세요.</p>`}
    `}
    ${issue && html`<p role="alert">${issue}</p>`}
  `
}
