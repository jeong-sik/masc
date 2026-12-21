/**
 * Unified Routing Info Table mounted on Runtime -> Lanes -> Failover.
 * Renders system/media targets, declared failover lanes, exact-output lanes,
 * and explicit/broken Keeper assignments with progressive candidate folding.
 */

import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
  type SyntheticEvent,
} from 'react'
import { isDismissEscape, isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { KeeperBadge } from '../../components/keeper-badge'
import {
  filterRoutingRows,
  type RoutingHopView,
  type RoutingOverviewModel,
  type RoutingOverviewRow,
  type RoutingQuickEditTarget,
  type RoutingScopeFilter,
} from './routing-overview-model'
import { formatMs } from './types'
import './runtime-info-clarity.css'
import './routing-overview.css'

const FOLDED_HOP_LIMIT = 4
const KBD_INTERACTIVE_ENTER_SELECTOR =
  'button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'
const KBD_NAV_CONTAINER_SELECTOR =
  '[role="tablist"], [role="menu"], [role="listbox"], [role="radiogroup"], [role="dialog"], dialog[open], [aria-modal="true"]'

function isAttentionRoutingRow(row: RoutingOverviewRow): boolean {
  return row.isBroken || row.failoverPromoted || row.tone === 'bad' || row.tone === 'warn'
}

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'enter' | null {
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null
  if (isEditableTarget(event.target)) return null
  if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"], dialog[open]')) {
    return null
  }
  if (event.target instanceof Element && event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return null
  if (event.code === 'KeyJ' || event.key === 'j' || event.key === 'ArrowDown') return 1
  if (event.code === 'KeyK' || event.key === 'k' || event.key === 'ArrowUp') return -1
  if (event.key === 'Enter') {
    if (event.repeat) return null
    if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return null
    return 'enter'
  }
  return null
}

const SCOPE_OPTIONS: readonly { readonly key: RoutingScopeFilter; readonly label: string }[] = [
  { key: 'all', label: '전체' },
  { key: 'system', label: '시스템 · 미디어' },
  { key: 'failover_lane', label: '페일오버 레인' },
  { key: 'exact_lane', label: 'Exact 레인' },
  { key: 'keeper_assignment', label: 'Keeper 배정' },
]

export interface RoutingOverviewTableProps {
  readonly model: RoutingOverviewModel
  readonly loading: boolean
  readonly failed?: boolean
  readonly onQuickEdit?: (target: RoutingQuickEditTarget) => void
}

function quickEditLabel(target: RoutingQuickEditTarget): string {
  switch (target.kind) {
    case 'default_route':
    case 'spare_lane':
    case 'media_overrides':
      return '설정'
    case 'edit_lane':
    case 'assign_keeper':
      return '편집'
    default: {
      const unreachable: never = target
      return unreachable
    }
  }
}

function exactSlotLabel(kind: RoutingHopView['exactSlotKind']): string | null {
  if (kind === null) return null
  switch (kind) {
    case 'http':
      return 'HTTP'
    case 'cli':
      return 'CLI'
    default: {
      const unreachable: never = kind
      return unreachable
    }
  }
}

function renderResponderCell(row: RoutingOverviewRow) {
  if (row.isBroken && row.effectiveResponder === null) {
    return html`
      <div className="rt-routing-responder">
        <span className="rt-info-alert">${row.brokenReason ?? '경로 확인 불가'}</span>
      </div>
    `
  }
  if (row.targetId === null) {
    return html`
      <div className="rt-routing-responder">
        <span className="rt-routing-sub">${row.standingLabel}</span>
      </div>
    `
  }
  if (row.order === 'spread_by_keeper') {
    return html`
      <div className="rt-routing-responder">
        <span className="rt-routing-model">Keeper별 분산</span>
        <span className="rt-routing-sub tnum">후보 ${row.totalCount}개 중 가용 ${row.healthyCount}개</span>
      </div>
    `
  }
  const responder = row.effectiveResponder
  if (responder === null) {
    return html`
      <div className="rt-routing-responder">
        <span className="rt-info-alert">${row.brokenReason ?? '후보 없음'}</span>
      </div>
    `
  }
  const slotKind = exactSlotLabel(responder.exactSlotKind)
  const metaParts: string[] = []
  if (responder.provider !== null) metaParts.push(responder.provider)
  if (responder.contextLabel !== null) metaParts.push(responder.contextLabel)
  if (responder.probeLatencyMs !== null) metaParts.push(formatMs(responder.probeLatencyMs))

  return html`
    <div className="rt-routing-responder">
      <div className="rt-routing-target-head">
        <span className="rt-routing-model">${responder.model}</span>
        ${row.failoverPromoted && html`
          <span
            className="rt-meta-chip"
            data-tone="warn"
            data-testid=${`routing-failover-badge-${row.key}`}
          >
            페일오버 #${responder.index} 응답
          </span>
        `}
        ${slotKind !== null && html`<span className="rt-meta-chip" data-tone="info">${slotKind}</span>`}
      </div>
      ${metaParts.length > 0 && html`<span className="rt-routing-sub tnum">${metaParts.join(' · ')}</span>`}
      ${row.isBroken && row.brokenReason !== null && html`<span className="rt-info-alert">${row.brokenReason}</span>`}
    </div>
  `
}

function renderHopsCell(
  row: RoutingOverviewRow,
  expanded: boolean,
  onToggleExpand: () => void,
) {
  if (row.hops.length === 0) {
    return html`<span className="rt-routing-sub">${row.targetId === null ? '—' : '등록된 후보 없음'}</span>`
  }
  const shouldFold = row.hops.length > FOLDED_HOP_LIMIT && !expanded
  const visibleHops = shouldFold ? row.hops.slice(0, FOLDED_HOP_LIMIT) : row.hops
  const hiddenCount = row.hops.length - visibleHops.length
  const separator = row.order === 'spread_by_keeper' ? '·' : '→'

  return html`
    <div className="rt-routing-hops">
      ${visibleHops.map((hop, idx) => {
        const held = hop.standing === null || hop.tone === 'bad' || hop.tone === 'warn'
        const slotKind = exactSlotLabel(hop.exactSlotKind)
        return html`
          <span key=${`${row.key}:${hop.runtimeId}:${hop.index}`} style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-1)', maxWidth: '100%' }}>
            ${idx > 0 && html`<span className="rt-hop-arrow" aria-hidden="true">${separator}</span>`}
            <span
              className="rt-hop-step"
              data-active=${hop.isEffectiveResponder ? 'true' : undefined}
              data-held=${held && !hop.isEffectiveResponder ? 'true' : undefined}
              data-tone=${hop.tone}
              title=${`${hop.runtimeId} · ${hop.standingLabel}`}
            >
              ${row.order === 'fixed' && html`<span className="rt-hop-index">#${hop.index}</span>`}
              <span>${hop.model}</span>
              ${slotKind !== null && html`<span className="rt-hop-status">${slotKind}</span>`}
              ${held && html`<span className="rt-hop-status">(${hop.standingLabel})</span>`}
            </span>
          </span>
        `
      })}
      ${row.hops.length > FOLDED_HOP_LIMIT && html`
        <button
          type="button"
          className="rt-hop-more-btn"
          data-testid=${`routing-expand-hops-${row.key}`}
          aria-expanded=${expanded}
          onClick=${onToggleExpand}
        >
          ${expanded ? '접기' : `+${hiddenCount}개 후보 더 보기`}
        </button>
      `}
    </div>
  `
}

export function RoutingOverviewTable(props: RoutingOverviewTableProps) {
  const { model, loading, failed = false, onQuickEdit } = props
  const sectionRef = useRef<HTMLElement>(null)
  const pendingFocusKeyRef = useRef<string | null>(null)
  useShortcutSearchTarget(sectionRef)

  const [scopeFilter, setScopeFilter] = useState<RoutingScopeFilter>('all')
  const [attentionOnly, setAttentionOnly] = useState(false)
  const [searchQuery, setSearchQuery] = useState('')
  const [expandedRows, setExpandedRows] = useState<ReadonlySet<string>>(() => new Set())
  const [defaultKeepersOpen, setDefaultKeepersOpen] = useState(false)
  const [selectedRowKey, setSelectedRowKey] = useState<string | null>(null)

  const filteredRows = useMemo(
    () => filterRoutingRows(model, scopeFilter, searchQuery),
    [model, scopeFilter, searchQuery],
  )
  const totalAttentionRows = useMemo(
    () => model.rows.filter(isAttentionRoutingRow).length,
    [model.rows],
  )
  const displayedRows = useMemo(
    () => (attentionOnly ? filteredRows.filter(isAttentionRoutingRow) : filteredRows),
    [filteredRows, attentionOnly],
  )
  const hasActiveFilter = searchQuery.trim() !== '' || scopeFilter !== 'all' || attentionOnly

  const effectiveSelectedKey = useMemo(() => {
    if (selectedRowKey === null) return null
    return displayedRows.some((row) => row.key === selectedRowKey) ? selectedRowKey : null
  }, [displayedRows, selectedRowKey])

  const matchingDefaultKeepers = useMemo(() => {
    const needle = searchQuery.trim().toLowerCase()
    if (needle === '') return model.defaultRoutedKeepers
    return model.defaultRoutedKeepers.filter((keeper) => keeper.toLowerCase().includes(needle))
  }, [model.defaultRoutedKeepers, searchQuery])

  const showDefaultKeepersFold =
    matchingDefaultKeepers.length > 0 && (scopeFilter === 'all' || scopeFilter === 'keeper_assignment')

  const toggleRow = useCallback((key: string) => {
    setExpandedRows((prev) => {
      const next = new Set(prev)
      if (next.has(key)) next.delete(key)
      else next.add(key)
      return next
    })
  }, [])

  const canActivateRow = useCallback(
    (row: RoutingOverviewRow): boolean =>
      (onQuickEdit !== undefined && row.quickEdit !== null) || row.hops.length > FOLDED_HOP_LIMIT,
    [onQuickEdit],
  )

  const activateRow = useCallback((row: RoutingOverviewRow): void => {
    if (onQuickEdit !== undefined && row.quickEdit !== null) {
      onQuickEdit(row.quickEdit)
    } else if (row.hops.length > FOLDED_HOP_LIMIT) {
      toggleRow(row.key)
    }
  }, [onQuickEdit, toggleRow])

  useEffect(() => {
    if (selectedRowKey !== null && effectiveSelectedKey === null) {
      setSelectedRowKey(null)
      pendingFocusKeyRef.current = null
    }
  }, [selectedRowKey, effectiveSelectedKey])

  useEffect(() => {
    if (effectiveSelectedKey === null || pendingFocusKeyRef.current !== effectiveSelectedKey) return
    const focusSelected = () => {
      const rowEl = sectionRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
      if (!rowEl) return false
      pendingFocusKeyRef.current = null
      rowEl.scrollIntoView?.({ block: 'nearest' })
      rowEl.focus({ preventScroll: true })
      return true
    }
    if (focusSelected()) return
    const frameId = window.requestAnimationFrame(() => {
      if (pendingFocusKeyRef.current !== effectiveSelectedKey) return
      focusSelected()
    })
    return () => window.cancelAnimationFrame(frameId)
  }, [effectiveSelectedKey])

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null || displayedRows.length === 0) return
      if (action === 'enter') {
        if (effectiveSelectedKey === null) return
        const selectedRow = displayedRows.find((row) => row.key === effectiveSelectedKey)
        if (!selectedRow || !canActivateRow(selectedRow)) return
        event.preventDefault()
        activateRow(selectedRow)
        return
      }
      const currentIdx = effectiveSelectedKey === null
        ? -1
        : displayedRows.findIndex((row) => row.key === effectiveSelectedKey)
      const nextIdx = currentIdx < 0
        ? 0
        : Math.max(0, Math.min(displayedRows.length - 1, currentIdx + action))
      const nextRow = displayedRows[nextIdx]
      if (!nextRow) return
      event.preventDefault()
      if (nextRow.key === effectiveSelectedKey) {
        const rowEl = sectionRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
        rowEl?.scrollIntoView?.({ block: 'nearest' })
        rowEl?.focus({ preventScroll: true })
        return
      }
      pendingFocusKeyRef.current = nextRow.key
      setSelectedRowKey(nextRow.key)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [displayedRows, effectiveSelectedKey, canActivateRow, activateRow])

  const handleRowClick = (rowKey: string, ev: ReactMouseEvent<HTMLTableRowElement>) => {
    if (ev.target instanceof Element && ev.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return
    setSelectedRowKey(rowKey)
  }

  const handleRowKeyDown = (row: RoutingOverviewRow, ev: ReactKeyboardEvent<HTMLTableRowElement>) => {
    if (ev.defaultPrevented || isImeComposing(ev) || ev.repeat) return
    if (ev.altKey || ev.ctrlKey || ev.metaKey || ev.shiftKey) return
    if (ev.key !== 'Enter') return
    if (ev.target instanceof Element && ev.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return
    if (!canActivateRow(row)) return
    ev.preventDefault()
    ev.stopPropagation()
    setSelectedRowKey(row.key)
    activateRow(row)
  }

  return html`
    <section
      ref=${sectionRef}
      className="wka-card rt-routing-section"
      data-testid="routing-overview-section"
      aria-label="라우팅 정보 표"
    >
      <div className="rt-routing-head">
        <h2>라우팅 정보 표</h2>
        <div className="rt-routing-summary">
          <span
            className="rt-meta-chip"
            data-tone=${model.counts.healthyPaths > 0 ? 'ok' : 'idle'}
            data-testid="routing-summary-healthy"
          >
            가용 경로 ${model.counts.healthyPaths}
          </span>
          <span
            className="rt-meta-chip"
            data-tone=${model.counts.failoverActiveCount > 0 ? 'warn' : 'idle'}
            data-testid="routing-summary-failover"
          >
            페일오버 동작 중 ${model.counts.failoverActiveCount}
          </span>
          <span
            className="rt-meta-chip"
            data-tone=${model.counts.attentionCount > 0 ? 'bad' : 'ok'}
            data-testid="routing-summary-attention"
          >
            주의/누락 ${model.counts.attentionCount}
          </span>
        </div>
      </div>

      <div className="rt-routing-controls">
        <div className="rt-routing-filter-bar">
          <div className="rt-routing-filters" role="group" aria-label="라우팅 범위 필터">
            ${SCOPE_OPTIONS.map((option) => html`
              <button
                key=${option.key}
                type="button"
                className="rt-routing-filter-btn"
                data-testid=${`routing-filter-${option.key}`}
                aria-pressed=${scopeFilter === option.key}
                onClick=${() => setScopeFilter(option.key)}
              >
                ${option.label}
              </button>
            `)}
          </div>
          <button
            type="button"
            className="rt-routing-filter-btn"
            data-testid="routing-filter-attention"
            aria-pressed=${attentionOnly}
            onClick=${() => setAttentionOnly((v) => !v)}
          >
            주의 · 페일오버 (${totalAttentionRows})
          </button>
        </div>
        <div className="rt-routing-search-group">
          ${hasActiveFilter && html`
            <span className="rt-routing-sub mono tnum" data-testid="routing-active-count">
              ${displayedRows.length} / ${model.rows.length}
            </span>
          `}
          <input
            type="search"
            className="rt-routing-search"
            data-shortcut-search="true"
            aria-label="라우팅 표 검색"
            placeholder="레인 · 모델 · 제공자 · Keeper 검색"
            value=${searchQuery}
            onInput=${(ev: SyntheticEvent) => setSearchQuery((ev.target as HTMLInputElement).value)}
            onKeyDown=${(ev: ReactKeyboardEvent<HTMLInputElement>) => {
              if (isDismissEscape(ev) && searchQuery !== '') {
                ev.preventDefault()
                ev.stopPropagation()
                setSearchQuery('')
              }
            }}
          />
        </div>
      </div>

      ${model.exactLanesUnavailableReason !== null && html`
        <div className="rt-routing-banner" role="status" data-testid="routing-exact-unavailable">
          Exact 레인 정보를 읽지 못했습니다: ${model.exactLanesUnavailableReason}
        </div>
      `}

      <div className="dtable-wrap ap-scroll-shadow-x">
        <table className="dtable rt-routing-table" data-testid="routing-overview-table" aria-label="라우팅 정보 표">
          <thead>
            <tr>
              <th scope="col">구분 · 대상</th>
              <th scope="col">실효 응답 모델</th>
              <th scope="col">페일오버 · 후보 체인</th>
              <th scope="col">가용성 · 동작</th>
            </tr>
          </thead>
          <tbody>
            ${displayedRows.length === 0
              ? html`
                  <tr>
                    <td colSpan="4" className="dtable-absent">
                      ${failed
                        ? '라우팅 정보를 읽지 못했습니다.'
                        : loading
                          ? '라우팅 정보를 불러오는 중입니다.'
                          : '조건에 맞는 라우팅 경로가 없습니다.'}
                    </td>
                  </tr>
                `
              : displayedRows.map((row) => html`
                  <tr
                    key=${row.key}
                    data-testid=${`routing-row-${row.key}`}
                    data-broken=${row.isBroken ? 'true' : undefined}
                    data-failover=${row.failoverPromoted ? 'true' : undefined}
                    data-selected=${effectiveSelectedKey === row.key ? 'true' : undefined}
                    tabIndex=${0}
                    onClick=${(ev: ReactMouseEvent<HTMLTableRowElement>) => handleRowClick(row.key, ev)}
                    onKeyDown=${(ev: ReactKeyboardEvent<HTMLTableRowElement>) => handleRowKeyDown(row, ev)}
                  >
                    <td data-label="구분 · 대상">
                      <div className="rt-routing-cell-target">
                        <div className="rt-routing-target-head">
                          <span className="rt-routing-kind-tag" data-kind=${row.kind}>${row.kindLabel}</span>
                          <span className="rt-routing-target-title">${row.title}</span>
                          ${row.kind !== 'system' && row.isDefault && html`
                            <span className="rt-meta-chip" data-tone="info">기본</span>
                          `}
                          ${row.kind !== 'system' && row.isSpare && html`
                            <span className="rt-meta-chip">예비</span>
                          `}
                        </div>
                        ${row.subtitle !== null && html`<span className="rt-routing-sub mono">${row.subtitle}</span>`}
                        ${row.kind === 'failover_lane' && row.assignedKeepers.length > 0 && html`
                          <span className="rt-routing-sub tnum">배정 Keeper ${row.assignedKeepers.length}명</span>
                        `}
                      </div>
                    </td>
                    <td data-label="실효 응답 모델">
                      ${renderResponderCell(row)}
                    </td>
                    <td data-label="페일오버 · 후보 체인">
                      ${renderHopsCell(row, expandedRows.has(row.key), () => toggleRow(row.key))}
                    </td>
                    <td data-label="가용성 · 동작">
                      <div className="rt-routing-status-cell">
                        <span className="rt-status-label" data-tone=${row.tone}>${row.standingLabel}</span>
                        <div className="rt-routing-status-meta">
                          ${row.totalCount > 0 && html`
                            <span className="rt-meta-chip" data-tone=${row.healthyCount > 0 ? 'idle' : 'bad'}>
                              가용 ${row.healthyCount}/${row.totalCount}
                            </span>
                          `}
                          ${row.admissionSummary !== null && html`
                            <span className="rt-meta-chip" data-tone=${row.admissionSaturated ? 'warn' : 'idle'}>
                              ${row.admissionSummary}
                            </span>
                          `}
                          ${onQuickEdit !== undefined && row.quickEdit !== null && html`
                            <button
                              type="button"
                              className="btn-ghost rt-routing-edit-btn"
                              data-testid=${`routing-edit-${row.key}`}
                              onClick=${() => onQuickEdit(row.quickEdit!)}
                            >
                              ${quickEditLabel(row.quickEdit)}
                            </button>
                          `}
                        </div>
                      </div>
                    </td>
                  </tr>
                `)}
          </tbody>
        </table>
      </div>

      ${showDefaultKeepersFold && html`
        <details
          className="rt-default-keepers"
          data-testid="routing-default-keepers"
          open=${defaultKeepersOpen}
          onToggle=${(ev: SyntheticEvent<HTMLDetailsElement>) => setDefaultKeepersOpen(ev.currentTarget.open)}
        >
          <summary>기본 라우트 상속 Keeper ${matchingDefaultKeepers.length}명</summary>
          ${defaultKeepersOpen && html`
            <div className="rt-default-keepers-list">
              ${matchingDefaultKeepers.map((keeper) => html`
                <${KeeperBadge} key=${keeper} id=${keeper} name=${keeper} />
              `)}
            </div>
          `}
        </details>
      `}
    </section>
  `
}
