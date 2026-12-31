/**
 * What the connector feed shows beside its list: the subjects that go on from
 * post to post, or the thread or subject the reader opened (RFC
 * connector-activity-is-read-as-posts-and-threads §3.6).
 */

import { useEffect, useRef, useState, type ReactNode } from 'react'
import { ArrowLeft, ChevronRight, ExternalLink } from 'lucide-react'
import { html } from '../../lib/html'
import { dayOf, dayWords, postTime, type ContinuingSubject, type FeedTurn, type PostGroup } from './connector-feed-model'
import { goOnFrom, keeperNames, Line, Strip, type Span } from './connector-feed-parts'
import { FeedPost } from './connector-feed-post'
import { ServiceMark } from './connector-timeline-event'

/** Subjects listed of one kind before the rest are asked for. */
const SUBJECTS_IN_KIND = 8

/**
 * The subjects two or more loaded posts worked on, a list for each kind. One
 * with an opaque id has no name to list it by: those are counted, and open
 * from their posts.
 */
export function Continuing({ subjects, older, ...props }: {
  readonly subjects: readonly ContinuingSubject[]
  readonly older: ReactNode
  readonly span: Span
  readonly now: Date
  readonly nameOf: (keeper: string) => string
  readonly onOpen: (subject: string) => void
}) {
  const kinds = new Map<string, ContinuingSubject[]>()
  const unnamed = new Map<string, number>()
  for (const item of subjects) {
    const { providerId, label, opaque } = item.subject
    if (opaque) {
      unnamed.set(label, (unnamed.get(label) ?? 0) + 1)
      continue
    }
    const kind = JSON.stringify([providerId, label])
    kinds.set(kind, [...kinds.get(kind) ?? [], item])
  }
  return html`
    <header className="cf-head"><div><h2>이어지는 일</h2><p>불러온 글 둘 이상에서 다룬 것, 최근 순</p></div></header>
    ${subjects.length === 0 && html`<p className="cf-empty">불러온 글에는 두 번 이상 다룬 일이 없습니다.</p>`}
    ${Array.from(kinds, ([kind, items]) => html`<${SubjectKind} key=${kind} items=${items} ...${props} />`)}
    ${unnamed.size > 0 && html`<p className="cf-unnamed">
      제목을 알 수 없는 ${Array.from(unnamed, ([label, count]) => `${label} ${count}개`).join(', ')}는 글에서 열 수 있습니다.
    </p>`}
    ${older}
  `
}

function SubjectKind({ items, span, now, nameOf, onOpen }: {
  readonly items: readonly ContinuingSubject[]
  readonly span: Span
  readonly now: Date
  readonly nameOf: (keeper: string) => string
  readonly onOpen: (subject: string) => void
}) {
  const [all, setAll] = useState(false)
  const shown = all ? items : items.slice(0, SUBJECTS_IN_KIND)
  const [first] = items
  if (!first) return null
  return html`
    <section className="cf-kind">
      <h3><${ServiceMark} id=${first.subject.providerId} label=${first.subject.label} />${first.subject.label}<small>${items.length}</small></h3>
      <ul>
        ${shown.map(({ key, subject, latest, turns }, index) => html`<li key=${key}>
          <button type="button" ref=${index === SUBJECTS_IN_KIND ? goOnFrom : undefined} onClick=${() => onOpen(key)}>
            <span className="cf-subject-ref" title=${subject.reference}>${subject.reference}</span>
            <${Strip} turns=${turns} ...${span} />
            <small>${postTime(latest.closedAt, now)} · 글 ${turns.length}개 · ${keeperNames(turns, nameOf)}</small>
          </button>
        </li>`)}
      </ul>
      ${shown.length < items.length && html`
        <button type="button" className="cf-more" onClick=${() => setAll(true)}>${items.length - shown.length}개 더 보기</button>`}
    </section>
  `
}

/**
 * A thread or a subject, oldest post first. It opens where the reader stopped:
 * at its first post when all of them are new, and at its last when none is.
 */
export function OpenedPosts({ group, title, path, url, lead, below, line, older, from, onBack, ...post }: {
  readonly group: PostGroup
  readonly title: ReactNode
  /** The screen of what the posts are about, or its page in the service. */
  readonly path?: string
  readonly url?: string | null
  readonly lead?: (turn: FeedTurn) => ReactNode
  readonly below?: (turn: FeedTurn) => ReactNode
  readonly line: number | null
  readonly older: ReactNode
  /** The pane it was opened from. A phone has a way back to the list already. */
  readonly from: 'list' | 'side'
  readonly onBack: () => void
  readonly now: Date
  readonly personal: boolean
  readonly nameOf: (keeper: string) => string
  readonly onKeeper: (keeper: string) => void
}) {
  const turns = [...group.turns].reverse()
  const firstNew = line === null ? -1 : turns.findIndex(turn => turn.closedAt > line)
  const stopped = useRef<HTMLDivElement>(null)
  const last = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (firstNew === 0) return undefined
    // The next frame: by then the posts have measured themselves and the pane has gone to its top.
    const frame = requestAnimationFrame(() => {
      if (stopped.current) stopped.current.scrollIntoView?.({ block: 'start' })
      else last.current?.scrollIntoView?.({ block: 'end' })
    })
    return () => cancelAnimationFrame(frame)
  }, [])
  return html`
    <header className="cf-head" data-from=${from}>
      <button type="button" className="cf-back" aria-label="이어지는 일 목록" onClick=${onBack}><${ArrowLeft} size=${18} aria-hidden="true" /></button>
      <div>
        <h2>${path ? html`<a href=${'#' + path}>${title}<${ChevronRight} size=${16} aria-hidden="true" /></a>`
          : url ? html`<a href=${url} target="_blank" rel="noopener noreferrer">${title}<${ExternalLink} size=${14} aria-label="새 창" /></a>`
          : title}</h2>
        <p>글 ${turns.length}개 · ${keeperNames(turns, post.nameOf)}</p>
      </div>
    </header>
    ${older}
    ${turns.map((turn, index) => {
      const before = turns[index - 1]
      return html`<div key=${turn.id} ref=${index === turns.length - 1 ? last : undefined}>
        ${(!before || dayOf(before.closedAt) !== dayOf(turn.closedAt)) && html`<h3 className="cf-day">${dayWords(turn.closedAt)}</h3>`}
        ${index > 0 && index === firstNew && html`<${Line} at=${line} now=${post.now} ref=${stopped} />`}
        <${FeedPost} ...${post} turn=${turn} isNew=${line !== null && turn.closedAt > line} lead=${lead?.(turn)}>${below?.(turn)}<//>
      </div>`
    })}
  `
}
