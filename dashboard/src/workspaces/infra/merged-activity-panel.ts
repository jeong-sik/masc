/**
 * Unified Total Connector & Merged Activity Log panel backed by Relay
 * `Query.mergedActivityConnection`.
 */

import { useEffect, useState, type SyntheticEvent } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { StructuredPayloadView } from '../../components/primitives'
import { sessionEpoch } from '../../core'
import { accessLost } from '../../core/transport'
import { html } from '../../lib/html'
import { expectWireRecord } from '../../lib/wire-decode'
import { formatUnixTs } from './types'
import {
  useActivityOpening,
  useActivityPage,
  type ActivityConnection,
  type ActivityFilter,
  type ActivityQueryRef,
  type ActivitySource,
} from './merged-activity-relay'

type SourceFilter = ActivityFilter['source']
type Entry = ActivityConnection['edges'][number]['node']

const SOURCE: Readonly<Record<ActivitySource, { readonly tab: string; readonly label: string }>> = {
  CONNECTOR: { tab: '커넥터 종합', label: '커넥터' },
  FORK_WALK: { tab: '키퍼·갈래 (Fork·Walk)', label: 'Fork·Walk' },
  PATCHBAY_ADDON: { tab: '패치베이·애드온', label: '패치베이·애드온' },
  HITL: { tab: '승인·질문 (HITL)', label: 'HITL' },
  SYSTEM_LOG: { tab: '시스템 로그', label: '시스템' },
}

const SOURCE_TABS: readonly SourceFilter[] = ['ALL', ...Object.keys(SOURCE) as ActivitySource[]]

function sourceLabel(source: Entry['source']): string {
  return source !== '%future added value' && Object.hasOwn(SOURCE, source)
    ? SOURCE[source].label
    : `알 수 없는 출처 (${source})`
}

function severityColor(severity: Entry['severity']): string {
  switch (severity) {
    case 'ERROR': return 'var(--err-fg)'
    case 'WARN': return 'var(--warn-fg)'
    case 'INFO': return 'var(--info-fg)'
    case 'DEBUG': return 'var(--fg-3)'
    default: return 'inherit'
  }
}

function ActivityDetail({ fieldsJson }: Pick<Entry, 'fieldsJson'>) {
  try {
    const fields = expectWireRecord(JSON.parse(fieldsJson) as unknown, '활동 상세')
    return html`<${StructuredPayloadView} value=${fields} defaultCollapsed=${false} testId="merged-activity-detail-payload" />`
  } catch {
    return html`<span role="alert" className="ap-error">이 활동의 상세 데이터를 해석할 수 없습니다.</span>`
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
  readonly bySource: ReadonlyMap<string, number>
}

export function MergedActivityPanel() {
  const epoch = sessionEpoch.value
  const [sourceFilter, setSourceFilter] = useState<SourceFilter>('ALL')
  const [keeperDraft, setKeeperDraft] = useState('')
  const [searchDraft, setSearchDraft] = useState('')
  const [filters, setFilters] = useState({ keeper: '', search: '' })
  const [unfilteredCounts, setUnfilteredCounts] = useState<UnfilteredCounts | null>(null)
  const [revision, reload] = useState(0)
  const filterKey = JSON.stringify([epoch, filters.keeper, filters.search])

  const countFor = (id: SourceFilter): number | null => {
    if (!unfilteredCounts || unfilteredCounts.filterKey !== filterKey) return null
    if (id === 'ALL') return unfilteredCounts.totalLoaded
    return unfilteredCounts.bySource.get(id) ?? null
  }

  const handleSubmit = (e: SyntheticEvent) => {
    e.preventDefault()
    setFilters({ keeper: keeperDraft.trim(), search: searchDraft.trim() })
  }

  return html`
    <section
      className="wka-card"
      data-testid="merged-activity-panel"
      aria-label="통합 활동 원장"
      style=${{ display: 'grid', gap: 'var(--sp-3)', minWidth: 0 }}
    >
      <div role="group" aria-label="통합 활동 출처 필터" style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-1)' }}>
        ${SOURCE_TABS.map((id) => {
          const count = countFor(id)
          const selected = sourceFilter === id
          return html`
            <button
              key=${id}
              type="button"
              aria-pressed=${selected ? 'true' : 'false'}
              data-testid=${`merged-source-${id}`}
              className=${selected ? 'btn-primary btn-compact' : 'btn-ghost btn-compact'}
              onClick=${() => setSourceFilter(id)}
            >
              ${id === 'ALL' ? '전체 통합' : SOURCE[id].tab}${count !== null ? ` (${count})` : ''}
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
        <button type="button" className="btn-ghost btn-compact" onClick=${() => {
          if (sourceFilter === 'ALL') setUnfilteredCounts(null)
          reload(n => n + 1)
        }}>
          새로고침
        </button>
      </form>

      <${ActivityRead}
        key=${JSON.stringify([filterKey, sourceFilter, revision])}
        filter=${{ source: sourceFilter, ...filters }}
        countsKey=${sourceFilter === 'ALL' ? filterKey : null}
        onCounts=${setUnfilteredCounts}
      />
    </section>
  `
}

interface CountsSink {
  readonly countsKey: string | null
  readonly onCounts: (counts: UnfilteredCounts | null) => void
}

function ActivityError({ message }: { readonly message: string }) {
  return html`<div className="ap-error" role="alert" data-testid="merged-activity-error">
    통합 활동 원장 조회 실패 · ${message}
  </div>`
}

function ActivityRead({ filter, ...counts }: CountsSink & { readonly filter: ActivityFilter }) {
  const read = useActivityOpening(filter)
  const { onCounts } = counts
  const denied = read.kind === 'failed' && accessLost(read.error)
  useEffect(() => { if (denied) onCounts(null) }, [denied, onCounts])
  switch (read.kind) {
    case 'loading':
      return html`<div role="status"><${InlineSpinner} /> 통합 활동 원장을 불러오는 중…</div>`
    case 'failed':
      return html`<${ActivityError} message=${read.error.message} />`
    case 'ready':
      return html`<${ActivityRows} queryRef=${read.queryRef} ...${counts} />`
  }
}

function ActivityRows({ queryRef, countsKey, onCounts }: CountsSink & {
  readonly queryRef: ActivityQueryRef
}) {
  const { connection, hasNext, isLoadingNext, error, loadMore } = useActivityPage(queryRef)
  const [expandedId, setExpandedId] = useState<string | null>(null)
  useEffect(() => {
    if (!connection) {
      onCounts(null)
      return
    }
    if (countsKey === null) return
    onCounts({
      filterKey: countsKey,
      totalLoaded: connection.totalLoaded,
      bySource: new Map(connection.sourceCounts.map(({ source, count }) => [source, count])),
    })
  }, [connection, countsKey, onCounts])

  if (!connection) return html`<${ActivityError} message=${error?.message ?? '통합 활동 응답 형식을 확인할 수 없습니다.'} />`
  return html`
    <div style=${{ display: 'grid', gap: 'var(--sp-2)', minWidth: 0 }}>
      <div className="tnum" style=${{ display: 'flex', flexWrap: 'wrap', alignItems: 'baseline', gap: 'var(--sp-2)', fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
        <strong>화면에 ${connection.edges.length}건</strong>
        <span>최근 조회 범위에서 ${connection.totalLoaded}건 일치</span>
        <span style=${{ marginInlineStart: 'auto' }}>${formatUnixTs(connection.generatedAt)} 기준</span>
      </div>
      ${connection.degradedSources.length > 0 && html`
        <div role="status" data-testid="merged-activity-degraded" style=${{ fontSize: 'var(--fs-11)', color: 'var(--warn-fg)', background: 'var(--warn-soft)', padding: 'var(--sp-2)', borderRadius: 'var(--radius-sm)' }}>
          ${connection.degradedSources.map(describeDegradedSource).join(' · ')}
        </div>
      `}

      ${error !== null && html`<${ActivityError} message=${error.message} />`}

      ${connection.edges.length === 0
          ? html`<div className="dtable-absent" data-testid="merged-activity-empty">조건에 맞는 통합 활동 기록이 없습니다.</div>`
          : html`
            <ol style=${{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 'var(--sp-1)' }} data-testid="merged-activity-list">
              ${connection.edges.map(({ node: item }) => {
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
                      <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${sourceLabel(item.source)}</span>
                      ${item.keeper && html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${item.keeper}</span>`}
                      <span style=${{ flex: '1 1 220px', minWidth: 0, overflowWrap: 'anywhere', color: 'var(--fg-1)' }}>${item.title}</span>
                      ${item.detailCode && html`
                        <code style=${{ color: 'var(--fg-2)', fontSize: 'var(--fs-11)', maxWidth: '100%', overflowWrap: 'anywhere' }}>${item.detailCode}</code>
                      `}
                      ${item.correlationId && html`
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', maxWidth: '100%', overflowWrap: 'anywhere' }} title="상관관계 ID">${item.correlationId}</span>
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
                        <${ActivityDetail} fieldsJson=${item.fieldsJson} />
                      </div>
                    `}
                  </li>
                `
              })}
            </ol>
          `}

      ${hasNext && html`
        <div style=${{ display: 'flex', justifyContent: 'center' }}>
          <button
            type="button"
            className="btn-ghost"
            data-testid="merged-activity-load-more"
            disabled=${isLoadingNext}
            onClick=${loadMore}
          >
            ${isLoadingNext ? '불러오는 중…' : '더 보기'}
          </button>
        </div>
      `}
    </div>
  `
}
