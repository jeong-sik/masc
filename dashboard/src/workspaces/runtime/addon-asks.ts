/**
 * The questions installed Add-ons ask the operator: `GET /api/v1/lane-addons/asks`, and the card that answers one.
 */
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { html } from '../../lib/html'
import {
  expectNullableStringField,
  expectRequiredArrayField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { answersOf, type AskAnswerDraft, type AskDraft, type AskAnswers } from '../work/ask-answer'
import { AskQuestionEditor } from '../work/ask-question-editor'
import { type AskChoiceItem, type AskQuestionItem } from '../work/types'
import type { LaneAddonAskRow, LaneAddonAsksResponse } from './types'
import { asNonEmptyString } from '../../lib/json-coerce'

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
    // `free_text` comes with every question; its `hint` comes only when the author invited words.
    // A blank hint is none, as the Inbox reads it.
    freeTextHint: freeText.hint === undefined
      ? null
      : asNonEmptyString(expectNullableStringField(freeText, 'hint', `${context}.free_text`)),
    choices: expectRequiredArrayField<unknown>(question, 'choices', context)
      .map((choice, index) => decodeChoice(choice, `${context}.choices[${index}]`)),
  }
}

/** Absent or null when the Add-on asks for nobody in particular. */
function decodeKeeper(raw: unknown, context: string): LaneAddonAskRow['keeper'] {
  if (raw === undefined || raw === null) return null
  const keeper = expectWireRecord(raw, context)
  const { called } = keeper
  if (typeof called !== 'boolean') throw new Error(`${context}: "called" 필드는 참이나 거짓이어야 합니다.`)
  return { name: expectRequiredStringField(keeper, 'name', context), called }
}

/** The Keeper that a recorded answer was also meant for and did not reach, as `told_json` writes it. */
export function decodeUntoldKeeper(raw: unknown): { readonly keeper: string; readonly detail: string } | null {
  const context = 'POST /api/v1/lane-addons/ask-answer told'
  const { told } = expectWireRecord(raw, context)
  if (told === undefined || told === null) return null
  const outcome = expectWireRecord(told, context)
  if (outcome.delivered === true) return null
  return { keeper: expectRequiredStringField(outcome, 'keeper', context), detail: expectRequiredStringField(outcome, 'detail', context) }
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
        keeper: decodeKeeper(ask.keeper, `${context}.keeper`),
        questions: expectRequiredArrayField<unknown>(ask, 'questions', context)
          .map((question, at) => decodeQuestion(question, `${context}.questions[${at}]`)),
      }
    }),
  }
}

/** Two installations of one package may ask under the same id. */
export const addonAskKey = (ask: LaneAddonAskRow): string => JSON.stringify([ask.declaration_id, ask.ask_id])

/** [sending] while the answers are on their way: the card takes no other until they are recorded or refused. */
export function AddonAskCard({ ask, draft, isAdmin, canAnswer, sending, onAnswer, onSubmit }: {
  ask: LaneAddonAskRow
  draft: AskDraft
  isAdmin: boolean
  canAnswer: boolean
  sending: boolean
  onAnswer: (questionId: string, change: Partial<AskAnswerDraft>) => void
  onSubmit: (answers: AskAnswers) => void
}) {
  const answered = answersOf(ask.questions, draft)
  return html`
    <div data-testid="lane-addon-ask" data-answering style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', padding: 'var(--sp-2)', background: 'var(--bg-2)', borderRadius: 'var(--radius-sm)' }}>
      <div style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${ask.title}</div>
      <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
        declaration=${ask.declaration_id} · ask=${ask.ask_id}
      </div>
      ${ask.context && html`<${MarkdownContent} class="wk-notice" text=${ask.context} />`}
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
