/** The form that opens under the top bar's line for a Keeper's question, with the editor the Inbox uses. */

import { html } from '../lib/html'
import { useLayoutEffect, type KeyboardEvent as ReactKeyboardEvent, type RefObject } from 'react'
import { MarkdownContent } from '../components/common/markdown-renderer'
import { KeeperBadge } from '../components/keeper-badge'
import { askReturnNote } from '../lib/ask-return-note'
import { KEEPER_ANSWER_LOCKED } from '../lib/gate-approval-labels'
import { isUnmodifiedKeyDown } from '../lib/keyboard'
import { answersOf, type AskAnswerDraft, type AskDraft } from '../workspaces/work/ask-answer'
import { AskQuestionEditor } from '../workspaces/work/ask-question-editor'
import type { PendingAskItem } from './shell-state'

export interface AskStripPanelProps {
  readonly id: string
  readonly panelRef: RefObject<HTMLElement | null>
  readonly ask: PendingAskItem
  readonly draft: AskDraft
  /** An answer is on its way, or the question takes none any more. */
  readonly locked: boolean
  readonly message: string | null
  readonly onAnswer: (questionId: string, answer: AskAnswerDraft | null) => void
  readonly onSend: () => void
}

export function AskStripPanel({ id, panelRef, ask, draft, locked, message, onAnswer, onSend }: AskStripPanelProps) {
  const answered = answersOf(ask.questions, draft)
  // A question of a kind added to the server after this build is left out of `questions`. The server takes only an
  // answer to them all.
  const unread = ask.questions.length < ask.questionCount
  const note = askReturnNote(ask.returnsTo)
  // A locked control drops the focus to the page. The panel takes it, so Escape still closes the panel.
  useLayoutEffect(() => {
    const panel = panelRef.current
    if (locked && panel?.contains(document.activeElement)) panel.focus()
  }, [locked])
  return html`
    <section
      ref=${panelRef}
      id=${id}
      className="ap-popover ap-fast-panel"
      role="region"
      aria-label=${`${ask.keeper}의 질문`}
      tabIndex=${-1}
      onKeyDown=${(event: ReactKeyboardEvent) => {
        // The screen behind has keys of its own: arrows, j and k move through its list.
        if (isUnmodifiedKeyDown(event) && event.key !== 'Escape') event.stopPropagation()
      }}
    >
      <${KeeperBadge} id=${ask.keeper} variant="persona" size="sm" portrait=${true} />
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
      ${note && html`<p className="wk-notice wk-notice--info">${note}</p>`}
      <${AskQuestionEditor} questions=${ask.questions} draft=${draft} locked=${locked || !ask.viewerCanAnswer} onAnswer=${onAnswer} />
      <div className="ap-fast-foot">
        ${unread && html`<div className="wk-notice wk-notice--err" role="alert">이 화면이 읽지 못한 질문이 있습니다. 페이지를 다시 불러오세요.</div>`}
        ${message && html`<div className="wk-notice wk-notice--err" role="alert">${message}</div>`}
        ${ask.viewerCanAnswer
          ? html`
              <div className="ap-fast-send">
                ${answered.kind === 'missing' && ask.questions.length > 1 && html`<span className="ap-muted">${answered.count}개 남음</span>`}
                <button type="button" className="btn-primary" disabled=${locked || unread || answered.kind === 'missing'} onClick=${onSend}>보내기</button>
              </div>
            `
          : html`<div className="wk-notice wk-notice--info" role="status">${KEEPER_ANSWER_LOCKED}</div>`}
      </div>
    </section>
  `
}
