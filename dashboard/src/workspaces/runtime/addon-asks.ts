/** The card that answers a question an installed Add-on asks the operator. */
import type { ReactNode } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { answersOf, type AskAnswerDraft } from '../work/ask-answer'
import { entityPath, ROUTE } from '../../routes/paths'
import { closeStudy, currentQuestion, progressOf, putAnswer, sendRound } from './study-session'
import { addonAskKey } from './addon-asks-read'
import { decisionPending } from './addon-workshop-receipts'
import { AskQuestionEditor } from '../work/ask-question-editor'
import type { WorkshopReply } from './addon-workshop'
import type { AskPlace, LaneAddonAskRow } from './types'
import { StudyNotes } from './study-notes'

function replyLabel(policy: WorkshopReply | undefined, answer: ReturnType<typeof answersOf>): string {
  const response = answer.kind === 'complete' ? answer.answers[0]?.response : undefined
  if (policy && response) {
    if (response.kind === 'wrote') return '의견만 저장하고 닫기'
    if (response.kind === 'skipped') return '선택 미루고 닫기'
    const id = response.choice_ids[0]
    if (policy === 'choose') return '제작 비용과 기록 전송에 동의하고 시작'
    if (policy === 'choose_local') return '비용에 동의하고 이 안으로 제작'
    if (policy === 'directions' && id === 'compare') return '기획 비용에 동의하고 두 안 받기'
    if (id === 'private') return '추가 전송 없이 보관'
    if (id === 'public') return '공개 요청 보내기'
  }
  return '질문 응답 제출'
}

/** The installation and the dialog share one draft and one in-flight submission. */
export function AddonAskCard({ ask, canAnswer, ownScreen, onRecorded, preview, anchor, reply }: {
  reply?: WorkshopReply
  preview?: ReactNode
  anchor?: string
  ask: LaneAddonAskRow
  canAnswer: boolean
  ownScreen?: AskPlace
  onRecorded?: (notice: string | null) => void
}) {
  const { draft, sending, error } = progressOf(ask)
  const key = addonAskKey(ask)
  const pending = decisionPending(key)
  const available = canAnswer && !pending
  const answered = answersOf(ask.questions, draft)
  const onAnswer = (id: string, change: Partial<AskAnswerDraft>) => putAnswer(ask, id, change)
  return html`
    <div data-testid="lane-addon-ask" data-answering className=${reply && 'lw-answer'} data-reply=${reply} id=${anchor} tabIndex=${anchor ? -1 : undefined} style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${ask.title}</div>
      <details className="lw-ask-id">
        <summary>질문 정보</summary>
        <code>${ask.declaration_id} · ${ask.ask_id}</code>
      </details>
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
      <${StudyNotes} ask=${ask} />
      ${ownScreen && html`<a className="btn-primary" style=${{ alignSelf: 'flex-start' }} href=${`#${ownScreen.path}`}>${ownScreen.label}</a>`}
      ${ask.keeper && html`
        <div data-testid="lane-addon-ask-keeper" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
          ${ask.keeper.called
            ? `답하면 Keeper ${ask.keeper.name} 에게도 전합니다.`
            : `Keeper ${ask.keeper.name} 대신 묻지만, 이 Keeper 가 Add-on 의 도구를 부른 것을 서버가 보지 못했습니다. 답은 Add-on 에만 갑니다.`}
        </div>
      `}
      ${preview}
      ${pending && html`
        <p role="status">작업실에 보낸 요청이 있어 이 질문에 답할 수 없습니다.
          ${!preview && html`<a href=${`#${entityPath(ROUTE.lanesAddons, ask.declaration_id)}`}
            onClick=${closeStudy}>작업실에서 확인</a>`}
        </p>`}
      <${AskQuestionEditor}
        questions=${ask.questions}
        draft=${draft}
        locked=${!available || sending}
        choiceOrWords=${true}
        onAnswer=${onAnswer}
      />
      ${error && html`<div className="ap-error" role="alert">Add-on 질문 응답 실패 · ${error}</div>`}
      ${available && html`
        <div style=${{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 'var(--sp-2)' }}>
          <button
            type="button"
            className="btn-primary"
            disabled=${sending || !currentQuestion(ask) || answered.kind === 'missing'}
            onClick=${() => void sendRound(ask, onRecorded)}
          >
            ${replyLabel(reply, answered)}
          </button>
          ${answered.kind === 'missing' && html`
            <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>답하지 않은 질문이 ${answered.questionIds.length}개 있습니다.</span>
          `}
        </div>
      `}
    </div>
  `
}
