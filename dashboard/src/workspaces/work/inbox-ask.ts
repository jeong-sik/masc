/** A Keeper's question in the Inbox, and the form that answers it. */
import { useRef, useState, type RefObject } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { KeeperBadge } from '../../components/keeper-badge'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { activeWorkspaceId } from '../../core/auth'
import { askReturnNote } from '../../lib/ask-return-note'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { askProgressOf, hasUnreadQuestion, putDownAnswer, UNREAD_QUESTION } from '../../shell/ask-progress'
import { answersOf, type AskAnswerDraft } from './ask-answer'
import { AskQuestionEditor } from './ask-question-editor'
import type { KeeperAskItem } from './types'

export function InboxAsk({ ask, headingRef, epoch, isOver, canAnswer, onSend, onRefresh }: {
  readonly ask: KeeperAskItem
  readonly headingRef: RefObject<HTMLHeadingElement | null>
  readonly epoch: number
  /** It left the list of questions that wait. */
  readonly isOver: boolean
  readonly canAnswer: boolean
  readonly onSend: () => void
  readonly onRefresh: () => void
}) {
  const { draft, sending, refusal } = askProgressOf(ask.askId)
  const isClosed = isOver || refusal?.kind === 'closed'
  const isLocked = !canAnswer || sending || isClosed
  const isUnread = !isClosed && hasUnreadQuestion(ask)
  const answered = answersOf(ask.questions, draft)
  // The questions without an answer are marked once the operator tried to send.
  const [isSendTried, setSendTried] = useState(false)
  const missing = isSendTried && !isClosed && answered.kind === 'missing' ? answered.questionIds : []
  const message = missing.length > 0 ? `미응답 질문이 ${missing.length}개 있습니다.` : refusal?.message ?? null
  const note = askReturnNote(ask.returnsTo)
  const form = useRef<HTMLDivElement>(null)
  const send = () => {
    setSendTried(true)
    if (answered.kind === 'complete') return onSend()
    const questions = [...form.current?.querySelectorAll<HTMLElement>('[data-question-id]') ?? []]
    questions.find((question) => question.dataset.questionId === answered.questionIds[0])?.focus()
  }
  return html`
    <div className="wk-section-head">
      <div className="wk-min-w-0">
        <span className="wk-badge wk-badge--info">Keeper Ask</span>
        <h2 ref=${headingRef} tabIndex=${-1} className="wk-heading" title=${ask.askId}>${ask.questions[0]?.header || '질문 응답'}</h2>
      </div>
      <${KeeperBadge} id=${ask.keeper} variant="persona" portrait=${true} />
    </div>
    ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
    ${note && html`<p className="wk-notice wk-notice--info">${note}</p>`}
    <div ref=${form} className="wk-ask-form">
      <${AskQuestionEditor}
        questions=${ask.questions}
        draft=${draft}
        locked=${isLocked}
        isOver=${isClosed}
        missing=${missing}
        onAnswer=${(questionId: string, answer: Partial<AskAnswerDraft>) => putDownAnswer(ask.askId, questionId, answer)}
      />
    </div>
    ${isUnread && html`<div className="wk-notice wk-notice--err" role="alert">${UNREAD_QUESTION}</div>`}
    ${message && html`<div className="wk-notice wk-notice--err" role="alert">${message}</div>`}
    ${!isOver && html`<${TargetLockedAction}
      target=${{ workspaceId: activeWorkspaceId.value, keeper: ask.keeper, requestId: ask.askId, revision: ask.revision }}
      lockedEpoch=${epoch}
      onRefresh=${onRefresh}
    >
      <button type="button" className="btn-primary" disabled=${isLocked || isUnread} onKeyDown=${preventRepeatedEnter} onClick=${send}>
        답변 제출 (Submit Answer)
      </button>
    <//>`}
  `
}
