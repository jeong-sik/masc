/**
 * Unified Total Connector & Merged Activity Log panel backed by Relay
 * `Query.mergedActivityConnection`.
 */

import { useCallback, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { StructuredPayloadView } from '../../components/primitives'
import { isEpochCurrent, sessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { formatUnixTs } from './types'
import {
  fetchMergedActivityRelay,
  type MergedActivityEntry,
  type MergedActivitySeverity,
  type MergedActivitySnapshot,
  type MergedActivitySource,
} from './merged-activity-relay'

type SourceFilter = 'ALL' | MergedActivitySource

const SOURCE_TABS: readonly { readonly id: SourceFilter; readonly label: string }[] = [
  { id: 'ALL', label: '전체 통합' },
  { id: 'CONNECTOR', label: '커넥터 종합' },
  { id: 'FORK_WALK', label: '키퍼·갈래 (Fork·Walk)' },
  { id: 'PATCHBAY_ADDON', label: '패치베이·애드온' },
  { id: 'HITL', label: '승인·질문 (HITL)' },
  { id: 'SYSTEM_LOG', label: '시스템 로그' },
]

const SOURCE_LABEL: Readonly<Record<MergedActivitySource, string>> = {
  CONNECTOR: '커넥터',
  FORK_WALK: 'Fork·Walk',
  PATCHBAY_ADDON: '패치베이·애드온',
  HITL: 'HITL',
  SYSTEM_LOG: '시스템',
}

function severityColor(severity: MergedActivitySeverity): string {
  switch (severity) {
    case 'ERROR': return 'var(--err-fg)'
    case 'WARN': return 'var(--warn-fg)'
    case 'INFO': return 'var(--info-fg)'
    case 'DEBUG': return 'var(--fg-3)'
  }
}

function describeDegradedSource(raw: string): string {
  if (raw === 'system_log:admin_required') return '시스템 로그 (관리자 권한 필요)'
  if (raw === 'fork_walk:authz_state_unavailable') return 'Fork·Walk (권한 상태 확인 불가로 제외)'
  if (raw === 'fork_walk:admin_required') return 'Fork·Walk (운영자 권한 필요)'
  if (raw === 'external_activity:unavailable') return '커넥터·패치베이 원장을 읽을 수 없음'
  if (raw === 'external_activity:authz_state_unavailable') return '권한 상태를 확인할 수 없어 커넥터 행이 제외됨'
  if (raw === 'external_activity:window_truncated') return '커넥터·패치베이 최근 100건 창만 표시됨'
  if (raw === 'hitl_settlements:unavailable') return 'HITL 승인 정산 이력을 읽을 수 없음'
  if (raw === 'hitl_settlements:window_truncated') return 'HITL 정산 최근 100건 창만 표시됨'
  if (raw === 'fork_walk:window_truncated') return 'Fork·Walk Keeper별 최근 20건 창만 표시됨'
  if (raw === 'system_log:window_truncated') return '시스템 로그 최근 200건 창만 표시됨'
  return raw
}

interface UnfilteredCounts {
  readonly filterKey: string
  readonly totalLoaded: number
  readonly bySource: ReadonlyMap<MergedActivitySource, number>
}

export function MergedActivityPanel() {
  const epoch = sessionEpoch.value
  const [sourceFilter, setSourceFilter] = useState<SourceFilter>('ALL')
  const [keeperDraft, setKeeperDraft] = useState('')
  const [searchDraft, setSearchDraft] = useState('')
  const [appliedKeeper, setAppliedKeeper] = useState('')
  const [appliedSearch, setAppliedSearch] = useState('')
  const [snapshot, setSnapshot] = useState<MergedActivitySnapshot | null>(null)
  const [unfilteredCounts, setUnfilteredCounts] = useState<UnfilteredCounts | null>(null)
  const [entries, setEntries] = useState<readonly MergedActivityEntry[]>([])
  const [loading, setLoading] = useState(true)
  const [loadingMore, setLoadingMore] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [expandedId, setExpandedId] = useState<string | null>(null)
  const abortRef = useRef<AbortController | null>(null)
  const filterKey = JSON.stringify([epoch, appliedKeeper, appliedSearch])

  const load = useCallback(
    async (cursor: string | null, append: boolean) => {
      abortRef.current?.abort()
      const controller = new AbortController()
      abortRef.current = controller
      if (append) setLoadingMore(true)
      else setLoading(true)
      setError(null)
      const res = await fetchMergedActivityRelay(
        {
          first: 80,
          after: cursor,
          sources: sourceFilter === 'ALL' ? null : [sourceFilter],
          keeper: appliedKeeper || null,
          search: appliedSearch || null,
        },
        { signal: controller.signal },
      )
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      setLoading(false)
      setLoadingMore(false)
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      setSnapshot(res.value)
      if (sourceFilter === 'ALL') {
        const bySource = new Map<MergedActivitySource, number>()
        for (const sc of res.value.sourceCounts) bySource.set(sc.source, sc.count)
        setUnfilteredCounts({ filterKey, totalLoaded: res.value.totalLoaded, bySource })
      }
      setEntries((prev) => (append ? [...prev, ...res.value.entries] : res.value.entries))
    },
    [appliedKeeper, appliedSearch, epoch, filterKey, sourceFilter],
  )

  useEffect(() => {
    void load(null, false)
    return () => abortRef.current?.abort()
  }, [load])

  const countFor = (id: SourceFilter): number | null => {
    if (!unfilteredCounts || unfilteredCounts.filterKey !== filterKey) return null
    if (id === 'ALL') return unfilteredCounts.totalLoaded
    return unfilteredCounts.bySource.get(id) ?? 0
  }

  const handleSubmit = (e: SyntheticEvent) => {
    e.preventDefault()
    setAppliedKeeper(keeperDraft.trim())
    setAppliedSearch(searchDraft.trim())
  }

  return html`
    <section
      className="wka-card"
      data-testid="merged-activity-panel"
      aria-label="통합 활동 원장"
      style=${{ display: 'grid', gap: 'var(--sp-3)', minWidth: 0 }}
    >
      <div role="tablist" aria-label="통합 활동 출처 필터" style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
        ${SOURCE_TABS.map((tab) => {
          const count = countFor(tab.id)
          const selected = sourceFilter === tab.id
          return html`
            <button
              key=${tab.id}
              type="button"
              role="tab"
              aria-selected=${selected ? 'true' : 'false'}
              data-testid=${`merged-source-${tab.id}`}
              className=${selected ? 'btn-primary btn-compact' : 'btn-ghost btn-compact'}
              onClick=${() => {
                setExpandedId(null)
                setSourceFilter(tab.id)
              }}
            >
              ${tab.label}${count !== null ? ` (${count})` : ''}
            </button>
          `
        })}
      </div>

      <form
        onSubmit=${handleSubmit}
        style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)', alignItems: 'center' }}
      >
        <input
          type="search"
          aria-label="Keeper 필터"
          placeholder="Keeper 이름 (선택)"
          value=${keeperDraft}
          onInput=${(e: SyntheticEvent) => setKeeperDraft((e.target as HTMLInputElement).value)}
          style=${{ flex: '0 1 180px', minWidth: '140px', padding: 'var(--sp-1) var(--sp-2)', fontSize: 'var(--fs-12)' }}
        />
        <input
          type="search"
          aria-label="통합 활동 검색"
          placeholder="제목 · 상관관계 ID · 필드 검색"
          value=${searchDraft}
          onInput=${(e: SyntheticEvent) => setSearchDraft((e.target as HTMLInputElement).value)}
          style=${{ flex: '1 1 240px', minWidth: '180px', padding: 'var(--sp-1) var(--sp-2)', fontSize: 'var(--fs-12)' }}
        />
        <button type="submit" className="btn-ghost btn-compact">적용</button>
        <button type="button" className="btn-ghost btn-compact" disabled=${loading} onClick=${() => void load(null, false)}>
          새로고침
        </button>
      </form>

      ${snapshot && snapshot.degradedSources.length > 0 && html`
        <div role="status" data-testid="merged-activity-degraded" style=${{ fontSize: 'var(--fs-11)', color: 'var(--warn-fg)', background: 'var(--warn-soft)', padding: 'var(--sp-2)', borderRadius: 'var(--radius-sm)' }}>
          일부 출처는 현재 볼 수 없거나 제외되었습니다: ${snapshot.degradedSources.map(describeDegradedSource).join(' · ')}
        </div>
      `}

      ${error !== null && html`
        <div className="ap-error" role="alert" data-testid="merged-activity-error">
          통합 활동 원장 조회 실패: ${error}
        </div>
      `}

      ${loading
        ? html`<div role="status" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-3)' }}><${InlineSpinner} /> 통합 활동 원장을 불러오는 중…</div>`
        : entries.length === 0
          ? html`<div className="dtable-absent" data-testid="merged-activity-empty">조건에 맞는 통합 활동 기록이 없습니다.</div>`
          : html`
            <ol style=${{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 'var(--sp-1)' }} data-testid="merged-activity-list">
              ${entries.map((item) => {
                const isExpanded = expandedId === item.entryId
                return html`
                  <li
                    key=${item.entryId}
                    data-testid="merged-activity-row"
                    style=${{
                      background: 'var(--bg-2)',
                      borderRadius: 'var(--radius-sm)',
                      padding: 'var(--sp-2)',
                      display: 'grid',
                      gap: 'var(--sp-1)',
                    }}
                  >
                    <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)', alignItems: 'baseline', fontSize: 'var(--fs-12)' }}>
                      <span className="mono tnum" style=${{ color: 'var(--fg-3)', fontSize: 'var(--fs-11)' }}>${formatUnixTs(item.observedAt)}</span>
                      <span className="mono" style=${{ color: severityColor(item.severity), fontWeight: 600, fontSize: 'var(--fs-11)' }}>${item.severity}</span>
                      <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${SOURCE_LABEL[item.source]}</span>
                      ${item.keeper && html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${item.keeper}</span>`}
                      <span style=${{ flex: '1 1 220px', minWidth: 0, overflowWrap: 'anywhere', color: 'var(--fg-1)' }}>${item.title}</span>
                      ${item.correlationId && html`
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }} title="상관관계 ID">${item.correlationId.slice(0, 20)}</span>
                      `}
                      ${item.routeHref && html`
                        <a href=${item.routeHref} className="btn-ghost btn-compact" style=${{ fontSize: 'var(--fs-11)' }}>이동</a>
                      `}
                      <button
                        type="button"
                        className="btn-ghost btn-compact"
                        aria-expanded=${isExpanded ? 'true' : 'false'}
                        onClick=${() => setExpandedId((prev) => (prev === item.entryId ? null : item.entryId))}
                      >
                        ${isExpanded ? '접기' : '세부'}
                      </button>
                    </div>
                    ${isExpanded && html`
                      <div style=${{ paddingTop: 'var(--sp-1)' }}>
                        <${StructuredPayloadView}
                          value=${item.fields}
                          defaultCollapsed=${false}
                          testId="merged-activity-detail-payload"
                        />
                      </div>
                    `}
                  </li>
                `
              })}
            </ol>
          `}

      ${snapshot && snapshot.hasNextPage && snapshot.endCursor && html`
        <div style=${{ display: 'flex', justifyContent: 'center' }}>
          <button
            type="button"
            className="btn-ghost"
            data-testid="merged-activity-load-more"
            disabled=${loadingMore}
            onClick=${() => void load(snapshot.endCursor, true)}
          >
            ${loadingMore ? '불러오는 중…' : '더 보기'}
          </button>
        </div>
      `}
    </section>
  `
}
