import { useEffect, useState } from 'react'
import { Check, Minus, PenLine } from 'lucide-react'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiGet } from '../../core/transport'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { AskFollowup } from './connector-ask-followup'
import type { TimelineAsk } from './connector-questions'

type Selection = { kind: 'wrote' | 'skipped' } | { kind: 'chose'; ids: readonly string[] }

function invalid(): never { throw new Error('기록된 답변과 질문이 일치하지 않습니다.') }

// Match the original question and both server instants. Unknown choices
// must not turn into an unchecked list that looks like a user's answer.
export function decodeSelections(ask: TimelineAsk, body: unknown) {
  const res = ask.resolution
  if (res.__typename !== 'KeeperAskAnswered' || !isRecord(body) || body.keeper !== ask.keeperName
    || body.ask_id !== ask.askId || body.asked_at !== ask.askedAt || body.answered_at !== res.answeredAt
    || !Array.isArray(body.selections) || body.selections.length !== ask.questions.length
    || res.answeredQuestionIds.length !== body.selections.length
    || new Set(res.answeredQuestionIds).size !== body.selections.length) return invalid()
  const result = new Map<string, Selection>()
  for (const selection of body.selections) {
    if (!isRecord(selection) || !Array.isArray(selection.choice_ids)) return invalid()
    const { kind, question_id: id, choice_ids: ids } = selection
    const q = ask.questions.find(q => q.questionId === id)
    if (!q || !res.answeredQuestionIds.includes(q.questionId) || result.has(q.questionId)) return invalid()
    if (kind === 'chose') {
      if (!ids.length || ids.length !== new Set(ids).size || (q.mode === 'SINGLE' && ids.length !== 1)
        || !ids.every(id => q.choices.some(c => c.choiceId === id))) return invalid()
      result.set(q.questionId, { kind, ids })
    } else if ((kind === 'skipped' || (kind === 'wrote' && q.freeText.allowed)) && ids.length === 0) {
      result.set(q.questionId, { kind })
    } else return invalid()
  }
  return result
}

export function RecordedAnswers({ ask, personal }: { ask: TimelineAsk; personal: boolean }) {
  const [attempt, retry] = useState(0)
  const [body, setBody] = useState<unknown>(null)
  const res = ask.resolution
  const answeredAt = res.__typename === 'KeeperAskAnswered' ? res.answeredAt : null
  useEffect(() => {
    if (answeredAt === null) return
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    const { signal } = controller
    const path = personal ? '/api/v1/external-activity/mine/answer' : '/api/v1/external-activity/answer'
    const query = new URLSearchParams({ keeper: ask.keeperName, ask: ask.askId })
    void apiGet<unknown>(path + '?' + query, { signal, cache: 'no-store' })
      .then(result => result.ok ? result.value : false, () => false)
      .then(value => {
        if (!signal.aborted && isEpochCurrent(epoch)) setBody(value ?? false)
      })
    return () => controller.abort()
  }, [personal, ask.keeperName, ask.askId, ask.askedAt, answeredAt, attempt])
  let answers: Map<string, Selection> | null = null
  if (body !== null) {
    try { answers = decodeSelections(ask, body) } catch { /* Render only the original questions. */ }
  }
  return html`<div className="ct-recorded">
    ${ask.context && html`<${MarkdownContent} class="ct-context" text=${ask.context} />`}
    ${answeredAt !== null && (body === null ? html`<span role="status">선택 기록 확인 중…</span>`
      : !answers && html`<span className="ct-recorded-err"><span role="alert">선택 기록을 확인할 수 없습니다.</span>
        <button type="button" onClick=${() => { setBody(null); retry(i => i + 1) }}>다시 확인</button></span>`)}
    ${ask.questions.map(q => {
      const answer = answers?.get(q.questionId)
      return html`<div className="ct-recorded-pair" key=${q.questionId}>
        <strong>${q.header}</strong> <small>${q.mode === 'MULTI' ? '복수 선택' : '단일 선택'}</small>
        <${MarkdownContent} text=${q.prompt} class="ct-prose" />
        ${answer?.kind === 'chose' && answer.ids.map(id => html`<span className="ct-selection" key=${id}>
          <${Check} size=${14} aria-hidden="true" />선택 · <bdi>${q.choices.find(c => c.choiceId === id)?.label}</bdi>
        </span>`)}
        ${answer?.kind === 'wrote' && html`<span className="ct-selection"><${PenLine} size=${14} aria-hidden="true" />직접 입력 · 본문 비공개</span>`}
        ${answer?.kind === 'skipped' && html`<span className="ct-selection"><${Minus} size=${14} aria-hidden="true" />건너뜀</span>`}
        ${q.choices.length > 0 && html`<details className="ct-offered">
          <summary>제시된 선택지 ${q.choices.length}개</summary>
          <ul>
            ${q.choices.map(choice => html`<li key=${choice.choiceId}>
              <bdi>${choice.label}</bdi>
              ${choice.description && html`<${MarkdownContent} text=${choice.description} class="ct-prose" />`}
            </li>`)}
          </ul>
        </details>`}
      </div>`
    })}
    ${answeredAt !== null && html`<${AskFollowup} id=${ask.id} />`}
  </div>`
}
