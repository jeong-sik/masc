/** The card of a Keeper's question: the whole of it, with the editor and the way to send that the Inbox uses. */

import { batch } from '@preact/signals-react'
import { useLayoutEffect } from 'react'
import { MarkdownContent } from '../../../components/common/markdown-renderer'
import { askReturnNote } from '../../../lib/ask-return-note'
import { html } from '../../../lib/html'
import { nowMs1sSignal } from '../../../lib/now-signal'
import {
  askProgressOf, hasUnreadQuestion, putDownAnswer, sendPutDown, toastRefusal, UNREAD_QUESTION,
} from '../../../shell/ask-progress'
import { hitlSourceStatus, pendingAsks, type PendingAskItem } from '../../../shell/shell-state'
import { answersOf, type AskAnswerDraft } from '../../work/ask-answer'
import { AskQuestionEditor } from '../../work/ask-question-editor'
import { formatRelativeTimeKo } from '../patchbay-model'
import { Face } from './look-parts'
import type { Faces } from './open-stage'
import './look-card-ask.css'

export interface AskCardProps {
  readonly ask: PendingAskItem
  readonly faces: Faces
  readonly onClose: () => void
}

/** The card on the screen now. An answer can come back after the person left the screen, and after they came back to it. */
let up: { readonly askId: string; readonly close: () => void } | null = null

const send = (ask: PendingAskItem) => sendPutDown(ask, (outcome, keep) => {
  const card = up?.askId === ask.askId ? up : null
  batch(() => {
    if (outcome.kind === 'recorded') card?.close()
    keep()
  })
  if (outcome.kind !== 'recorded' && card === null) toastRefusal(ask, outcome)
})

export function AskCard({ ask, faces, onClose }: AskCardProps) {
  useLayoutEffect(() => {
    const mine = { askId: ask.askId, close: onClose }
    up = mine
    return () => { if (up === mine) up = null }
  }, [ask.askId, onClose])
  const { draft, sending, refusal } = askProgressOf(ask.askId)
  // Only a list that was read tells that the question is gone.
  const gone = !sending && hitlSourceStatus.value.asks.kind === 'ok' && !pendingAsks.value.some(({ askId }) => askId === ask.askId)
  const closed = refusal?.kind === 'closed' ? refusal.message : gone ? '이미 답했거나 철회된 질문입니다.' : null
  const message = closed ?? refusal?.message ?? null
  const answered = answersOf(ask.questions, draft)
  const unread = hasUnreadQuestion(ask)
  const asked = formatRelativeTimeKo(ask.askedAt, Math.floor(nowMs1sSignal.value / 1000))
  const note = askReturnNote(ask.returnsTo)
  return html`
    <header className="lk-head">
      <${Face} name=${ask.keeper} faces=${faces} />
      <div>
        <h2>${ask.keeper}</h2>
        ${asked !== null && html`<p className="lk-soft">${asked}</p>`}
      </div>
    </header>
    ${ask.context !== null && html`<${MarkdownContent} class="lk-soft lk-context" text=${ask.context} />`}
    <div className="lk-ask" data-single=${ask.questions.length === 1 || undefined}>
      ${ask.viewerCanAnswer
        ? html`
            <${AskQuestionEditor}
              questions=${ask.questions}
              draft=${draft}
              locked=${sending || closed !== null}
              onAnswer=${(questionId: string, answer: AskAnswerDraft | null) => putDownAnswer(ask.askId, questionId, answer)}
            />
          `
        : ask.questions.map((question) => html`
            <section key=${question.questionId} className="wk-section">
              <${MarkdownContent} class="wk-prose" text=${question.prompt} />
              ${question.choices.length > 0 && html`<ul>${question.choices.map((choice) => html`<li key=${choice.choiceId}>${choice.label}</li>`)}</ul>`}
            </section>
          `)}
    </div>
    ${!ask.viewerCanAnswer && html`<p className="lk-soft">답할 권한이 없습니다.</p>`}
    ${unread && html`<p className="lk-refused" role="alert">${UNREAD_QUESTION}</p>`}
    ${message !== null && html`<p className="lk-refused" role="alert">${message}</p>`}
    ${ask.viewerCanAnswer && closed === null && html`
      <footer className="lk-foot">
        <button
          type="button"
          className="lk-press"
          disabled=${sending || unread || answered.kind === 'missing'}
          onClick=${() => void send(ask)}
        >${sending ? '보내는 중' : '보내기'}</button>
        ${note !== null && html`<p className="lk-soft">${note}</p>`}
      </footer>
    `}
  `
}
