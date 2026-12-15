import { useId, useLayoutEffect, useMemo, useRef, useState, type ChangeEvent, type ReactNode, type Ref } from 'react'
import { ChartBar, LayoutList, Table2 } from 'lucide-react'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { tCommon } from '../../lib/copy'
import { html } from '../../lib/html'
import { statusTone } from './connector-operation-views'
import { bylines, CurrentPhotos, itemPortrait, useResultPhotos } from './connector-people'
import { assigneeIdentity, columnNames, type ConnectorItem, type Dimension, type Service } from './connector-model'

export const tableChoice = { value: 'table', label: '표', icon: html`<${Table2} size=${14} aria-hidden="true" />` }
export const chartChoice = { value: 'chart', label: '차트', icon: html`<${ChartBar} size=${14} aria-hidden="true" />` }
const cardsChoice = { value: 'cards', label: '카드', icon: html`<${LayoutList} size=${14} aria-hidden="true" />` }
const dimensions = Object.keys(columnNames) as Dimension[]

type Group = { readonly field: Dimension; readonly value: string | undefined; readonly identity?: string }
type View = { readonly kind: 'cards' | 'chart' } | { readonly kind: 'table'; readonly filter?: Group }

const missingValue = '값 없음'
function groupName(value: string | undefined): string {
  return value === undefined ? missingValue : `“${value}”`
}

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

function tableText(item: ConnectorItem) {
  return item.excerpt ?? (item.bodyFormat === 'html' ? undefined : item.bodyText)
}

// Sort absolute instants chronologically. An all-day's first boundary is
// a date on this calendar, not UTC midnight on the previous local day.
function calendarSort(field: Dimension, items: readonly ConnectorItem[]) {
  if ((field !== 'start' && field !== 'end') || !items.some(item => item.agenda)) return
  // Project known instants into a common wall clock, never guess the
  // offset of a local time during a daylight-saving gap or overlap.
  const zones = new Set(items.map(item => item.agenda?.wallZones?.[field]).filter(Boolean))
  const zone = zones.size === 1 ? [...zones][0] : undefined
  const clock = zone && new Intl.DateTimeFormat('en-GB', {
    timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit',
    hourCycle: 'h23', hour: '2-digit', minute: '2-digit', second: '2-digit', fractionalSecondDigits: 3,
  })
  const header = columnNames[field] + (zone ? ` (${zone} 기준)` : zones.size ? ' (현지 시각순)' : '')
  const sortValue = (item: ConnectorItem) => {
    const value = item.metadata[field]
    if (!value) return ''
    const day = /^\d{4}-\d\d-\d\d$/.test(value)
    const offset = /(?:Z|[+-]\d\d:\d\d)$/
    if (zones.size) {
      if (day || !clock || !offset.test(value)) return value.replace(offset, '')
      const parts = Object.fromEntries(clock.formatToParts(new Date(value)).map(p => [p.type, p.value]))
      return `${parts.year}-${parts.month}-${parts.day}T${parts.hour}:${parts.minute}:${parts.second}.${parts.fractionalSecond}`
    }
    const instant = new Date(day ? value + 'T00:00:00' : value)
    return Number.isFinite(instant.getTime()) ? instant.toISOString() : value
  }
  return { header, sortValue }
}

function operationSort(field: Dimension, items: readonly ConnectorItem[]) {
  if (field !== 'start' && field !== 'end' && field !== 'updated') return
  if (!items.every(item => item.kind === 'deployment' || item.kind === 'test'
    || item.kind === 'log' || item.kind === 'alert')) return
  return { sortValue: (item: ConnectorItem) => {
    const value = item.metadata[field]
    if (!value || !/^\d{4}-\d\d-\d\dT.+(?:Z|[+-]\d\d:\d\d)$/.test(value)) return value ?? ''
    const instant = new Date(value)
    return Number.isFinite(instant.getTime()) ? instant.toISOString() : value
  } }
}

function columns(fields: readonly Dimension[], items: readonly ConnectorItem[]): DataTableColumn<ConnectorItem>[] {
  return [
    {
      id: 'title', header: '제목', width: '16rem', sortable: true, accessor: item => item.title,
      cell: item => html`<span className="cr-table-title">
        ${itemPortrait(item)}
        ${item.href
          ? html`<a href=${item.href} target="_blank" rel="noopener noreferrer"><bdi>${item.title}</bdi></a>`
          : html`<bdi>${item.title}</bdi>`}
      </span>`,
    },
    ...(items.some(tableText) ? [{
      id: 'excerpt', header: '내용', width: '20rem', sortable: true, accessor: tableText,
    }] : []),
    ...(items.some(item => item.properties?.length) ? [{
      id: 'properties', header: '속성', width: '16rem',
      accessor: (item: ConnectorItem) => item.properties?.map(prop =>
        prop.name + ' · ' + prop.values.map(option => option.text).join(', ')).join(' / '),
    }] : []),
    ...(items.some(item => item.files?.length) ? [{
      id: 'fileNames', header: '파일 이름', width: '14rem', sortable: true,
      accessor: (item: ConnectorItem) => item.files?.map(file => file.name).join(', '),
      cell: (item: ConnectorItem) => item.files?.map((file, i) => html`<div key=${i}>
        ${file.href ? html`<a href=${file.href} rel="noopener noreferrer" target="_blank"><bdi>${file.name}</bdi></a>`
          : html`<bdi>${file.name}</bdi>`}
      </div>`),
    }] : []),
    ...(items.some(item => item.timestamp) ? [{
      id: 'timestamp', header: '시각 (UTC)', width: '12rem', sortable: true, accessor: (item: ConnectorItem) => item.timestamp,
    }] : []),
    ...fields.map(field => ({
      id: field, header: columnNames[field], width: '8rem', sortable: true,
      accessor: (item: ConnectorItem) => item.metadata[field],
      ...calendarSort(field, items),
      ...operationSort(field, items),
      ...((field === 'duration' || field === 'elapsed') && items.some(item => item.durationMs !== undefined) && {
        sortValue: (item: ConnectorItem) => item.durationMs,
        sortUndefined: 'last' as const,
      }),
      cell: (item: ConnectorItem) => bylines(item, field) ?? item.metadata[field]
        ?? html`<span className="dtable-absent">${tCommon('empty')}</span>`,
    })),
  ]
}

function ResultTable({ items, fields, filter, clear, clearRef }: {
  readonly items: readonly ConnectorItem[]
  readonly fields: readonly Dimension[]
  readonly filter?: Group
  readonly clear: () => void
  readonly clearRef: Ref<HTMLButtonElement>
}) {
  const summary = useId()
  const data = filter ? items.filter(item => filter.identity !== undefined
    ? item[assigneeIdentity] === filter.identity
    : item.metadata[filter.field] === filter.value) : items
  const label = filter?.identity && !data.length ? '목록에 없음'
    : filter && groupName(data[0]?.metadata[filter.field] ?? filter.value)
  const cols = useMemo(() => columns(fields, items), [fields, items])
  return html`
    ${filter && html`
      <div className="connector-controls">
        <span id=${summary}>${columnNames[filter.field]} · <bdi>${label}</bdi> · ${data.length}건</span>
        <button type="button" className="btn-ghost" ref=${clearRef} aria-describedby=${summary} onClick=${clear}>필터 해제</button>
      </div>
    `}
    <${DataTable} data=${data} columns=${cols} caption="커넥터 조회 결과"
      className="connector-grid" maxHeight="min(45dvh, 25rem)" />
  `
}

export function useConnectorItemView() {
  return useState<View>({ kind: 'cards' })
}

// This is a breakdown of the rows on the current page. Reuse the chart's
// exact grouping and table filter, including the bucket for a missing value.
function StatusBreakdown({ items, service, inspect }: {
  readonly service: Service
  readonly items: readonly ConnectorItem[]
  readonly inspect: (group: Group) => void
}) {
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

export function ConnectorItemViews({ items, service, children, selection, inTimeline }: {
  readonly service: Service
  readonly inTimeline?: boolean
  readonly selection: ReturnType<typeof useConnectorItemView>
  readonly items: readonly ConnectorItem[]
  readonly children: ReactNode
}) {
  const fields = useMemo(() => dimensions.filter(field => items.some(item => item.metadata[field] !== undefined)), [items])
  const [view, setView] = selection
  const [picked, setPicked] = useState<Dimension | null>(null)
  const field = picked && fields.includes(picked) ? picked : fields[0]
  const photos = useResultPhotos(items)
  const multiple = items.length > 1
  // A refresh can leave just one unrelated result. Keep an active
  // filter visible and removable even when the view picker disappears.
  const table = view.kind === 'table' && (multiple || !!view.filter)
  const mode = !multiple || (view.kind === 'chart' && !field) ? 'cards' : view.kind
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
  const clear = () => {
    // The picker disappears if a refresh leaves a single item. Its named
    // result region stays mounted when returning to that item's card.
    const target = toolbar.current?.querySelector<HTMLButtonElement>('[role="radio"][aria-checked="true"]')
      ?? clearRef.current?.closest<HTMLElement>('.connector-results')
    target?.focus()
    setView({ kind: 'table' })
  }
  const controls = multiple || !!photos.button
  const hasStatus = fields.includes('status') || fields.includes('level')
  return html`<${CurrentPhotos.Provider} value=${photos.value}>
    ${controls && html`<div className="connector-controls" ref=${toolbar}>
      ${multiple && html`<span className="tnum">받은 결과 ${items.length}건</span>`}
      ${photos.button}
      ${multiple && html`<${SegmentedControl} ariaLabel="결과 보기" value=${mode}
        options=${field ? [cardsChoice, tableChoice, chartChoice] : [cardsChoice, tableChoice]}
        onChange=${(kind: View['kind']) => setView({ kind })} />`}
    </div>`}
    ${inTimeline && multiple && mode === 'cards' && hasStatus && html`
      <${StatusBreakdown} items=${items} service=${service} inspect=${inspect} />
    `}
    ${!table && mode === 'cards' && children}
    ${table && html`
      <${ResultTable} items=${items} fields=${fields} filter=${view.filter} clear=${clear} clearRef=${clearRef} />
    `}
    ${mode === 'chart' && field && html`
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
