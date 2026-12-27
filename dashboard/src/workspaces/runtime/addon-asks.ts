/** The card that answers a question an installed Add-on asks the operator. */
import type { ReactNode } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { answersOf, type AskAnswerDraft, type AskDraft, type AskAnswers } from '../work/ask-answer'
import { AskQuestionEditor } from '../work/ask-question-editor'
import type { AskPlace, LaneAddonAskRow } from './types'

/** [sending] while the answers are on their way: the card takes no other until they are recorded or refused. */
export function AddonAskCard({ ask, draft, isAdmin, canAnswer, sending, ownScreen, onAnswer, onSubmit, preview, anchor }: {
  preview?: ReactNode
  anchor?: string
  ask: LaneAddonAskRow
  draft: AskDraft
  isAdmin: boolean
  canAnswer: boolean
  sending: boolean
  /** The Add-on's own screen for this question, when it has one: what is asked about can be seen there. */
  ownScreen: AskPlace | undefined
  onAnswer: (questionId: string, change: Partial<AskAnswerDraft>) => void
  onSubmit: (answers: AskAnswers) => void
}) {
  const answered = answersOf(ask.questions, draft)
  return html`
    <div data-testid="lane-addon-ask" data-answering id=${anchor} tabIndex=${anchor ? -1 : undefined} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${ask.title}</div>
      <details className="lw-ask-id">
        <summary>질문 정보</summary>
        <code>${ask.declaration_id} · ${ask.ask_id}</code>
      </details>
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
      ${ownScreen && html`<a className="btn-primary" style=${{ alignSelf: 'flex-start' }} href=${`#${ownScreen.path}`}>${ownScreen.label}</a>`}
      ${ask.keeper && html`
        <div data-testid="lane-addon-ask-keeper" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
          ${ask.keeper.called
            ? `답하면 Keeper ${ask.keeper.name} 에게도 전합니다.`
            : `Keeper ${ask.keeper.name} 대신 묻지만, 이 Keeper 가 Add-on 의 도구를 부른 것을 서버가 보지 못했습니다. 답은 Add-on 에만 갑니다.`}
        </div>
      `}
      ${preview}
      <${AskQuestionEditor}
        questions=${ask.questions}
        draft=${draft}
        locked=${!canAnswer || sending}
        choiceOrWords=${true}
        onAnswer=${onAnswer}
      />
      ${canAnswer && html`
        <div style=${{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 'var(--sp-2)' }}>
          <button
            type="button"
            className="btn-primary"
            disabled=${sending || answered.kind === 'missing'}
            onClick=${() => { if (answered.kind === 'complete') onSubmit(answered.answers) }}
          >
            질문 응답 제출
          </button>
          ${answered.kind === 'missing' && html`
            <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>답하지 않은 질문이 ${answered.questionIds.length}개 있습니다.</span>
          `}
        </div>
      `}
      ${!isAdmin && html`
        <div className="dtable-absent" data-testid="addon-ask-admin-locked" role="status">
          Add-on 질문 응답 제출은 관리자 전용입니다.
        </div>
      `}
    </div>
  `
}
