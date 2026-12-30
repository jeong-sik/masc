/**
 * The tokens part of Usage: input by hour, stacked as cache reads, new input
 * and input that cannot be divided; the day's totals; and the runtimes ranked
 * by input. A table opens beside each chart. What the day cost, its turns and
 * its cache hit rate are on the charts above it.
 */

import { html } from '../../lib/html'
import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type ChangeEvent as ReactChangeEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { formatSharePercent } from '../../lib/format-metrics'
import { formatTimestampKo } from '../../lib/format-time'
import { isDismissEscape } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import type { RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'
import { readNotice, Section, TableToggle, type OverviewRead } from './quotas-overview-parts'
import {
  hourlyTokens,
  rankRuntimesByInput,
  tokenTotals,
  type HourTokens,
  type InputParts,
  type RuntimeTokenRow,
} from './quotas-tokens-model'
import { formatCompactNumber } from './types'
import './quotas-overview.css'
import './quotas-tokens.css'

function count(value: number | null, missing = false): string {
  if (value === null) return '보고 없음'
  return `${formatCompactNumber(value)}${missing ? ' (일부)' : ''}`
}

/** One part of an hour's input: not known when the input is not. */
function inputPart(hour: HourTokens, value: number): string {
  return count(hour.input === null ? null : value, hour.inputMissing)
}

function pct(value: number | null): string {
  return value === null ? '보고 없음' : formatSharePercent(value)
}

function hourLabel(startSec: number): string {
  const start = new Date(startSec * 1000)
  return `${String(start.getHours()).padStart(2, '0')}:00`
}

const CHART_HEIGHT = 160
/** The width drawn before the chart's box is measured. */
const UNMEASURED_CHART_WIDTH = 720
const CHART_TOP = 8
const CHART_BOTTOM = 20
const CHART_LEFT = 44
const BAR_GAP = 2
const RANK_BAR_HEIGHT = 8
const X_LABEL_EVERY_HOURS = 6

const TICK_UNITS: readonly (readonly [number, string])[] = [[1_000_000_000, 'B'], [1_000_000, 'M'], [1_000, 'k']]

/** An axis tick in the units of formatCompactNumber, without trailing zeros. */
function tickLabel(value: number): string {
  for (const [size, unit] of TICK_UNITS) {
    if (Math.abs(value) >= size) return `${Number((value / size).toFixed(2))}${unit}`
  }
  return String(Number(value.toFixed(2)))
}

/** The CSS width of the chart's box. The SVG is drawn at that width, so its
 *  text keeps its size instead of scaling with the box. */
function useBoxWidth(box: { readonly current: HTMLDivElement | null }): number {
  const [width, setWidth] = useState(UNMEASURED_CHART_WIDTH)
  useEffect(() => {
    const el = box.current
    if (el === null) return undefined
    const measure = () => {
      const measured = Math.round(el.clientWidth)
      if (measured > 0) setWidth(measured)
    }
    measure()
    if (typeof ResizeObserver === 'undefined') return undefined
    const observer = new ResizeObserver(measure)
    observer.observe(el)
    return () => observer.disconnect()
  }, [box])
  return width
}

function niceCeiling(value: number): number {
  if (value <= 0) return 1
  const magnitude = 10 ** Math.floor(Math.log10(value))
  for (const step of [1, 2, 2.5, 5, 10]) {
    if (step * magnitude >= value) return step * magnitude
  }
  return 10 * magnitude
}

interface HourTooltipProps {
  readonly hour: HourTokens
  readonly bucketMinutes: number
  /** The hovered bar's middle, in percent of the chart's width. */
  readonly xPct: number
}

/** Beyond these, the tooltip opens away from the chart's edge. */
const TIP_EDGE_PCT = 20

function HourTooltip(props: HourTooltipProps) {
  const { hour, xPct } = props
  const perMinute = hour.input !== null && hour.minutes > 0 ? hour.input / hour.minutes : null
  const end = hour.startSec + props.bucketMinutes * 60
  const side = xPct < TIP_EDGE_PCT ? 'qo-tip-start' : xPct > 100 - TIP_EDGE_PCT ? 'qo-tip-end' : ''
  return html`
    <div className=${`qo-tip ${side}`} role="status" style=${{ left: `${xPct}%` }}>
      <strong>${hourLabel(hour.startSec)}–${hourLabel(end)}${hour.minutes < props.bucketMinutes ? ` (${Math.round(hour.minutes)}분)` : ''}</strong>
      <dl>
        <dt>입력</dt><dd className="mono tnum">${count(hour.input, hour.inputMissing)}</dd>
        <dt><i className="qo-swatch qo-part-cache" aria-hidden="true"></i>캐시 읽기</dt><dd className="mono tnum">${inputPart(hour, hour.cacheRead)}</dd>
        <dt><i className="qo-swatch qo-part-fresh" aria-hidden="true"></i>새 입력</dt><dd className="mono tnum">${inputPart(hour, hour.fresh)}</dd>
        <dt><i className="qo-swatch qo-part-unsplit" aria-hidden="true"></i>나뉘지 않음</dt><dd className="mono tnum">${inputPart(hour, hour.unsplit)}</dd>
        <dt>출력</dt><dd className="mono tnum">${count(hour.output, hour.outputMissing)}</dd>
        <dt>턴</dt><dd className="mono tnum">${hour.turns}</dd>
        <dt>분당 입력</dt><dd className="mono tnum">${perMinute === null ? '—' : count(perMinute, hour.inputMissing)}</dd>
      </dl>
    </div>
  `
}

function HourChart(props: { readonly hours: readonly HourTokens[]; readonly bucketMinutes: number }) {
  // A refresh can fill in a missing count while the pointer stays put.
  const [hoverIndex, setHoverIndex] = useState<number | null>(null)
  const hovered = hoverIndex === null ? undefined : props.hours[hoverIndex]
  const box = useRef<HTMLDivElement | null>(null)
  const width = useBoxWidth(box)
  const plotWidth = width - CHART_LEFT
  const plotHeight = CHART_HEIGHT - CHART_TOP - CHART_BOTTOM
  const max = niceCeiling(props.hours.reduce((m, hour) => Math.max(m, hour.input ?? 0), 0))
  const slot = plotWidth / Math.max(props.hours.length, 1)
  const barWidth = Math.max(slot - BAR_GAP, 1)
  const y = (value: number) => CHART_TOP + plotHeight - (value / max) * plotHeight
  const ticks = [0, max / 2, max]
  return html`
    <div className="qo-chart" ref=${box} onMouseLeave=${() => setHoverIndex(null)}>
      <svg
        width=${width}
        height=${CHART_HEIGHT}
        viewBox=${`0 0 ${width} ${CHART_HEIGHT}`}
        role="img"
        aria-label="시간당 입력 토큰, 캐시 읽기·새 입력·나뉘지 않음으로 쌓음"
        data-testid="qo-tokens-chart"
      >
        <defs>
          <pattern id="qo-hatch" width="4" height="4" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
            <rect width="4" height="4" className="qo-part-unsplit-bg"></rect>
            <line x1="0" y1="0" x2="0" y2="4" className="qo-hatch-line"></line>
          </pattern>
        </defs>
        ${ticks.map((tick) => html`
          <g key=${tick} className="qo-grid">
            <line x1=${CHART_LEFT} x2=${width} y1=${y(tick)} y2=${y(tick)}></line>
            <text x=${CHART_LEFT - 6} y=${y(tick) + 3} textAnchor="end">${tickLabel(tick)}</text>
          </g>
        `)}
        ${props.hours.map((hour, index) => {
          const x = CHART_LEFT + index * slot + BAR_GAP / 2
          const parts: readonly (readonly [string, number])[] = [
            ['qo-part-cache', hour.cacheRead],
            ['qo-part-fresh', hour.fresh],
            ['qo-part-unsplit-fill', hour.unsplit],
          ]
          let base = 0
          const marker = hour.input === null ? '?' : hour.inputMissing ? '*' : null
          const label = new Date(hour.startSec * 1000).getHours() % X_LABEL_EVERY_HOURS === 0
          return html`
            <g key=${hour.startSec}>
              ${parts.map(([cls, value]) => {
                if (value <= 0) return null
                const top = y(base + value)
                const h = y(base) - top
                base += value
                return html`<rect key=${cls} className=${cls} x=${x} y=${top} width=${barWidth} height=${Math.max(h - (h > BAR_GAP ? BAR_GAP / 2 : 0), 0.5)}></rect>`
              })}
              ${marker && html`<text className="qo-axis" x=${x + barWidth / 2} y=${Math.max(CHART_TOP, y(hour.input ?? 0) - BAR_GAP)} textAnchor="middle">${marker}</text>`}
              ${label && html`<text className="qo-axis" x=${x + barWidth / 2} y=${CHART_HEIGHT - 6} textAnchor="middle">${hourLabel(hour.startSec)}</text>`}
              <rect
                className="qo-hit"
                x=${CHART_LEFT + index * slot}
                y=${CHART_TOP}
                width=${slot}
                height=${plotHeight}
                onMouseEnter=${() => setHoverIndex(index)}
              ></rect>
            </g>
          `
        })}
      </svg>
      ${hoverIndex !== null && hovered !== undefined && html`
        <${HourTooltip} hour=${hovered} bucketMinutes=${props.bucketMinutes}
          xPct=${((CHART_LEFT + hoverIndex * slot + slot / 2) / width) * 100} />
      `}
    </div>
  `
}

function hourColumns(bucketMinutes: number): readonly DataTableColumn<HourTokens>[] {
  return [
    {
      id: 'hour',
      header: '시간',
      accessor: (hour) => `${formatTimestampKo(hour.startSec)}${hour.minutes < bucketMinutes ? ` (${Math.round(hour.minutes)}분)` : ''}`,
      sortable: true,
      sortValue: (hour) => hour.startSec,
    },
    { id: 'input', header: '입력', accessor: (hour) => count(hour.input, hour.inputMissing), numeric: true, sortable: true, sortValue: (hour) => hour.input ?? -1 },
    { id: 'cache', header: '캐시 읽기', accessor: (hour) => inputPart(hour, hour.cacheRead), numeric: true },
    { id: 'fresh', header: '새 입력', accessor: (hour) => inputPart(hour, hour.fresh), numeric: true },
    { id: 'unsplit', header: '나뉘지 않음', accessor: (hour) => inputPart(hour, hour.unsplit), numeric: true },
    { id: 'output', header: '출력', accessor: (hour) => count(hour.output, hour.outputMissing), numeric: true },
    { id: 'turns', header: '턴', accessor: (hour) => hour.turns, numeric: true },
  ]
}

function PartsBar(props: { readonly parts: InputParts; readonly max: number }) {
  const parts: readonly (readonly [string, number])[] = [
    ['qo-part-cache', props.parts.cacheRead],
    ['qo-part-fresh', props.parts.fresh],
    ['qo-part-unsplit-fill', props.parts.unsplit],
  ]
  const total = parts.reduce((sum, [, value]) => sum + value, 0)
  const width = props.max > 0 ? (total / props.max) * 100 : 0
  return html`
    <span className="qo-rank-track" aria-hidden="true">
      <span className="qo-rank-bar" style=${{ width: `${width}%`, height: `${RANK_BAR_HEIGHT}px` }}>
        ${parts.map(([cls, value]) => value > 0 && html`<span key=${cls} className=${cls} style=${{ flexGrow: value }}></span>`)}
      </span>
    </span>
  `
}

function RuntimeRankRow(props: {
  readonly row: RuntimeTokenRow
  readonly max: number
  readonly formatRuntimeName?: (runtimeId: string) => string
}) {
  const { row } = props
  const label = props.formatRuntimeName !== undefined ? props.formatRuntimeName(row.runtimeId) : row.runtimeId
  const showIdTitle = label !== row.runtimeId
  return html`
    <div className="qo-rank" role="listitem" data-testid=${`qo-runtime-${row.runtimeId}`}>
      <span className="qo-rank-name mono" title=${showIdTitle ? `${label} (${row.runtimeId})` : row.runtimeId}>${label}</span>
      <${PartsBar} parts=${row.parts} max=${props.max} />
      <span className="qo-rank-text mono tnum">
        ${count(row.input)}${row.avgInputPerTurn !== null ? ` (${formatCompactNumber(row.avgInputPerTurn)}/턴)` : ''} · 턴 ${row.turns}${row.cacheHitPct !== null ? ` · 캐시 ${pct(row.cacheHitPct)}` : ''}${row.errors > 0 ? html` · <span className="qo-rank-err">오류 ${row.errors}</span>` : ''}
      </span>
    </div>
  `
}

function runtimeColumns(formatRuntimeName?: (runtimeId: string) => string): readonly DataTableColumn<RuntimeTokenRow>[] {
  return [
    { id: 'runtime', header: '모델 · 계정', accessor: (row) => (formatRuntimeName !== undefined ? formatRuntimeName(row.runtimeId) : row.runtimeId), sortable: true },
    { id: 'input', header: '입력', accessor: (row) => count(row.input), numeric: true, sortable: true, sortValue: (row) => row.input ?? -1 },
    { id: 'avg', header: '평균 입력/턴', accessor: (row) => count(row.avgInputPerTurn), numeric: true, sortable: true, sortValue: (row) => row.avgInputPerTurn ?? -1 },
    { id: 'cache', header: '캐시 히트', accessor: (row) => pct(row.cacheHitPct), numeric: true, sortable: true, sortValue: (row) => row.cacheHitPct ?? -1 },
    { id: 'output', header: '출력', accessor: (row) => count(row.output), numeric: true, sortable: true, sortValue: (row) => row.output ?? -1 },
    { id: 'turns', header: '턴', accessor: (row) => row.turns, numeric: true, sortable: true },
    { id: 'readings', header: '요청', accessor: (row) => row.readings, numeric: true, sortable: true },
    { id: 'errors', header: '오류', accessor: (row) => row.errors, numeric: true, sortable: true },
  ]
}

function TokensBody(props: {
  readonly metrics: Extract<RuntimeMetrics24hSnapshot, { state: 'ready' }>
  readonly formatRuntimeName?: (runtimeId: string) => string
}) {
  const bodyRef = useRef<HTMLDivElement | null>(null)
  const searchInputRef = useRef<HTMLInputElement | null>(null)
  useShortcutSearchTarget(bodyRef)
  const [table, setTable] = useState(false)
  const [restOpen, setRestOpen] = useState(false)
  const [query, setQuery] = useState('')
  const [errorsOnly, setErrorsOnly] = useState(false)
  const hours = useMemo(() => hourlyTokens(props.metrics), [props.metrics])
  const ranks = useMemo(() => rankRuntimesByInput(props.metrics.runtimes), [props.metrics])
  const allRuntimes = useMemo(() => [...ranks.top, ...ranks.rest], [ranks])
  const errorRuntimeCount = useMemo(() => allRuntimes.filter((r) => r.errors > 0).length, [allRuntimes])
  const normalizedQuery = query.trim().toLowerCase()
  const isFiltering = normalizedQuery !== '' || errorsOnly
  const filteredRuntimes = useMemo(() => {
    if (!isFiltering) return allRuntimes
    return allRuntimes.filter((row) => {
      if (errorsOnly && row.errors <= 0) return false
      if (normalizedQuery === '') return true
      const label = props.formatRuntimeName !== undefined ? props.formatRuntimeName(row.runtimeId) : row.runtimeId
      return row.runtimeId.toLowerCase().includes(normalizedQuery)
        || label.toLowerCase().includes(normalizedQuery)
    })
  }, [allRuntimes, errorsOnly, isFiltering, normalizedQuery, props.formatRuntimeName])
  const handleSearchKeyDown = (event: ReactKeyboardEvent<HTMLInputElement>) => {
    if (!isDismissEscape(event)) return
    if (query !== '') {
      event.preventDefault()
      event.stopPropagation()
      setQuery('')
      return
    }
    if (errorsOnly) {
      event.preventDefault()
      event.stopPropagation()
      setErrorsOnly(false)
      return
    }
    event.currentTarget.blur()
  }
  const undivided = hours.kind === 'hours' ? hours.hours.reduce((n, hour) => n + hour.undividedRuntimes, 0) : 0
  return html`
    <div className="qo-tokens-body" ref=${bodyRef}>
      <div className="qo-legend" aria-label="막대 범례">
        <span><i className="qo-swatch qo-part-cache" aria-hidden="true"></i>캐시 읽기</span>
        <span><i className="qo-swatch qo-part-fresh" aria-hidden="true"></i>새 입력</span>
        <span><i className="qo-swatch qo-part-unsplit" aria-hidden="true"></i>나뉘지 않음 (캐시를 보고하지 않음)</span>
        ${hours.kind === 'hours' && hours.hours.some((hour) => hour.inputMissing) && html`
          <span>? 입력 보고 없음 · * 일부 모델만 입력 보고</span>
        `}
        <${TableToggle} open=${table} onToggle=${() => setTable(!table)} testId="qo-tokens-table-toggle" />
      </div>
      ${hours.kind === 'hours'
        ? html`<${HourChart} hours=${hours.hours} bucketMinutes=${hours.bucketMinutes} />`
        : html`<p className="qo-note">이 서버는 시간당 기록을 보내지 않습니다.</p>`}
      ${hours.kind === 'hours' && table && html`
        <${DataTable}
          caption="시간당 토큰"
          data=${hours.hours}
          getRowId=${(hour: HourTokens) => String(hour.startSec)}
          columns=${hourColumns(hours.bucketMinutes)}
          initialSort=${{ id: 'hour', desc: true }}
        />
      `}
      ${undivided > 0 && html`<p className="qo-note">입력과 캐시 보고가 맞지 않아 나누지 못한 기록 ${undivided}건은 나뉘지 않음에 넣었습니다.</p>`}
      ${hours.kind === 'hours' && hours.outside > 0 && html`<p className="qo-note">창 밖 시간의 기록 ${hours.outside}건은 그리지 않았습니다.</p>`}
      ${props.metrics.unattributedEntries > 0 && html`<p className="qo-note">모델을 확인할 수 없는 기록 ${props.metrics.unattributedEntries}건은 모델별 목록에 없습니다.</p>`}
      ${allRuntimes.length > 0 && html`
        <div className="qo-tokens-filter" data-testid="qo-tokens-filter">
          <input
            ref=${searchInputRef}
            type="search"
            enterKeyHint="search"
            className="ap-input qo-tokens-search"
            data-shortcut-search="true"
            data-testid="qo-tokens-search"
            aria-label="모델 토큰 검색"
            placeholder="모델 · 계정 · 제공자 검색…"
            value=${query}
            onChange=${(e: ReactChangeEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)}
            onKeyDown=${handleSearchKeyDown}
          />
          <button
            type="button"
            className="btn-ghost btn-compact qo-tokens-err-btn"
            data-testid="qo-tokens-errors-only"
            aria-pressed=${errorsOnly}
            disabled=${errorRuntimeCount === 0 && !errorsOnly}
            onClick=${() => setErrorsOnly((v) => !v)}
          >오류 있음 (${errorRuntimeCount})</button>
          ${isFiltering && html`
            <span className="qo-note mono tnum" aria-live="polite" aria-atomic="true" data-testid="qo-tokens-filter-count">${filteredRuntimes.length} / ${allRuntimes.length}</span>
          `}
        </div>
        ${isFiltering
          ? filteredRuntimes.length > 0
            ? html`
                <div className="qo-ranks" role="list" aria-label="모델별 입력">
                  ${filteredRuntimes.map((row) => html`<${RuntimeRankRow} key=${row.runtimeId} row=${row} max=${ranks.maxInput} formatRuntimeName=${props.formatRuntimeName} />`)}
                </div>
              `
            : (() => {
                const searchOnly = normalizedQuery !== '' && !errorsOnly
                return html`
                  <div className="qo-tokens-filter" data-testid="qo-tokens-empty-filter">
                    <p className="qo-note">검색 조건에 맞는 모델이 없습니다.</p>
                    <button
                      type="button"
                      className="btn-ghost btn-compact"
                      data-testid="qo-tokens-filter-reset"
                      onClick=${() => {
                        setQuery('')
                        if (!searchOnly) setErrorsOnly(false)
                        queueMicrotask(() => {
                          if (searchInputRef.current?.isConnected) searchInputRef.current.focus()
                        })
                      }}
                    >
                      ${searchOnly ? '검색어 지우기' : '필터 초기화'}
                    </button>
                  </div>
                `
              })()
          : html`
              <div className="qo-ranks" role="list" aria-label="모델별 입력">
                ${ranks.top.map((row) => html`<${RuntimeRankRow} key=${row.runtimeId} row=${row} max=${ranks.maxInput} formatRuntimeName=${props.formatRuntimeName} />`)}
                ${restOpen && ranks.rest.map((row) => html`<${RuntimeRankRow} key=${row.runtimeId} row=${row} max=${ranks.maxInput} formatRuntimeName=${props.formatRuntimeName} />`)}
              </div>
              ${ranks.rest.length > 0 && html`
                <button type="button" className="qo-table-toggle" aria-expanded=${restOpen} data-testid="qo-runtime-rest"
                  onClick=${() => setRestOpen(!restOpen)}>${restOpen ? '접기' : `나머지 ${ranks.rest.length}개`}</button>
              `}
            `}
      `}
      ${table && allRuntimes.length > 0 && html`
        <${DataTable}
          caption="모델별 토큰"
          data=${isFiltering ? filteredRuntimes : allRuntimes}
          getRowId=${(row: RuntimeTokenRow) => row.runtimeId}
          columns=${runtimeColumns(props.formatRuntimeName)}
          initialSort=${{ id: 'input', desc: true }}
        />
      `}
    </div>
  `
}

const TITLE = '모델별 토큰 · 최근 24시간'

export function TokensSection(props: {
  readonly metrics: OverviewRead<RuntimeMetrics24hSnapshot>
  readonly formatRuntimeName?: (runtimeId: string) => string
}) {
  const read = props.metrics
  if (read.kind !== 'ready') {
    return html`<${Section} title=${TITLE} testId="qo-tokens">${readNotice(read)}<//>`
  }
  const metrics = read.data
  if (metrics.state !== 'ready') {
    return html`<${Section} title=${TITLE} testId="qo-tokens"><p className="qo-note">${metrics.reason}</p><//>`
  }
  if (metrics.runtimes.length === 0 && metrics.unattributedEntries === 0) {
    return html`<${Section} title=${TITLE} testId="qo-tokens"><p className="qo-note">이 동안 모델을 부르지 않았습니다.</p><//>`
  }
  const totals = tokenTotals(metrics.runtimes)
  return html`
    <${Section} title=${TITLE} testId="qo-tokens"
      aside=${html`
        <span className="qo-totals mono tnum" data-testid="qo-token-totals">
          입력 ${count(totals.input)} · 출력 ${count(totals.output)}${totals.avgInputPerTurn !== null ? ` · 턴당 입력 ${formatCompactNumber(totals.avgInputPerTurn)}` : ''}
        </span>
      `}>
      <${TokensBody} metrics=${metrics} formatRuntimeName=${props.formatRuntimeName} />
    <//>
  `
}
