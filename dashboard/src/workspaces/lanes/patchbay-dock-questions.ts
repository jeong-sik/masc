/**
 * The questions a drop on the Patchbay rack waits on.
 *
 * The server asks them (`PatchbayDockNeedsAnswers`) and decides whether the
 * answers are enough. This form shows every question with its default and
 * sends an answer for each one, touched or not. The server validates the
 * answers. A required choice without options has no possible answer, so
 * the form explains how to proceed and keeps cancellation available.
 */

import { useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { NO_CHANNEL_YET, parseChannelFilter } from '../../patchbay/patchbay-channel-filter'
import type { DockAnswer, DockQuestion, DockRejected } from '../../patchbay/patchbay-dock'
import { OwnerMentionChannels } from './patchbay-owner-mention'
import { useSlackChannelsForDrop } from './patchbay-slack-channels'

export interface PatchbayDockQuestionsProps {
  /** What the questions are about, in one line. */
  readonly title: string
  readonly sourceKeeper?: string | null
  readonly questions: readonly DockQuestion[]
  /** Why the answers sent last were not enough. */
  readonly rejected: DockRejected | null
  /** True while the answers are on their way. */
  readonly busy: boolean
  readonly onSubmit: (answers: readonly DockAnswer[]) => void
  readonly onCancel: () => void
}

/** What the reader has typed into one field, by the kind of field. */
type Typed =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'number'; readonly text: string }
  | { readonly kind: 'flag'; readonly flag: boolean }
  | { readonly kind: 'items'; readonly text: string }

const LIST_SEPARATOR = ','

function untouched(question: DockQuestion): Typed {
  switch (question.kind) {
    case 'text':
      return { kind: 'text', text: '' }
    case 'select':
      return { kind: 'text', text: question.defaultKey ?? '' }
    case 'number':
      return { kind: 'number', text: String(question.defaultNumber) }
    case 'list':
      return { kind: 'items', text: question.defaultItems.join(`${LIST_SEPARATOR} `) }
    case 'flag':
      return { kind: 'flag', flag: question.defaultFlag }
    case 'authority':
      return { kind: 'flag', flag: false }
  }
}

/** The answer the form sends for one question. A number field that holds no
 *  whole number sends none: the server then says the answer is missing. */
function dockAnswerFor(question: DockQuestion, typed: Typed): DockAnswer | null {
  switch (typed.kind) {
    case 'text':
      return { kind: 'text', fieldId: question.fieldId, text: question.kind === 'select' ? typed.text : typed.text.trim() }
    case 'number': {
      const value = Number(typed.text.trim())
      return typed.text.trim() !== '' && Number.isInteger(value)
        ? { kind: 'number', fieldId: question.fieldId, number: value }
        : null
    }
    case 'flag':
      return { kind: 'flag', fieldId: question.fieldId, flag: typed.flag }
    case 'items':
      return {
        kind: 'items',
        fieldId: question.fieldId,
        items: typed.text.split(LIST_SEPARATOR).map((item) => item.trim()).filter((item) => item !== ''),
      }
  }
}

/** What was typed, and the kind of question it was typed for. */
interface Kept {
  readonly asked: DockQuestion['kind']
  readonly typed: Typed
}

function needsOptions(question: DockQuestion): boolean {
  return question.kind === 'select' && question.required && question.options.length === 0
}

/** The text field defined by Patchbay_drop_intake.channel_question. */
function asksChannels(question: DockQuestion): boolean {
  return question.kind === 'text' && question.fieldId === 'channel_filter'
}

export function PatchbayDockQuestions(props: PatchbayDockQuestionsProps) {
  // Kept by question id, so an answer stays when the server comes back with
  // more questions than it first asked.
  const [keptById, setKeptById] = useState<ReadonlyMap<string, Kept>>(new Map())
  const typedFor = (question: DockQuestion): Typed => {
    const kept = keptById.get(question.fieldId)
    // What was typed for another kind of question under the same id is no
    // answer to this one: the field on screen starts over, and so does what is sent.
    return kept !== undefined && kept.asked === question.kind ? kept.typed : untouched(question)
  }
  const type = (question: DockQuestion, typed: Typed) =>
    setKeptById((prev) => {
      const next = new Map(prev)
      if (question.fieldId === 'out_port') {
        for (const field of props.questions) {
          if (asksChannels(field) || field.kind === 'authority') next.delete(field.fieldId)
        }
      }
      return next.set(question.fieldId, { asked: question.kind, typed })
    })

  // The server returns the output it asked these channels for as the
  // selection. Never take that list along when changing the connection.
  const output = props.questions.find((q) => q.fieldId === 'out_port')
  const selected = output && typedFor(output)
  const changed = output?.kind === 'select' && selected?.kind === 'text' && selected.text !== output.defaultKey
  const questions = output && changed && props.questions.some(asksChannels) ? [output] : props.questions
  const channel = questions.find(asksChannels)
  const channelAnswer = channel && typedFor(channel)
  const value = channelAnswer?.kind === 'text' && channelAnswer.text !== '' ? channelAnswer.text : NO_CHANNEL_YET
  const channels = useSlackChannelsForDrop(channel ? props.sourceKeeper ?? null : null)
  const choice = parseChannelFilter(value)
  const needsChannels = channel !== undefined && choice.kind !== 'every' && choice.kind !== 'these'
  const cannotSubmit = props.busy || needsChannels || questions.some(needsOptions)

  const handleSubmit = (event: SyntheticEvent) => {
    event.preventDefault()
    if (cannotSubmit) return
    props.onSubmit(
      questions.flatMap((question) => {
        const answer = dockAnswerFor(question, typedFor(question))
        return answer === null ? [] : [answer]
      }),
    )
  }

  const renderField = (question: DockQuestion) => {
    const typed = typedFor(question)
    const inputId = `pb-dockq-${question.fieldId}`
    switch (question.kind) {
      case 'text': {
        const listId = `${inputId}-suggestions`
        return html`
          <input
            id=${inputId}
            type="text"
            className=${`pb-quiet-input ${question.slug ? 'mono' : ''}`}
            data-testid=${`pb-dockq-input-${question.fieldId}`}
            placeholder=${question.placeholder}
            list=${question.suggestions.length > 0 ? listId : undefined}
            value=${typed.kind === 'text' ? typed.text : ''}
            disabled=${props.busy}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => type(question, { kind: 'text', text: e.currentTarget.value })}
          />
          ${question.suggestions.length > 0 && html`
            <datalist id=${listId}>
              ${question.suggestions.map((s) => html`<option key=${s} value=${s}></option>`)}
            </datalist>
          `}
        `
      }
      case 'select': {
        const empty = needsOptions(question)
        return html`
          <select
            id=${inputId}
            className="pb-select pb-dockq-select"
            data-testid=${`pb-dockq-input-${question.fieldId}`}
            value=${typed.kind === 'text' ? typed.text : ''}
            disabled=${props.busy || empty}
            aria-describedby=${empty ? `${inputId}-empty` : undefined}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) => type(question, { kind: 'text', text: e.currentTarget.value })}
          >
            <option value="">${empty ? '선택 가능한 항목 없음' : '고르세요'}</option>
            ${question.options.map((option) => html`<option key=${option.key} value=${option.key}>${option.label}</option>`)}
          </select>
        `
      }
      case 'number':
        return html`
          <input
            id=${inputId}
            type="number"
            className="pb-quiet-input tnum"
            data-testid=${`pb-dockq-input-${question.fieldId}`}
            min=${question.minNumber}
            step="1"
            value=${typed.kind === 'number' ? typed.text : ''}
            disabled=${props.busy}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => type(question, { kind: 'number', text: e.currentTarget.value })}
          />
        `
      case 'list':
        return html`
          <input
            id=${inputId}
            type="text"
            className="pb-quiet-input mono"
            data-testid=${`pb-dockq-input-${question.fieldId}`}
            placeholder=${`쉼표로 나눠 ${question.minItems}개 이상`}
            value=${typed.kind === 'items' ? typed.text : ''}
            disabled=${props.busy}
            onInput=${(e: SyntheticEvent<HTMLInputElement>) => type(question, { kind: 'items', text: e.currentTarget.value })}
          />
        `
      case 'flag':
      case 'authority':
        return html`
          <input
            id=${inputId}
            type="checkbox"
            data-testid=${`pb-dockq-input-${question.fieldId}`}
            checked=${typed.kind === 'flag' ? typed.flag : false}
            disabled=${props.busy}
            onChange=${(e: SyntheticEvent<HTMLInputElement>) => type(question, { kind: 'flag', flag: e.currentTarget.checked })}
          />
        `
    }
  }

  return html`
    <form
      className="pb-dockq"
      data-testid="pb-dock-questions"
      aria-label=${props.title}
      aria-busy=${props.busy}
      onSubmit=${handleSubmit}
    >
      <p className="pb-dockq-title">${props.title}</p>
      ${questions.map((question) => {
        const wrong = props.rejected !== null && props.rejected.fieldId === question.fieldId
        if (asksChannels(question)) {
          return html`
            <div key=${question.fieldId} className="pb-dockq-row">
              <${OwnerMentionChannels} value=${value} disabled=${props.busy} channels=${channels}
                onChange=${(text: string) => type(question, { kind: 'text', text })} />
              ${needsChannels && html`<p className="pb-dockq-note" role="status">
                ${choice.kind === 'unreadable' ? '채널 ID와 중복 여부를 확인하세요.' : '글을 받을 채널을 선택하세요.'}
              </p>`}
              ${wrong && props.rejected !== null && html`
                <p className="pb-dockq-wrong" role="alert">${props.rejected.detail}</p>
              `}
            </div>
          `
        }
        return html`
          <div
            key=${question.fieldId}
            className="pb-dockq-row"
            data-testid=${`pb-dockq-${question.fieldId}`}
            data-wrong=${wrong ? 'true' : 'false'}
          >
            <label className="pb-dockq-label" htmlFor=${`pb-dockq-${question.fieldId}`}>
              ${question.prompt}
              ${!question.required && html`<span className="pb-dockq-optional"> (선택)</span>`}
            </label>
            ${renderField(question)}
            ${needsOptions(question) && html`
              <p id=${`pb-dockq-${question.fieldId}-empty`} className="pb-dockq-note" role="status">
                ${question.fieldId === 'schedule_id'
                  ? '선택할 수 있는 예약이 없습니다. 취소한 뒤 예약의 전달 방식이 ‘Patchbay 예약 신호’인지, 조회 권한이 있는지 확인하세요.'
                  : '필수 항목을 선택할 수 없습니다. 취소한 뒤 연결할 대상을 확인하세요.'}
              </p>
            `}
            ${question.kind === 'authority' && html`<p className="pb-dockq-note">${question.detail}</p>`}
            ${wrong && props.rejected !== null && html`
              <p className="pb-dockq-wrong" role="alert">${props.rejected.detail}</p>
            `}
          </div>
        `
      })}
      ${props.rejected !== null && props.rejected.fieldId === null && html`
        <p className="pb-dockq-wrong" role="alert" data-testid="pb-dockq-refused">${props.rejected.detail}</p>
      `}
      <div className="pb-dockq-actions">
        <button type="submit" className="pb-btn pb-btn--sm pb-btn--primary" data-testid="pb-dockq-submit" disabled=${cannotSubmit}>
          ${props.busy ? '놓는 중…' : '놓기'}
        </button>
        <button type="button" className="pb-btn pb-btn--sm pb-btn--quiet" data-testid="pb-dockq-cancel" onClick=${props.onCancel}>
          취소
        </button>
      </div>
    </form>
  `
}
