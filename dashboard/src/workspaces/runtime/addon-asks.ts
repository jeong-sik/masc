/** The card that answers a question an installed Add-on asks the operator. */
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { answersOf, type AskAnswerDraft } from '../work/ask-answer'
import { currentQuestion, progressOf, putAnswer, sendRound } from './study-session'
import { AskQuestionEditor } from '../work/ask-question-editor'
import type { LaneAddonAskRow } from './types'

/** The installation and the dialog share one draft and one in-flight submission. */
export function AddonAskCard({ ask, isAdmin, canAnswer, onRecorded }: {
  ask: LaneAddonAskRow
  isAdmin: boolean
  canAnswer: boolean
  onRecorded?: (notice: string | null) => void
}) {
  const { draft, sending, error } = progressOf(ask)
  const answered = answersOf(ask.questions, draft)
  const onAnswer = (id: string, change: Partial<AskAnswerDraft>) => putAnswer(ask, id, change)
  return html`
    <div data-testid="lane-addon-ask" data-answering style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${ask.title}</div>
      <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
        declaration=${ask.declaration_id} · ask=${ask.ask_id}
      </div>
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
      ${ownScreen && html`<a className="btn-primary" style=${{ alignSelf: 'flex-start' }} href=${`#${ownScreen.path}`}>${ownScreen.label}</a>`}
      ${ask.keeper && html`
        <div data-testid="lane-addon-ask-keeper" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
          ${ask.keeper.called
            ? `답하면 Keeper ${ask.keeper.name} 에게도 전합니다.`
            : `Keeper ${ask.keeper.name} 대신 묻지만, 이 Keeper 가 Add-on 의 도구를 부른 것을 서버가 보지 못했습니다. 답은 Add-on 에만 갑니다.`}
        </div>
      `}
      <${AskQuestionEditor}
        questions=${ask.questions}
        draft=${draft}
        locked=${!canAnswer || sending}
        choiceOrWords=${true}
        onAnswer=${onAnswer}
      />
      ${error && html`<div className="ap-error" role="alert">Add-on 질문 응답 실패 · ${error}</div>`}
      ${canAnswer && html`
        <div style=${{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 'var(--sp-2)' }}>
          <button
            type="button"
            className="btn-primary"
            disabled=${sending || !currentQuestion(ask) || answered.kind === 'missing'}
            onClick=${() => void sendRound(ask, onRecorded)}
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
