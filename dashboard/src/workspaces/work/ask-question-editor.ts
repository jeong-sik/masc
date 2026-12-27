/**
 * The editor the Inbox and the Add-ons tab share: it answers the questions of an ask, a Keeper's or an installed
 * Add-on's. Both are `Keeper_ask` questions on the server, and both routes read the answer with
 * `Keeper_ask.submissions_of_json`.
 */
import { useId, useLayoutEffect, useRef, useState, type ReactNode, type SyntheticEvent } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { isMobileViewport } from '../../shell/shell-state'
import { NO_ANSWER, type AskAnswerDraft, type AskDraft } from './ask-answer'
import type { AskQuestionItem } from './types'
import './work.css'
import './ask-question.css'

interface StudyLayout {
  readonly guide: ReactNode
}

function AskQuestion({ question: q, answer, locked, isOver, missing, choiceOrWords, study, onAnswer }: {
  question: AskQuestionItem
  answer: AskAnswerDraft
  locked: boolean
  isOver: boolean
  missing: boolean
  choiceOrWords: boolean
  study: StudyLayout | null
  onAnswer: (change: Partial<AskAnswerDraft>) => void
}) {
  const promptId = useId()
  const inputId = useId()
  const { choiceIds, text, isSkipped } = answer
  const hasChoices = q.choices.length > 0
  const alternate = study !== null && hasChoices
  const [writing, setWriting] = useState(false)
  const words = useRef<HTMLTextAreaElement>(null)
  const offerWords = alternate && !writing && text.length === 0
  useLayoutEffect(() => {
    if (writing) words.current?.focus()
  }, [writing])
  const choiceButton = (choiceId: string, label: string) => {
    const active = choiceIds.includes(choiceId)
    const toggle = () => {
      const others = q.mode === 'single' ? [] : choiceIds.filter((id) => id !== choiceId)
      const chosen = { choiceIds: active ? others : [...others, choiceId] }
      if (alternate) setWriting(false)
      onAnswer(choiceOrWords ? { ...chosen, text: '' } : chosen)
    }
    return html`
      <button key=${choiceId} type="button" className="wk-chip" aria-pressed=${active} disabled=${locked || isSkipped} onClick=${toggle}>${label}</button>
    `
  }
  // Study and phone layouts put the entire choice on one tappable row.
  const asRows = study !== null || isMobileViewport.value || q.choices.some((c) => Boolean(c.description))
  const wordsHint = q.freeTextHint ?? (hasChoices && !study ? '선택' : null)
  const wordsLabel = alternate ? '보기 대신 직접 입력'
    : choiceIds.length > 0 && !choiceOrWords ? '덧붙일 말' : '직접 입력'
  return html`
    <section className="wk-section" role="group" aria-labelledby=${promptId} data-answering tabIndex=${-1} data-question-id=${q.questionId} data-missing=${missing || undefined}>
      <div className="wk-section-head">
        <strong>${q.header}</strong>
        <span className="wk-row-wrap">
          ${missing && html`<span className="wk-badge wk-badge--warn">답 없음</span>`}
          ${hasChoices && html`<span className="wk-badge" data-mode=${q.mode}>${q.mode === 'multi' ? '복수 선택' : '단일 선택'}</span>`}
        </span>
      </div>
      <div id=${promptId} className="wk-ask-prompt">
        ${study?.guide}
        <${MarkdownContent} class="wk-prose" text=${q.prompt} />
      </div>
      ${hasChoices && (asRows
        ? html`
            <div className="wk-ask-choices">
              ${q.choices.map((c) => html`
                <div key=${c.choiceId} className="wk-ask-choice-card" data-selected=${choiceIds.includes(c.choiceId)}>
                  ${choiceButton(c.choiceId, c.label)}
                  ${c.description && html`<${MarkdownContent} class="wk-prose" text=${c.description} />`}
                </div>
              `)}
            </div>
          `
        : html`<div className="wk-chips">${q.choices.map((c) => choiceButton(c.choiceId, c.label))}</div>`)}
      ${!offerWords && html`<div className="wk-field">
        <label htmlFor=${inputId}>${wordsLabel}${wordsHint !== null && ` (${wordsHint})`}</label>
        <textarea
          id=${inputId}
          ref=${words}
          rows=${study && !hasChoices ? 4 : 2}
          className="wk-textarea wk-ask-words"
          aria-describedby=${promptId}
          disabled=${isSkipped || (locked && !isOver)}
          readOnly=${isOver}
          value=${text}
          onInput=${(e: SyntheticEvent) => {
            // A resumed answer stays editable even after the last character is erased.
            if (alternate) setWriting(true)
            const written = { text: (e.target as HTMLTextAreaElement).value }
            onAnswer(choiceOrWords ? { ...written, choiceIds: [] } : written)
          }}
        ></textarea>
      </div>`}
      <div className=${alternate ? 'study-line' : undefined}>
        ${offerWords && html`<button type="button" className="btn-ghost"
          disabled=${locked || isSkipped} onClick=${() => setWriting(true)}>${wordsLabel}</button>`}
        <button
          type="button"
          className="btn-ghost"
          aria-pressed=${isSkipped}
          disabled=${locked}
          onClick=${() => onAnswer({ isSkipped: !isSkipped })}
        >
          ${isSkipped ? '건너뛰기 선택됨' : '이 질문 건너뛰기'}
        </button>
      </div>
    </section>
  `
}

/**
 * The questions with what is put down for each, and a mark on the `missing` ones. A locked editor takes nothing. One
 * whose questions take no answer any more (`isOver`) keeps the caret in the words too: a disabled field drops the focus
 * to the page, where the letters typed next are keys of the screen.
 *
 * A Keeper reads a choice and the words beside it. An Add-on acts on the choice itself, so its editor takes one of the
 * two (`choiceOrWords`), and putting down one takes the other away.
 */
export function AskQuestionEditor({
  questions, draft, locked = false, isOver = false, missing, choiceOrWords = false, study = null, onAnswer,
}: {
  questions: readonly AskQuestionItem[]
  draft: AskDraft
  locked?: boolean
  isOver?: boolean
  missing?: readonly string[]
  choiceOrWords?: boolean
  study?: StudyLayout
  onAnswer: (questionId: string, change: Partial<AskAnswerDraft>) => void
}) {
  return questions.map((q) => html`
    <${AskQuestion}
      key=${q.questionId}
      question=${q}
      answer=${draft.get(q.questionId) ?? NO_ANSWER}
      locked=${locked}
      isOver=${isOver}
      missing=${missing?.includes(q.questionId) ?? false}
      choiceOrWords=${choiceOrWords}
      study=${study}
      onAnswer=${(change: Partial<AskAnswerDraft>) => onAnswer(q.questionId, change)}
    />
  `)
}
