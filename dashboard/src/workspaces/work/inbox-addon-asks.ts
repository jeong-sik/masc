/**
 * The questions of installed Add-ons in the Inbox. The Inbox says that one waits and since when, and leads to
 * where it can be answered: the board of a design studio, with the drafts in view, or the Add-on's own card.
 */

import type { RefObject } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { entityPath, ROUTE } from '../../routes/paths'
import { boardOfAsk } from '../design-board/design-ask'
import { StudyInvite } from '../runtime/study-invite'
import { studyScope } from '../runtime/study-notes'
import { openQuestion, progressOf, studyButton } from '../runtime/study-session'
import type { AskPlace, LaneAddonAskRow } from '../runtime/types'
import { QueueWait } from './inbox-queue'
import type { InboxEntry } from './types'

type AddonAskEntry = Extract<InboxEntry, { readonly kind: 'addon_ask' }>

export function placeOfAddonAsk(ask: LaneAddonAskRow): AskPlace {
  return boardOfAsk(ask) ?? { path: entityPath(ROUTE.lanesAddons, ask.declaration_id), label: '답하러 가기' }
}

const headline = (ask: LaneAddonAskRow): string => ask.questions[0]?.header ?? ask.title

/** Study rounds open in place. Other installations can provide their own answering screen. */
export function AddonAskRow({ entry, place, selected, canAnswer, onGo }: {
  readonly entry: AddonAskEntry
  readonly place: AskPlace
  readonly canAnswer: boolean
  readonly selected: boolean
  readonly onGo: (path: string) => void
}) {
  const { item } = entry
  const prompt = item.questions[0]?.prompt
  const rowTitle = item.studyNotes ? `시험 범위 · ${studyScope(item)}`
    : prompt === undefined ? headline(item) : `${headline(item)} — ${prompt}`
  return html`
    <button type="button" role=${item.study ? undefined : 'link'} className="wk-row-btn" data-selected=${selected ? 'true' : 'false'}
      disabled=${item.study && (!canAnswer || progressOf(item).sending)}
      onClick=${() => item.study ? openQuestion(item) : onGo(place.path)}>
      <div className="wk-row-top">
        <span className="wk-row-title" title=${rowTitle}>${rowTitle}</span>
        <span className="wk-badge wk-badge--warn">${item.study ? '퀴즈' : 'Add-on Ask'}</span>
      </div>
      <div className="wk-row-meta">
        <span>${item.title} · ${item.declaration_id}</span>
        <span className="wk-row-way">${item.study ? studyButton(item) : `${place.label} →`}</span>
        <${QueueWait} entry=${entry} />
      </div>
    </button>
  `
}

/** Beside the list on a wide screen, for the row that the Inbox picked. */
export function AddonAskDetail({ ask, place, headingRef, isOver, canAnswer }: {
  readonly ask: LaneAddonAskRow
  readonly place: AskPlace
  readonly canAnswer: boolean
  readonly headingRef: RefObject<HTMLHeadingElement | null>
  /** It left the list of questions that wait. */
  readonly isOver: boolean
}) {
  if (ask.study) {
    return html`<${StudyInvite} ask=${ask} disabled=${isOver || !canAnswer} headingRef=${headingRef} />`
  }
  return html`
    <div className="wk-section-head">
      <div className="wk-min-w-0">
        <span className="wk-badge wk-badge--info">Add-on Ask</span>
        <h2 ref=${headingRef} tabIndex=${-1} className="wk-heading" title=${ask.ask_id}>${headline(ask)}</h2>
      </div>
      <span className="wk-muted-sm">${ask.title}</span>
    </div>
    ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
    ${ask.questions[0] && html`<${MarkdownContent} class="wk-prose" text=${ask.questions[0].prompt} />`}
    ${!isOver && html`<div className="wk-actions"><a className="btn-primary" href=${`#${place.path}`}>${place.label}</a></div>`}
  `
}
