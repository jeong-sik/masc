/**
 * A Keeper's question on the line under the top bar (`fast-approval-strip.ts`): its choices when they fit there, and
 * the form that opens under the line (`ask-strip-panel.ts`) for the whole of it.
 *
 * What is put down stays while the strip does, on every screen. A change of account or workspace drops it.
 */

import { html } from '../lib/html'
import { useId, useLayoutEffect, useRef, useState, type ReactElement } from 'react'
import { flushSync } from 'react-dom'
import { KeeperBadge } from '../components/keeper-badge'
import { isEpochCurrent } from '../core/auth'
import { resourceCache } from '../core/resource-cache'
import { askReturnNote } from '../lib/ask-return-note'
import { createPreloadableLazy } from '../lib/lazy-component'
import { ROUTE, entityPath } from '../routes/paths'
import { navigate } from '../routes/router'
import {
  answersOf,
  EMPTY_ASK_DRAFT,
  sendAskAnswer,
  withAnswer,
  type AskAnswerDraft,
  type AskAnswerRefusal,
  type AskDraft,
} from '../workspaces/work/ask-answer'
import type { AskQuestionItem } from '../workspaces/work/types'
import type { AskStripPanelProps } from './ask-strip-panel'
import {
  isMobileViewport,
  pendingAsks,
  pushShellToast,
  refreshPendingHitl,
  rereadHitlAfterDecision,
  viewportWidth,
  type PendingAskItem,
} from './shell-state'

/** The editor brings the Markdown renderer, so it loads when a question is first opened. */
const askPanel = createPreloadableLazy<AskStripPanelProps>(async () => (await import('./ask-strip-panel')).AskStripPanel)

/** How much of a question stays readable beside its choices: about twenty letters. */
const QUESTION_MIN_PX = 240

interface AskStripState {
  readonly epoch: number
  /** The question whose form is open, as it was read then. The list can drop it meanwhile. */
  readonly open: PendingAskItem | null
  readonly drafts: Readonly<Record<string, AskDraft>>
  readonly sending: string | null
  readonly refusal: (AskAnswerRefusal & { readonly askId: string }) | null
}

const nothingPutDown = (epoch: number): AskStripState => ({ epoch, open: null, drafts: {}, sending: null, refusal: null })

export type AskStrip = ReturnType<typeof useAskStrip>

export function useAskStrip(epoch: number, shownInInbox: string | null) {
  const [state, setState] = useState(() => nothingPutDown(epoch))
  if (state.epoch !== epoch) setState(nothingPutDown(epoch))
  // The Inbox has a form of its own for the question it shows.
  else if (state.open && state.open.askId === shownInInbox) setState({ ...state, open: null })

  const openerRef = useRef<HTMLButtonElement>(null)
  const panelRef = useRef<HTMLElement>(null)
  const panelId = useId()

  const update = (change: (now: AskStripState) => AskStripState) => {
    if (isEpochCurrent(epoch)) setState(change)
  }
  const draftOf = (ask: PendingAskItem) => state.drafts[ask.askId] ?? EMPTY_ASK_DRAFT
  const isSending = (ask: PendingAskItem) => state.sending === ask.askId

  // The focus moves to what the change draws, so the change is drawn first.
  const open = async (ask: PendingAskItem) => {
    try {
      await askPanel.preload()
    } catch {
      // The server can have moved on to a newer build. The Inbox opens the same question, or offers to load the page again.
      if (isEpochCurrent(epoch)) navigate(entityPath(ROUTE.workInbox, ask.askId))
      return
    }
    flushSync(() => update((now) => ({ ...now, open: now.open ?? ask })))
  }

  return {
    openAsk: state.open,
    openerRef,
    panelRef,
    panelId,
    draftOf,
    isSending,
    refusalOf: (ask: PendingAskItem) => (state.refusal?.askId === ask.askId ? state.refusal : null),
    show: (ask: PendingAskItem) => void open(ask).then(() => panelRef.current?.focus()),
    close() {
      flushSync(() => update((now) => ({ ...now, open: null })))
      openerRef.current?.focus()
    },
    put(ask: PendingAskItem, questionId: string, answer: AskAnswerDraft | null) {
      update((now) => ({
        ...now,
        drafts: { ...now.drafts, [ask.askId]: withAnswer(now.drafts[ask.askId] ?? EMPTY_ASK_DRAFT, questionId, answer) },
      }))
    },
    async send(ask: PendingAskItem) {
      const answered = answersOf(ask.questions, draftOf(ask))
      if (answered.kind === 'missing' || !isEpochCurrent(epoch)) return
      update((now) => ({ ...now, sending: ask.askId, refusal: null }))
      const outcome = await sendAskAnswer(ask, answered.answers)
      if (!isEpochCurrent(epoch)) return
      const recorded = outcome.kind === 'recorded'
      const over = recorded || outcome.kind === 'closed'
      const fromPanel = panelRef.current?.contains(document.activeElement)
      flushSync(() => {
        if (over) pendingAsks.value = pendingAsks.peek().filter((row) => row.askId !== ask.askId)
        update((now) => ({
          ...now,
          open: recorded && now.open?.askId === ask.askId ? null : now.open,
          drafts: over ? { ...now.drafts, [ask.askId]: EMPTY_ASK_DRAFT } : now.drafts,
          sending: now.sending === ask.askId ? null : now.sending,
          refusal: recorded ? null : { ...outcome, askId: ask.askId },
        }))
      })
      if (recorded) {
        pushShellToast(`${ask.keeper} 질문에 답변을 기록했습니다.`, 'success')
        if (fromPanel) openerRef.current?.focus()
      } else {
        // The line's choices go as the form opens, and the focus with them. A focus that is elsewhere stays there.
        void open(ask).then(() => { if (document.activeElement === document.body) panelRef.current?.focus() })
      }
      rereadHitlAfterDecision(['asks'])
      resourceCache.invalidateTopic('ask')
      void refreshPendingHitl(undefined, { sources: ['asks'] })
    },
  }
}

/** The question whose choices can be the line's buttons: the only one, with one choice allowed. */
function choicesForLine(ask: PendingAskItem): AskQuestionItem | null {
  const question = ask.questions[0]
  return question && ask.questionCount === 1 && ask.viewerCanAnswer && question.mode === 'single' && question.choices.length > 0
    ? question
    : null
}

/** `jumpButton` draws the button that opens the form. */
export function AskStripRow({ ask, tag, strip, jumpButton }: {
  readonly ask: PendingAskItem
  readonly tag: ReactElement
  readonly strip: AskStrip
  readonly jumpButton: (label: string, tone: 'btn-primary' | 'btn-ghost') => ReactElement
}) {
  const textRef = useRef<HTMLSpanElement>(null)
  const noteId = useId()
  // Whether the choices fit is measured once for each question and window width.
  const line = `${ask.askId} ${viewportWidth.value}`
  const [crowdedLine, setCrowdedLine] = useState<string | null>(null)
  const question = isMobileViewport.value || strip.openAsk || crowdedLine === line ? null : choicesForLine(ask)
  useLayoutEffect(() => {
    const text = textRef.current
    if (question && text && text.clientWidth < Math.min(text.scrollWidth, QUESTION_MIN_PX)) setCrowdedLine(line)
  }, [line, question === null])

  const answer = question && strip.draftOf(ask).get(question.questionId)
  const chosen = answer?.kind === 'chose' ? question?.choices.find((choice) => choice.choiceId === answer.choiceIds[0]) : undefined
  const sending = strip.isSending(ask)
  // What the choice commits to and who hears the answer, to be read before it is sent.
  const notes = chosen ? [chosen.description, askReturnNote(ask.returnsTo)].filter((note) => note !== null) : []
  return html`
    <div className="ap-fast-row">
      <div className="ap-fast-summary">
        ${tag}
        <${KeeperBadge} id=${ask.keeper} portrait=${true} />
        <span ref=${textRef} className="ap-fast-question" title=${ask.prompt}>${ask.prompt}</span>
      </div>
      ${question && html`
        <div className="ap-fast-choices" role="group" aria-label=${question.header}>
          ${question.choices.map((choice) => html`
            <button
              key=${choice.choiceId}
              type="button"
              className="btn-ghost ap-fast-btn"
              title=${choice.description ?? undefined}
              aria-pressed=${choice === chosen}
              disabled=${sending}
              onClick=${() => strip.put(ask, question.questionId, choice === chosen ? null : { kind: 'chose', choiceIds: [choice.choiceId] })}
            >${choice.label}</button>
          `)}
          <button
            type="button"
            className="btn-primary ap-fast-btn"
            style=${{ visibility: chosen ? undefined : 'hidden' }}
            aria-describedby=${notes.length > 0 ? noteId : undefined}
            disabled=${sending}
            onClick=${() => void strip.send(ask)}
          >보내기</button>
          ${notes.length > 0 && html`<div id=${noteId} className="ap-popover">${notes.map((note) => html`<p key=${note}>${note}</p>`)}</div>`}
        </div>
      `}
      <div className="ap-fast-actions">
        ${ask.viewerCanAnswer && !question ? jumpButton('답하기', 'btn-primary') : jumpButton('펼치기', 'btn-ghost')}
      </div>
    </div>
  `
}

/** The open form. It stays when an approval takes the line, and when the question leaves the list, until it is closed. */
export function AskStripForm({ ask, strip }: { readonly ask: PendingAskItem; readonly strip: AskStrip }) {
  const waits = pendingAsks.value.some((row) => row.askId === ask.askId)
  const sending = strip.isSending(ask)
  const refusal = strip.refusalOf(ask)
  const closedElsewhere = !waits && !sending && refusal?.kind !== 'closed'
  return html`
    <${askPanel.Component}
      id=${strip.panelId}
      panelRef=${strip.panelRef}
      ask=${ask}
      draft=${strip.draftOf(ask)}
      locked=${!waits || sending}
      message=${closedElsewhere ? '이미 답했거나 철회된 질문입니다.' : refusal?.message ?? null}
      onAnswer=${(questionId: string, answer: AskAnswerDraft | null) => strip.put(ask, questionId, answer)}
      onSend=${() => void strip.send(ask)}
    />
  `
}
