import './world-memory-time-views.css'
import { html } from 'htm/preact'
import { useMemo, useState } from 'preact/hooks'
import type { TimeWindow } from '../../core/time-window'
import {
  WORLD_MEMORY_CHANGE_LABELS as CHANGE_LABELS,
  type WorldMemoryChronicleEvent as Change,
  type WorldMemoryChronology,
} from './world-memory-chronology-model'

interface TimeViewProps {
  readonly chronology: WorldMemoryChronology
  readonly window: TimeWindow
  readonly selectedEventKey: string | null
  readonly selectedClaimId: string | null
  readonly onSelectEvent: (event: Change) => void
}

type DatedChange = Change & { readonly timestampSec: number }
type ChangeKind = Change['kind']
const CHANGE_KINDS = Object.keys(CHANGE_LABELS) as ChangeKind[]
const DATE_LOCALE = 'ko-KR'
const LOCAL_TIME_ZONE = Intl.DateTimeFormat().resolvedOptions().timeZone
const AXIS_TIME = new Intl.DateTimeFormat(DATE_LOCALE, {
  month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
})
const TICK_DATE = new Intl.DateTimeFormat('en-US', { month: 'numeric', day: 'numeric' })
const TICK_TIME = new Intl.DateTimeFormat(DATE_LOCALE, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const EXACT_TIME = new Intl.DateTimeFormat(DATE_LOCALE, {
  year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit',
  second: '2-digit', hourCycle: 'h23', timeZoneName: 'short',
})
const NUMBER = new Intl.NumberFormat(DATE_LOCALE)
const MIN_MARK_SPACING = 1 / 24
const PAGE_SIZE = 12
const DEFAULT_ANGLE = -24
const SLICE_COUNTS = { '24h': 4, '7d': 4, '30d': 5 } satisfies Record<TimeWindow, number>
const EMPTY_CHANGES: readonly Change[] = []

function keeperLabel(keeper: string | null): string {
  return keeper ?? 'Keeper 미상'
}

function changeTitle(event: Change): string {
  return event.claimLabel ?? event.summary ?? event.factId ?? CHANGE_LABELS[event.kind]
}

function changeSelected(event: Change, { selectedEventKey, selectedClaimId }: TimeViewProps): boolean {
  return selectedEventKey !== null
    ? selectedEventKey === event.key
    : selectedClaimId !== null && selectedClaimId === event.currentClaimId
}

interface DateDomain {
  readonly start: number
  readonly end: number
}

function useTimeData(chronology: WorldMemoryChronology) {
  return useMemo(() => {
    const dated: DatedChange[] = []
    const undated: Change[] = []
    let first = Infinity
    let last = -Infinity
    for (const event of chronology.events) {
      if (event.timestampSec === null) {
        undated.push(event)
      } else {
        const timestampSec = event.timestampSec
        dated.push({ ...event, timestampSec })
        first = Math.min(first, timestampSec)
        last = Math.max(last, timestampSec)
      }
    }
    const domain = dated.length === 0 ? null : {
      start: Math.min(first, chronology.rangeStartSec ?? first),
      end: Math.max(last, chronology.rangeEndSec ?? last),
    }
    return { dated, undated, domain }
  }, [chronology])
}

function relativeTime(timestamp: number, { start, end }: DateDomain): number {
  return start === end ? 0.5 : (timestamp - start) / (end - start)
}

function ChangeKindLegend({ dated }: { readonly dated: readonly DatedChange[] }) {
  const shownKinds = useMemo(() => new Set(dated.map((event) => event.kind)), [dated])
  return html`
    <ul class="wt-kind-legend" aria-label="변경 유형 범례" role="list">
      ${CHANGE_KINDS.filter((kind) => shownKinds.has(kind)).map((kind) => html`
        <li key=${kind} data-kind=${kind}>${CHANGE_LABELS[kind]}</li>
      `)}
    </ul>
  `
}

function PageControls({ page, total, label, onPage }: {
  readonly page: number
  readonly total: number
  readonly label: string
  readonly onPage: (page: number) => void
}) {
  return total > 1 && html`
    <nav class="wt-pagination" aria-label=${label}>
      <button type="button" disabled=${page === 0} onClick=${() => onPage(page - 1)}>이전</button>
      <span>${NUMBER.format(page + 1)} / ${NUMBER.format(total)}</span>
      <button type="button" disabled=${page + 1 === total} onClick=${() => onPage(page + 1)}>다음</button>
    </nav>
  `
}

function ChangeList({ title, events, props }: {
  readonly title: string
  readonly events: readonly Change[]
  readonly props: TimeViewProps
}) {
  const selectedIndex = events.findIndex((event) => changeSelected(event, props))
  const anchor = events[selectedIndex]?.key
  const [draft, setDraft] = useState({ anchor, index: Math.floor(Math.max(0, selectedIndex) / PAGE_SIZE) })
  const total = Math.ceil(events.length / PAGE_SIZE)
  const anchoredPage = Math.floor(Math.max(0, selectedIndex) / PAGE_SIZE)
  const page = Math.min(draft.anchor === anchor ? draft.index : anchoredPage, Math.max(0, total - 1))
  return html`
    <section class="wt-evidence" aria-label=${title}>
      <h6>${title} <span>${NUMBER.format(events.length)}건</span></h6>
      ${events.length === 0 ? html`<p class="wt-hint">이 구간에 기록된 변경이 없습니다.</p>` : html`
        <ul class="wt-changes" role="list">
          ${events.slice(page * PAGE_SIZE, (page + 1) * PAGE_SIZE).map((event) => {
            const date = event.timestampSec === null ? null : new Date(event.timestampSec * 1000)
            return html`
              <li key=${event.key}>
                <button type="button" data-kind=${event.kind} aria-pressed=${changeSelected(event, props)}
                  onClick=${() => props.onSelectEvent(event)}>
                  <span class="wt-kind">${CHANGE_LABELS[event.kind]}</span> <strong>${changeTitle(event)}</strong>
                  <span class="wt-change-meta">
                    ${date ? html`<time dateTime=${date.toISOString()}>${EXACT_TIME.format(date)}</time>` : '시각 미상'}
                    <span>${keeperLabel(event.authorKeeper)}</span>
                  </span>
                </button>
              </li>
            `
          })}
        </ul>
        <${PageControls} page=${page} total=${total} label=${`${title} 페이지`}
          onPage=${(index: number) => setDraft({ anchor, index })} />
      `}
    </section>
  `
}

interface KeeperRow {
  readonly keeper: string | null
  readonly changes: readonly DatedChange[]
  readonly marks: readonly LaneMark[]
}

interface LaneMark {
  readonly position: number
  readonly changes: DatedChange[]
}

function buildLanes(dated: readonly DatedChange[], domain: DateDomain | null): KeeperRow[] {
  if (domain === null) return []
  const groups = new Map<string | null, DatedChange[]>()
  for (const event of dated) {
    const existing = groups.get(event.authorKeeper)
    if (existing) existing.push(event)
    else groups.set(event.authorKeeper, [event])
  }
  return [...groups].sort(([left], [right]) => {
    if (left === null) return 1
    if (right === null) return -1
    return left.localeCompare(right, DATE_LOCALE)
  }).map(([keeper, changes]) => {
    const marks: LaneMark[] = []
    for (const event of changes) {
      const position = relativeTime(event.timestampSec, domain)
      const mark = marks.at(-1)
      if (mark && mark.position - position < MIN_MARK_SPACING) mark.changes.push(event)
      else marks.push({ position, changes: [event] })
    }
    return { keeper, changes, marks: marks.reverse() }
  })
}

function TimeTicks({ domain }: { readonly domain: DateDomain }) {
  const ticks = domain.start === domain.end ? [0.5] : [0, 0.25, 0.5, 0.75, 1]
  return html`
    <div class="wt-lane-ticks">
      ${ticks.map((fraction) => {
        const date = new Date((domain.start + fraction * (domain.end - domain.start)) * 1000)
        return html`<time key=${fraction} style=${{ '--position': `${fraction * 100}%` }}
          data-align=${fraction === 0 ? 'start' : fraction === 1 ? 'end' : 'center'}
          dateTime=${date.toISOString()} title=${AXIS_TIME.format(date)}>${TICK_DATE.format(date)} ${TICK_TIME.format(date)}</time>`
      })}
    </div>
  `
}

export function WorldMemoryKeeperLanes(props: TimeViewProps) {
  const { dated, domain, undated } = useTimeData(props.chronology)
  const lanes = useMemo(() => buildLanes(dated, domain), [dated, domain])
  const selectedLaneIndex = lanes.findIndex(({ changes }) => changes.some((event) => changeSelected(event, props)))
  const selected = lanes[selectedLaneIndex]
  const anchor = props.selectedEventKey ?? props.selectedClaimId
  const [draft, setDraft] = useState<{
    readonly window: TimeWindow
    readonly anchor: string | null
    readonly page: number
  } | null>(null)
  const [explicitMark, setExplicitMark] = useState<{ key: string; window: TimeWindow; anchor: string | null } | null>(null)
  const activeMark = explicitMark?.window === props.window && explicitMark.anchor === anchor ? explicitMark.key : null
  const total = Math.ceil(lanes.length / PAGE_SIZE)
  const targetPage = Math.floor(Math.max(0, selectedLaneIndex) / PAGE_SIZE)
  const userPaged = draft?.window === props.window && draft.anchor === anchor
  const page = Math.min(userPaged ? draft.page : targetPage, Math.max(0, total - 1))
  const visibleLanes = lanes.slice(page * PAGE_SIZE, (page + 1) * PAGE_SIZE)
  const picked = visibleLanes.find(({ marks }) => marks.some(({ changes }) => changes[0]?.key === activeMark))
  const keeper = picked ?? (selected && visibleLanes.includes(selected) ? selected : visibleLanes[0])
  const currentBucket = keeper?.marks.find(({ changes }) => changes[0]?.key === activeMark)
    ?? keeper?.marks.find(({ changes }) => changes.some((event) => changeSelected(event, props)))
  const exactChanges = currentBucket?.changes ?? keeper?.changes ?? EMPTY_CHANGES

  return html`
    <figure class="wt-figure" aria-label="Keeper별 시간 레인">
      <figcaption class="wt-title">
        <div>
          <h5>Keeper별 시간 레인</h5>
          <p>각 행은 변경을 기록한 Keeper입니다. 인접 시각의 점은 묶어서 표시합니다.</p>
          <p class="wt-scroll-hint">옆으로 밀어 날짜를 더 볼 수 있습니다.</p>
        </div>
        <span class="wt-stamp">${LOCAL_TIME_ZONE}</span>
      </figcaption>
      ${domain && html`
        <div class="wt-lane-scroll" role="region" aria-label="Keeper와 변경 시각" tabIndex=${0}>
          <div class="wt-lane-grid">
            <div class="wt-lane-row">
              <span class="wt-keeper wt-keeper-axis" aria-hidden="true">Keeper</span>
              <${TimeTicks} domain=${domain} />
            </div>
            ${visibleLanes.map(({ keeper: laneKeeper, changes, marks }) => html`
              <div class="wt-lane-row" key=${laneKeeper === null ? 'unknown' : `keeper:${laneKeeper}`}>
                <div class="wt-keeper"><strong>${keeperLabel(laneKeeper)}</strong><span>${NUMBER.format(changes.length)}건</span></div>
                <div class="wt-lane-track">
                  ${marks.map((mark) => {
                    const { position, changes: samples } = mark
                    const first = samples[0]
                    if (!first) return null
                    const isGroup = samples.length > 1
                    const label = isGroup ? `${keeperLabel(laneKeeper)}, 인접 변경 ${NUMBER.format(samples.length)}건`
                      : `${EXACT_TIME.format(first.timestampSec * 1000)} ${CHANGE_LABELS[first.kind]} ${changeTitle(first)}`
                    return html`
                      <button class="wt-mark" type="button" key=${first.key} data-kind=${isGroup ? undefined : first.kind}
                        style=${{ '--position': `${position * 100}%` }} aria-label=${label} title=${label}
                        aria-pressed=${mark === currentBucket}
                        onClick=${() => {
                          if (isGroup) setExplicitMark({ key: first.key, window: props.window, anchor })
                          else props.onSelectEvent(first)
                        }}>${isGroup ? NUMBER.format(samples.length) : ''}</button>
                    `
                  })}
                </div>
              </div>
            `)}
          </div>
        </div>
        <${ChangeKindLegend} dated=${dated} />
        <${PageControls} page=${page} total=${total} label="Keeper 레인 페이지"
          onPage=${(next: number) => {
            setExplicitMark(null)
            setDraft({ window: props.window, anchor, page: next })
          }} />
        ${keeper && html`<${ChangeList} key=${currentBucket?.changes[0]?.key ?? keeper.keeper}
          title=${`${keeperLabel(keeper.keeper)} 변경 기록`} events=${exactChanges} props=${props} />`}
      `}
      ${undated.length > 0 && html`<${ChangeList} title="시각 미상" events=${undated} props=${props} />`}
      ${dated.length === 0 && undated.length === 0 && html`<p class="wt-hint">이 기간에 기록된 변경이 없습니다.</p>`}
    </figure>
  `
}

interface TimeSlice extends DateDomain {
  readonly changes: DatedChange[]
}

function buildSlices(dated: readonly DatedChange[], domain: DateDomain | null, window: TimeWindow): TimeSlice[] {
  if (domain === null) return []
  const span = domain.end - domain.start
  const count = span === 0 ? 1 : SLICE_COUNTS[window]
  const unit = span / count
  const slices = Array.from({ length: count }, (_, index): TimeSlice => ({
    start: domain.start + index * unit,
    end: index + 1 === count ? domain.end : domain.start + (index + 1) * unit,
    changes: [],
  }))
  for (const change of dated) {
    const index = Math.min(count - 1, Math.floor(relativeTime(change.timestampSec, domain) * count))
    slices[index]?.changes.push(change)
  }
  return slices
}

type Point = readonly [x: number, y: number]

function sliceLabel({ start, end }: TimeSlice): string {
  return start === end ? AXIS_TIME.format(start * 1000)
    : `${AXIS_TIME.format(start * 1000)} – ${AXIS_TIME.format(end * 1000)}`
}

function TimeSlicePlot({ slices, active, angle, props, onSlice }: {
  readonly slices: readonly TimeSlice[]
  readonly active: number
  readonly angle: number
  readonly props: TimeViewProps
  readonly onSlice: (index: number) => void
}) {
  const width = 650
  const height = 315
  const halfWidth = 180
  const halfDepth = 78
  const distance = slices.length > 1 ? 145 / (slices.length - 1) : 0
  const radians = angle * Math.PI / 180
  const cos = Math.cos(radians)
  const sin = Math.sin(radians)
  const project = (x: number, depth: number, elevation: number): Point => [
    width / 2 + x * cos + depth * sin,
    height * (slices.length > 1 ? 0.74 : 0.5) + 0.37 * (-x * sin + depth * cos) - elevation,
  ]
  return html`
    <svg class="wt-slices-stage" aria-hidden="true" viewBox=${`0 0 ${width} ${height}`}>
      ${slices.map((slice, index) => {
        const elevation = index * distance
        const topLeft = project(-halfWidth, -halfDepth, elevation)
        const topRight = project(halfWidth, -halfDepth, elevation)
        const frame = [topLeft, topRight, project(halfWidth, halfDepth, elevation), project(-halfWidth, halfDepth, elevation)]
        const marks = new Map<ChangeKind, Set<string>>()
        const selectedMarks = new Set<string>()
        for (const change of slice.changes) {
          const kindIndex = CHANGE_KINDS.indexOf(change.kind)
          const fraction = relativeTime(change.timestampSec, slice)
          const depth = (kindIndex / (CHANGE_KINDS.length - 1) - 0.5) * (halfDepth * 1.6)
          const [x, y] = project((fraction - 0.5) * halfWidth * 1.8, depth, elevation)
          const position = `M${x.toFixed(1)} ${y.toFixed(1)}h.01`
          let kind = marks.get(change.kind)
          if (!kind) {
            kind = new Set()
            marks.set(change.kind, kind)
          }
          kind.add(position)
          if (changeSelected(change, props)) selectedMarks.add(position)
        }
        return html`
          <g key=${index} data-active=${active === index}>
            <polygon class="wt-slice-plane" points=${frame.map((point) => point.join(',')).join(' ')}
              onClick=${() => onSlice(index)} />
            ${selectedMarks.size > 0 && html`<path class="wt-slice-highlight" d=${[...selectedMarks].join('')} />`}
            ${[...marks].map(([kind, paths]) => html`
              <path key=${kind} class="wt-slice-marks" data-kind=${kind} d=${[...paths].join('')} />
            `)}
            <text x=${topRight[0] + 9} y=${topRight[1]} class="wt-slice-order">${index + 1}</text>
          </g>
        `
      })}
    </svg>
  `
}

export function WorldMemoryTimeSlices(props: TimeViewProps) {
  const { dated, domain, undated } = useTimeData(props.chronology)
  const slices = useMemo(() => buildSlices(dated, domain, props.window), [dated, domain, props.window])
  const [angle, setAngle] = useState(DEFAULT_ANGLE)
  const [draft, setDraft] = useState<{
    readonly window: TimeWindow
    readonly anchor: string | null
    readonly index: number
  } | null>(null)
  const anchor = props.selectedEventKey ?? props.selectedClaimId
  let selectedIndex = -1
  let newestIndex = -1
  slices.forEach(({ changes }, index) => {
    if (changes.length > 0) newestIndex = index
    if (changes.some((event) => changeSelected(event, props))) selectedIndex = index
  })
  const active = draft?.window === props.window && draft.anchor === anchor && draft.index < slices.length
    ? draft.index : (selectedIndex < 0 ? newestIndex : selectedIndex)
  const picked = slices[active]
  const choose = (index: number) => setDraft({ window: props.window, anchor, index })
  return html`
    <figure class="wt-figure" aria-label="3D 시간 단면">
      <figcaption class="wt-title">
        <div>
          <h5>3D 시간 단면</h5>
          <p>위로 갈수록 최근입니다. 단면을 선택하면 그 시간대의 변경을 확인할 수 있습니다.</p>
        </div>
        <span class="wt-stamp">실험</span>
      </figcaption>
      ${slices.length > 0 && html`
        <${TimeSlicePlot} slices=${slices} active=${active} angle=${angle} props=${props} onSlice=${choose} />
        <div class="wt-slice-controls">
          <label>좌우 회전 <input type="range" min="-60" max="60" value=${angle}
            onInput=${(event: Event) => setAngle((event.currentTarget as HTMLInputElement).valueAsNumber)} /></label>
          <button type="button" onClick=${() => setAngle(DEFAULT_ANGLE)}>기본 각도</button>
          <span class="wt-stamp">${LOCAL_TIME_ZONE}</span>
        </div>
        <${ChangeKindLegend} dated=${dated} />
        <div class="wt-slice-periods" role="group" aria-label="단면 시간 구간">
          ${slices.map((slice, index) => html`
            <button type="button" key=${index} aria-pressed=${index === active} onClick=${() => choose(index)}>
              <strong>${index + 1}</strong><span>${sliceLabel(slice)}<small>${NUMBER.format(slice.changes.length)}건</small></span>
            </button>
          `)}
        </div>
        ${picked && html`<${ChangeList} key=${picked.start} title="선택한 단면의 변경" events=${picked.changes} props=${props} />`}
      `}
      ${undated.length > 0 && html`<${ChangeList} title="시각 미상" events=${undated} props=${props} />`}
      ${dated.length === 0 && undated.length === 0 && html`<p class="wt-hint">이 기간에 기록된 변경이 없습니다.</p>`}
    </figure>
  `
}
