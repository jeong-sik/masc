import type { RefObject } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { StudyGuide } from './study-guide'
import { StudyNotes } from './study-notes'
import { openQuestion, progressOf, studyButton, studySteps } from './study-session'
import type { LaneAddonAskRow } from './types'

export function StudyInvite({ ask, disabled, headingRef, anchor }: {
  ask: LaneAddonAskRow; disabled: boolean; headingRef?: RefObject<HTMLHeadingElement | null>; anchor?: string
}) {
  const { draft, sending } = progressOf(ask)
  return html`
    <section className="study-invite">
      <h2 ref=${headingRef} id=${anchor} tabIndex=${-1} className="ap-card-title">
        ${ask.study && html`<${StudyGuide} pose="invite" />`}${ask.title}
      </h2>
      <div className="study-line">
        <span>${ask.declaration_id} · ${ask.questions.length}${ask.study ? '문제' : '개 질문'}</span>
        <button type="button" className="btn-primary" disabled=${disabled || sending} onClick=${() => openQuestion(ask)}>
          ${studyButton(ask)}
        </button>
      </div>
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
      <${StudyNotes} ask=${ask} />
      <ol>
        ${studySteps(ask, draft).map(({ question, mark }) => html`
          <li key=${question.questionId}>${question.header} ${mark && `· ${mark.label}`}</li>`)}
      </ol>
    </section>
  `
}
