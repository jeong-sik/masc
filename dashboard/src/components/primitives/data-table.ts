/**
 * Virtualized `@tanstack/react-table` v9 data grid primitive.
 *
 * - Right-aligned `tabular-nums slashed-zero` on numeric columns (`.is-num`).
 * - Honest `Observed<T>` formatting (`"없음"` for absent, `"미보고"` for unreported, `"0"` for zero).
 * - Automatic `@container dtable (max-width: 767px)` mobile card collapse via `data-label`.
 * - Virtualized scrolling via `@tanstack/virtual-core` when row count exceeds `virtualizeThreshold`.
 *   A windowed row is measured as drawn; `estimateRowHeight` stands in only until then.
 * - Columns with a declared `width` keep their place whichever rows are drawn.
 */

import { html } from '../../lib/html'
import {
  type ReactNode,
  useCallback,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import {
  createColumnHelper,
  createSortedRowModel,
  flexRender,
  rowSortingFeature,
  sortFns,
  tableFeatures,
  useTable,
  type SortingState,
} from '@tanstack/react-table'
import { formatObserved, type Observed } from '../../core/resource-cache'
import { resolveCopy, tCommon } from '../../lib/copy'
import { EmptyState } from '../common/feedback-state'
import { useVirtualList } from './virtual-list'
import { isUnmodifiedKeyDown } from '../../lib/keyboard'

const TABLE_FEATURES = tableFeatures({
  rowSortingFeature,
  sortedRowModel: createSortedRowModel(),
  sortFns,
})

export interface DataTableColumn<T> {
  readonly id: string
  readonly header: string
  readonly headerMuted?: boolean
  readonly accessor?: (row: T) => unknown
  readonly cell?: (row: T) => ReactNode
  readonly observed?: (row: T) => Observed<unknown>
  readonly formatValue?: (value: unknown) => string
  readonly numeric?: boolean
  readonly sortable?: boolean
  readonly sortValue?: (row: T) => string | number | bigint | undefined
  readonly sortUndefined?: 'first' | 'last'
  /**
   * The column's width, as CSS: `'8rem'`, `'30%'`.
   *
   * A table with a width on any column is laid out from its columns and not
   * from its rows. A windowed table needs that: sized from the rows it has
   * drawn, its columns move as it scrolls.
   *
   * Give a column the width of its widest value on one line. With a width on
   * every column, room left over is spread across them in proportion, and a
   * table with less room than their sum scrolls sideways. A column without a
   * width takes what the others leave, down to nothing.
   */
  readonly width?: string
}

export interface DataTableProps<T> {
  readonly data: readonly T[]
  readonly columns: readonly DataTableColumn<T>[]
  readonly getRowId?: (row: T, index: number) => string
  readonly selectedRowId?: string | null
  readonly onRowClick?: (row: T) => void
  readonly onSortedRowsChange?: (rows: readonly T[]) => void
  readonly estimateRowHeight?: number
  readonly virtualizeThreshold?: number
  readonly maxHeight?: number | string
  readonly emptyLabel?: string
  readonly caption?: string
  readonly className?: string
  /** The order the table opens in. The header shows it from the first paint,
   *  so a reader never has to guess what a list is sorted by. */
  readonly initialSort?: InitialSort
}

type InitialSort = { readonly id: string; readonly desc?: boolean }

/** The order a table shows with the columns it has now. A parent may drop a
 *  column while the table stays, as when a column every row agrees on is
 *  said once above the table: a sort on a column that left is dropped, and a
 *  table that opened in a column's order goes back to it rather than to an
 *  order no header names. The same array comes back while nothing left. */
function sortingForColumns(
  sorting: SortingState,
  columnIds: ReadonlySet<string>,
  initialSort: InitialSort | undefined,
): SortingState {
  const kept = sorting.filter((entry) => columnIds.has(entry.id))
  if (kept.length === sorting.length) return sorting
  if (kept.length > 0 || initialSort === undefined || !columnIds.has(initialSort.id)) return kept
  return [{ id: initialSort.id, desc: initialSort.desc === true }]
}

function resolveCellTooltip<T>(col: DataTableColumn<T>, row: T): string | undefined {
  if (col.cell) {
    if (col.sortValue) {
      const sv = col.sortValue(row)
      if (typeof sv === 'string' && sv.length > 24) return sv
    }
    return undefined
  }
  if (col.observed) {
    const obs = col.observed(row)
    if (obs.kind === 'failed') return obs.error.message
    if (obs.kind !== 'value') return undefined
    const text = formatObserved(obs, col.formatValue)
    return text.length > 24 ? text : undefined
  }
  const raw = col.accessor ? col.accessor(row) : undefined
  if (raw === undefined || raw === null) return undefined
  const text = col.formatValue ? col.formatValue(raw) : String(raw)
  return text.length > 24 ? text : undefined
}

function renderCellContent<T>(col: DataTableColumn<T>, row: T): ReactNode {
  if (col.cell) return col.cell(row)
  if (col.observed) {
    const obs = col.observed(row)
    const text = formatObserved(obs, col.formatValue)
    if (obs.kind === 'absent' || obs.kind === 'unreported') {
      return html`<span className="dtable-absent">${text}</span>`
    }
    return text
  }
  const raw = col.accessor ? col.accessor(row) : undefined
  if (raw === undefined || raw === null) {
    return html`<span className="dtable-absent">${tCommon('empty')}</span>`
  }
  return col.formatValue ? col.formatValue(raw) : String(raw)
}

// Keep cell rendering behind a stable component type so rebuilding `columns`
// updates existing cell subtrees in place instead of unmounting/remounting
// every cell (which would drop focus and re-run child effects).
function DataCell<T>({ col, row }: { readonly col: DataTableColumn<T>; readonly row: T }) {
  return html`${renderCellContent(col, row)}`
}

export function DataTable<T extends object>(props: DataTableProps<T>) {
  const scrollRef = useRef<HTMLDivElement>(null)
  const [sorting, setSorting] = useState<SortingState>(() =>
    props.initialSort ? [{ id: props.initialSort.id, desc: props.initialSort.desc === true }] : [])
  const threshold = props.virtualizeThreshold ?? 80
  const rowHeight = props.estimateRowHeight ?? 38

  const columnMetaById = useMemo(() => {
    const map = new Map<string, DataTableColumn<T>>()
    for (const col of props.columns) map.set(col.id, col)
    return map
  }, [props.columns])
  const columnIds = useMemo(() => new Set(columnMetaById.keys()), [columnMetaById])
  // The table keeps its rows, scroll and focus when its columns change; only
  // the order follows the columns it has. The order is the state itself while
  // no sorted column left. When one did, the dropped order is kept in the
  // state too, so the column coming back does not bring its old order back
  // with no press.
  const initialSortId = props.initialSort?.id
  const initialSortDesc = props.initialSort?.desc === true
  const shownSorting = useMemo(
    () => sortingForColumns(
      sorting,
      columnIds,
      initialSortId === undefined ? undefined : { id: initialSortId, desc: initialSortDesc },
    ),
    [sorting, columnIds, initialSortId, initialSortDesc],
  )
  if (shownSorting !== sorting) setSorting(shownSorting)

  const tanstackColumns = useMemo(() => {
    const helper = createColumnHelper<typeof TABLE_FEATURES, T>()
    return props.columns.map((col) =>
      helper.accessor(
        (row) => {
          if (col.sortValue) return col.sortValue(row)
          if (col.observed) {
            const obs = col.observed(row)
            return obs.kind === 'value' ? obs.data : null
          }
          return col.accessor ? col.accessor(row) : ''
        },
        {
          id: col.id,
          header: col.header,
          enableSorting: col.sortable ?? false,
          ...(col.sortUndefined && { sortUndefined: col.sortUndefined }),
          cell: (ctx) => renderCellContent(col, ctx.row.original),
        },
      ),
    )
  }, [props.columns])

  // A row caches each column's value the first time it is read. New column
  // definitions may read newer data (an open-PR count that arrived later), so
  // they get new rows.
  const dataArray = useMemo(() => [...props.data], [props.data, tanstackColumns])

  const table = useTable<typeof TABLE_FEATURES, T>({
    features: TABLE_FEATURES,
    data: dataArray,
    columns: tanstackColumns,
    state: { sorting: shownSorting },
    onSortingChange: setSorting,
    // A table that opens in a column's order always says its order: a press
    // on a header turns the order round or moves it to that column. It never
    // leaves the rows in an order that no header names.
    enableSortingRemoval: props.initialSort === undefined,
    getRowId: props.getRowId
      ? (row, index) => props.getRowId!(row, index)
      : undefined,
  })

  const rows = table.getRowModel().rows
  const shouldVirtualize = rows.length > threshold
  const sized = props.columns.some((col) => col.width !== undefined)

  const sortedOriginals = useMemo(() => rows.map((r) => r.original), [rows])
  const onSortedRowsChange = props.onSortedRowsChange
  useLayoutEffect(() => {
    onSortedRowsChange?.(sortedOriginals)
  }, [onSortedRowsChange, sortedOriginals])

  useLayoutEffect(() => {
    if (!shouldVirtualize || props.selectedRowId == null) return
    const el = scrollRef.current
    if (!el) return
    const idx = rows.findIndex((r) => r.id === props.selectedRowId)
    if (idx < 0) return
    const estTop = idx * rowHeight
    const estBottom = estTop + rowHeight
    if (estTop < el.scrollTop) {
      el.scrollTop = estTop
    } else if (estBottom > el.scrollTop + el.clientHeight) {
      el.scrollTop = estBottom - el.clientHeight
    }
  }, [shouldVirtualize, props.selectedRowId, rows, rowHeight])

  // A measured height belongs to a row, not to a position: after a sort or a
  // filter the row at an index is another row.
  const getItemKey = useCallback((index: number) => rows[index]?.id ?? index, [rows])
  const getScrollElement = useCallback(() => scrollRef.current, [])
  const estimateSize = useCallback(() => rowHeight, [rowHeight])

  const { virtualItems, totalSize, measureElement } = useVirtualList({
    count: shouldVirtualize ? rows.length : 0,
    getScrollElement,
    estimateSize,
    overscan: 8,
    initialHeight: typeof props.maxHeight === 'number' ? props.maxHeight : 480,
    getItemKey,
  })

  // A row drawn in a window is watched by its index. Keyed by mode, the body is
  // built anew when the window comes or goes, so no such row is kept as a row
  // of the whole list, which has no index.
  const bodyKey = shouldVirtualize ? 'window' : 'all'

  const visibleRows = shouldVirtualize
    ? virtualItems.map((vi) => ({ row: rows[vi.index]!, vi }))
    : rows.map((row) => ({ row, vi: null }))

  const topPadding = shouldVirtualize && virtualItems.length > 0 ? virtualItems[0]!.start : 0
  const bottomPadding = shouldVirtualize && virtualItems.length > 0
    ? Math.max(0, totalSize - virtualItems[virtualItems.length - 1]!.end)
    : 0

  const scrollStyle = props.maxHeight !== undefined
    ? { maxHeight: typeof props.maxHeight === 'number' ? `${props.maxHeight}px` : props.maxHeight }
    : undefined
  const trimmedCaption = props.caption?.trim() ?? ''
  const scrollLabel = trimmedCaption !== ''
    ? (/(?:표|table)$/i.test(trimmedCaption)
        ? `${trimmedCaption} ${resolveCopy({ ko: '스크롤', en: 'scroll' })}`
        : `${trimmedCaption} ${resolveCopy({ ko: '표', en: 'table' })}`)
    : resolveCopy({ ko: '데이터 표', en: 'Data table' })

  return html`
    <div className=${`dtable-wrap ${props.className ?? ''}`.trim()}>
      <div
        ref=${scrollRef}
        className="dtable-scroll ap-scroll-shadow"
        style=${scrollStyle}
        tabIndex=${0}
        role="group"
        aria-label=${scrollLabel}
      >
        <table className="dtable" data-sized=${sized ? 'true' : undefined}>
          ${props.caption && html`<caption className="sr-only">${props.caption}</caption>`}
          ${sized && html`
            <colgroup>
              ${props.columns.map((col) => html`
                <col key=${col.id} style=${col.width !== undefined ? { width: col.width } : undefined} />
              `)}
            </colgroup>
          `}
          <thead>
            ${table.getHeaderGroups().map((group) => html`
              <tr key=${group.id}>
                ${group.headers.map((header) => {
                  const meta = columnMetaById.get(header.column.id)
                  const canSort = header.column.getCanSort()
                  const sorted = header.column.getIsSorted()
                  const ariaSort = sorted === 'asc'
                    ? 'ascending'
                    : sorted === 'desc'
                      ? 'descending'
                      : undefined
                  const label = flexRender(header.column.columnDef.header, header.getContext())
                  return html`
                    <th
                      key=${header.id}
                      scope="col"
                      className=${meta?.numeric ? 'is-num' : ''}
                      data-muted=${meta?.headerMuted || undefined}
                      aria-sort=${ariaSort}
                      title=${sized ? meta?.header : undefined}
                    >
                      ${canSort
                        ? html`
                            <button
                              type="button"
                              className="dtable-sort-btn"
                              onClick=${header.column.getToggleSortingHandler()}
                            >
                              <span className="dtable-sort-label">${label}</span>
                              <span aria-hidden="true">
                                ${sorted === 'asc' ? '▲' : sorted === 'desc' ? '▼' : '↕'}
                              </span>
                            </button>
                          `
                        : label}
                    </th>
                  `
                })}
              </tr>
            `)}
          </thead>
          <tbody key=${bodyKey}>
            ${rows.length === 0
              ? html`
                  <tr>
                    <td colSpan=${Math.max(1, props.columns.length)}>
                      <${EmptyState} compact message=${props.emptyLabel ?? tCommon('noData')} />
                    </td>
                  </tr>
                `
              : html`
                  ${topPadding > 0 && html`
                    <tr aria-hidden="true">
                      <td colSpan=${props.columns.length} style=${{ height: `${topPadding}px`, padding: 0, border: 'none' }} />
                    </tr>
                  `}
                  ${visibleRows.map(({ row, vi }) => {
                    const isSelected = props.selectedRowId != null && row.id === props.selectedRowId
                    const isInteractiveDescendant = (target: EventTarget | null, currentTarget: EventTarget | null): boolean =>
                      target !== currentTarget
                      && target instanceof HTMLElement
                      && target.closest('button, a, input, select, textarea, [role="button"]') !== null
                    return html`
                      <tr
                        key=${row.id}
                        ref=${vi ? measureElement : undefined}
                        data-index=${vi ? vi.index : undefined}
                        data-selected=${isSelected ? 'true' : undefined}
                        tabIndex=${props.onRowClick ? 0 : undefined}
                        onClick=${props.onRowClick ? (event: ReactMouseEvent) => {
                          if (event.defaultPrevented) return
                          if (isInteractiveDescendant(event.target, event.currentTarget)) return
                          props.onRowClick!(row.original)
                        } : undefined}
                        onKeyDown=${props.onRowClick ? (event: ReactKeyboardEvent) => {
                          if (!isUnmodifiedKeyDown(event)) return
                          if (event.key !== 'Enter' && event.key !== ' ') return
                          if (isInteractiveDescendant(event.target, event.currentTarget)) return
                          event.preventDefault()
                          if (!event.repeat) props.onRowClick!(row.original)
                        } : undefined}
                      >
                        ${row.getAllCells().map((cell) => {
                          const meta = columnMetaById.get(cell.column.id)
                          const cellTitle = meta ? resolveCellTooltip(meta, row.original) : undefined
                          return html`
                            <td
                              key=${cell.id}
                              className=${meta?.numeric ? 'is-num' : ''}
                              data-label=${meta?.header ?? cell.column.id}
                              title=${cellTitle}
                            >
                              ${meta
                                ? html`<${DataCell} col=${meta} row=${row.original} />`
                                : flexRender(cell.column.columnDef.cell, cell.getContext())}
                            </td>
                          `
                        })}
                      </tr>
                    `
                  })}
                  ${bottomPadding > 0 && html`
                    <tr aria-hidden="true">
                      <td colSpan=${props.columns.length} style=${{ height: `${bottomPadding}px`, padding: 0, border: 'none' }} />
                    </tr>
                  `}
                `}
          </tbody>
        </table>
      </div>
    </div>
  `
}
