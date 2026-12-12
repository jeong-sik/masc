import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { bindMedia, type MediaSession, type MediaView } from './addon-media'
import { AddonMediaFeedback } from './addon-media-feedback'
import type { LaneAddonInstanceRow } from './types'
import './addon-playbar.css'

interface Props {
  readonly instance: LaneAddonInstanceRow
  readonly epoch: number
}

interface Connection {
  readonly session: MediaSession
  readonly refresh: () => void
  readonly refreshIfPassive: () => void
  readonly effects: boolean
  readonly mail: boolean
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
    const session = bindMedia(instance, epoch, lifetime.signal, () => {
      disconnect()
      latest.current = null
      setConnection(null)
      setView(null)
      setReadError('플레이어 접근 권한을 확인할 수 없습니다. 권한을 확인한 뒤 새로고침해 주세요.')
    })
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
    const refreshIfPassive = () => {
      if (effects && latest.current?.passive) void refresh()
    }
    const visible = () => {
      if (document.hidden) clearTimeout(timer)
      else refreshIfPassive()
    }
    void session.describe().then(supported => {
      if (!session.current() || !supported) return
      effects = supported.effects
      setConnection({ session, refresh, refreshIfPassive, effects, mail: supported.mail })
      document.addEventListener('visibilitychange', visible)
    }).catch(error => {
      if (session.current()) setReadError(errorMessage(error))
    })
    function disconnect() {
      lifetime.abort()
      clearTimeout(timer)
      document.removeEventListener('visibilitychange', visible)
    }
    return disconnect
  }, [epoch, instance.instance_id, instance.incarnation, attempt])

  if (!connection && !readError) return null
  return html`
    <section className="addon-playbar" aria-label="PlayBar">
      <div className="addon-playbar-row">
        <strong>PlayBar · ${instance.title || instance.addon_id}</strong>
        <span role="status" className=${view?.active && !readError ? 'addon-playbar-live' : ''}>
          ${readError ? '연결 확인 필요' : view?.label ?? '방송 상태 확인'}
        </span>
        <button type="button" className="btn-ghost" onClick=${() => {
          if (connection) connection.refresh()
          else { setReadError(null); setAttempt(value => value + 1) }
        }}>${view || readError ? '새로고침' : '플레이어 열기'}</button>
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
  type Action = 'link' | 'skip' | 'stop'
  const [busy, setBusy] = useState<Action | null>(null)
  const [accepted, setAccepted] = useState<{ action: 'skip' | 'stop'; position: number | null } | null>(null)
  const [link, setLink] = useState<string | null>(null)
  const [issue, setIssue] = useState<string | null>(null)
  const inFlight = useRef<{ action: Action } | null>(null)
  const perform = async (action: Action) => {
    if (!current() || !view.active || !view.request) return
    // Stop can supersede a slow link or skip. Ignore the older reply even
    // if the listener starts another action before that reply arrives.
    if (inFlight.current && (action !== 'stop' || inFlight.current.action === 'stop')) return
    const intent = { action }
    const latest = () => inFlight.current === intent && current()
    inFlight.current = intent
    setBusy(action)
    setIssue(null)
    try {
      if (action === 'link') {
        const url = await connection.session.link(view.request)
        if (latest()) setLink(url)
      } else {
        await connection.session.control(view.request, action, view.position)
        if (latest()) {
          setAccepted({ action, position: view.position })
          if (action === 'stop') setLink(null)
        }
      }
    } catch (error) {
      if (latest()) setIssue(errorMessage(error))
    } finally {
      if (latest()) {
        inFlight.current = null
        setBusy(null)
        connection.refreshIfPassive()
      }
    }
  }
  const stopping = busy === 'stop' || accepted?.action === 'stop' || view.pending === 'stop' || view.pending === 'interrupt'
  const skipping = accepted?.action === 'skip' && accepted.position === view.position
  return html`
    ${view.phase === 'idle' && html`<p>방송을 시작한 뒤 새로고침해 주세요.</p>`}
    ${view.title && html`
      <div className="addon-playbar-now">
        <span aria-hidden="true" className="addon-disc"></span>
        <div>
          <h3>${view.title}</h3>
          ${view.current && html`<strong>${view.current.label}</strong>`}
          ${view.next && html`<p>다음 · ${view.next.label}</p>`}
        </div>
      </div>`}
    ${view.progress && html`<div className="addon-playbar-meter">
      <span>방송 순서</span>
      <progress aria-label="완료한 방송 순서" max=${view.progress.total} value=${view.progress.done} />
      <span>${view.progress.done} / ${view.progress.total}</span>
    </div>`}
    ${view.active && html`
      <div className="addon-playbar-row">
        ${!stale && !stopping && view.phase !== 'receipt_unavailable' && (link
          ? html`<a className="btn-primary" href=${link} target="_blank" rel="noreferrer noopener">청취 페이지 열기 ↗</a>`
          : html`<button type="button" className="btn-primary" disabled=${busy !== null}
              onClick=${() => void perform('link')}>청취 링크 받기</button>`)}
        ${view.current?.kind === 'music' && html`
          <button type="button" className="btn-ghost" disabled=${stale || stopping || skipping || busy !== null || view.pending !== null}
            onClick=${() => void perform('skip')}>곡 건너뛰기</button>`}
        <button type="button" className="btn-ghost" disabled=${stopping}
          onClick=${() => void perform('stop')}>${stopping ? '중지 요청됨' : '방송 중지'}</button>
      </div>
      ${view.phase === 'awaiting_listener' && html`<p>방송을 진행하는 Mac에서 청취 페이지를 열어 재생해 주세요.</p>`}
      ${!(connection.effects && view.passive) && html`<p>수동 갱신 · 조작 후 새로고침으로 결과를 확인하세요.</p>`}
    `}
    ${issue && html`<p role="alert">${issue}</p>`}
    ${connection.mail && view.request && html`
      <${AddonMediaFeedback} request=${view.request} session=${connection.session}
        current=${current} refresh=${connection.refresh} refreshIfPassive=${connection.refreshIfPassive} page=${view.mail}
        live=${view.active && !stopping} disabled=${stale || view.phase === 'receipt_unavailable'} />
    `}
  `
}
