import type { RefObject } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { openQuestion, progressOf, studySteps } from './study-session'
import type { LaneAddonAskRow } from './types'

export function StudyInvite({ ask, disabled, headingRef }: {
  ask: LaneAddonAskRow; disabled: boolean; headingRef?: RefObject<HTMLHeadingElement | null>
}) {
  const { draft, sending } = progressOf(ask)
  return html`
    <section className="study-invite">
      <h2 ref=${headingRef} tabIndex=${-1} className="ap-card-title">${ask.title}</h2>
      <div className="study-line">
        <span>${ask.declaration_id} · ${ask.questions.length}${ask.study ? '문제' : '개 질문'}</span>
        <button type="button" className="btn-primary" disabled=${disabled || sending} onClick=${() => openQuestion(ask)}>
          ${sending ? '기록 중…' : draft.size > 0 ? '이어 풀기' : ask.study ? '바로 풀기' : '답하기'}
        </button>
      </div>
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
      <ol>
        ${studySteps(ask, draft).map(({ question, mark }) => html`
          <li key=${question.questionId}>${question.header} ${mark && `· ${mark.label}`}</li>`)}
      </ol>
    </section>
  `
}
