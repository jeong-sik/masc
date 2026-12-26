/** Sets when a schedule runs: a day on a strip, week days on a row, an interval on a slider, a time on a ruler. */
import { useId, useMemo, useRef, useState, type MouseEvent, type SyntheticEvent } from 'react'
import { SegmentedControl, type SegmentedOption } from '../../components/primitives/segmented-control'
import { useToggleToolbar } from '../../components/primitives/use-manual-tabs'
import { daysAhead, MS_PER_DAY, SECONDS_PER_DAY, SECONDS_PER_HOUR } from '../../lib/format-time'
import { html } from '../../lib/html'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { IntervalSlider } from './interval-slider'
import { dayName, sameDays, WEEK_DAYS, WORK_DAYS, type WeekDay } from './schedule-calendar'
import {
  addTime, atClock, chosenWhen, cronOf, editRuns, firstBeat, MAX_TIMES_A_DAY, minuteOfDay, moveFirst, moveTime, nextRuns,
  needsStartDate, onDays, removeTime, turnWhen, type CalendarPlace, type CronWhen, type EveryWhen, type OnceWhen, type WeeklyWhen,
  type When, type WhenDraft, type WhenEdit,
} from './schedule-when'
import { ClockInput, DateInput, marking, textOf, WeekDayPicker, type Marked } from './schedule-when-inputs'
import { clockWords, INTERVAL_UNITS, intervalAmount, runWords } from './schedule-words'
import { calendarZone, hereDay, hereZone, MINUTE_MS, sameClock, zoneChoices, zoneDay } from './schedule-zone'
import { soonestStep, TimeRuler } from './time-ruler'
import './schedule-when.css'

const KINDS: readonly SegmentedOption<When['kind']>[] = [
  { value: 'once', label: '한 번' },
  { value: 'weekly', label: '요일마다' },
  { value: 'every', label: '간격마다' },
  { value: 'cron', label: 'cron' },
]
const STRIP_DAYS = 14
const RUNS_SHOWN = 3
const SOON = [
  { minutes: 10, label: '10분 뒤' },
  { minutes: 60, label: '1시간 뒤' },
  { minutes: 180, label: '3시간 뒤' },
] as const

/** A time moved to another day, which `2027-01-04` names on this browser's calendar. Never before `soonest`. */
function toDay(day: string, at: number, soonest: number): number {
  return Math.max(soonest, atClock(new Date(`${day}T00:00`).getTime(), minuteOfDay(at), new Date(at).getSeconds()))
}

/** The next two weeks, one Tab stop with the arrow keys between the days. */
function DayStrip({ at, now, soonest, disabled, onPick }: {
  readonly at: number
  readonly now: number
  readonly soonest: number
  readonly disabled: boolean
  readonly onPick: (day: string) => void
}) {
  const chosen = daysAhead(at / 1000, now / 1000)
  const earliest = daysAhead(soonest / 1000, now / 1000)
  const strip = useToggleToolbar(String(chosen >= earliest && chosen < STRIP_DAYS ? chosen : earliest))
  return html`
    <div className="wk-when-days ap-scroll-shadow-x" aria-label="날짜" ...${strip.list}>
      ${Array.from({ length: STRIP_DAYS }, (_, ahead) => {
        const day = new Date(now)
        day.setDate(day.getDate() + ahead)
        const name = `${day.getMonth() + 1}월 ${day.getDate()}일 ${dayName(day.getDay())}요일`
        return html`
          <button key=${ahead} type="button" ...${strip.toggle(String(ahead))} aria-pressed=${ahead === chosen}
            aria-label=${ahead === 0 ? `오늘, ${name}` : name} disabled=${disabled || ahead < earliest}
            onClick=${() => onPick(hereDay(day.getTime()))}>
            <small>${ahead === 0 ? '오늘' : dayName(day.getDay())}</small>
            <span className="tnum">${day.getDate()}</span>
          </button>
        `
      })}
    </div>
  `
}

function OncePicker({ when, now, disabled, problemId, onChange }: Marked & {
  readonly when: OnceWhen
  readonly now: number
  readonly onChange: (when: OnceWhen) => void
}) {
  const { at } = when
  const soonest = soonestStep(now)
  const set = (next: number) => onChange({ kind: 'once', at: next })
  const pick = (day: string) => set(toDay(day, at, soonest))
  return html`
    <${DayStrip} at=${at} now=${now} soonest=${soonest} disabled=${disabled} onPick=${pick} />
    <div className="wk-when-row">
      <${ClockInput} ...${marking(problemId)} label="실행 시각" dayMinute=${minuteOfDay(at)} second=${new Date(at).getSeconds()}
        disabled=${disabled} onChange=${(minute: number, second: number) => set(atClock(at, minute, second))} />
      ${SOON.map(({ minutes, label }) => html`
        <button key=${minutes} type="button" className="btn-ghost" disabled=${disabled}
          onClick=${() => set((Math.floor(now / MINUTE_MS) + minutes) * MINUTE_MS)}>${label}</button>
      `)}
      <${DateInput} label="실행 날짜" day=${hereDay(at)} today=${hereDay(now)} disabled=${disabled} onPick=${pick} />
    </div>
    <${TimeRuler} label="실행 시각" times=${[minuteOfDay(at)]} disabled=${disabled}
      from=${hereDay(at) === hereDay(now) ? minuteOfDay(soonest) : 0}
      onMove=${(_: number, minute: number) => set(atClock(at, minute))} />
  `
}

function WeeklyPicker({ when, disabled, problemId, onChange }: Marked & {
  readonly when: WeeklyWhen
  readonly onChange: (when: WeeklyWhen) => void
}) {
  const { days, hours, minute, second } = when
  const several = hours.length > 1
  const full = hours.length >= MAX_TIMES_A_DAY
  const preset = (label: string, chosen: readonly WeekDay[]) => html`
    <button type="button" className="btn-ghost" disabled=${disabled} aria-pressed=${sameDays(days, chosen)}
      onClick=${() => onChange(onDays(when, chosen))}>${label}</button>
  `
  const remove = (event: MouseEvent<HTMLElement>, index: number) => {
    // The last field and its button go. Stay with the time that takes this one's place.
    const fields = event.currentTarget.closest('.wk-when-row')?.querySelectorAll('input')
    fields?.[Math.min(index, hours.length - 2)]?.focus()
    onChange(removeTime(when, index))
  }
  return html`
    <div className="wk-when-row">
      <${WeekDayPicker} days=${days} disabled=${disabled} problemId=${problemId}
        onChange=${(next: readonly WeekDay[]) => onChange(onDays(when, next))} />
      ${preset('평일', WORK_DAYS)}
      ${preset('매일', WEEK_DAYS)}
    </div>
    <div className="wk-when-row">
      ${hours.map((hour, i) => html`
        <span key=${i} className="wk-when-time">
          <${ClockInput} label=${several ? `실행 시각 ${i + 1}` : '실행 시각'} dayMinute=${hour * 60 + minute} second=${second}
            disabled=${disabled} onChange=${(next: number, seconds: number) => onChange(moveTime(when, i, next, seconds))} />
          ${several && html`
            <button type="button" className="btn-ghost" disabled=${disabled} aria-label=${`${clockWords(hour, minute)} 빼기`}
              onClick=${(event: MouseEvent<HTMLElement>) => remove(event, i)}>✕</button>
          `}
        </span>
      `)}
      <button type="button" className="btn-ghost" disabled=${disabled} aria-disabled=${full || undefined}
        title=${full ? `하루 ${MAX_TIMES_A_DAY}번까지 정할 수 있습니다.` : undefined}
        onClick=${() => { if (!full) onChange(addTime(when)) }}>+ 시각</button>
      ${several && html`<small>분은 모두 같이 바뀝니다.</small>`}
    </div>
    <${TimeRuler} label="실행 시각" times=${hours.map((hour) => hour * 60 + minute)} disabled=${disabled}
      onMove=${(index: number, next: number) => onChange(moveTime(when, index, next))} />
  `
}

/** Whole seconds to repeat after, or null for a number that is not some. */
function wholeSeconds(seconds: number): number | null {
  const whole = Math.round(seconds)
  // 1.1 minutes are 66 seconds, which the product misses by the last bits.
  return whole > 0 && Number.isSafeInteger(whole) && Math.abs(whole - seconds) < 1e-6 ? whole : null
}

function EveryPicker({ when, now, disabled, problemId, onChange }: Marked & {
  readonly when: EveryWhen
  readonly now: number
  readonly onChange: (when: EveryWhen) => void
}) {
  const { seconds } = when
  // The number while it is typed, which may not be one to run by yet.
  const [typed, setTyped] = useState<string | null>(null)
  const [pickedUnit, setPickedUnit] = useState<number | null>(null)
  // The unit stays while a number is typed in it, and then for as long as the interval is whole in it.
  const unit = pickedUnit !== null && (typed !== null || seconds === null || seconds % pickedUnit === 0)
    ? pickedUnit : intervalAmount(seconds ?? SECONDS_PER_HOUR).unit.seconds
  const first = firstBeat(when, now)
  const soonest = soonestStep(now)
  const today = hereDay(now)
  const marks: number[] = []
  if (seconds !== null && seconds >= SECONDS_PER_HOUR) {
    for (let at = first + seconds * 1000; at < first + MS_PER_DAY; at += seconds * 1000) marks.push(minuteOfDay(at))
  }
  return html`
    <div className="wk-when-row">
      <input ...${marking(problemId)} type="number" min="0" step="any" className="wk-input tnum wk-when-amount"
        aria-label="반복 간격" disabled=${disabled} value=${typed ?? (seconds === null ? '' : seconds / unit)}
        onBlur=${() => { if (seconds !== null) setTyped(null) }}
        onChange=${(event: SyntheticEvent) => {
          const text = textOf(event)
          setTyped(text)
          setPickedUnit(unit)
          onChange({ ...when, seconds: wholeSeconds(Number(text) * unit) })
        }} />
      <select className="wk-select" aria-label="반복 간격 단위" disabled=${disabled} value=${unit}
        onChange=${(event: SyntheticEvent) => {
          const next = Number(textOf(event))
          setPickedUnit(next)
          if (seconds === null) return
          setTyped(null)
          onChange({ ...when, seconds: wholeSeconds((seconds / unit) * next) })
        }}>
        ${INTERVAL_UNITS.map(({ seconds: size, word }) => html`<option key=${size} value=${size}>${word}</option>`)}
      </select>
      <span>마다</span>
    </div>
    <${IntervalSlider} seconds=${seconds} disabled=${disabled} onChange=${(next: number) => {
      setTyped(null)
      setPickedUnit(null)
      onChange({ ...when, seconds: next })
    }} />
    <div className="wk-when-row wk-when-first">
      <span>첫 실행</span>
      <${ClockInput} label="첫 실행 시각" dayMinute=${minuteOfDay(first)} second=${new Date(first).getSeconds()} disabled=${disabled}
        onChange=${(minute: number, second: number) => onChange(moveFirst(when, now, minute, second))} />
      <${DateInput} label="첫 실행 날짜" day=${hereDay(first)} today=${today} disabled=${disabled}
        onPick=${(day: string) => onChange({ ...when, first: toDay(day, first, soonest) })} />
    </div>
    ${seconds !== null && seconds >= SECONDS_PER_HOUR && html`
      <${TimeRuler} label="첫 실행 시각" times=${[minuteOfDay(first)]} marks=${marks} disabled=${disabled}
        from=${seconds >= SECONDS_PER_DAY && hereDay(first) === today ? minuteOfDay(soonest) : 0}
        onMove=${(_: number, minute: number) => onChange(moveFirst(when, now, minute))} />
    `}
  `
}

/** The zone a rule on the calendar keeps, and the day it starts on when that is not its next one. */
function PlacePicker({ when, now, disabled, needsDate, onChange }: {
  readonly when: WeeklyWhen | CronWhen
  readonly now: number
  readonly disabled: boolean
  readonly needsDate: boolean
  readonly onChange: (place: Partial<CalendarPlace>) => void
}) {
  const [stored] = useState(when.zone)
  const [typing, setTyping] = useState(when.zone === '')
  const zone = calendarZone(when.zone)
  const selected = typing ? '' : when.zone
  const options = useMemo(() => zoneChoices(stored, selected).filter(name => name !== '').map((name) =>
    html`<option key=${name} value=${name}>${name}</option>`), [stored, selected])
  const directDate = zone === null || needsDate
  return html`
    <span className="wk-when-place">
      ${directDate ? html`<span>시작 날짜${needsDate && ' (필수)'}</span>` : html`
        <button type="button" className="btn-ghost" disabled=${disabled} aria-pressed=${when.from !== null}
          onClick=${() => onChange({ from: when.from === null ? zoneDay((nextRuns(when, now, 1) ?? [])[0] ?? now, zone) : null })}
        >시작 날짜</button>
      `}
      ${(directDate || when.from !== null) && html`
        <${DateInput} key=${when.zone} label="시작 날짜" day=${when.from ?? ''}
          today=${zone === null ? null : zoneDay(now, zone)} disabled=${disabled}
          onClear=${directDate ? () => onChange({ from: null }) : undefined}
          onPick=${(from: string) => onChange({ from })} />
      `}
      <select className="wk-select tnum" aria-label="시간대" disabled=${disabled} value=${selected}
        onChange=${(event: SyntheticEvent) => {
          const name = textOf(event)
          setTyping(name === '')
          onChange({ zone: name })
        }}>
        ${options}
        <option value="">지역 이름 직접 입력</option>
      </select>
      ${typing && html`
        <input type="text" className="wk-input tnum" aria-label="지역 이름" placeholder="America/New_York"
          disabled=${disabled} value=${when.zone} spellCheck=${false}
          onInput=${(event: SyntheticEvent) => onChange({ zone: textOf(event) })} />
      `}
    </span>
  `
}

function NextRuns({ edit, now, needsDate }: { readonly edit: WhenEdit; readonly now: number; readonly needsDate: boolean }) {
  const when = chosenWhen(edit.draft)
  // A cron minute and the stored first run are the only instants when a cron preview can change.
  const minute = Math.floor(now / MINUTE_MS) * MINUTE_MS
  const cronAfter = edit.due !== null && edit.due > minute && edit.due <= now ? edit.due : minute
  const after = when.kind === 'cron' ? cronAfter : now
  const missingDate = needsDate && 'zone' in when && when.from === null
  const runs = useMemo(() => missingDate ? null : editRuns(edit, after, RUNS_SHOWN), [edit, after, missingDate])
  if (runs === null) return html`<p className="wk-when-next" role="status">시작 날짜를 직접 고르세요. 저장된 시각으로는 날짜를 정할 수 없습니다.</p>`
  const { storedDue, preview } = runs
  if (storedDue === null && preview?.length === 0 && when.kind !== 'cron') return null
  const elsewhere = 'zone' in when && !sameClock(when.zone, hereZone())
  const time = (at: number) => html`<time key=${at} className="tnum" dateTime=${new Date(at).toISOString()}>${runWords(at, now)}</time>`
  return html`
    <div>
      ${storedDue !== null && html`
        <p className="wk-when-next" data-source="server">
          <span>서버에 저장된 다음 실행${elsewhere && ' (이 컴퓨터 시각)'}</span>
          ${time(storedDue)}
        </p>
      `}
      ${preview === null
        ? html`<p className="wk-when-next" role="status">이 브라우저에서 반복 규칙이나 시간대를 읽을 수 없어 미리보기를 표시할 수 없습니다.</p>`
        : preview.length > 0
          ? html`<p className="wk-when-next" data-source="browser">
              <span>브라우저 미리보기${elsewhere && ' (이 컴퓨터 시각)'}</span>
              ${preview.map(time)}
            </p>`
          : when.kind === 'cron' && html`<p className="wk-when-next">이 시간대에서 미리 볼 다음 실행이 없습니다.</p>`}
    </div>
  `
}

export function ScheduleWhenEditor({ edit, onceOnly = false, disabled = false, problem = null, onChange }: {
  readonly edit: WhenEdit
  /** A wake that waits for a receipt or a GitHub run comes once. */
  readonly onceOnly?: boolean
  readonly disabled?: boolean
  readonly problem?: string | null
  readonly onChange: (edit: WhenEdit) => void
}) {
  useNowSecondsTicker()
  const now = nowSecondsSignal.value * 1000
  const id = useId()
  const problemId = problem === null ? undefined : id
  const { draft } = edit
  const when = chosenWhen(draft)
  const needsDate = 'zone' in when && needsStartDate(edit, now)
  const set = (next: WhenDraft) => onChange({ ...edit, draft: next })
  // The week days take a change with them to the cron way, which then says the same again.
  const setWeekly = (weekly: WeeklyWhen) => set({ ...draft, weekly, cron: null })
  const setCron = (cron: CronWhen) => set({ ...draft, cron })
  const pressed = useRef(draft)
  return html`
    <div className="wk-when" role="group" aria-label="실행 시각과 반복"
      onPointerDownCapture=${() => { pressed.current = draft }}
      onPointerCancel=${() => {
        // The browser took the press to scroll the page, so it has set nothing.
        if (pressed.current !== draft) set(pressed.current)
      }}>
      ${!onceOnly && html`
        <${SegmentedControl} ariaLabel="반복" value=${draft.kind} options=${KINDS.map((kind) => ({ ...kind, disabled }))}
          onChange=${(kind: When['kind']) => set(turnWhen(draft, kind))} />
      `}
      ${draft.kind === 'once' && html`
        <${OncePicker} when=${draft.once} now=${now} disabled=${disabled} problemId=${problemId}
          onChange=${(once: OnceWhen) => set({ ...draft, once })} />
      `}
      ${draft.kind === 'weekly' && html`
        <${WeeklyPicker} when=${draft.weekly} disabled=${disabled} problemId=${problemId} onChange=${setWeekly} />
      `}
      ${draft.kind === 'every' && html`
        <${EveryPicker} when=${draft.every} now=${now} disabled=${disabled} problemId=${problemId}
          onChange=${(every: EveryWhen) => set({ ...draft, every })} />
      `}
      ${draft.kind === 'cron' && (when.kind === 'weekly' || when.kind === 'cron') && html`
        <input ...${marking(problemId)} type="text" className="wk-input mono" aria-label="cron 규칙" disabled=${disabled}
          placeholder="0 9 * * 1-5" value=${when.kind === 'weekly' ? cronOf(when) : when.expression}
          onChange=${(event: SyntheticEvent) => setCron({ kind: 'cron', expression: textOf(event), zone: when.zone, from: when.from })} />
      `}
      ${problem !== null && html`<small id=${id} className="wk-schedule-field-error" role="alert">${problem}</small>`}
      <div className="wk-when-foot">
        <${NextRuns} edit=${edit} now=${now} needsDate=${needsDate} />
        ${(when.kind === 'weekly' || when.kind === 'cron') && html`
          <${PlacePicker} when=${when} now=${now} disabled=${disabled} needsDate=${needsDate} onChange=${(place: Partial<CalendarPlace>) => {
            if (when.kind === 'weekly') setWeekly({ ...when, ...place })
            else setCron({ ...when, ...place })
          }} />
        `}
      </div>
    </div>
  `
}
