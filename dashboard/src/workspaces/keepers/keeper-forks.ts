import { useCallback, useEffect, useRef, useState } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics, observerSseInstanceId, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync,
} from '../../core/observer'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { canAdminOperatorKeeper } from './keeper-access'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { readKeeperForks, type ForkSnapshot, type ForkView } from './keeper-forks-api'
import { elapsed, ForkDetail, ForkTimeline, showAt } from './keeper-fork-timeline'
import type { KeeperOwnership } from './types'
import './keeper-forks.css'

interface Props { keeper: string; ownership?: KeeperOwnership }

export function KeeperForks({ keeper, ownership }: Props) {
  if (!canAdminOperatorKeeper(ownership, authSession.value)) return null
  return html`<${Scope} key=${JSON.stringify([sessionEpoch.value, keeper])} keeper=${keeper} />`
}

type FetchPage = (view: ForkView, before: string | null, signal: AbortSignal) => ReturnType<typeof readKeeperForks>

function Scope({ keeper }: { keeper: string }) {
  const live = observerSseInstanceId.value
  const [scope, setScope] = useState({ key: live, instance: live })
  const pin = useCallback((instance: string) => {
    setScope(s => s.instance === null ? { ...s, instance } : s)
  }, [])
  // A delayed handshake from the HTTP page's own instance preserves
  // the selection. A different workspace discards the whole page stack.
  const current = live !== null && live !== scope.instance ? { key: live, instance: live } : scope
  if (current !== scope) setScope(current)
  return html`<${Browser} key=${current.key} initial=${current.instance} pin=${pin} keeper=${keeper} />`
}

function Browser({ keeper, initial, pin }: {
  keeper: string; initial: string | null; pin: (instance: string) => void
}) {
  const instance = useRef(initial)
  const fetchPage = useCallback<FetchPage>(async (view, before, signal) => {
    const result = await readKeeperForks(keeper, view, before, instance.current, signal)
    if (result.ok && !signal.aborted && instance.current === null) {
      instance.current = result.value.instance
      pin(result.value.instance)
    }
    return result
  }, [keeper, pin])
  const [view, setView] = useState<ForkView>('recent')
  const [pages, setPages] = useState<string[]>([])
  const before = pages.at(-1) ?? null
  const switchTo = (next: ForkView) => { setPages([]); setView(next) }
  return html`<${Page} key=${JSON.stringify([view, before])} fetchPage=${fetchPage} keeper=${keeper} view=${view}
    before=${before} switchTo=${switchTo}
    back=${() => setPages(p => p.slice(0, -1))}
    next=${(cursor: string) => setPages(p => [...p, cursor])} />`
}

// Invalidations carry no observations. Collapse a burst during IO to one
// follow-up read and never leave a hidden panel repeatedly scanning logs.
function useChanges(keeper: string, refresh: () => Promise<unknown>) {
  useEffect(() => {
    let live = true
    let reading = false
    let pending = false
    const drain = async () => {
      if (reading || document.hidden) return
      reading = true
      try {
        while (live && pending && !document.hidden) {
          pending = false
          await refresh()
        }
      } finally { reading = false }
    }
    const request = () => { pending = true; void drain() }
    const visibility = () => { if (!document.hidden) request() }
    const frames = subscribeObserverFrames(frame => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('keeper_roster_changed')) { request(); return }
      if (!topics.some(t => t === 'keeper_forks_changed' || t === 'keeper_turn_changed'
          || t === 'keeper_turn_succeeded' || t === 'keeper_row_changed')) return
      const data = isRecord(frame.data) ? frame.data : null
      const payload = isRecord(data?.params) ? data.params : data
      if (payload?.name === keeper) request()
    })
    const reconnect = subscribeObserverReconnect(request)
    const resync = subscribeObserverResync(request)
    document.addEventListener('visibilitychange', visibility)
    return () => {
      live = false
      frames(); reconnect(); resync()
      document.removeEventListener('visibilitychange', visibility)
    }
  }, [keeper, refresh])
}

const enrollment = {
  enabled: '사용 중', paused: '새 실행 일시 정지', absent: '미등록',
  unreadable: '설정 읽기 실패', unbound: 'Keeper ID 확인 필요',
} satisfies Record<ForkSnapshot['enrollment'], string>
const coverage = {
  not_needed: '', complete: '전체 턴 로그 대조', tail: '최근 턴 로그만 대조',
  partial: '일부 턴 로그는 읽지 못했습니다.', unavailable: '턴 로그를 확인할 수 없습니다.',
} satisfies Record<ForkSnapshot['turn_log'], string>

function Overview({ report }: { report: ForkSnapshot }) {
  const { outstanding: q, enrollment: status } = report
  const wait = q.waiting + q.awaiting_snapshot
  const oldest = report.first_waiting_at
  const slots = status === 'enabled' || status === 'paused' ? report.configured_slots : null
  return html`<div className="kf-stats">
    <div><span>슬롯 점유</span><strong>${q.occupied} <small>/ ${slots ?? '—'}</small></strong></div>
    <div><span>실행 대기</span><strong>${wait}</strong>
      ${oldest !== null && html`<small>최장 ${elapsed(report.sampled_at - oldest)}</small>`}
    </div>
    <div><span>결과 인계 대기</span><strong>${q.awaiting_handoff}</strong></div>
    <div data-alert=${q.held_destinations > 0}><span>대화 보류</span><strong>${q.held_destinations}</strong></div>
  </div>`
}

function Page({ keeper, view, before, switchTo, back, next, fetchPage }: {
  keeper: string; view: ForkView; before: string | null; fetchPage: FetchPage
  switchTo: (view: ForkView) => void; back: () => void; next: (cursor: string) => void
}) {
  const read = useKeeperRead(useCallback((signal: AbortSignal) =>
    fetchPage(view, before, signal), [fetchPage, view, before]), false, true, { retainOnError: false })
  useChanges(keeper, read.refresh)
  const [choice, setChoice] = useState<string | null>(null)
  const report = read.data?.report
  const selected = choice === null ? report?.rows[0] : report?.rows.find(r => r.fork_id === choice)
  const empty = report?.journal === 'absent' || (report?.rows.length === 0 && view === 'recent' && before === null)
  const cursor = report?.next_before
  return html`<section className="kp-card kf-panel" aria-label="Fork 흐름">
    <div className="kp-card-head">
      <div className="kf-head">
        <svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" aria-hidden="true">
          <path d="M4 12H20M4 12C10 12 6 4 12 4S14 12 20 12M4 12C10 12 6 20 12 20S14 12 20 12"/>
          <circle cx="4" cy="12" r="2"/><circle cx="20" cy="12" r="2"/>
        </svg>
        <h3>Fork 흐름</h3>
        ${report && html`<span className="kp-pill" data-tone=${report.enrollment === 'enabled' ? 'ok' : 'warn'}>
          ${enrollment[report.enrollment]}</span>`}
      </div>
      <div className="kf-tools">
        ${report && html`<time>${showAt(report.sampled_at)} 기준</time>`}
        <${RefreshButton} reading=${read.loading} targetLabel="Fork" onRefresh=${read.refresh} />
      </div>
    </div>
    ${(!report || read.error !== null) && html`<${KeeperReadNotice} label="Fork" read=${read} />`}
    ${report && (empty
      ? html`<p className="kp-roster-sub">${report.enrollment === 'absent'
        ? '이 Keeper에 등록된 Fork와 처리 기록이 없습니다.'
        : '아직 접수된 Fork가 없습니다.'}</p>`
      : html`
        <${Overview} report=${report} />
        <div className="kf-controls">
          <div className="kf-toggle" role="group" aria-label="분기 범위">
            <button type="button" aria-pressed=${view === 'recent'} onClick=${() => switchTo('recent')}>최근 접수</button>
            <button type="button" aria-pressed=${view === 'outstanding'} onClick=${() => switchTo('outstanding')}>
              미해결 ${report.outstanding.total}
            </button>
          </div>
          <span>이전 생애 포함 · 보류 중인 대화는 다른 항목과 겹칠 수 있습니다</span>
        </div>
        ${report.rows.length > 0 ? html`<div className="kf-split">
          <${ForkTimeline} report=${report} selected=${selected?.fork_id ?? null} select=${setChoice} />
          ${selected ? html`<${ForkDetail} row=${selected} report=${report} />`
            : html`<div className="kf-detail" role="status">선택한 분기가 이 페이지를 벗어났습니다. 목록에서 다시 선택하세요.</div>`}
        </div>` : html`<p role="status">${before !== null ? '이 페이지에 남은 분기가 없습니다.' : '미해결 분기가 없습니다.'}</p>`}
        <div className="kf-foot">
          <span>${coverage[report.turn_log]} ${report.turn_log !== 'not_needed' && '· 턴 입력은 모델의 사용이나 전송 완료를 보장하지 않습니다.'}</span>
          ${(before !== null || cursor) && html`<div className="kf-tools">
            <button type="button" className="btn-ghost" disabled=${before === null} onClick=${back}>← 이전</button>
            <button type="button" className="btn-ghost" disabled=${!cursor} onClick=${() => cursor && next(cursor)}>다음 →</button>
          </div>`}
        </div>
      `)}
    ${!report && (view !== 'recent' || before !== null) && html`<button className="btn-ghost" type="button" onClick=${() => switchTo('recent')}>최근 접수로 돌아가기</button>`}
    ${!report && read.error && view === 'recent' && html`<button type="button" className="btn-ghost" onClick=${() => switchTo('outstanding')}>미해결만 조회</button>`}
  </section>`
}
