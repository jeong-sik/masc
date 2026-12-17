/**
 * The questions installed Add-ons ask the operator: `GET /api/v1/lane-addons/asks`, and the card that answers one.
 */
import { useState } from 'react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import {
  expectNullableStringField,
  expectRequiredArrayField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { answersOf, AskQuestionEditor, type AskAnswerDraft, type AskDraft, type AskAnswers } from '../work/ask-question-editor'
import type { AskChoiceItem, AskQuestionItem } from '../work/types'
import type { LaneAddonAskRow, LaneAddonAsksResponse } from './types'

function decodeMode(raw: string, context: string): AskQuestionItem['mode'] {
  if (raw === 'single' || raw === 'multi') return raw
  throw new Error(`${context}: 알 수 없는 답변 방식 "${raw}" 입니다.`)
}

function decodeChoice(raw: unknown, context: string): AskChoiceItem {
  const choice = expectWireRecord(raw, context)
  return {
    choiceId: expectRequiredStringField(choice, 'choice_id', context),
    label: expectRequiredStringField(choice, 'label', context),
    description: expectNullableStringField(choice, 'description', context),
  }
}

/** One question as `Keeper_ask_operator_projection.ask_question_json` writes it. */
function decodeQuestion(raw: unknown, context: string): AskQuestionItem {
  const question = expectWireRecord(raw, context)
  const freeText = expectRequiredRecordField(question, 'free_text', context)
  return {
    questionId: expectRequiredStringField(question, 'question_id', context),
    header: expectRequiredStringField(question, 'header', context),
    prompt: expectRequiredStringField(question, 'prompt', context),
    mode: decodeMode(expectRequiredStringField(question, 'mode', context), context),
    // Sent only with a question whose author invited words.
    freeTextHint: freeText.hint === undefined ? null : expectNullableStringField(freeText, 'hint', `${context}.free_text`),
    choices: expectRequiredArrayField<unknown>(question, 'choices', context)
      .map((choice, index) => decodeChoice(choice, `${context}.choices[${index}]`)),
  }
}

export function decodeLaneAddonAsksResponse(raw: unknown): LaneAddonAsksResponse {
  const route = 'GET /api/v1/lane-addons/asks'
  const asks = expectRequiredArrayField<unknown>(expectWireRecord(raw, route), 'asks', route)
  return {
    asks: asks.map((row, index): LaneAddonAskRow => {
      const context = `${route} asks[${index}]`
      const ask = expectWireRecord(row, context)
      return {
        declaration_id: expectRequiredStringField(ask, 'declaration_id', context),
        title: expectRequiredStringField(ask, 'title', context),
        ask_id: expectRequiredStringField(ask, 'ask_id', context),
        context: expectNullableStringField(ask, 'context', context),
        questions: expectRequiredArrayField<unknown>(ask, 'questions', context)
          .map((question, at) => decodeQuestion(question, `${context}.questions[${at}]`)),
      }
    }),
  }
}

/** Two installations of one package may ask under the same id. */
export const addonAskKey = (ask: LaneAddonAskRow): string => JSON.stringify([ask.declaration_id, ask.ask_id])

export function AddonAskCard({ ask, draft, isAdmin, canAnswer, onAnswer, onSubmit }: {
  ask: LaneAddonAskRow
  draft: AskDraft
  isAdmin: boolean
  canAnswer: boolean
  onAnswer: (questionId: string, answer: AskAnswerDraft | null) => void
  onSubmit: (answers: AskAnswers) => Promise<void>
}) {
  const [sending, setSending] = useState(false)
  const answered = answersOf(ask.questions, draft)
  const submit = async (answers: AskAnswers) => {
    setSending(true)
    try {
      await onSubmit(answers)
    } finally {
      setSending(false)
    }
  }
  return html`
    <div data-testid="lane-addon-ask" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${ask.title}</div>
      <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
        declaration=${ask.declaration_id} · ask=${ask.ask_id}
      </div>
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
      <fieldset
        disabled=${!canAnswer || sending}
        style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0, margin: 0, padding: 0, border: 0 }}
      >
        <${AskQuestionEditor} questions=${ask.questions} draft=${draft} onAnswer=${onAnswer} />
        ${canAnswer && html`
          <div style=${{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: 'var(--sp-2)' }}>
            <button
              type="button"
              className="btn-primary"
              disabled=${answered.kind === 'missing'}
              onClick=${() => { if (answered.kind === 'complete') void submit(answered.answers) }}
            >
              질문 응답 제출
            </button>
            ${answered.kind === 'missing' && html`
              <span style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>답하지 않은 질문이 ${answered.count}개 있습니다.</span>
            `}
          </div>
        `}
      </fieldset>
      ${!isAdmin && html`
        <div className="dtable-absent" data-testid="addon-ask-admin-locked" role="status">
          Add-on 질문 응답 제출은 관리자 전용입니다.
        </div>
      `}
    </div>
  `
}
