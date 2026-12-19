/**
 * The editor the Inbox and the Add-ons tab share: it answers the questions of an ask, a Keeper's or an installed
 * Add-on's. Both are `Keeper_ask` questions on the server, and both routes read the answer with
 * `Keeper_ask.submissions_of_json`.
 */
import { useId, type SyntheticEvent } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import { isMobileViewport } from '../../shell/shell-state'
import type { AskQuestionItem } from './types'
import './work.css'
import './ask-question.css'

/** The answer put down for one question. */
export type AskAnswerDraft =
  | { readonly kind: 'chose'; readonly choiceIds: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }

/** What is put down for one ask so far, by question id. */
export type AskDraft = ReadonlyMap<string, AskAnswerDraft>

export const EMPTY_ASK_DRAFT: AskDraft = new Map()

export function withAnswer(draft: AskDraft, questionId: string, answer: AskAnswerDraft | null): AskDraft {
  const next = new Map(draft)
  if (answer === null) next.delete(questionId)
  else next.set(questionId, answer)
  return next
}

type AskResponse =
  | { readonly kind: 'chose'; readonly choice_ids: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }

function responseOf(answer: AskAnswerDraft | undefined): AskResponse | null {
  if (answer === undefined) return null
  switch (answer.kind) {
    case 'chose': return answer.choiceIds.length === 0 ? null : { kind: 'chose', choice_ids: answer.choiceIds }
    case 'wrote': {
      const text = answer.text.trim()
      return text === '' ? null : { kind: 'wrote', text }
    }
    case 'skipped': return { kind: 'skipped' }
  }
}

/** Answers as the server takes them, one for each question. */
export type AskAnswers = readonly { readonly question_id: string; readonly response: AskResponse }[]

/** The answers to send, or how many questions have none yet. A question is skipped only when the operator says so. */
export function answersOf(questions: readonly AskQuestionItem[], draft: AskDraft):
  | { readonly kind: 'complete'; readonly answers: AskAnswers }
  | { readonly kind: 'missing'; readonly count: number } {
  const answers = questions.flatMap(({ questionId }) => {
    const response = responseOf(draft.get(questionId))
    return response === null ? [] : [{ question_id: questionId, response }]
  })
  return answers.length === questions.length
    ? { kind: 'complete', answers }
    : { kind: 'missing', count: questions.length - answers.length }
}

function AskQuestion({ question: q, answer, locked, onAnswer }: {
  question: AskQuestionItem
  answer: AskAnswerDraft | undefined
  locked: boolean
  onAnswer: (next: AskAnswerDraft | null) => void
}) {
  const promptId = useId()
  const inputId = useId()
  const chosenIds = answer?.kind === 'chose' ? answer.choiceIds : []
  const skipped = answer?.kind === 'skipped'
  const choiceButton = (choiceId: string, label: string) => {
    const active = chosenIds.includes(choiceId)
    const toggle = () => {
      const nextIds = active
        ? chosenIds.filter((id) => id !== choiceId)
        : q.mode === 'single' ? [choiceId] : [...chosenIds, choiceId]
      onAnswer(nextIds.length === 0 ? null : { kind: 'chose', choiceIds: nextIds })
    }
    return html`
      <button key=${choiceId} type="button" className="wk-chip" aria-pressed=${active} disabled=${locked} onClick=${toggle}>${label}</button>
    `
  }
  const hasChoices = q.choices.length > 0
  // A phone lists every choice as a row the thumb takes whole; a wider screen
  // keeps short choices as chips on one line.
  const asRows = isMobileViewport.value || q.choices.some((c) => Boolean(c.description))
  const wordsHint = q.freeTextHint ?? (hasChoices ? '선택' : null)
  return html`
    <section className="wk-section" role="group" aria-labelledby=${promptId}>
      <div className="wk-section-head">
        <strong>${q.header}</strong>
        ${hasChoices && html`<span className="wk-badge">${q.mode === 'multi' ? '복수 선택' : '단일 선택'}</span>`}
      </div>
      <div id=${promptId}>
        <${MarkdownContent} class="wk-prose" text=${q.prompt} />
      </div>
      ${hasChoices && (asRows
        ? html`
            <div className="wk-ask-choices">
              ${q.choices.map((c) => html`
                <div key=${c.choiceId} className="wk-ask-choice-card" data-selected=${chosenIds.includes(c.choiceId)}>
                  ${choiceButton(c.choiceId, c.label)}
                  ${c.description && html`<${MarkdownContent} class="wk-prose" text=${c.description} />`}
                </div>
              `)}
            </div>
          `
        : html`<div className="wk-chips">${q.choices.map((c) => choiceButton(c.choiceId, c.label))}</div>`)}
      <div className="wk-field">
        <label htmlFor=${inputId}>직접 입력${wordsHint !== null && ` (${wordsHint})`}</label>
        <input
          id=${inputId}
          type="text"
          className="wk-input"
          aria-describedby=${promptId}
          disabled=${locked}
          value=${answer?.kind === 'wrote' ? answer.text : ''}
          onInput=${(e: SyntheticEvent) => {
            const text = (e.target as HTMLInputElement).value
            onAnswer(text === '' ? null : { kind: 'wrote', text })
          }}
        />
      </div>
      <div>
        <button
          type="button"
          className="btn-ghost"
          aria-pressed=${skipped}
          disabled=${locked}
          onClick=${() => onAnswer(skipped ? null : { kind: 'skipped' })}
        >
          ${skipped ? '건너뛰기 선택됨' : '이 질문 건너뛰기'}
        </button>
      </div>
    </section>
  `
}

/** The questions with what is put down for each. A locked editor shows them and takes nothing. */
export function AskQuestionEditor({ questions, draft, locked = false, onAnswer }: {
  questions: readonly AskQuestionItem[]
  draft: AskDraft
  locked?: boolean
  onAnswer: (questionId: string, answer: AskAnswerDraft | null) => void
}) {
  return questions.map((q) => html`
    <${AskQuestion}
      key=${q.questionId}
      question=${q}
      answer=${draft.get(q.questionId)}
      locked=${locked}
      onAnswer=${(next: AskAnswerDraft | null) => onAnswer(q.questionId, next)}
    />
  `)
}
