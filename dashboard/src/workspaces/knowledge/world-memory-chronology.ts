import './world-memory-chronology.css'
import { html } from '../../lib/html'
import {
  type RefObject,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type SyntheticEvent,
} from 'react'
import { TIME_WINDOWS, type TimeWindow } from '../../core/time-window'
import { currentUiLang, type UiLang } from '../../lib/copy'
import { labelForWorldEdgeKind } from './memory-graph-model'
import { useChronicleActionFocus, type ChronicleActionFocus } from './world-memory-chronology-focus'
import {
  WORLD_MEMORY_CHANGE_LABELS as KIND_LABELS,
  chronicleDisplayFactId,
  sameChronicleRecord,
  type WorldMemoryChronicleEvent,
  type WorldMemoryChronology as WorldMemoryChronologyData,
} from './world-memory-chronology-model'
import {
  WorldMemoryKeeperLanes, WorldMemoryTimeSlices,
  type WorldMemoryKeeperLanePosition, type WorldMemoryTimeSlicePosition,
} from './world-memory-time-views'
import { hasPartialWorldHistory, type WorldClaimRow, type WorldDiffViewModel } from './types'

type ChronicleKind = WorldMemoryChronicleEvent['kind']
export type WorldMemoryChronologyView = 'list' | 'lanes' | 'slices'

export interface WorldMemoryChronologySelection {
  readonly event: WorldMemoryChronicleEvent
  readonly snapshot: WorldDiffViewModel | null
  readonly origin?: 'relation' | 'claim-date' | 'reply-link'
}

export type WorldMemoryRelationLookupStatus = 'loading' | 'unavailable' | 'failed'

interface ChronologyProps {
  readonly chronology: WorldMemoryChronologyData | null
  readonly diff: WorldDiffViewModel | null
  readonly window: TimeWindow
  readonly onWindowChange: (window: TimeWindow) => void
  readonly status: 'loading' | 'failed' | 'unavailable' | 'ready'
  readonly onOpenEventClaim: (event: WorldMemoryChronicleEvent) => void
  readonly view: WorldMemoryChronologyView
  readonly onViewChange: (view: WorldMemoryChronologyView) => void
  readonly revealRequest?: number
  readonly selectedChange: WorldMemoryChronologySelection | null
  readonly replyChange?: WorldMemoryChronicleEvent | null
  readonly selectedClaimId: string | null
  readonly relationLookup?: { readonly status: WorldMemoryRelationLookupStatus; readonly seq: number }
  readonly onSelectEvent: (event: WorldMemoryChronicleEvent) => void
  readonly selectedRecordAnchor?: RefObject<HTMLElement>
}

const KINDS = Object.keys(KIND_LABELS) as ChronicleKind[]
const CHRONOLOGY_VIEWS = [
  ['list', '변경 목록'],
  ['lanes', 'Keeper 시간 레인'],
  ['slices', '3D 시간 단면'],
] as const
const WINDOW_LABELS = { '24h': '24시간', '7d': '7일', '30d': '30일' } satisfies Record<TimeWindow, string>
function chronologyFormats(locale: UiLang) {
  return {
    number: new Intl.NumberFormat(locale),
    day: new Intl.NumberFormat(locale, { minimumIntegerDigits: 2 }),
    month: new Intl.DateTimeFormat(locale, { month: 'long' }),
    dateContext: new Intl.DateTimeFormat(locale, { year: 'numeric', weekday: 'long' }),
    fullDate: new Intl.DateTimeFormat(locale, { dateStyle: 'full' }),
    time: new Intl.DateTimeFormat(locale, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }),
    recordTime: new Intl.DateTimeFormat(locale, { hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' }),
    axisTime: new Intl.DateTimeFormat(locale, {
      month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
    }),
  }
}
const chronologyFormatsByLanguage = { ko: chronologyFormats('ko'), en: chronologyFormats('en') }
const AXIS_WIDTH = 1000
const AXIS_HEIGHT = 16
const AXIS_PADDING = 3
const PAGE_SIZE = 12
const EMPTY_EVENTS: readonly WorldMemoryChronicleEvent[] = []

interface Filter {
  readonly kind: ChronicleKind | ''
  readonly category: string
  readonly page: number
}
const EMPTY_FILTER: Filter = { kind: '', category: '', page: 0 }

function dayKey(date: Date): string {
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, '0')
  const day = String(date.getDate()).padStart(2, '0')
  return `${year}-${month}-${day}`
}

function categoryLabel(category: string): string {
  return category.replaceAll('_', ' ')
}

function recordDate(timestampSec: number | null): Date | null {
  if (timestampSec === null) return null
  const date = new Date(timestampSec * 1000)
  return Number.isFinite(date.getTime()) ? date : null
}

export function WorldMemoryClaimDates({ claimId, chronology, status, window, selectedChange, snapshot, partialCoverage, onOpen }: {
  readonly claimId: string
  readonly chronology: WorldMemoryChronologyData | null
  readonly status: ChronologyProps['status']
  readonly window: TimeWindow
  readonly selectedChange: WorldMemoryChronologySelection | null
  readonly snapshot: WorldDiffViewModel | null
  readonly partialCoverage: boolean
  readonly onOpen: (event: WorldMemoryChronicleEvent) => void
}) {
  const formats = chronologyFormatsByLanguage[currentUiLang()]
  const heading = useRef<HTMLHeadingElement>(null)
  const focusedDate = useRef<HTMLButtonElement | null>(null)
  const snapshotIndex = useRef(0)
  const snapshotKey = useMemo(() => ++snapshotIndex.current, [snapshot])
  const selectedEvent = selectedChange && selectedChange.origin !== 'reply-link'
    && (selectedChange.event.seq !== null || selectedChange.snapshot === snapshot)
    ? selectedChange.event : null
  useLayoutEffect(() => {
    const button = focusedDate.current
    const title = heading.current
    if (!button || !title || title.ownerDocument.activeElement === button) return
    focusedDate.current = null
    if (!button.isConnected && title.ownerDocument.activeElement === title.ownerDocument.body) {
      title.focus({ preventScroll: true })
    }
  })

  const changesByDate = useMemo(() => {
    const days = new Map<string, { readonly date: Date; readonly event: WorldMemoryChronicleEvent }>()
    if (!chronology || status !== 'ready') return days
    for (const event of chronology.events) {
      if (event.currentClaimId !== claimId || event.timestampSec === null
        || event.kind === 'index_upserted' || event.kind === 'digest_committed' || event.kind === 'edge_added'
        || (chronology.rangeStartSec !== null && event.timestampSec < chronology.rangeStartSec)
        || (chronology.rangeEndSec !== null && event.timestampSec > chronology.rangeEndSec)) continue
      const date = recordDate(event.timestampSec)
      if (!date) continue
      const day = dayKey(date)
      if (days.has(day)) continue
      days.set(day, { date, event })
      if (days.size === 3) break
    }
    return days
  }, [claimId, chronology, status])

  return html`
    <section className="wc-claim-dates" aria-label="선택한 기억의 변경일">
      <div className="wc-claim-dates-head">
        <h5 ref=${heading} tabIndex="-1">기억의 변경일</h5>
        <span>최근 ${WINDOW_LABELS[window]} · ${partialCoverage ? '날짜별 마지막 확인 기록 · 일부 기록' : '날짜별 마지막 변경'}</span>
      </div>
      ${changesByDate.size > 0 ? html`
        <ol>
          ${[...changesByDate].map(([day, { date, event }]) => html`
            <li key=${JSON.stringify([event.key, event.factId, event.timestampSec, event.seq === null ? snapshotKey : null])}>
              <button type="button" className="wc-claim-date" aria-current=${selectedEvent && sameChronicleRecord(event, selectedEvent) ? 'date' : undefined}
                aria-label=${`${formats.fullDate.format(date)} ${formats.recordTime.format(date)} ${KIND_LABELS[event.kind]}${event.seq === null ? '' : ` 리비전 ${formats.number.format(event.seq)}`} 연대기에서 보기`}
                onFocus=${(e: ReactFocusEvent) => { focusedDate.current = e.currentTarget as HTMLButtonElement }}
                onBlur=${(e: ReactFocusEvent) => {
                  const button = e.currentTarget as HTMLButtonElement
                  if (e.relatedTarget) {
                    focusedDate.current = null
                    return
                  }
                  queueMicrotask(() => {
                    if (button.isConnected && focusedDate.current === button && button.ownerDocument.activeElement !== button) {
                      focusedDate.current = null
                    }
                  })
                }}
                onClick=${() => onOpen(event)}>
                <span className="wc-claim-date-point" aria-hidden="true"></span>
                <time dateTime=${date.toISOString()}>${day}</time>
                <span>${KIND_LABELS[event.kind]} · ${formats.recordTime.format(date)}</span>
              </button>
            </li>
          `)}
        </ol>
      ` : html`<p className="wc-claim-dates-note" role="status">${status === 'loading' ? '변경 기록을 불러오는 중입니다.'
        : status === 'ready' ? '이 기간에서 확인된 변경 날짜가 없습니다.' : '변경 기록을 확인할 수 없습니다.'}</p>`}
    </section>
  `
}

export function WorldMemorySelectionCaption({ claim, event, linked }: {
  readonly claim?: WorldClaimRow
  readonly event?: WorldMemoryChronicleEvent
  readonly linked?: boolean
}) {
  const { recordTime } = chronologyFormatsByLanguage[currentUiLang()]
  const date = event ? recordDate(event.timestampSec) : null
  const title = event
    ? event.relation?.resultTitle ?? event.claimLabel ?? event.summary ?? chronicleDisplayFactId(event) ?? KIND_LABELS[event.kind]
    : claim?.claim
  return html`
    <span className="mg-selection-point" aria-hidden="true"></span>
    <div>
      <strong title=${title} dir="auto">${title}</strong>
      <div className="mg-selection-meta">
        <span>${linked ? '연결된 변경' : event ? KIND_LABELS[event.kind] : '기억'}</span>
        ${event?.seq != null && html`<span className="mono">r${event.seq}</span>`}
        ${date ? html`<time dateTime=${date.toISOString()}>${dayKey(date)} ${recordTime.format(date)}</time>`
          : event && html`<span>시각 미상</span>`}
      </div>
    </div>
  `
}

export function WorldMemoryReplacementRoute({
  anchor, event, priorId, successorId, selectedClaimId, onFocusClaim, onShowRecord,
}: {
  readonly anchor: RefObject<HTMLElement>
  readonly event: WorldMemoryChronicleEvent
  readonly priorId: string | null
  readonly successorId: string
  readonly selectedClaimId: string | null
  readonly onFocusClaim: (claimId: string) => void
  readonly onShowRecord: () => void
}) {
  const { relation, seq } = event
  const formats = chronologyFormatsByLanguage[currentUiLang()]
  const date = recordDate(event.timestampSec)
  if (!date || seq === null || relation?.kind !== 'supersedes') return null
  const endpoint = (id: string, label: string, title: string) => html`
    <button type="button" className="mg-replacement-endpoint"
      aria-label=${`${label} ${title}`} aria-pressed=${selectedClaimId === id} onClick=${() => onFocusClaim(id)}>
      <span>${label}</span>
      <strong dir="auto">${title}</strong>
    </button>
  `
  return html`
    <section className="mg-replacement-route" aria-label="선택한 대체 관계" ref=${anchor} tabIndex=${-1}>
      <header className="mg-replacement-header">
        <h4>기억의 대체 관계</h4>
        <div className="mg-replacement-date mono">
          <time dateTime=${date.toISOString()}>${dayKey(date)} ${formats.recordTime.format(date)}</time>
          <span aria-label=${`리비전 ${formats.number.format(seq)}`}>r${formats.number.format(seq)}</span>
        </div>
      </header>
      <div className="mg-replacement-endpoints" role="group" aria-label=${priorId === null ? '공개 대체 관계의 두 기억' : '현재 공개 기억'}>
        ${priorId === null ? html`
          <div className="mg-replacement-endpoint mg-replacement-endpoint--retired">
            <span>이전 기억 · 대체됨</span>
            <strong dir="auto">${relation.sourceTitle}</strong>
          </div>
        ` : endpoint(priorId, '이전 기억', relation.sourceTitle)}
        <span className="mg-replacement-arrow" aria-hidden="true"></span>
        ${endpoint(successorId, priorId === null ? '대체한 기억 · 현재 공개 문장' : '대체한 기억', relation.resultTitle)}
      </div>
      <footer className="mg-replacement-footer">
        ${relation.reason && html`<p dir="auto">${relation.reason}</p>`}
        <button type="button" className="wc-link" onClick=${onShowRecord}>
          연대기에서 기록 보기 <span aria-hidden="true">↗</span>
        </button>
      </footer>
    </section>
  `
}

interface ChronicleDay {
  readonly key: string
  readonly date: Date | null
  readonly events: WorldMemoryChronicleEvent[]
}

function groupDays(events: readonly WorldMemoryChronicleEvent[]): readonly ChronicleDay[] {
  const days = new Map<string, ChronicleDay>()
  for (const event of events) {
    const date = recordDate(event.timestampSec)
    const key = date ? dayKey(date) : 'undated'
    const day = days.get(key)
    if (day) day.events.push(event)
    else days.set(key, { key, date, events: [event] })
  }
  return [...days.values()]
}

function axisTickPosition(timestamp: number, start: number, end: number): number {
  const fraction = start === end ? 0.5 : (timestamp - start) / (end - start)
  const x = AXIS_PADDING + fraction * (AXIS_WIDTH - AXIS_PADDING * 2)
  return Math.round(x * 10) / 10
}

function buildAxis(chronology: WorldMemoryChronologyData, events: readonly WorldMemoryChronicleEvent[]) {
  const byKind = new Map<ChronicleKind, Set<number>>()
  let first = Infinity
  let last = -Infinity
  for (const { kind, timestampSec } of events) {
    if (timestampSec === null || !Number.isFinite(timestampSec)) continue
    first = Math.min(first, timestampSec)
    last = Math.max(last, timestampSec)
    let timestamps = byKind.get(kind)
    if (!timestamps) {
      timestamps = new Set()
      byKind.set(kind, timestamps)
    }
    timestamps.add(timestampSec)
  }
  if (byKind.size === 0) return null

  const start = chronology.rangeStartSec ?? first
  const end = chronology.rangeEndSec ?? last
  const domainStart = Math.min(start, first)
  const domainEnd = Math.max(end, last)
  const startDate = recordDate(domainStart)
  const endDate = recordDate(domainEnd)
  if (!startDate || !endDate) return null

  const lanes = KINDS.flatMap((kind) => {
    const timestamps = byKind.get(kind)
    if (!timestamps) return []
    const positions = new Set<number>()
    for (const timestamp of timestamps) {
      positions.add(axisTickPosition(timestamp, domainStart, domainEnd))
    }
    return [{
      kind,
      path: [...positions].map((x) => `M${x} 3v10`).join(''),
    }]
  })
  return { start: startDate, end: endDate, domainStart, domainEnd, lanes }
}

function ChronologyAxis({ axis, selectedEvent }: {
  readonly axis: NonNullable<ReturnType<typeof buildAxis>>
  readonly selectedEvent?: WorldMemoryChronicleEvent
}) {
  const formats = chronologyFormatsByLanguage[currentUiLang()]
  const { start, end, domainStart, domainEnd, lanes } = axis
  const sameInstant = start.getTime() === end.getTime()
  const selectedTime = selectedEvent?.timestampSec ?? null
  const date = recordDate(selectedTime)
  const selection = date && selectedTime !== null ? {
    date,
    position: axisTickPosition(selectedTime, domainStart, domainEnd),
    label: `${formats.fullDate.format(date)} ${formats.recordTime.format(date)}`,
  } : null
  return html`
    <figure className="wc-axis" aria-label="기록 시각 분포">
      <figcaption className="wc-axis-title">기록 시각 <span>현지 시각</span></figcaption>
      ${lanes.map(({ kind, path }) => html`
        <div className="wc-axis-lane" key=${kind} data-kind=${kind}>
          <span>${KIND_LABELS[kind]}</span>
          <div className="wc-axis-track">
            <svg aria-hidden="true" viewBox=${`0 0 ${AXIS_WIDTH} ${AXIS_HEIGHT}`} preserveAspectRatio="none">
              <path className="wc-axis-baseline" d=${`M0 8H${AXIS_WIDTH}`} vectorEffect="non-scaling-stroke" />
              <path className="wc-axis-marks" d=${path} vectorEffect="non-scaling-stroke" />
            </svg>
            ${selection && selectedEvent?.kind === kind && html`
              <time className="wc-axis-selection" dateTime=${selection.date.toISOString()}
                style=${{ left: `${selection.position / AXIS_WIDTH * 100}%` }} title=${selection.label}>
                <span className="sr-only">선택한 변경 시각 ${selection.label}</span>
              </time>
            `}
          </div>
        </div>
      `)}
      <div className="wc-axis-labels" data-single=${sameInstant}>
        <time dateTime=${start.toISOString()}>${formats.axisTime.format(start)}</time>
        ${!sameInstant && html`<time dateTime=${end.toISOString()}>${formats.axisTime.format(end)}</time>`}
      </div>
    </figure>
  `
}

function ChronicleEntry({ event, onOpenEventClaim, focusAction, selected = false, showDate = false }: {
  readonly event: WorldMemoryChronicleEvent
  readonly selected?: boolean
  readonly showDate?: boolean
  readonly onOpenEventClaim: (event: WorldMemoryChronicleEvent) => void
  readonly focusAction: ChronicleActionFocus
}) {
  const formats = chronologyFormatsByLanguage[currentUiLang()]
  const { kind, timestampSec, claimLabel, previousClaimText, summary, category, authorKeeper, seq, currentClaimId, relation } = event
  const date = recordDate(timestampSec)
  const factId = chronicleDisplayFactId(event)
  const title = relation ? labelForWorldEdgeKind(relation.kind) : claimLabel ?? summary ?? KIND_LABELS[kind]
  return html`
    <li className="wc-entry" data-kind=${kind} aria-current=${selected ? 'true' : undefined}>
      ${date
        ? html`<time className="wc-entry-time" dateTime=${date.toISOString()}>${(showDate ? formats.recordTime : formats.time).format(date)}</time>`
        : html`<span className="wc-entry-time">시각 미상</span>`}
      <div className="wc-entry-body">
        <div className="wc-entry-meta">
          <span className="wc-entry-kind">${KIND_LABELS[kind]}</span>
          ${category && html`<span title="현재 기억의 카테고리">${categoryLabel(category)}</span>`}
          ${authorKeeper && html`<span>${authorKeeper}</span>`}
          ${showDate && date && html`<time dateTime=${dayKey(date)}>${formats.fullDate.format(date)}</time>`}
        </div>
        <h6 className="wc-entry-title">${title}</h6>
        ${summary && summary !== title && html`<p>${summary}</p>`}
        ${relation ? html`
          <dl className="wc-entry-relation" aria-label=${relation.retiredPredecessor ? '공개 대체 관계의 두 기억' : '현재 공개 기억'}>
            <div><dt>${relation.retiredPredecessor ? '이전 기억 · 대체됨' : relation.kind === 'contradicts' ? '기억 1' : '출처 기억'}</dt><dd>${relation.sourceTitle}</dd></div>
            <div><dt>${relation.retiredPredecessor ? '대체한 기억 · 조회 시점 문장' : relation.kind === 'contradicts' ? '기억 2' : '결과 기억'}</dt><dd>${relation.resultTitle}</dd></div>
          </dl>
          ${relation.reason && html`<p>${relation.reason}</p>`}
        ` : !claimLabel && !summary && factId && html`<p className="wc-entry-id">${factId}</p>`}
        ${previousClaimText && html`
          <details className="wc-entry-before">
            <summary>수정 전 기록</summary>
            <p>${previousClaimText}</p>
          </details>
        `}
      </div>
      <div className="wc-entry-actions">
        ${seq !== null && html`<span className="wc-revision" aria-label=${`리비전 ${formats.number.format(seq)}`}>r${formats.number.format(seq)}</span>`}
        ${currentClaimId && html`
          <button type="button" className="wc-link" ...${focusAction(event)} onClick=${() => onOpenEventClaim(event)}>
            현재 기억을 지도에서 보기 <span aria-hidden="true">↗</span>
          </button>
        `}
      </div>
    </li>
  `
}

export function WorldMemoryPeriodPicker({ window, onWindowChange }: {
  readonly window: TimeWindow
  readonly onWindowChange: (window: TimeWindow) => void
}) {
  return html`
    <div className="wc-period" role="group" aria-label="조회 기간">
      ${TIME_WINDOWS.map((period) => html`
        <button key=${period} type="button" aria-pressed=${window === period} onClick=${() => onWindowChange(period)}>
          ${WINDOW_LABELS[period]}
        </button>
      `)}
    </div>
  `
}

export function WorldMemoryHistoryCoverage({ coverage }: {
  readonly coverage: WorldDiffViewModel['historyCoverage']
}) {
  const { number } = chronologyFormatsByLanguage[currentUiLang()]
  if (!coverage) return null
  const { retainedFromSequence, missingEvidenceCount, unparseableTimestamps = 0 } = coverage
  const retained = retainedFromSequence !== null && retainedFromSequence > 1
  const missing = missingEvidenceCount !== null && missingEvidenceCount > 0
  if (!retained && !missing && unparseableTimestamps === 0) return null
  return html`
    <p className="wc-coverage">
      ${retained && html`보존 로그 시작 r${number.format(retainedFromSequence)}. `}
      ${missing && html`이 기간에 원문 근거가 없는 변경 ${number.format(missingEvidenceCount)}건. `}
      ${unparseableTimestamps > 0 && html`시각을 확인할 수 없는 변경 ${number.format(unparseableTimestamps)}건은 기간 조회에서 제외됐습니다.`}
    </p>
  `
}

export function WorldMemoryChronology({
  chronology, diff, window, onWindowChange, status, onOpenEventClaim, view, onViewChange,
  selectedChange, replyChange, selectedClaimId, onSelectEvent, relationLookup, revealRequest, selectedRecordAnchor,
}: ChronologyProps) {
  const formats = chronologyFormatsByLanguage[currentUiLang()]
  const [draft, setDraft] = useState<{ readonly window: TimeWindow; readonly filter: Filter }>({ window, filter: EMPTY_FILTER })
  const heading = useRef<HTMLHeadingElement>(null)
  const focusAction = useChronicleActionFocus(diff, heading)
  const slicePosition = useRef<WorldMemoryTimeSlicePosition>({})
  const lanePosition = useRef<WorldMemoryKeeperLanePosition>({})
  const filter = draft.window === window ? draft.filter : EMPTY_FILTER
  const events = chronology?.events ?? EMPTY_EVENTS
  const hasMissingEvidence = (diff?.historyCoverage?.missingEvidenceCount ?? 0) > 0
  const partialHistory = hasPartialWorldHistory(diff?.historyCoverage)
  const choices = useMemo(() => {
    const categories = new Set<string>()
    const kinds = new Set<ChronicleKind>()
    for (const { kind, category } of events) {
      kinds.add(kind)
      if (category !== null) categories.add(category)
    }
    return { kinds, categories: [...categories].sort((a, b) => categoryLabel(a).localeCompare(categoryLabel(b), 'ko-KR')) }
  }, [events])
  const kind = filter.kind && choices.kinds.has(filter.kind) ? filter.kind : ''
  const category = choices.categories.includes(filter.category) ? filter.category : ''
  const matches = useMemo(
    () => !kind && !category ? events : events.filter((event) => (!kind || event.kind === kind) && (!category || event.category === category)),
    [events, kind, category],
  )
  const totalPages = Math.ceil(matches.length / PAGE_SIZE)
  const page = Math.min(filter.page, Math.max(0, totalPages - 1))
  const start = page * PAGE_SIZE
  const end = Math.min(start + PAGE_SIZE, matches.length)
  const days = useMemo(() => view === 'list' ? groupDays(matches.slice(start, end)) : [], [matches, start, end, view])
  const axis = useMemo(() => chronology && view === 'list' ? buildAxis(chronology, matches) : null, [chronology, matches, view])
  const selectedRecord = selectedChange?.event
  const pinnedChange = selectedChange?.origin === 'relation' || selectedChange?.origin === 'reply-link' ? selectedChange.event : null
  const pinnedTitle = selectedChange?.origin === 'reply-link' ? '연결된 변경 기록' : '선택한 관계 기록'
  const outsidePeriod = (time: number | null) => time !== null && chronology !== null && (
    (chronology.rangeStartSec !== null && time < chronology.rangeStartSec)
    || (chronology.rangeEndSec !== null && time > chronology.rangeEndSec)
  )
  // Row-index keys only identify records within the response that contained them.
  const verifiedSelection = selectedRecord && (selectedRecord.seq !== null || selectedChange?.snapshot === diff)
  const exactEvent = verifiedSelection && selectedChange?.origin !== 'reply-link'
    ? matches.find((event) => sameChronicleRecord(event, selectedRecord))
    : undefined
  const filteredDate = selectedChange?.origin === 'claim-date' && !exactEvent && verifiedSelection
    ? events.find((event) => event.currentClaimId === selectedClaimId && sameChronicleRecord(event, selectedRecord))
    : undefined
  const selectedEvent = selectedRecord || relationLookup || selectedClaimId === null ? exactEvent
    : matches.find((event) => event.currentClaimId === selectedClaimId && event.claimLabel !== null)
      ?? matches.find((event) => event.currentClaimId === selectedClaimId)
  const showSelectedDetail = !pinnedChange && selectedEvent && (view !== 'list' || !days.some((day) => day.events.includes(selectedEvent)))
  const detailTitle = selectedChange ? '선택한 변경' : '선택한 기억의 관련 변경'
  const filteredChronology = useMemo(() => chronology && { ...chronology, events: matches }, [chronology, matches])
  const detail = (selectedEvent: WorldMemoryChronicleEvent, outsideFilters = false) => html`
    <section className="wc-chosen" aria-label=${detailTitle} aria-current=${outsideFilters ? 'true' : undefined}>
      <h5>${outsideFilters ? `${detailTitle} · 현재 필터 밖` : detailTitle}</h5>
      <ul className="wc-entries" role="list">
        <${ChronicleEntry} event=${selectedEvent} onOpenEventClaim=${onOpenEventClaim} focusAction=${focusAction} showDate=${true} />
      </ul>
    </section>
  `
  const selectedDetail = showSelectedDetail && detail(selectedEvent)
  const pinnedDetail = (event: WorldMemoryChronicleEvent, title: string, selected: boolean) => html`
    <section className="wc-chosen" aria-label=${title} ref=${selected ? selectedRecordAnchor : undefined} tabIndex=${selected ? -1 : undefined}>
      <h5>${title}${outsidePeriod(event.timestampSec) ? ' · 조회 기간 밖' : ''}</h5>
      <ul className="wc-entries" role="list">
        <${ChronicleEntry} event=${event} onOpenEventClaim=${onOpenEventClaim}
          focusAction=${focusAction} showDate=${true} selected=${selected} />
      </ul>
    </section>
  `

  const setFilter = (next: Filter) => setDraft({ window, filter: next })
  const changeWindow = (next: TimeWindow) => {
    if (next === window) return
    setDraft({ window: next, filter: EMPTY_FILTER })
    onWindowChange(next)
  }

  return html`
    <section className="wc-chronology" aria-label="월드 메모리 연대기" data-testid="world-memory-chronology">
      <header className="wc-header">
        <div>
          <h4 className="wc-title" ref=${heading} tabIndex=${-1}>기억의 연대기</h4>
          ${status === 'ready' && events.length > 0 && html`
            <p className="wc-header-detail">
              최근 ${WINDOW_LABELS[window]}의 ${partialHistory ? '확인 가능한 변경 기록' : '변경 기록'} <strong>${formats.number.format(events.length)}건</strong>
            </p>
          `}
        </div>
        <${WorldMemoryPeriodPicker} window=${window} onWindowChange=${changeWindow} />
      </header>

      ${relationLookup && html`
        <p className="wc-coverage" role="status">${relationLookup.status === 'loading'
          ? `관계 기록 r${formats.number.format(relationLookup.seq)}을 불러오는 중입니다.`
          : relationLookup.status === 'failed'
            ? `관계 기록 r${formats.number.format(relationLookup.seq)}을 조회하지 못했습니다.`
            : `관계 기록 r${formats.number.format(relationLookup.seq)}의 날짜를 확인할 수 없습니다.`}</p>
      `}
      ${pinnedChange && pinnedDetail(pinnedChange, pinnedTitle, true)}
      ${replyChange && selectedChange?.origin !== 'reply-link' && pinnedDetail(replyChange, '연결된 변경 기록', false)}
      ${status === 'ready' && html`<${WorldMemoryHistoryCoverage} coverage=${diff?.historyCoverage} />`}
      ${status === 'loading' && html`<p className="wc-empty" role="status">변경 기록을 불러오는 중입니다.</p>`}
      ${status === 'failed' && html`<p className="wc-empty" role="status">변경 기록을 불러오지 못했습니다.</p>`}
      ${status === 'unavailable' && html`<p className="wc-empty" role="status">변경 기록을 확인할 수 없습니다.</p>`}
      ${status === 'ready' && filteredDate && detail(filteredDate, true)}
      ${status === 'ready' && selectedRecord && !selectedEvent && !pinnedChange && !filteredDate && html`
        <p className="wc-coverage" role="status">선택한 변경${selectedRecord.seq === null ? '' : ` (r${formats.number.format(selectedRecord.seq)})`}이 현재 조회 결과에 없습니다.</p>
      `}
      ${status === 'ready' && (events.length === 0
        ? html`<p className="wc-empty" role="status">${hasMissingEvidence
          ? '이 기간에 기록된 변경의 원문 근거를 확인할 수 없습니다.'
          : partialHistory ? '날짜가 확인된 변경 중 이 기간에 해당하는 기록이 없습니다.' : '이 기간에 기록된 변경이 없습니다.'}</p>`
        : html`
          <div className="wc-controls">
            <div className="wc-period wc-views" role="group" aria-label="연대기 보기">
              ${CHRONOLOGY_VIEWS.map(([value, label]) => html`
                <button type="button" key=${value} aria-pressed=${value === view} onClick=${() => onViewChange(value)}>${label}</button>
              `)}
            </div>
            <div className="wc-filters">
              <span className=${kind || category ? "wc-filter-count" : "sr-only"} role="status">${formats.number.format(matches.length)}건</span>
              <label className="sr-only" htmlFor="wc-chronology-kind">변경 유형</label>
              <select id="wc-chronology-kind" value=${kind} onChange=${(event: SyntheticEvent) => {
                const selected = (event.currentTarget as HTMLSelectElement).value
                const next = KINDS.find((option) => option === selected) ?? ''
                setFilter({ kind: next, category, page: 0 })
              }}>
                <option value="">모든 변경</option>
                ${KINDS.filter((option) => choices.kinds.has(option)).map((option) => html`
                  <option key=${option} value=${option}>${KIND_LABELS[option]}</option>
                `)}
              </select>
              ${choices.categories.length > 0 && html`
                <label className="sr-only" htmlFor="wc-chronology-category">현재 기억의 카테고리</label>
                <select id="wc-chronology-category" value=${category} onChange=${(event: SyntheticEvent) => {
                  setFilter({ category: (event.currentTarget as HTMLSelectElement).value, kind, page: 0 })
                }}>
                  <option value="">모든 카테고리</option>
                  ${choices.categories.map((option) => html`<option key=${option} value=${option}>${categoryLabel(option)}</option>`)}
                </select>
              `}
            </div>
          </div>
          ${axis && html`<${ChronologyAxis} axis=${axis} selectedEvent=${outsidePeriod(pinnedChange?.timestampSec ?? null) ? undefined : exactEvent} />`}
          ${view === 'lanes' && filteredChronology && html`
            <${WorldMemoryKeeperLanes} chronology=${filteredChronology} window=${window}
              selectedEventKey=${selectedEvent?.key ?? null} selectedClaimId=${selectedChange || relationLookup ? null : selectedClaimId}
              onSelectEvent=${onSelectEvent} focusAction=${focusAction}
              position=${lanePosition} revealRequest=${revealRequest} />
          `}
          ${view === 'slices' && filteredChronology && html`
            <${WorldMemoryTimeSlices} chronology=${filteredChronology} window=${window}
              selectedEventKey=${selectedEvent?.key ?? null} selectedClaimId=${selectedChange || relationLookup ? null : selectedClaimId}
              onSelectEvent=${onSelectEvent} focusAction=${focusAction}
              selectedDetail=${selectedDetail} position=${slicePosition} revealRequest=${revealRequest} />
          `}
          ${view !== 'slices' && selectedDetail}
          ${!selectedChange && !relationLookup && selectedClaimId !== null && !selectedEvent && html`
            <p className="wc-coverage" role="status">이 조회 결과에 선택한 기억의 변경 기록이 없습니다.</p>
          `}
          ${view === 'list' && html`
            ${days.length === 0 ? html`<p className="wc-empty">선택한 범위에서 확인할 수 있는 변경 기록이 없습니다.</p>` : html`
              <div className="wc-days">
                ${days.map(({ key, date, events: dayEvents }) => html`
                  <section className="wc-day" key=${key}>
                    <h5 className="wc-day-heading">
                      ${date ? html`<time dateTime=${key} aria-label=${formats.fullDate.format(date)}>
                        <span className="wc-date-numeral"><strong>${formats.day.format(date.getDate())}</strong><span>${formats.month.format(date)}</span></span>
                        <span className="wc-date-context">${formats.dateContext.format(date)}</span>
                      </time>` : html`<strong>날짜 미상</strong>`}
                    </h5>
                    <ol className="wc-entries" role="list">
                      ${dayEvents.map((event) => html`<${ChronicleEntry} key=${event.key} event=${event}
                        onOpenEventClaim=${onOpenEventClaim} focusAction=${focusAction} selected=${event.key === selectedEvent?.key} />`)}
                    </ol>
                  </section>
                `)}
              </div>
            `}
            ${totalPages > 1 && html`
              <div className="wc-pagination" role="group" aria-label="연대기 페이지">
                <span role="status">${formats.number.format(start + 1)}–${formats.number.format(end)} / ${formats.number.format(matches.length)}</span>
                <button type="button" aria-label="이전 기록 페이지" aria-disabled=${page === 0} onClick=${() => {
                  if (page > 0) setFilter({ kind, category, page: page - 1 })
                }}>이전</button>
                <button type="button" aria-label="다음 기록 페이지" aria-disabled=${page === totalPages - 1} onClick=${() => {
                  if (page < totalPages - 1) setFilter({ kind, category, page: page + 1 })
                }}>다음</button>
              </div>
            `}
          `}
        `)}
    </section>
  `
}
