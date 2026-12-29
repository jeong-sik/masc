import { useId, useMemo, type Ref } from 'react'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { tCommon } from '../../lib/copy'
import { html } from '../../lib/html'
import { bylines, itemPortrait } from './connector-people'
import { assigneeIdentity, columnNames, type ConnectorItem, type Dimension } from './connector-model'
import { statusVisual } from './connector-scan-status'

export type Group = {
  readonly field: Dimension
  readonly value: string | undefined
  readonly identity?: string
}

export const missingValue = '값 없음'

export function groupName(value: string | undefined): string {
  return value === undefined ? missingValue : `“${value}”`
}

export function filterByGroup(items: readonly ConnectorItem[], filter: Group): readonly ConnectorItem[] {
  return items.filter(item => filter.identity !== undefined
    ? item[assigneeIdentity] === filter.identity
    : item.metadata[filter.field] === filter.value)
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
      id: field, header: columnNames[field], width: field === 'status' ? '10rem' : '8rem', sortable: true,
      accessor: (item: ConnectorItem) => item.metadata[field],
      ...calendarSort(field, items),
      ...operationSort(field, items),
      ...((field === 'duration' || field === 'elapsed') && items.some(item => item.durationMs !== undefined) && {
        sortValue: (item: ConnectorItem) => item.durationMs,
        sortUndefined: 'last' as const,
      }),
      cell: (item: ConnectorItem) => {
        const people = bylines(item, field)
        if (people) return people
        const value = item.metadata[field]
        if (value === undefined) return html`<span className="dtable-absent">${tCommon('empty')}</span>`
        if (field === 'status' && (item.kind === 'issue' || item.kind === 'pull_request')) {
          const visual = statusVisual(item)
          return html`<span className="cr-status-pill" data-cat=${visual.category} title=${value} aria-description=${visual.description}>
            <${visual.icon} size=${13} aria-hidden="true" />
            <span>${value}</span>
          </span>`
        }
        return value
      },
    })),
  ]
}

export function ResultTable({ items, fields, filter, clear, clearRef }: {
  readonly items: readonly ConnectorItem[]
  readonly fields: readonly Dimension[]
  readonly filter?: Group
  readonly clear: () => void
  readonly clearRef: Ref<HTMLButtonElement>
}) {
  const summary = useId()
  const data = filter ? filterByGroup(items, filter) : items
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
