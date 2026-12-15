import { useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { ChevronLeft, ChevronRight, Clock3, Server, UserRound, Users } from 'lucide-react'
import { html } from '../../lib/html'
import { KeeperBadge } from '../../components/keeper-badge'
import { newestFirst, rowKeeper, type TimelineRow } from './connector-timeline-model'
import { useTimelinePlayback } from './connector-timeline-playback'
import { displayZone } from './connector-timeline-facets'
import './connector-timeline-columns.css'

export type ColumnMode = 'keeper' | 'service' | 'account' | 'runtime'
export type TimeScale = 'second' | 'minute' | 'ten_minutes' | 'hour'
export interface TimelineAccounts {
  readonly mine: string
  readonly operators: ReadonlySet<string>
  readonly personal: ReadonlyMap<string, string>
  readonly runtime: ReadonlyMap<string, { id: string; label: string }>
}

const intervals = { second: 1, minute: 60, ten_minutes: 600, hour: 3600 } as const
// These format already-local clock coordinates without applying the zone twice.
const dayFormat = new Intl.DateTimeFormat('ko-KR', { timeZone: 'UTC', year: 'numeric', month: 'long', day: 'numeric', weekday: 'short' })
const minuteFormat = new Intl.DateTimeFormat('ko-KR', { timeZone: 'UTC', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const secondFormat = new Intl.DateTimeFormat('ko-KR', { timeZone: 'UTC', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' })

type Column = { id: string; label: string; keeper?: string; provider?: string; personal?: boolean }
function columnFor(row: TimelineRow, mode: ColumnMode, accounts?: TimelineAccounts): Column {
  const keeper = rowKeeper(row)
  if (mode === 'service') {
    const { providerId, providerLabel } = row.connection
    return { id: 'service:' + providerId, label: providerLabel, provider: providerId }
  }
  if (keeper === null) return { id: 'public', label: '서버 공용' }
  switch (mode) {
    case 'keeper': return { id: 'keeper:' + keeper, label: accounts?.personal.get(keeper) ?? keeper, keeper }
    case 'account':
      if (accounts?.personal.has(keeper)) return { id: 'mine', label: accounts.mine, personal: true }
      if (accounts?.operators.has(keeper)) return { id: 'operator', label: '서버 운영자' }
      return { id: 'unknown', label: '소유 계정 미확인' }
    case 'runtime': {
      const runtime = accounts?.runtime.get(keeper)
      return runtime ? { id: 'runtime:' + runtime.id, label: runtime.label } : { id: 'unknown', label: '실행 계정 미확인' }
    }
  }
}

// Keep the clock label separate from elapsed time. The first half of a
// local hour can be skipped, and a fall-back can repeat the same label.
function coordinate(instant: Date | null, scale: TimeScale) {
  if (!instant) return { start: null, wall: null, offset: null }
  const offset = instant.getTimezoneOffset()
  const unit = intervals[scale] * 1000
  const wall = Math.floor((instant.getTime() - offset * 60_000) / unit) * unit
  return { start: wall + offset * 60_000, wall, offset }
}

function offsetLabel(offset: number) {
  const minutes = Math.abs(offset)
  return (offset > 0 ? '−' : '+') + String(Math.floor(minutes / 60)).padStart(2, '0') + ':' + String(minutes % 60).padStart(2, '0')
}

type Tick = ReturnType<typeof coordinate> & {
  readonly day: string
  readonly cells: Map<number, TimelineRow[]>
}

export function timelineColumns(rows: readonly TimelineRow[], mode: ColumnMode, scale: TimeScale,
  accounts?: TimelineAccounts, page?: { all: readonly TimelineRow[]; previous?: readonly string[] }) {
  // A new event can push every row in a lane past the first page. Keep its
  // place while it has matches, even when none are in the current slice.
  const all = page?.all ?? rows
  const order = new Set(page?.previous)
  const byId = new Map<string, Column & { position: number; count: number; total: number; waiting: number; firstWaiting?: number }>()
  for (const [index, row] of all.entries()) {
    const owner = columnFor(row, mode, accounts)
    order.add(owner.id)
    let column = byId.get(owner.id)
    if (!column) {
      column = { ...owner, position: 0, count: 0, total: 0, waiting: 0 }
      byId.set(owner.id, column)
    }
    column.total++
    if (row.outcome === 'waiting') {
      column.waiting++
      column.firstWaiting ??= index
    }
  }
  const columns = []
  for (const id of order) {
    const column = byId.get(id)
    if (!column) continue
    column.position = columns.length + 2
    columns.push(column)
  }
  const ticks: Tick[] = []
  const offsets = new Set<number>()
  for (const row of rows) {
    const column = byId.get(columnFor(row, mode, accounts).id)!
    column.count++
    const point = coordinate(row.instant, scale)
    let tick = ticks.at(-1)
    if (!tick || tick.wall !== point.wall || tick.offset !== point.offset) {
      tick = { ...point, day: row.day, cells: new Map() }
      ticks.push(tick)
      if (point.offset !== null) offsets.add(point.offset)
    }
    const entries = tick.cells.get(column.position)
    if (entries) entries.push(row)
    else tick.cells.set(column.position, [row])
  }
  const last = ticks.at(-1)
  const next = all[rows.length]
  const following = next && coordinate(next.instant, scale)
  const partial = !!last && !!following && last.wall === following.wall && last.offset === following.offset
  return { columns, ticks, partial, showOffsets: offsets.size > 1 }
}

function elapsedLabel(seconds: number) {
  const days = Math.floor(seconds / 86400)
  const hours = Math.floor(seconds % 86400 / 3600)
  const minutes = Math.floor(seconds % 3600 / 60)
  const rest = seconds % 60
  return [days && days + '일', hours && hours + '시간', minutes && minutes + '분', rest && rest + '초'].filter(Boolean).join(' ')
}

export function TimelineColumns({ rows, all, mode, scale, accounts, render, mark, more, selection, workKey, revealThrough, onKeeper, onProvider }: {
  rows: readonly TimelineRow[]
  all: readonly TimelineRow[]
  mode: ColumnMode
  scale: TimeScale
  accounts?: TimelineAccounts
  render: (row: TimelineRow, playing: boolean) => ReactNode
  mark: (id: string, label: string) => ReactNode
  more: ReactNode
  selection: object
  workKey?: string | null
  revealThrough: (index: number) => void
  onKeeper: (name: string) => void
  onProvider: (id: string) => void
}) {
  const scroll = useRef<HTMLDivElement>(null)
  const scope = useMemo(() => workKey ? { workKey, mode, scale, selection } : null, [workKey, mode, scale, selection])
  const { current, controls } = useTimelinePlayback(rows, scope, scroll, accounts?.personal)
  const latest = useMemo(() => all.reduce<TimelineRow | undefined>((prior, row) =>
    row.instant && (!prior || newestFirst(row, prior) < 0) ? row : prior, undefined), [all])
  const previous = useRef<{ mode: ColumnMode; selection: object; ids: string[] } | null>(null)
  const { columns, ticks, partial, showOffsets } = useMemo(() => {
    const prior = previous.current
    return timelineColumns(rows, mode, scale, accounts, {
      all, previous: prior?.selection === selection && prior.mode === mode ? prior.ids : undefined,
    })
  }, [rows, all, mode, scale, accounts, selection])
  // Only committed renders establish an order for subsequent event batches.
  useLayoutEffect(() => {
    previous.current = { mode, selection, ids: columns.map(column => column.id) }
  }, [columns, mode, selection])
  const clock = scale === 'second' ? secondFormat : minuteFormat
  const [edge, setEdge] = useState({ left: true, right: true })
  useLayoutEffect(() => {
    const pane = scroll.current
    if (!pane) return
    const measure = () => {
      const left = pane.scrollLeft <= 1
      const right = pane.scrollLeft + pane.clientWidth >= pane.scrollWidth - 1
      setEdge(prev => prev.left === left && prev.right === right ? prev : { left, right })
    }
    measure()
    const observer = typeof ResizeObserver !== 'undefined' ? new ResizeObserver(measure) : null
    observer?.observe(pane)
    if (pane.firstElementChild) observer?.observe(pane.firstElementChild)
    pane.addEventListener('scroll', measure, { passive: true })
    return () => {
      observer?.disconnect()
      pane.removeEventListener('scroll', measure)
    }
  }, [columns.length])
  const reveal = useRef<{ lane: string; row: string } | null>(null)
  const focusPending = (position: number) => {
    const pending = scroll.current?.querySelector<HTMLElement>(
      `[data-lane="${position}"] > article[data-outcome="waiting"]`)
    if (!pending) return
    pending.scrollIntoView?.({ block: 'start', inline: 'nearest' })
    pending.focus({ preventScroll: true })
  }
  // A matching lane may have no entries on the visible page. Only focus
  // the requested decision after that page has actually reached the DOM.
  const goToPending = (column: typeof columns[number]) => {
    const index = column.firstWaiting
    if (index === undefined) return
    if (index < rows.length) return focusPending(column.position)
    reveal.current = { lane: column.id, row: all[index]!.id }
    revealThrough(index)
  }
  useLayoutEffect(() => {
    const target = reveal.current
    if (!target) return
    reveal.current = null
    const column = columns.find(c => c.id === target.lane)
    if (column?.firstWaiting !== undefined && rows[column.firstWaiting]?.id === target.row) {
      focusPending(column.position)
    }
  }, [columns, rows])
  const step = (delta: number) => {
    const pane = scroll.current
    const column = pane?.querySelector('.ct-column-head')
    if (pane && column) pane.scrollLeft += delta * column.getBoundingClientRect().width
  }
  useLayoutEffect(() => {
    if (scroll.current) {
      scroll.current.scrollLeft = 0
      scroll.current.scrollTop = 0
    }
  }, [selection, mode, scale])
  return html`
    <div className="ct-comparison">
      <div className="ct-column-info" data-playing=${!!current}>
        <span><${Clock3} size=${14} aria-hidden="true" />${displayZone} · ${columns.length}열 · ${rows.length.toLocaleString()}${all.length > rows.length ? ' / ' + all.length.toLocaleString() : ''}건</span>
        <span>${mode === 'runtime' ? '현재 런타임에 연결된 계정 기준' : '같은 시간대의 활동을 나란히 표시합니다.'}</span>
        ${controls}
        ${!current && !(edge.left && edge.right) && html`<div>
          <button type="button" disabled=${edge.left} aria-label="이전 열" onClick=${() => step(-1)}><${ChevronLeft} size=${15} /></button>
          <button type="button" disabled=${edge.right} aria-label="다음 열" onClick=${() => step(1)}><${ChevronRight} size=${15} /></button>
        </div>`}
      </div>
      <div className="ct-column-scroll" ref=${scroll} role="region" aria-label="시간대별 활동 비교" tabIndex=${0}>
        <div className="ct-grid" inert=${!!current} style=${{ '--ct-cols': columns.length }}>
          <div className="ct-grid-row ct-grid-head">
            <span className="ct-axis">시각</span>
            ${columns.map(col => html`<div key=${col.id} className="ct-column-head" data-provider=${col.provider}>
              ${col.keeper ? html`<${KeeperBadge} id=${col.keeper} name=${col.label} variant="sigil" portrait size="sm" />`
                : col.provider ? mark(col.provider, col.label)
                  : html`<${col.personal ? UserRound : col.id === 'public' ? Server : Users} size=${16} aria-hidden="true" />`}
              ${col.keeper ? html`<button type="button" title=${col.label} aria-label=${col.label + ' Keeper만 보기'}
                onClick=${() => onKeeper(col.keeper!)}><bdi>${col.label}</bdi></button>`
                : col.provider ? html`<button type="button" title=${col.label} aria-label=${col.label + '만 보기'}
                  onClick=${() => onProvider(col.provider!)}><bdi>${col.label}</bdi></button>`
                : html`<bdi title=${col.label}>${col.label}</bdi>`}
              ${col.waiting > 0 && html`<button type="button" className="ct-lane-wait"
                aria-label=${col.label + ' 응답 대기 ' + col.waiting + '건 중 첫 번째로 이동'}
                title="이 열의 첫 응답 대기 건으로 이동"
                onClick=${() => goToPending(col)}>대기 ${col.waiting}</button>`}
              <small title=${col.count < col.total ? '표시한 기록 / 필터에 맞는 기록' : undefined}>
                ${col.count.toLocaleString()}${col.count < col.total ? '/' + col.total.toLocaleString() : '건'}
              </small>
            </div>`)}
          </div>
          ${ticks.map((tick, i) => {
            const previous = ticks[i - 1]
            const dated = tick.start !== null
            const gap = tick.start !== null && previous?.start != null
              ? Math.abs(tick.start - previous.start) / 1000 - intervals[scale] : 0
            const dayChanged = tick.day !== previous?.day
            const marker = current ?? latest
            const marked = marker && Array.from(tick.cells.values()).some(items => items.includes(marker))
            const paired = tick.cells.size > 1 && Array.from(tick.cells.values()).every(items =>
              items.length === 1 && items[0]?.flow === 'decision' && items[0].outcome === 'waiting')
            return html`<div key=${tick.wall + '/' + tick.offset} className="ct-tick">
              ${(dayChanged || gap > 0) && html`<div className="ct-grid-divider">
                <div>
                  ${dayChanged && html`<strong>${dated ? dayFormat.format(tick.wall!) : '시각 미기록'}</strong>`}
                  ${gap > 0 && html`<span>⋯ ${elapsedLabel(gap)} 간격</span>`}
                </div>
              </div>`}
              <div className="ct-grid-row ct-grid-events" data-paired=${paired || undefined}>
                <span className="ct-axis" data-marked=${marked || undefined} title=${dated ? 'UTC' + offsetLabel(tick.offset!) : undefined}>
                  ${dated ? clock.format(tick.wall!) : '—'}
                  ${showOffsets && dated && html`<br /><small>${offsetLabel(tick.offset!)}</small>`}
                  ${partial && i === ticks.length - 1 && html`<br /><small title="더 보기로 같은 시간대의 나머지 기록을 확인하세요.">일부 표시</small>`}
                  ${marked && html`<i key=${marker.id} aria-hidden="true"></i>`}
                </span>
                ${Array.from(tick.cells, ([position, items]) => html`<div key=${columns[position - 2]!.id}
                  className="ct-cell" data-lane=${position} role="group" aria-label=${columns[position - 2]!.label}
                  style=${{ gridColumn: position }}>
                  ${items.map(row => render(row, current === row))}
                </div>`)}
              </div>
            </div>`
          })}
        </div>
        ${more}
      </div>
    </div>`
}
