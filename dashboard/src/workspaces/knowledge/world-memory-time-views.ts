import './world-memory-time-views.css'
import { html } from '../../lib/html'
import {
  type ReactNode,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type SyntheticEvent,
} from 'react'
import type { TimeWindow } from '../../core/time-window'
import { currentUiLang, type UiLang } from '../../lib/copy'
import type { ChronicleActionFocus } from './world-memory-chronology-focus'
import {
  WORLD_MEMORY_CHANGE_LABELS as CHANGE_LABELS,
  chronicleDisplayFactId,
  sameChronicleRecord,
  type WorldMemoryChronicleEvent as Change,
  type WorldMemoryChronology,
} from './world-memory-chronology-model'

interface TimeViewProps {
  readonly chronology: WorldMemoryChronology
  readonly window: TimeWindow
  readonly selectedEventKey: string | null
  readonly selectedClaimId: string | null
  readonly onSelectEvent: (event: Change) => void
  readonly revealRequest?: number
  readonly focusAction?: ChronicleActionFocus
}

type DatedChange = Change & { readonly timestampSec: number }
type ChangeKind = Change['kind']
const CHANGE_KINDS = Object.keys(CHANGE_LABELS) as ChangeKind[]
const KEEPER_ORDER = new Intl.Collator('ko')
const LOCAL_TIME_ZONE = Intl.DateTimeFormat().resolvedOptions().timeZone
function timeViewFormats(locale: UiLang) {
  return {
    axisTime: new Intl.DateTimeFormat(locale, {
      month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
    }),
    tickDate: new Intl.DateTimeFormat(locale, { month: 'numeric', day: 'numeric' }),
    tickTime: new Intl.DateTimeFormat(locale, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }),
    exactTime: new Intl.DateTimeFormat(locale, {
      year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit',
      second: '2-digit', hourCycle: 'h23', timeZoneName: 'short',
    }),
    number: new Intl.NumberFormat(locale),
  }
}
const timeViewFormatsByLanguage = { ko: timeViewFormats('ko'), en: timeViewFormats('en') }
const MIN_MARK_SPACING = 1 / 19
const PAGE_SIZE = 12
const DEFAULT_ANGLE = -24
const SLICE_COUNTS = { '24h': 4, '7d': 4, '30d': 5 } satisfies Record<TimeWindow, number>
const EMPTY_CHANGES: readonly Change[] = []

function keeperLabel(keeper: string | null): string {
  return keeper ?? 'Keeper 미상'
}

function changeTitle(event: Change): string {
  if (event.relation) {
    const { kind, sourceTitle, resultTitle } = event.relation
    return `${sourceTitle} ${kind === 'contradicts' ? '↔' : '→'} ${resultTitle}`
  }
  return event.claimLabel ?? event.summary ?? chronicleDisplayFactId(event) ?? CHANGE_LABELS[event.kind]
}

function changeSelected(event: Change, { selectedEventKey, selectedClaimId }: Pick<TimeViewProps, 'selectedEventKey' | 'selectedClaimId'>): boolean {
  return selectedEventKey !== null
    ? selectedEventKey === event.key
    : selectedClaimId !== null && selectedClaimId === event.currentClaimId
}

function isDatedChange(event: Change): event is DatedChange {
  return event.timestampSec !== null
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
      if (isDatedChange(event)) {
        dated.push(event)
        first = Math.min(first, event.timestampSec)
        last = Math.max(last, event.timestampSec)
      } else {
        undated.push(event)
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
    <ul className="wt-kind-legend" aria-label="변경 유형 범례" role="list">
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
  const { number } = timeViewFormatsByLanguage[currentUiLang()]
  return total > 1 && html`
    <nav className="wt-pagination" aria-label=${label}>
      <button type="button" disabled=${page === 0} onClick=${() => onPage(page - 1)}>이전</button>
      <span>${number.format(page + 1)} / ${number.format(total)}</span>
      <button type="button" disabled=${page + 1 === total} onClick=${() => onPage(page + 1)}>다음</button>
    </nav>
  `
}

function ChangeList({ title, events, props }: {
  readonly title: string
  readonly events: readonly Change[]
  readonly props: TimeViewProps
}) {
  const formats = timeViewFormatsByLanguage[currentUiLang()]
  const selectedIndex = events.findIndex((event) => changeSelected(event, props))
  const anchor = events[selectedIndex]?.key
  const revealRequest = anchor !== undefined && props.selectedEventKey !== null ? props.revealRequest : undefined
  const anchoredPage = Math.floor(Math.max(0, selectedIndex) / PAGE_SIZE)
  const [draft, setDraft] = useState({ anchor, revealRequest, index: anchoredPage })
  const total = Math.ceil(events.length / PAGE_SIZE)
  const index = draft.anchor === anchor && draft.revealRequest === revealRequest ? draft.index : anchoredPage
  const page = Math.min(index, Math.max(0, total - 1))
  return html`
    <section className="wt-evidence" aria-label=${title}>
      <h6>${title} <span>${formats.number.format(events.length)}건</span></h6>
      ${events.length === 0 ? html`<p className="wt-hint">이 구간에서 확인할 수 있는 변경 기록이 없습니다.</p>` : html`
        <ul className="wt-changes" role="list">
          ${events.slice(page * PAGE_SIZE, (page + 1) * PAGE_SIZE).map((event) => {
            const date = event.timestampSec === null ? null : new Date(event.timestampSec * 1000)
            return html`
              <li key=${event.key}>
                <button type="button" data-kind=${event.kind} aria-pressed=${changeSelected(event, props)}
                  ...${props.focusAction?.(event)} onClick=${() => props.onSelectEvent(event)}>
                  <span className="wt-kind">${CHANGE_LABELS[event.kind]}</span> <strong>${changeTitle(event)}</strong>
                  <span className="wt-change-meta">
                    ${date ? html`<time dateTime=${date.toISOString()}>${formats.exactTime.format(date)}</time>` : '시각 미상'}
                    <span>${keeperLabel(event.authorKeeper)}</span>
                  </span>
                </button>
              </li>
            `
          })}
        </ul>
        <${PageControls} page=${page} total=${total} label=${`${title} 페이지`}
          onPage=${(index: number) => setDraft({ anchor, revealRequest, index })} />
      `}
    </section>
  `
}

interface KeeperRow {
  readonly keeper: string | null
  readonly changes: readonly DatedChange[]
}

interface LaneMark {
  readonly first: DatedChange
  readonly position: number
  readonly changes: DatedChange[]
}

interface KeeperLaneBrowse {
  readonly events: readonly Change[]
  readonly window: TimeWindow
  readonly eventKey: string | null
  readonly claimId: string | null
  readonly revealRequest: number | undefined
  readonly page: number | null
  readonly mark: LaneMark | null
}

export interface WorldMemoryKeeperLanePosition {
  browse?: KeeperLaneBrowse
}

interface KeeperLanesProps extends TimeViewProps {
  readonly position?: { readonly current: WorldMemoryKeeperLanePosition }
}

function groupByKeeper(dated: readonly DatedChange[]): KeeperRow[] {
  const groups = new Map<string | null, DatedChange[]>()
  for (const event of dated) {
    const existing = groups.get(event.authorKeeper)
    if (existing) existing.push(event)
    else groups.set(event.authorKeeper, [event])
  }
  return [...groups].sort(([left], [right]) => {
    if (left === null) return 1
    if (right === null) return -1
    return KEEPER_ORDER.compare(left, right)
  }).map(([keeper, changes]) => ({ keeper, changes }))
}

function buildLaneMarks({ keeper, changes }: KeeperRow, domain: DateDomain, formats: ReturnType<typeof timeViewFormats>) {
  const marks: LaneMark[] = []
  for (const event of changes) {
    const position = relativeTime(event.timestampSec, domain)
    const mark = marks.at(-1)
    if (mark && mark.position - position < MIN_MARK_SPACING) mark.changes.push(event)
    else marks.push({ first: event, position, changes: [event] })
  }
  return marks.reverse().map((mark) => {
    const { first, changes: samples } = mark
    const count = samples.length > 1 ? formats.number.format(samples.length) : null
    const label = count === null
      ? `${formats.exactTime.format(first.timestampSec * 1000)} ${CHANGE_LABELS[first.kind]} ${changeTitle(first)}`
      : `${keeperLabel(keeper)}, 인접 변경 ${count}건`
    return { mark, count, label }
  })
}

function sameLaneMark(current: LaneMark, opened: LaneMark): boolean {
  if (current === opened) return true
  if (current.first.authorKeeper !== opened.first.authorKeeper || current.changes.length !== opened.changes.length) return false
  return current.changes.every((event, index) => {
    const previous = opened.changes[index]
    // Rows without revision sequences can only be matched inside the same history snapshot.
    return event === previous || (event.seq !== null && previous?.seq === event.seq && sameChronicleRecord(event, previous))
  })
}

function TimeTicks({ domain }: { readonly domain: DateDomain }) {
  const formats = timeViewFormatsByLanguage[currentUiLang()]
  const ticks = domain.start === domain.end ? [0.5] : [0, 0.25, 0.5, 0.75, 1]
  return html`
    <div className="wt-lane-ticks">
      ${ticks.map((fraction) => {
        const date = new Date((domain.start + fraction * (domain.end - domain.start)) * 1000)
        return html`<time key=${fraction} style=${{ '--position': `${fraction * 100}%` }}
          data-align=${fraction === 0 ? 'start' : fraction === 1 ? 'end' : 'center'}
          dateTime=${date.toISOString()} title=${formats.axisTime.format(date)}>
          <strong>${formats.tickDate.format(date)}</strong> <span>${formats.tickTime.format(date)}</span>
        </time>`
      })}
    </div>
  `
}

export function WorldMemoryKeeperLanes(props: KeeperLanesProps) {
  const formats = timeViewFormatsByLanguage[currentUiLang()]
  const { dated, domain, undated } = useTimeData(props.chronology)
  const lanes = useMemo(() => groupByKeeper(dated), [dated])
  const laneScroll = useRef<HTMLDivElement>(null)
  const focusedMark = useRef<{ button: HTMLButtonElement; mark: LaneMark } | null>(null)
  const { selectedEventKey, selectedClaimId, revealRequest } = props
  const anchor = selectedEventKey ?? selectedClaimId
  const selectedLaneIndex = useMemo(() => anchor === null ? -1 : lanes.findIndex(({ changes }) =>
    changes.some((event) => changeSelected(event, { selectedEventKey, selectedClaimId }))),
  [lanes, anchor, selectedEventKey, selectedClaimId])
  const selected = lanes[selectedLaneIndex]
  const [draft, setDraft] = useState<KeeperLaneBrowse | null>(() => {
    const saved = props.position?.current.browse
    if (!saved) return null
    // The page number belongs to this event set. A remembered group still
    // needs to match the current lane's exact records after any refresh.
    return saved.events === props.chronology.events ? saved : { ...saved, page: null }
  })
  const browsing = draft?.window === props.window && draft.eventKey === selectedEventKey
    && draft.claimId === selectedClaimId && (selectedLaneIndex < 0 || draft.revealRequest === revealRequest) ? draft : null
  const activeMark = browsing?.mark ?? null
  const restoredLane = useMemo(() => {
    if (activeMark === null || domain === null || browsing?.events === props.chronology.events) return null
    // Find the same evidence before slicing pages. Only the remembered Keeper's
    // marks need to be built to decide where this refreshed group belongs.
    const index = lanes.findIndex(({ keeper }) => keeper === activeMark.first.authorKeeper)
    const lane = lanes[index]
    if (!lane) return null
    const marks = buildLaneMarks(lane, domain, formats)
    return marks.some(({ mark }) => sameLaneMark(mark, activeMark))
      ? { lane, marks, page: Math.floor(index / PAGE_SIZE) }
      : null
  }, [activeMark, browsing?.events, props.chronology.events, domain, lanes, formats])
  const total = Math.ceil(lanes.length / PAGE_SIZE)
  const targetPage = Math.floor(Math.max(0, selectedLaneIndex) / PAGE_SIZE)
  const page = Math.min(restoredLane?.page ?? browsing?.page ?? targetPage, Math.max(0, total - 1))
  const rememberBrowse = (page: number | null, mark: LaneMark | null) => {
    const next = { events: props.chronology.events, window: props.window,
      eventKey: selectedEventKey, claimId: selectedClaimId, revealRequest, page, mark }
    setDraft(next)
    if (props.position) props.position.current.browse = next
  }
  const visibleLanes = useMemo(() => domain === null ? [] : lanes
    .slice(page * PAGE_SIZE, (page + 1) * PAGE_SIZE)
    .map((lane) => ({
      lane, marks: restoredLane?.lane === lane ? restoredLane.marks : buildLaneMarks(lane, domain, formats),
    })), [lanes, domain, page, restoredLane, formats])
  useLayoutEffect(() => {
    const focused = focusedMark.current
    if (!focused || focused.button.ownerDocument.activeElement !== focused.button) return
    if (visibleLanes.some(({ marks }) => marks.some(({ mark }) => sameLaneMark(mark, focused.mark)))) return
    // A reused row can describe different evidence after refresh. Return focus to the lane.
    focusedMark.current = null
    laneScroll.current?.focus({ preventScroll: true })
  }, [visibleLanes])
  const opened = useMemo(() => {
    if (activeMark === null) return null
    for (const row of visibleLanes) {
      const bucket = row.marks.find(({ mark }) => sameLaneMark(mark, activeMark))
      if (bucket) return { row, mark: bucket.mark }
    }
    return null
  }, [activeMark, visibleLanes])
  const keeper = opened?.row ?? visibleLanes.find(({ lane }) => lane === selected) ?? visibleLanes[0]
  const currentBucket = opened?.mark ?? (anchor === null ? null
    : keeper?.marks.find(({ mark }) => mark.changes.some((event) => changeSelected(event, props)))?.mark)
  const exactChanges = currentBucket?.changes ?? keeper?.lane.changes ?? EMPTY_CHANGES

  return html`
    <figure className="wt-figure" aria-label="Keeper별 시간 레인">
      <figcaption className="wt-title">
        <div>
          <h5>Keeper별 시간 레인</h5>
          <p>각 행은 변경을 기록한 Keeper입니다. 인접 시각의 점은 묶어서 표시합니다.</p>
          <p className="wt-scroll-hint">옆으로 밀어 날짜를 더 볼 수 있습니다.</p>
        </div>
        <span className="wt-stamp">${LOCAL_TIME_ZONE}</span>
      </figcaption>
      ${domain && html`
        <div className="wt-lane-scroll" ref=${laneScroll} role="region" aria-label="Keeper와 변경 시각" tabIndex=${0}>
          <div className="wt-lane-grid">
            <div className="wt-lane-row">
              <span className="wt-keeper wt-keeper-axis" aria-hidden="true">Keeper</span>
              <${TimeTicks} domain=${domain} />
            </div>
            ${visibleLanes.map(({ lane: { keeper: laneKeeper, changes }, marks }) => html`
              <div className="wt-lane-row" key=${laneKeeper === null ? 'unknown' : `keeper:${laneKeeper}`}>
                <div className="wt-keeper" data-active=${laneKeeper === keeper?.lane.keeper}>
                  <strong>${keeperLabel(laneKeeper)}</strong><span>${formats.number.format(changes.length)}건</span>
                </div>
                <div className="wt-lane-track">
                  ${marks.map(({ mark, count, label }) => {
                    const { first, position } = mark
                    return html`
                      <button className="wt-mark" type="button" key=${first.key} data-kind=${count === null ? first.kind : undefined}
                        style=${{ '--position': `${position * 100}%` }} aria-label=${label} title=${label}
                        aria-pressed=${mark === currentBucket}
                        onFocus=${(event: ReactFocusEvent) => {
                          if (event.currentTarget instanceof HTMLButtonElement) {
                            focusedMark.current = { button: event.currentTarget, mark }
                          }
                        }}
                        onBlur=${() => { focusedMark.current = null }}
                        onClick=${() => {
                          if (count !== null) rememberBrowse(page, mark)
                          else props.onSelectEvent(first)
                        }}>${count}</button>
                    `
                  })}
                </div>
              </div>
            `)}
          </div>
        </div>
        <${ChangeKindLegend} dated=${dated} />
        <${PageControls} page=${page} total=${total} label="Keeper 레인 페이지"
          onPage=${(next: number) => rememberBrowse(next, null)} />
        ${keeper && html`<${ChangeList} key=${currentBucket?.first.key ?? keeper.lane.keeper}
          title=${`${keeperLabel(keeper.lane.keeper)} 변경 기록`} events=${exactChanges} props=${props} />`}
      `}
      ${undated.length > 0 && html`<${ChangeList} title="시각 미상" events=${undated} props=${props} />`}
      ${dated.length === 0 && undated.length === 0 && html`<p className="wt-hint">이 보기에서 확인할 수 있는 변경 기록이 없습니다.</p>`}
    </figure>
  `
}

interface TimeSlice extends DateDomain {
  readonly changes: DatedChange[]
}

interface SliceFocus {
  readonly index: number
  readonly point: Point
}

interface SliceBrowse {
  readonly window: TimeWindow
  readonly eventKey: string | null
  readonly claimId: string | null
  readonly revealRequest: number | undefined
  readonly timestampSec: number
}

export interface WorldMemoryTimeSlicePosition {
  angle?: number
  period?: SliceBrowse
}

interface TimeSlicesProps extends TimeViewProps {
  readonly selectedDetail?: ReactNode
  readonly position?: { readonly current: WorldMemoryTimeSlicePosition }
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

function sliceLabel({ start, end }: TimeSlice, format: Intl.DateTimeFormat): string {
  return start === end ? format.format(start * 1000)
    : `${format.format(start * 1000)} – ${format.format(end * 1000)}`
}

function sliceMark(kind: ChangeKind, [x, y]: Point): string {
  const point = `M${x.toFixed(1)} ${y.toFixed(1)}`
  switch (kind) {
    case 'added': return `${point}m-2.8 0a2.8 2.8 0 1 0 5.6 0a2.8 2.8 0 1 0 -5.6 0z`
    case 'updated': return `${point}m0 -4l4 4 -4 4 -4 -4z`
    case 'claim_joined': return `${point}m-3 0h6m-3 -3v6`
    case 'claim_shrank': return `${point}m-3 0h6`
    case 'retracted': return `${point}m-3 -3l6 6m0 -6l-6 6`
    case 'edge_added': return `${point}m-4 0h8`
    case 'index_upserted': return `${point}m-3 -3h6v6h-6z`
    case 'digest_committed': return `${point}m0 -4l4 7h-8z`
  }
}

const SLICE_TICK_FRACTIONS = [0.25, 0.5, 0.75]
const SLICE_HALF_WIDTH = 173
const SLICE_HALF_DEPTH = 70
const SLICE_TIME_WIDTH = SLICE_HALF_WIDTH * 1.8
const SLICE_TILT = 0.37
// One bin per glyph width in the unrotated viewBox. The evidence list keeps every event.
const SLICE_TIME_BINS = Math.ceil(SLICE_TIME_WIDTH / 8)

function sliceTimePosition(fraction: number): number {
  return (fraction - 0.5) * SLICE_TIME_WIDTH
}

function sliceKindDepth(index: number): number {
  return (index / (CHANGE_KINDS.length - 1) - 0.5) * (SLICE_HALF_DEPTH * 1.6)
}

function buildSliceMarks(slice: TimeSlice) {
  const binsByKind = new Map<ChangeKind, Map<number, { count: number; positionSum: number }>>()
  for (const { kind, timestampSec } of slice.changes) {
    const fraction = relativeTime(timestampSec, slice)
    const bin = Math.min(SLICE_TIME_BINS - 1, Math.floor(fraction * SLICE_TIME_BINS))
    let bins = binsByKind.get(kind)
    if (!bins) {
      bins = new Map()
      binsByKind.set(kind, bins)
    }
    const bucket = bins.get(bin)
    if (bucket) {
      bucket.count++
      bucket.positionSum += fraction
    } else {
      bins.set(bin, { count: 1, positionSum: fraction })
    }
  }
  return CHANGE_KINDS.flatMap((kind, index) => {
    const bins = binsByKind.get(kind)
    if (!bins) return []
    const paths = { single: '', cluster: '', dense: '' }
    const depth = sliceKindDepth(index)
    for (const { count, positionSum } of bins.values()) {
      const density = count === 1 ? 'single' : count < 4 ? 'cluster' : 'dense'
      paths[density] += sliceMark(kind, [sliceTimePosition(positionSum / count), depth])
    }
    return Object.entries(paths).flatMap(([density, path]) => path ? [{ kind, density, path }] : [])
  })
}

function TimeSlicePlot({ slices, active, focus, daily, initialAngle, onAngleChange, onSlice }: {
  readonly slices: readonly TimeSlice[]
  readonly active: number
  readonly focus: SliceFocus | null
  readonly daily: boolean
  readonly initialAngle?: number
  readonly onAngleChange?: (angle: number) => void
  readonly onSlice: (index: number) => void
}) {
  const { tickTime, tickDate } = timeViewFormatsByLanguage[currentUiLang()]
  const [angle, setAngle] = useState(initialAngle ?? DEFAULT_ANGLE)
  const glowId = useId()
  const marks = useMemo(() => slices.map(buildSliceMarks), [slices])
  const railLabels = useMemo(() => slices.map(({ start }) => (daily ? tickTime : tickDate).format(start * 1000)),
    [slices, daily, tickTime, tickDate])
  if (slices.length === 0) return null
  const width = 620
  const height = 290
  const distance = slices.length > 1 ? 137 / (slices.length - 1) : 0
  const radians = angle * Math.PI / 180
  const cos = Math.cos(radians)
  const sin = Math.sin(radians)
  const centerX = width * 0.45
  const centerY = height * (slices.length > 1 ? 0.73 : 0.5)
  const levels = slices.map((_, index) => {
    const y = centerY - index * distance
    return { y, transform: `matrix(${cos} ${-SLICE_TILT * sin} ${sin} ${SLICE_TILT * cos} ${centerX} ${y})` }
  })
  const selectedLevel = focus ? levels[focus.index] : null
  // Leave the pin round in screen space while its center follows the plate.
  const pin = focus && selectedLevel ? {
    x: centerX + focus.point[0] * cos + focus.point[1] * sin,
    y: selectedLevel.y + SLICE_TILT * (-focus.point[0] * sin + focus.point[1] * cos),
    index: focus.index,
  } : null
  const railX = width - 99
  const changeAngle = (next: number) => {
    setAngle(next)
    onAngleChange?.(next)
  }
  return html`
    <svg className="wt-slices-stage" aria-hidden="true" viewBox=${`0 0 ${width} ${height}`}>
      <defs>
        <radialGradient id=${glowId}>
          <stop offset="0%" className="wt-slice-glow-core" />
          <stop offset="100%" className="wt-slice-glow-edge" />
        </radialGradient>
      </defs>
      ${levels.map(({ transform }, index) => html`
        <g key=${index} className="wt-slice-layer" data-active=${active === index} data-slice-index=${index} transform=${transform}>
          <rect className="wt-slice-plane" x=${-SLICE_HALF_WIDTH} y=${-SLICE_HALF_DEPTH}
            width=${SLICE_HALF_WIDTH * 2} height=${SLICE_HALF_DEPTH * 2} onClick=${() => onSlice(index)} />
          ${active === index && SLICE_TICK_FRACTIONS.map((fraction) => {
            const x = sliceTimePosition(fraction)
            return html`<line key=${fraction} className="wt-slice-guide" x1=${x} y1=${-SLICE_HALF_DEPTH}
              x2=${x} y2=${SLICE_HALF_DEPTH} />`
          })}
          ${marks[index]?.map(({ kind, density, path }) => html`
            <path key=${`${kind}-${density}`} className="wt-slice-marks" data-kind=${kind} data-density=${density} d=${path} />
          `)}
        </g>
      `)}
      <line className="wt-slice-rail" x1=${railX} y1=${levels[0]?.y} x2=${railX} y2=${levels.at(-1)?.y} />
      ${levels.map(({ y }, index) => html`
        <g className="wt-slice-level" key=${index} data-active=${active === index}>
          <line x1=${railX - 6} x2=${railX + 5} y1=${y} y2=${y} />
          <text x=${railX + 14} y=${y + 4} className="wt-slice-order">
            ${railLabels[index]}
          </text>
        </g>
      `)}
      ${pin && html`
        <g className="wt-slice-pin" data-slice-index=${pin.index} transform=${`translate(${pin.x} ${pin.y})`}>
          <circle r="24" fill=${`url(#${glowId})`} />
          <circle r="8" className="wt-slice-pin-ring" />
          <circle r="3.2" className="wt-slice-pin-core" />
          <circle r="13" className="wt-slice-pin-target" onClick=${() => onSlice(pin.index)} />
        </g>
      `}
    </svg>
    <div className="wt-slice-controls">
      <label>좌우 회전 <input type="range" min="-60" max="60" value=${angle}
        onInput=${(event: SyntheticEvent) => changeAngle((event.currentTarget as HTMLInputElement).valueAsNumber)} /></label>
      <button type="button" onClick=${() => changeAngle(DEFAULT_ANGLE)}>기본 각도</button>
      <span className="wt-stamp">${LOCAL_TIME_ZONE}</span>
    </div>
  `
}

export function WorldMemoryTimeSlices(props: TimeSlicesProps) {
  const formats = timeViewFormatsByLanguage[currentUiLang()]
  const { dated, domain, undated } = useTimeData(props.chronology)
  const slices = useMemo(() => buildSlices(dated, domain, props.window), [dated, domain, props.window])
  const [draft, setDraft] = useState<SliceBrowse | null>(props.position?.current.period ?? null)
  const { selectedEventKey, selectedClaimId, revealRequest } = props
  const anchor = selectedEventKey ?? selectedClaimId
  const { newestIndex, focus } = useMemo((): { newestIndex: number; focus: SliceFocus | null } => {
    let newestIndex = -1
    for (let index = slices.length - 1; index >= 0; index--) {
      const slice = slices[index]!
      if (slice.changes.length === 0) continue
      if (newestIndex < 0) newestIndex = index
      if (anchor === null) break
      const event = slice.changes.find((change) => changeSelected(change, { selectedEventKey, selectedClaimId }))
      if (event) return { newestIndex, focus: {
        index,
        point: [sliceTimePosition(relativeTime(event.timestampSec, slice)), sliceKindDepth(CHANGE_KINDS.indexOf(event.kind))],
      } }
    }
    return { newestIndex, focus: null }
  }, [slices, anchor, selectedEventKey, selectedClaimId])
  // Use a point in the browsed period so a rolling window cannot silently
  // move the user's choice to a different time of day.
  const browsedIndex = draft?.window === props.window && draft.eventKey === selectedEventKey
    && draft.claimId === selectedClaimId && (!focus || draft.revealRequest === revealRequest)
    ? slices.findIndex(({ start, end }, index) => draft.timestampSec >= start
      && (draft.timestampSec < end || (index === slices.length - 1 && draft.timestampSec === end)))
    : -1
  const active = browsedIndex >= 0 ? browsedIndex : (focus?.index ?? newestIndex)
  const picked = slices[active]
  const choose = (index: number) => {
    const { start, end } = slices[index]!
    const period = { window: props.window, eventKey: selectedEventKey, claimId: selectedClaimId,
      revealRequest, timestampSec: start + (end - start) / 2 }
    setDraft(period)
    if (props.position) props.position.current.period = period
  }
  return html`
    <figure className="wt-figure" aria-label="3D 시간 단면">
      <figcaption className="wt-title">
        <div>
          <h5>3D 시간 단면</h5>
          <p>위로 갈수록 최근입니다. 각 단면의 가로축은 시각, 깊이는 변경 유형입니다.</p>
        </div>
      </figcaption>
      <div className="wt-slice-layout">
        ${slices.length > 0 && html`
          <div className="wt-slice-plot">
            <${TimeSlicePlot} slices=${slices} active=${active} focus=${focus} daily=${props.window === '24h'}
              initialAngle=${props.position?.current.angle} onAngleChange=${(angle: number) => {
                if (props.position) props.position.current.angle = angle
              }} onSlice=${choose} />
            <${ChangeKindLegend} dated=${dated} />
            <p className="wt-density-key">같은 유형의 기록이 가까운 시각에 많을수록 표식이 진해집니다.</p>
          </div>
        `}
        <div className="wt-slice-reading">
          ${props.selectedDetail}
          ${slices.length > 0 && html`
            <div className="wt-slice-periods" role="group" aria-label="단면 시간 구간">
              ${slices.map((slice, index) => html`
                <button type="button" key=${index} aria-pressed=${index === active} onClick=${() => choose(index)}>
                  <span>${sliceLabel(slice, formats.axisTime)}</span><small>${formats.number.format(slice.changes.length)}건</small>
                </button>
              `)}
            </div>
          `}
        </div>
      </div>
      ${slices.length > 0 && html`
        ${picked && html`<${ChangeList} key=${picked.start} title="선택한 단면의 변경" events=${picked.changes} props=${props} />`}
      `}
      ${undated.length > 0 && html`<${ChangeList} title="시각 미상" events=${undated} props=${props} />`}
      ${dated.length === 0 && undated.length === 0 && html`<p className="wt-hint">이 보기에서 확인할 수 있는 변경 기록이 없습니다.</p>`}
    </figure>
  `
}
