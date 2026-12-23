/**
 * Fork & Walk status of the whole fleet, backed by Relay `Query.keeperForksFleet`.
 * It stands folded and reads when somebody opens it.
 */

import { useCallback, useEffect, useId, useRef, useState } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { isEpochCurrent, sessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { formatUnixTs } from '../infra/types'
import {
  fetchKeeperForksFleetRelay,
  type KeeperForkFleetView,
  type KeeperForksFleetSnapshot,
} from './keeper-forks-fleet-relay'
import './keeper-forks-fleet-strip.css'

const ROWS_PER_KEEPER = 8

function journalLabel(journal: string): string {
  if (journal === 'present') return '기록 있음'
  if (journal === 'absent') return '기록 없음'
  return journal
}

function ForksFleet() {
  const epoch = sessionEpoch.value
  const [view, setView] = useState<KeeperForkFleetView>('RECENT')
  const [snapshot, setSnapshot] = useState<KeeperForksFleetSnapshot | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const abortRef = useRef<AbortController | null>(null)

  const load = useCallback(async () => {
    abortRef.current?.abort()
    const controller = new AbortController()
    abortRef.current = controller
    setLoading(true)
    setError(null)
    const res = await fetchKeeperForksFleetRelay(
      { view, limitPerKeeper: ROWS_PER_KEEPER },
      { signal: controller.signal },
    )
    if (controller.signal.aborted || !isEpochCurrent(epoch)) return
    setLoading(false)
    if (!res.ok) {
      setError(res.error.message)
      return
    }
    setSnapshot(res.value)
  }, [epoch, view])

  useEffect(() => {
    void load()
    return () => abortRef.current?.abort()
  }, [load])

  const summaryStats = [
    { id: 'occupied', label: '실행 중', value: snapshot?.totalOccupied ?? null, tone: 'info' },
    { id: 'waiting', label: '대기 중', value: snapshot?.totalWaiting ?? null, tone: undefined },
    { id: 'handoff', label: '인계 대기', value: snapshot?.totalAwaitingHandoff ?? null, tone: 'warn' },
    { id: 'held', label: '보류 대상', value: snapshot?.totalHeldDestinations ?? null, tone: 'err' },
  ] as const

  return html`
    <div className="kp-forks-head">
      <span className="mono tnum kp-forks-quiet">
        ${snapshot && `관측 시각 ${formatUnixTs(snapshot.sampledAt)} · Keeper ${snapshot.keepers.length}개`}
      </span>
      <div className="kp-forks-views">
        <div role="group" aria-label="Fork·Walk 조회 범위" className="kp-forks-views">
          <button
            type="button"
            data-testid="forks-fleet-view-RECENT"
            className=${view === 'RECENT' ? 'btn-primary btn-compact' : 'btn-ghost btn-compact'}
            aria-pressed=${view === 'RECENT' ? 'true' : 'false'}
            onClick=${() => setView('RECENT')}
          >
            최근
          </button>
          <button
            type="button"
            data-testid="forks-fleet-view-OUTSTANDING"
            className=${view === 'OUTSTANDING' ? 'btn-primary btn-compact' : 'btn-ghost btn-compact'}
            aria-pressed=${view === 'OUTSTANDING' ? 'true' : 'false'}
            onClick=${() => setView('OUTSTANDING')}
          >
            진행·대기 중
          </button>
        </div>
        <button type="button" className="btn-ghost btn-compact" aria-label="Fork·Walk 새로고침" disabled=${loading} onClick=${() => void load()}>
          새로고침
        </button>
      </div>
    </div>

    <div className="kp-forks-stats">
      ${summaryStats.map((stat) => html`
        <div key=${stat.id} className="kp-forks-box" data-testid=${`forks-fleet-stat-${stat.id}`}>
          <span className="kp-forks-quiet">${stat.label}</span>
          <span className="mono tnum kp-forks-number" data-tone=${stat.value ? stat.tone : undefined}>
            ${stat.value === null ? '—' : stat.value}
          </span>
        </div>
      `)}
    </div>

    ${snapshot && snapshot.degradedKeepers.length > 0 && html`
      <div role="status" className="kp-forks-degraded" data-testid="keeper-forks-fleet-degraded">
        일부 Keeper 기록을 읽지 못했습니다: ${snapshot.degradedKeepers.join(' · ')}
      </div>
    `}

    ${error !== null && html`
      <div className="ap-error" role="status" data-testid="keeper-forks-fleet-error">
        Fork·Walk 현황을 읽지 못했습니다: ${error}
      </div>
    `}

    ${loading && snapshot === null
      ? html`<div role="status" className="kp-forks-quiet"><${InlineSpinner} /> Fork·Walk 현황을 읽는 중입니다.</div>`
      : snapshot && snapshot.keepers.length === 0
        ? html`<div className="dtable-absent" data-testid="keeper-forks-fleet-empty">표시할 Keeper가 없습니다.</div>`
        : snapshot && html`
          <div className="kp-forks-keepers">
            ${snapshot.keepers.map((k) => html`
              <article key=${k.keeper} className="kp-forks-box" data-testid="keeper-forks-fleet-card" data-keeper=${k.keeper}>
                <div className="kp-forks-keeper">
                  <a
                    href=${`#/keepers/${encodeURIComponent(k.keeper)}`}
                    className="mono"
                    data-testid=${`forks-fleet-link-${k.keeper}`}
                  >
                    ${k.keeper}
                  </a>
                  <span className="kp-forks-quiet">${journalLabel(k.journal)}</span>
                </div>
                <div className="mono tnum kp-forks-counts">
                  <span>실행 ${k.occupied}</span>
                  <span>대기 ${k.waiting + k.awaitingSnapshot}</span>
                  <span>인계 ${k.awaitingHandoff}</span>
                  <span>보류 ${k.heldDestinations}</span>
                </div>
                ${k.firstWaitingAt !== null && html`
                  <div className="mono tnum kp-forks-quiet">최초 대기 ${formatUnixTs(k.firstWaitingAt)}</div>
                `}
                ${k.rows.length > 0 && html`
                  <ul className="kp-forks-rows">
                    ${k.rows.slice(0, 3).map((r) => html`
                      <li key=${r.forkId} className="mono" data-held=${r.held ? 'true' : undefined}>
                        <span>${r.kind} · ${r.phase}${r.result ? ` → ${r.result}` : ''}</span>
                        ${r.held && html`<span>보류</span>`}
                      </li>
                    `)}
                  </ul>
                `}
              </article>
            `)}
          </div>
        `}
  `
}

export function KeeperForksFleetStrip() {
  const id = useId()
  const [isOpen, setIsOpen] = useState(false)
  return html`
    <section className="ap-disclosure kp-forks" data-testid="keeper-forks-fleet-strip" aria-label="Fork·Walk 현황">
      <button
        type="button" className="ap-disclosure-trigger" aria-expanded=${isOpen ? 'true' : 'false'} aria-controls=${id}
        onClick=${() => setIsOpen(!isOpen)}
      >
        Fork·Walk 현황
        <${ShellIcon} name="chevron" />
      </button>
      <div id=${id} hidden=${!isOpen}>
        ${isOpen && html`<div className="ap-disclosure-body"><${ForksFleet} /></div>`}
      </div>
    </section>
  `
}
