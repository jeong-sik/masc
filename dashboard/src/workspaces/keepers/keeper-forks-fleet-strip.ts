/**
 * Fleet-wide Fork & Walk status strip backed by Relay `Query.keeperForksFleet`.
 */

import { useCallback, useEffect, useRef, useState } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { isEpochCurrent, sessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { formatUnixTs } from '../infra/types'
import {
  fetchKeeperForksFleetRelay,
  type KeeperForkFleetView,
  type KeeperForksFleetSnapshot,
} from './keeper-forks-fleet-relay'

function journalLabel(journal: string): string {
  if (journal === 'present') return '기록 있음'
  if (journal === 'absent') return '기록 없음'
  return journal
}

export function KeeperForksFleetStrip({ limitPerKeeper = 8 }: { limitPerKeeper?: number }) {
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
      { view, limitPerKeeper },
      { signal: controller.signal },
    )
    if (controller.signal.aborted || !isEpochCurrent(epoch)) return
    setLoading(false)
    if (!res.ok) {
      setError(res.error.message)
      return
    }
    setSnapshot(res.value)
  }, [epoch, limitPerKeeper, view])

  useEffect(() => {
    void load()
    return () => abortRef.current?.abort()
  }, [load])

  const summaryStats = [
    { id: 'occupied', label: '실행 중', value: snapshot?.totalOccupied ?? null, tone: 'var(--info-fg)' },
    { id: 'waiting', label: '대기 중', value: snapshot?.totalWaiting ?? null, tone: 'var(--fg-1)' },
    { id: 'handoff', label: '인계 대기', value: snapshot?.totalAwaitingHandoff ?? null, tone: 'var(--warn-fg)' },
    { id: 'held', label: '보류 대상', value: snapshot?.totalHeldDestinations ?? null, tone: 'var(--err-fg)' },
  ] as const

  return html`
    <section
      className="wka-card"
      data-testid="keeper-forks-fleet-strip"
      aria-label="Fork·Walk 플릿 현황"
      style=${{ display: 'grid', gap: 'var(--sp-3)', minWidth: 0 }}
    >
      <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
        <div style=${{ display: 'grid', gap: '2px' }}>
          <h2 style=${{ margin: 0, fontSize: 'var(--fs-14)' }}>Fork·Walk 플릿 현황</h2>
          ${snapshot && html`
            <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
              관측 시각 ${formatUnixTs(snapshot.sampledAt)} · Keeper ${snapshot.keepers.length}개
            </span>
          `}
        </div>
        <div style=${{ display: 'flex', gap: 'var(--sp-1)', alignItems: 'center', flexWrap: 'wrap' }}>
          <div role="group" aria-label="Fork·Walk 조회 범위" style=${{ display: 'flex', gap: 'var(--sp-1)' }}>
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
          <button type="button" className="btn-ghost btn-compact" disabled=${loading} onClick=${() => void load()}>
            새로고침
          </button>
        </div>
      </div>

      <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(120px, 1fr))', gap: 'var(--sp-2)' }}>
        ${summaryStats.map((stat) => html`
          <div
            key=${stat.id}
            data-testid=${`forks-fleet-stat-${stat.id}`}
            style=${{
              background: 'var(--bg-2)',
              borderRadius: 'var(--radius-sm)',
              padding: 'var(--sp-2)',
              display: 'grid',
              gap: '2px',
            }}
          >
            <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${stat.label}</span>
            <span className="mono tnum" style=${{ fontSize: 'var(--fs-16)', fontWeight: 600, color: stat.value && stat.value > 0 ? stat.tone : 'var(--fg-1)' }}>
              ${stat.value === null ? '—' : stat.value}
            </span>
          </div>
        `)}
      </div>

      ${snapshot && snapshot.degradedKeepers.length > 0 && html`
        <div role="status" data-testid="keeper-forks-fleet-degraded" style=${{ fontSize: 'var(--fs-11)', color: 'var(--warn-fg)', background: 'var(--warn-soft)', padding: 'var(--sp-2)', borderRadius: 'var(--radius-sm)' }}>
          일부 Keeper 기록을 읽지 못했습니다: ${snapshot.degradedKeepers.join(' · ')}
        </div>
      `}

      ${error !== null && html`
        <div className="ap-error" role="status" data-testid="keeper-forks-fleet-error">
          Fork·Walk 플릿 조회 실패: ${error}
        </div>
      `}

      ${loading && snapshot === null
        ? html`<div role="status" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-3)' }}><${InlineSpinner} /> Fork·Walk 플릿 상태를 불러오는 중…</div>`
        : snapshot && snapshot.keepers.length === 0
          ? html`<div className="dtable-absent" data-testid="keeper-forks-fleet-empty">표시할 Keeper가 없습니다.</div>`
          : snapshot && html`
            <div style=${{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(240px, 1fr))', gap: 'var(--sp-2)' }}>
              ${snapshot.keepers.map((k) => html`
                <article
                  key=${k.keeper}
                  data-testid="keeper-forks-fleet-card"
                  data-keeper=${k.keeper}
                  style=${{
                    background: 'var(--bg-2)',
                    borderRadius: 'var(--radius-sm)',
                    padding: 'var(--sp-2)',
                    display: 'grid',
                    gap: 'var(--sp-1)',
                    minWidth: 0,
                  }}
                >
                  <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'baseline', gap: 'var(--sp-2)' }}>
                    <a
                      href=${`#/keepers/${encodeURIComponent(k.keeper)}`}
                      className="mono"
                      data-testid=${`forks-fleet-link-${k.keeper}`}
                      style=${{ fontSize: 'var(--fs-12)', fontWeight: 600, color: 'var(--info-fg)', overflowWrap: 'anywhere' }}
                    >
                      ${k.keeper}
                    </a>
                    <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', whiteSpace: 'nowrap' }}>
                      ${journalLabel(k.journal)}
                    </span>
                  </div>
                  <div className="mono tnum" style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)', fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
                    <span>실행 ${k.occupied}</span>
                    <span>대기 ${k.waiting + k.awaitingSnapshot}</span>
                    <span>인계 ${k.awaitingHandoff}</span>
                    <span>보류 ${k.heldDestinations}</span>
                  </div>
                  ${k.firstWaitingAt !== null && html`
                    <div className="mono tnum" style=${{ fontSize: 'var(--fs-10)', color: 'var(--fg-3)' }}>
                      최초 대기 ${formatUnixTs(k.firstWaitingAt)}
                    </div>
                  `}
                  ${k.rows.length > 0 && html`
                    <ul style=${{ listStyle: 'none', margin: 0, padding: 'var(--sp-1) 0 0 0', borderTop: '1px solid var(--line-2)', display: 'grid', gap: '2px', fontSize: 'var(--fs-11)' }}>
                      ${k.rows.slice(0, 3).map((r) => html`
                        <li key=${r.forkId} className="mono" style=${{ display: 'flex', justifyContent: 'space-between', gap: 'var(--sp-1)', color: r.held ? 'var(--err-fg)' : 'var(--fg-2)' }}>
                          <span style=${{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>${r.kind} · ${r.phase}${r.result ? ` → ${r.result}` : ''}</span>
                          ${r.held && html`<span style=${{ whiteSpace: 'nowrap' }}>보류</span>`}
                        </li>
                      `)}
                    </ul>
                  `}
                </article>
              `)}
            </div>
          `}
    </section>
  `
}
