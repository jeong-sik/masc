/**
 * A Keeper's question on the line under the top bar (`fast-approval-strip.ts`): its choices when they fit there, and
 * the form that opens under the line (`ask-strip-panel.ts`) for the whole of it.
 *
 * What is put down is kept in `ask-progress.ts`.
 */

import { askTarget } from '../api/keeper-ask-target'
import { html } from '../lib/html'
import { useId, useLayoutEffect, useRef, useState, type MouseEvent as ReactMouseEvent, type ReactElement } from 'react'
import { flushSync } from 'react-dom'
import { KeeperBadge } from '../components/keeper-badge'
import { isEpochCurrent } from '../core/auth'
import { askReturnNote } from '../lib/ask-return-note'
import { createPreloadableLazy } from '../lib/lazy-component'
import { inboxItemPath } from '../routes/paths'
import { navigate } from '../routes/router'
import type { AskAnswerDraft, AskAnswerRefusal } from '../workspaces/work/ask-answer'
import type { AskQuestionItem } from '../workspaces/work/types'
import { askProgressOf, putDownAnswer, sendPutDown, toastOutcome, whyAskClosed } from './ask-progress'
import type { AskStripPanelProps } from './ask-strip-panel'
import { asksOnStage, isMobileViewport, pendingAsks, viewportWidth, type PendingAskItem } from './shell-state'

/** The editor brings the Markdown renderer, so it loads when a question is first opened. */
const askPanel = createPreloadableLazy<AskStripPanelProps>(async () => (await import('./ask-strip-panel')).AskStripPanel)

/** How much of a question stays readable beside its choices: about twenty letters. */
const QUESTION_MIN_PX = 240

interface AskStripState {
  readonly epoch: number
  /** The question whose form is open, as it was read then. The list can drop it meanwhile. */
  readonly open: PendingAskItem | null
}

export type AskStrip = ReturnType<typeof useAskStrip>

export function useAskStrip(epoch: number, shownInInbox: string | null) {
  const [state, setState] = useState<AskStripState>({ epoch, open: null })
  if (state.epoch !== epoch) setState({ epoch, open: null })
  // What is on screen, for an answer or a file that arrives after the render that asked for it.
  const drawn = useRef({ open: state.open, shownInInbox })
  drawn.current = { open: state.open, shownInInbox }

  const sectionRef = useRef<HTMLElement>(null)
  const openerRef = useRef<HTMLButtonElement>(null)
  const panelRef = useRef<HTMLElement>(null)
  const panelId = useId()

  const update = (change: (now: AskStripState) => AskStripState) => {
    if (isEpochCurrent(epoch)) setState(change)
  }

  // The Inbox has a form of its own for the question it shows, with the same answer in it, so an open one gives way to
  // it. But the Inbox also moves to a question by itself, when the one before is answered: a form in use stays.
  useLayoutEffect(() => {
    if (state.open === null || askTarget(state.open) !== shownInInbox) return
    if (panelRef.current?.contains(document.activeElement)) return
    update((now) => ({ ...now, open: null }))
  }, [shownInInbox])

  /**
   * Opens the question's form, unless another one is open or the Inbox shows the question. Resolves, once it is drawn,
   * to whether it is the open one.
   */
  const open = async (ask: PendingAskItem): Promise<boolean> => {
    await askPanel.preload()
    if (drawn.current.shownInInbox !== askTarget(ask)) flushSync(() => update((now) => ({ ...now, open: now.open ?? ask })))
    return drawn.current.open !== null && askTarget(drawn.current.open) === askTarget(ask)
  }

  /** In the question's form, or in a toast when that form cannot be the open one. */
  const tellRefusal = async (ask: PendingAskItem, refusal: AskAnswerRefusal) => {
    const opened = asksOnStage.peek() === null && await open(ask).catch(() => false)
    if (!isEpochCurrent(epoch)) return
    if (!opened) toastOutcome(ask, refusal)
    // A focus that went elsewhere on the page meanwhile stays there.
    else if (document.activeElement === document.body || document.activeElement === sectionRef.current) panelRef.current?.focus()
  }

  const openKey = state.open && askTarget(state.open)
  return {
    openAsk: openKey === null ? null
      : pendingAsks.value.find(item => askTarget(item) === openKey) ?? state.open,
    sectionRef,
    openerRef,
    panelRef,
    panelId,
    async show(ask: PendingAskItem) {
      try {
        if (await open(ask)) panelRef.current?.focus()
      } catch {
        // The server can have moved on to a newer build. The Inbox opens the same question, or offers to load the page again.
        if (isEpochCurrent(epoch)) navigate(inboxItemPath('keeper_ask', ask.askId, ask.keeper))
      }
    },
    close() {
      flushSync(() => update((now) => ({ ...now, open: null })))
      openerRef.current?.focus()
    },
    put(ask: PendingAskItem, questionId: string, answer: Partial<AskAnswerDraft>) {
      if (isEpochCurrent(epoch)) putDownAnswer(ask, questionId, answer)
    },
    async send(ask: PendingAskItem) {
      if (!isEpochCurrent(epoch)) return
      const latest = pendingAsks.peek().find(row => askTarget(row) === askTarget(ask))
      if (!latest?.viewerCanAnswer) return
      await sendPutDown(ask, (outcome, keep) => {
        const closes = outcome.kind === 'recorded' && drawn.current.open !== null && askTarget(drawn.current.open) === askTarget(ask)
        const fromPanel = closes && panelRef.current?.contains(document.activeElement)
        flushSync(() => {
          keep()
          if (closes) update((now) => ({ ...now, open: null }))
        })
        if (fromPanel) openerRef.current?.focus()
        if (outcome.kind === 'recorded') toastOutcome(ask, outcome)
        else void tellRefusal(ask, outcome)
      })
    },
  }
}

/**
 * The question whose choices can be the line's buttons: the only one, with one choice allowed. An answer in words or a
 * skip is not to be seen on the line, so it is sent from the form.
 */
function choicesForLine(ask: PendingAskItem): AskQuestionItem | null {
  const question = ask.questions[0]
  if (!question || ask.questionCount !== 1 || !ask.viewerCanAnswer) return null
  if (question.mode !== 'single' || question.choices.length === 0) return null
  const answer = askProgressOf(ask).draft.get(question.questionId)
  return answer?.isSkipped || answer?.text.trim() ? null : question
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
  const line = `${askTarget(ask)} ${viewportWidth.value}`
  const [crowdedLine, setCrowdedLine] = useState<string | null>(null)
  const question = isMobileViewport.value || strip.openAsk || crowdedLine === line ? null : choicesForLine(ask)
  useLayoutEffect(() => {
    const text = textRef.current
    if (question && text && text.clientWidth < Math.min(text.scrollWidth, QUESTION_MIN_PX)) setCrowdedLine(line)
  }, [line, question === null])

  const { draft, sending } = askProgressOf(ask)
  const answer = question && draft.get(question.questionId)
  const chosen = question?.choices.find((choice) => answer?.choiceIds.includes(choice.choiceId))
  const choicesRef = useRef<HTMLDivElement>(null)
  // A disabled button drops the focus to the page. The strip takes it, so Tab goes on to what has the line next.
  useLayoutEffect(() => {
    if (sending && choicesRef.current?.contains(document.activeElement)) strip.sectionRef.current?.focus()
  }, [sending])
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
        <div key=${askTarget(ask)} ref=${choicesRef} className="ap-fast-choices" role="group" aria-label=${question.header}>
          ${question.choices.map((choice) => html`
            <button
              key=${choice.choiceId}
              type="button"
              className="btn-ghost ap-fast-btn"
              title=${choice.description ?? undefined}
              aria-pressed=${choice === chosen}
              disabled=${sending}
              onClick=${() => strip.put(ask, question.questionId, { choiceIds: choice === chosen ? [] : [choice.choiceId] })}
            >${choice.label}</button>
          `)}
          <button
            type="button"
            className="btn-primary ap-fast-btn"
            style=${{ visibility: chosen ? undefined : 'hidden' }}
            aria-describedby=${notes.length > 0 ? noteId : undefined}
            disabled=${sending}
            onClick=${(event: ReactMouseEvent) => {
              // The second press of a double press can land on the question that has the line by then.
              if (event.detail <= 1) void strip.send(ask)
            }}
          >보내기</button>
          ${notes.length > 0 && html`<div id=${noteId} className="ap-popover">${notes.map((note) => html`<p key=${note}>${note}</p>`)}</div>`}
        </div>
      `}
      <div className="ap-fast-actions">
        ${ask.viewerCanAnswer && !question
          ? jumpButton('답하기', 'btn-primary')
          : jumpButton(ask.context ? '설명 보기' : '펼치기', 'btn-ghost')}
      </div>
    </div>
  `
}

/** The open form. It stays when an approval takes the line, and when the question leaves the list, until it is closed. */
export function AskStripForm({ ask, strip }: { readonly ask: PendingAskItem; readonly strip: AskStrip }) {
  const { draft, sending, refusal } = askProgressOf(ask)
  const closed = whyAskClosed(ask)
  return html`
    <${askPanel.Component}
      id=${strip.panelId}
      panelRef=${strip.panelRef}
      ask=${ask}
      draft=${draft}
      locked=${sending || closed !== null}
      message=${closed ?? refusal?.message ?? null}
      onAnswer=${(questionId: string, answer: Partial<AskAnswerDraft>) => strip.put(ask, questionId, answer)}
      onSend=${() => void strip.send(ask)}
    />
  `
}
