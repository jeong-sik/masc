import { useId, useLayoutEffect, useMemo, useRef, useState, type ChangeEvent, type ReactNode } from 'react'
import { ChartBar, LayoutList, Rows3, Table2 } from 'lucide-react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { statusTone } from './connector-operation-views'
import { CurrentPhotos, useResultPhotos } from './connector-people'
import { assigneeIdentity, columnNames, type ConnectorItem, type Dimension, type Service } from './connector-model'
import { filterByGroup, groupName, missingValue, ResultTable, type Group } from './connector-item-table'
import { hasMultipleScopes, isScannableList, ScanList } from './connector-scan-list'
import { breakdownToneOf, statusCategoryOf, type ScanStatusCategory } from './connector-scan-status'

export const scanChoice = { value: 'scan', label: '목록', icon: html`<${Rows3} size=${14} aria-hidden="true" />` }
export const tableChoice = { value: 'table', label: '표', icon: html`<${Table2} size=${14} aria-hidden="true" />` }
export const chartChoice = { value: 'chart', label: '차트', icon: html`<${ChartBar} size=${14} aria-hidden="true" />` }
const cardsChoice = { value: 'cards', label: '카드', icon: html`<${LayoutList} size=${14} aria-hidden="true" />` }
const logsChoice = { value: 'cards', label: '로그', icon: html`<${Rows3} size=${14} aria-hidden="true" />` }
const dimensions = Object.keys(columnNames) as Dimension[]

export type ItemViewKind = 'scan' | 'cards' | 'table' | 'chart'
type View =
  | { readonly kind: 'cards' | 'chart' }
  | { readonly kind: 'scan' | 'table'; readonly filter?: Group }

function counts(items: readonly ConnectorItem[], field: Dimension) {
  // Group on the named field, including missing values. An actual category
  // called "값 없음" must remain distinct from a missing category.
  const totals = new Map<string | undefined, { group: Group; count: number }>()
  for (const item of items) {
    const value = item.metadata[field]
    const identity = field === 'assignee' ? item[assigneeIdentity] : undefined
    const key = identity ?? value
    const bucket = totals.get(key)
    if (bucket) bucket.count++
    else totals.set(key, { group: { field, value, identity }, count: 1 })
  }
  return [...totals.values()].sort((a, b) => b.count - a.count)
}

export function useConnectorItemView(initialKind: ItemViewKind = 'cards') {
  return useState<View>({ kind: initialKind })
}

// This is a breakdown of the rows on the current page. Reuse the chart's
// exact grouping and table filter, including the bucket for a missing value.
function StatusBreakdown({ items, service, inspect }: {
  readonly service: Service
  readonly items: readonly ConnectorItem[]
  readonly inspect: (group: Group) => void
}) {
  // The filter groups by name, which may span multiple Jira workflows.
  // A mixed bucket has no single completion state to advertise.
  const categories = useMemo(() => {
    const byName = new Map<string, ScanStatusCategory>()
    for (const item of items) {
      if (item.kind !== 'issue' && item.kind !== 'pull_request') continue
      const name = item.metadata.status
      if (name === undefined) continue
      const previous = byName.get(name)
      const current = statusCategoryOf(item)
      byName.set(name, previous === undefined || previous === current ? current : 'unknown')
    }
    return byName
  }, [items])
  const groups = useMemo(() => {
    const statuses = counts(items, 'status')
    return statuses.length > 1 ? statuses : counts(items, 'level')
  }, [items])
  if (groups.length < 2) return null
  const field = groups[0]!.group.field
  // GitHub issue search can include PRs. Open issues share the open mark.
  // A closed issue alone does not imply a closed, unmerged pull request.
  const tone = (value?: string) => {
    if (field === 'status' && service === 'github') {
      if (value === 'open') return 'ok'
      if (value === 'draft') return 'quiet'
      if (value === 'merged') return 'merged'
      if (value === 'closed') {
        const onlyPulls = items.every(item => item.metadata.status !== value || item.kind === 'pull_request')
        return onlyPulls ? 'error' : 'quiet'
      }
    }
    if (field === 'status' && value !== undefined) {
      const category = categories.get(value)
      if (category) return breakdownToneOf(category)
    }
    return statusTone(value)
  }
  // Position each segment as part of its label button. Both targets open
  // the same rows, with one tab stop for each group.
  let start = 0
  return html`<div className="ct-breakdown" role="group" aria-label=${'받은 결과 · ' + columnNames[field] + '별 건수'}>
    ${groups.map(({ group, count }, i) => {
      const offset = start
      start += count
      return html`<button key=${i} type="button" data-tone=${tone(group.value)}
        style=${{ '--ct-start': offset / items.length * 100 + '%', '--ct-width': count / items.length * 100 + '%' }}
        aria-label=${groupName(group.value) + ' ' + count + '건 표로 보기'} onClick=${() => inspect(group)}>
        ${group.value === undefined ? html`<em>${missingValue}</em>` : html`<bdi>${group.value === missingValue ? groupName(group.value) : group.value}</bdi>`}
        <strong className="tnum">${count}</strong>
      </button>`
    })}
  </div>`
}

export function ConnectorItemViews({ items, service, children, selection, inTimeline, logs }: {
  readonly service: Service
  readonly inTimeline?: boolean
  readonly logs?: boolean
  readonly selection: ReturnType<typeof useConnectorItemView>
  readonly items: readonly ConnectorItem[]
  readonly children: ReactNode
}) {
  const fields = useMemo(() => dimensions.filter(field => items.some(item => item.metadata[field] !== undefined)), [items])
  const [view, setView] = selection
  const [picked, setPicked] = useState<Dimension | null>(null)
  const field = picked && fields.includes(picked) ? picked : fields[0]
  const photos = useResultPhotos(items)
  const scanSummary = useId()
  const multiple = items.length > 1
  const scannable = isScannableList(items)
  // A refresh can leave just one unrelated result. Keep an active
  // filter visible and removable even when the view picker disappears.
  const table = view.kind === 'table' && (multiple || !!view.filter)
  const mode: ItemViewKind = !multiple
    ? 'cards'
    : view.kind === 'chart' && !field ? 'cards'
    : view.kind === 'scan' && !scannable ? 'cards'
    : view.kind
  // The clicked group disappears when the table replaces it. Transfer focus
  // only on that interaction, never on a refresh restoring a saved filter.
  const toolbar = useRef<HTMLDivElement>(null)
  const clearRef = useRef<HTMLButtonElement>(null)
  const enteringTable = useRef(false)
  const inspect = (filter: Group) => {
    enteringTable.current = true
    setView({ kind: 'table', filter })
  }
  useLayoutEffect(() => {
    if (!enteringTable.current) return
    enteringTable.current = false
    clearRef.current?.focus()
  }, [view])
  const focusActiveControl = () => {
    const target = toolbar.current?.querySelector<HTMLButtonElement>('[role="radio"][aria-checked="true"]')
      ?? clearRef.current?.closest<HTMLElement>('.connector-results')
    target?.focus()
  }
  const clearTable = () => {
    focusActiveControl()
    setView({ kind: 'table' })
  }
  const clearScan = () => {
    focusActiveControl()
    setView({ kind: 'scan' })
  }
  const toggleScanStatus = (status: string) => {
    setView(current => current.kind === 'scan'
      && current.filter?.field === 'status' && current.filter.value === status
      ? { kind: 'scan' }
      : { kind: 'scan', filter: { field: 'status', value: status } })
  }
  const scanFilter = view.kind === 'scan' ? view.filter : undefined
  const scanItems = scanFilter ? filterByGroup(items, scanFilter) : items
  const multiScope = useMemo(() => hasMultipleScopes(items), [items])
  const controls = multiple || !!photos.button
  const hasStatus = fields.includes('status') || fields.includes('level')
  const options = [
    ...(scannable ? [scanChoice] : []),
    logs ? logsChoice : cardsChoice,
    tableChoice,
    ...(field ? [chartChoice] : []),
  ]
  return html`<${CurrentPhotos.Provider} value=${photos.value}>
    ${controls && html`<div className="connector-controls" ref=${toolbar}>
      ${multiple && !(logs && mode === 'cards') && html`<span className="tnum">받은 결과 ${items.length}건</span>`}
      ${photos.button}
      ${multiple && html`<${SegmentedControl} ariaLabel="결과 보기" value=${mode}
        options=${options}
        onChange=${(kind: ItemViewKind) => setView({ kind })} />`}
    </div>`}
    ${inTimeline && multiple && (mode === 'cards' || mode === 'scan') && hasStatus && html`
      <${StatusBreakdown} items=${items} service=${service} inspect=${inspect} />
    `}
    ${!table && mode === 'scan' && html`
      ${scanFilter && html`
        <div className="connector-controls cr-scan-filter">
          <span id=${scanSummary}>${columnNames[scanFilter.field]} · <bdi>${groupName(scanFilter.value)}</bdi> · ${scanItems.length}건</span>
          <button type="button" className="btn-ghost" ref=${clearRef} aria-describedby=${scanSummary} onClick=${clearScan}>필터 해제</button>
        </div>
      `}
      <${ScanList} items=${scanItems} service=${service} showScope=${multiScope}
        activeStatus=${scanFilter?.field === 'status' ? scanFilter.value : undefined}
        onToggleStatus=${toggleScanStatus} />
    `}
    ${!table && mode === 'cards' && children}
    ${table && html`
      <${ResultTable} items=${items} fields=${fields} filter=${view.filter} clear=${clearTable} clearRef=${clearRef} />
    `}
    ${!table && mode === 'chart' && field && html`
      <div className="connector-summary">
        <div className="connector-controls">
          <label>집계 기준
            <select value=${field} onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
              const next = fields.find(key => key === e.currentTarget.value)
              if (next) setPicked(next)
            }}>
              ${fields.map(key => html`<option key=${key} value=${key}>${columnNames[key]}</option>`)}
            </select>
          </label>
          <small>막대를 누르면 해당 결과를 표로 봅니다.</small>
        </div>
        <div role="group" aria-label=${`${columnNames[field]}별 건수`} className="connector-bars">
          ${counts(items, field).map(({ group, count }, i) => html`
            <button key=${i} type="button" className="connector-bar"
              aria-label=${`${groupName(group.value)} ${count}건 표로 보기`}
              onClick=${() => inspect(group)}>
              <bdi>${group.value === undefined ? html`<em>${missingValue}</em>` : groupName(group.value)}</bdi>
              <span aria-hidden="true"><i style=${{ width: `${count / items.length * 100}%` }} /></span>
              <strong className="tnum">${count}건</strong>
            </button>
          `)}
        </div>
      </div>
    `}
  <//>`
}
