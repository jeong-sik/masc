/**
 * A Keeper's question on the line under the top bar (`fast-approval-strip.ts`): its choices when they fit there, and
 * the form that opens under the line (`ask-strip-panel.ts`) for the whole of it.
 *
 * What is put down stays while the strip does, on every screen. A change of account or workspace drops it.
 */

import { html } from '../lib/html'
import { useId, useLayoutEffect, useRef, useState, type MouseEvent as ReactMouseEvent, type ReactElement } from 'react'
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
  asksOnStage,
  hitlSourceStatus,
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

/** What is put down for one question, and what came of sending it. */
interface AskProgress {
  readonly draft: AskDraft
  readonly sending: boolean
  readonly refusal: AskAnswerRefusal | null
}

const UNTOUCHED: AskProgress = { draft: EMPTY_ASK_DRAFT, sending: false, refusal: null }

interface AskStripState {
  readonly epoch: number
  /** The question whose form is open, as it was read then. The list can drop it meanwhile. */
  readonly open: PendingAskItem | null
  readonly progress: Readonly<Record<string, AskProgress>>
}

const nothingPutDown = (epoch: number): AskStripState => ({ epoch, open: null, progress: {} })

export type AskStrip = ReturnType<typeof useAskStrip>

export function useAskStrip(epoch: number, shownInInbox: string | null) {
  const [state, setState] = useState(() => nothingPutDown(epoch))
  if (state.epoch !== epoch) setState(nothingPutDown(epoch))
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
  const progressOf = (ask: PendingAskItem) => state.progress[ask.askId] ?? UNTOUCHED
  const updateProgress = (ask: PendingAskItem, change: (now: AskProgress) => AskProgress) =>
    update((now) => ({
      ...now,
      progress: { ...now.progress, [ask.askId]: change(now.progress[ask.askId] ?? UNTOUCHED) },
    }))

  // The Inbox has a form of its own for the question it shows, so an open one gives way to it. But the Inbox also moves
  // to a question by itself, when the one before is answered: a form that holds an answer or the focus stays.
  useLayoutEffect(() => {
    if (state.open === null || state.open.askId !== shownInInbox) return
    if (progressOf(state.open).draft.size > 0 || panelRef.current?.contains(document.activeElement)) return
    update((now) => ({ ...now, open: null }))
  }, [shownInInbox])

  /**
   * Opens the question's form, unless another one is open or the Inbox shows the question. Resolves, once it is drawn,
   * to whether it is the open one.
   */
  const open = async (ask: PendingAskItem): Promise<boolean> => {
    await askPanel.preload()
    if (drawn.current.shownInInbox !== ask.askId) flushSync(() => update((now) => ({ ...now, open: now.open ?? ask })))
    return drawn.current.open?.askId === ask.askId
  }

  /** In the question's form, or in a toast when that form cannot be the open one. */
  const tellRefusal = async (ask: PendingAskItem, refusal: AskAnswerRefusal) => {
    const opened = asksOnStage.peek() === null && await open(ask).catch(() => false)
    if (!isEpochCurrent(epoch)) return
    if (!opened) pushShellToast(`${ask.keeper} 질문: ${refusal.message}`, 'error')
    // A focus that went elsewhere on the page meanwhile stays there.
    else if (document.activeElement === document.body || document.activeElement === sectionRef.current) panelRef.current?.focus()
  }

  return {
    openAsk: state.open,
    sectionRef,
    openerRef,
    panelRef,
    panelId,
    progressOf,
    async show(ask: PendingAskItem) {
      try {
        if (await open(ask)) panelRef.current?.focus()
      } catch {
        // The server can have moved on to a newer build. The Inbox opens the same question, or offers to load the page again.
        if (isEpochCurrent(epoch)) navigate(entityPath(ROUTE.workInbox, ask.askId))
      }
    },
    close() {
      flushSync(() => update((now) => ({ ...now, open: null })))
      openerRef.current?.focus()
    },
    put(ask: PendingAskItem, questionId: string, answer: AskAnswerDraft | null) {
      updateProgress(ask, (now) => ({ ...now, draft: withAnswer(now.draft, questionId, answer) }))
    },
    async send(ask: PendingAskItem) {
      const answered = answersOf(ask.questions, progressOf(ask).draft)
      if (answered.kind === 'missing' || !isEpochCurrent(epoch)) return
      updateProgress(ask, (now) => ({ ...now, sending: true, refusal: null }))
      const outcome = await sendAskAnswer(ask, answered.answers)
      if (!isEpochCurrent(epoch)) return
      const recorded = outcome.kind === 'recorded'
      const over = recorded || outcome.kind === 'closed'
      const closes = recorded && drawn.current.open?.askId === ask.askId
      const fromPanel = closes && panelRef.current?.contains(document.activeElement)
      flushSync(() => {
        if (over) pendingAsks.value = pendingAsks.peek().filter((row) => row.askId !== ask.askId)
        if (closes) update((now) => ({ ...now, open: null }))
        updateProgress(ask, (now) => ({
          draft: over ? EMPTY_ASK_DRAFT : now.draft,
          sending: false,
          refusal: recorded ? null : outcome,
        }))
      })
      if (recorded) {
        pushShellToast(`${ask.keeper} 질문에 답변을 기록했습니다.`, 'success')
        if (fromPanel) openerRef.current?.focus()
      } else {
        void tellRefusal(ask, outcome)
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

  const { draft, sending } = strip.progressOf(ask)
  const answer = question && draft.get(question.questionId)
  const chosen = answer?.kind === 'chose' ? question?.choices.find((choice) => choice.choiceId === answer.choiceIds[0]) : undefined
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
        <div key=${ask.askId} ref=${choicesRef} className="ap-fast-choices" role="group" aria-label=${question.header}>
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
  const { draft, sending, refusal } = strip.progressOf(ask)
  // Only a list that was read tells that the question is gone. A session that cannot be read empties the list.
  const gone = !sending && hitlSourceStatus.value.asks.kind === 'ok' && !pendingAsks.value.some((row) => row.askId === ask.askId)
  const closed = refusal?.kind === 'closed' ? refusal.message : gone ? '이미 답했거나 철회된 질문입니다.' : null
  return html`
    <${askPanel.Component}
      id=${strip.panelId}
      panelRef=${strip.panelRef}
      ask=${ask}
      draft=${draft}
      locked=${sending || closed !== null}
      message=${closed ?? refusal?.message ?? null}
      onAnswer=${(questionId: string, answer: AskAnswerDraft | null) => strip.put(ask, questionId, answer)}
      onSend=${() => void strip.send(ask)}
    />
  `
}
