/**
 * The small pieces the connector feed's list and its side pane share (RFC
 * connector-activity-is-read-as-posts-and-threads §3.6).
 */

import { useRef, useState, type ComponentType, type Ref } from 'react'
import { CalendarClock, CornerDownRight, ExternalLink, ListTodo, MessagesSquare } from 'lucide-react'
import { html } from '../../lib/html'
import { causeOf, postTime, subjectKey, type Cause, type FeedSubject, type FeedTurn } from './connector-feed-model'
import { ServiceMark } from './connector-timeline-event'

/** Subjects named under a post before the rest are asked for. */
const SUBJECTS_IN_POST = 3

/**
 * The ref of the first row a "more" button reveals. The button goes away with
 * the focus, and the reader goes on from the row that took its place.
 */
export function goOnFrom(row: HTMLElement | null) {
  row?.focus({ preventScroll: true })
}

/** Where the reader stopped. */
export function Line({ at, now, ref }: {
  readonly at: number | null
  readonly now: Date
  readonly ref?: Ref<HTMLDivElement>
}) {
  return html`<div className="cf-line" ref=${ref}>여기까지 봤습니다${at !== null && ` · ${postTime(at, now)}`}</div>`
}

const causeIcons: Readonly<Record<Cause['kind'], ComponentType<{ size: number; 'aria-hidden': 'true' }>>> = {
  schedule: CalendarClock, task: ListTodo, post: MessagesSquare, other: CornerDownRight,
}

export function CauseWords({ cause }: { readonly cause: Cause }) {
  return html`<${causeIcons[cause.kind]} size=${14} aria-hidden="true" /><span>${cause.words}</span>`
}

/** Why the turn ran. It opens the thread when the cause names one. */
export function CauseLine({ turn, onOpen }: { readonly turn: FeedTurn; readonly onOpen: (thread: string) => void }) {
  const cause = causeOf(turn)
  const { thread } = cause
  if (thread === null) return html`<span className="cf-cause"><${CauseWords} cause=${cause} /></span>`
  return html`<button type="button" className="cf-cause" title=${cause.words} data-opens-detail="true"
    onClick=${() => onOpen(thread)}><${CauseWords} cause=${cause} /></button>`
}

/** What a person can call it. An opaque id tells them nothing, so it goes by its kind. */
export function subjectName({ label, reference, opaque }: FeedSubject): string {
  return opaque ? label : `${label} ${reference}`
}

/**
 * What the post's calls worked on. One that other loaded posts worked on too
 * opens them all. Several of a kind with opaque ids look the same, so those
 * are counted until the reader asks.
 */
export function Subjects({ subjects, counts, onOpen, expanded, onExpand }: {
  readonly subjects: readonly FeedSubject[]
  readonly counts: ReadonlyMap<string, number>
  readonly onOpen: (subject: string) => void
  readonly expanded?: boolean
  readonly onExpand?: () => void
}) {
  const [localAll, setLocalAll] = useState(false)
  const justExpandedRef = useRef(false)
  const all = expanded ?? localAll
  if (subjects.length === 0) return null
  const alone = subjects.filter(({ opaque }) => opaque).length === 1
  const named = subjects.filter(({ opaque }) => alone || !opaque).slice(0, SUBJECTS_IN_POST)
  const rest = subjects.filter(subject => !named.includes(subject))
  const revealRow = (row: HTMLElement | null) => {
    if (!row || !justExpandedRef.current) return
    justExpandedRef.current = false
    goOnFrom(row)
  }
  return html`
    <ul className="cf-subjects">
      ${(all ? [...named, ...rest] : named).map(subject => {
        const key = subjectKey(subject)
        const count = counts.get(key)
        const name = html`
          <${ServiceMark} id=${subject.providerId} label=${subject.label} />
          <b>${subject.label}</b>
          ${!subject.opaque && subject.reference && html`<span className="cf-subject-ref" title=${subject.reference}>${subject.reference}</span>`}
        `
        const revealed = subject === rest[0]
        return html`<li key=${key} tabIndex=${revealed ? -1 : undefined} ref=${revealed ? revealRow : undefined}>
          ${count === undefined ? html`<span className="cf-subject">${name}</span>` : html`
            <button type="button" className="cf-subject" data-opens-detail="true" onClick=${() => onOpen(key)}>
              ${name}<small className="cf-subject-count">글 ${count}개</small>
            </button>`}
          ${subject.url && html`<a href=${subject.url} target="_blank" rel="noopener noreferrer"
            aria-label=${`${subjectName(subject)} 새 창으로 열기`}><${ExternalLink} size=${14} aria-hidden="true" /></a>`}
        </li>`
      })}
      ${!all && rest.length > 0 && html`<li>
        <button type="button" className="cf-more" onClick=${() => {
          justExpandedRef.current = true
          if (onExpand) onExpand()
          else setLocalAll(true)
        }}>
          ${[...new Set(rest.map(({ label }) => label))].join(' · ')} ${rest.length}개${named.length > 0 && ' 더'} 보기
        </button>
      </li>`}
    </ul>
  `
}

/** The time the loaded posts cover, in Unix seconds. */
export interface Span {
  readonly from: number
  readonly until: number
}

const STRIP = { width: 100, height: 16, mark: 2, top: 4 }

/** When the posts came, across the time the loaded posts cover. The words beside it say how many. */
export function Strip({ turns, from, until }: Span & { readonly turns: readonly FeedTurn[] }) {
  const scale = (STRIP.width - STRIP.mark) / (until - from || 1)
  return html`
    <svg className="cf-strip" viewBox=${`0 0 ${STRIP.width} ${STRIP.height}`} preserveAspectRatio="none" aria-hidden="true">
      <line x1="0" x2=${STRIP.width} y1=${STRIP.height} y2=${STRIP.height} />
      ${turns.map(turn => html`<rect key=${turn.id} x=${(turn.closedAt - from) * scale} y=${STRIP.top}
        width=${STRIP.mark} height=${STRIP.height - STRIP.top} />`)}
    </svg>
  `
}

export function keeperNames(turns: readonly FeedTurn[], nameOf: (keeper: string) => string): string {
  return [...new Set(turns.map(turn => nameOf(turn.keeperName)))].join(', ')
}
