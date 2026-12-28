/** Only the open sheet owns the dialogue. A plain answer can clarify the
 * last proposal, but cannot stand in for a new checked proposal. */
import { html } from '../../lib/html'
import type { PlanAnswer, PlanExchange, PlanRequest, PlanRuntime } from '../../api/patchbay-plan-wire'
import type { PatchbayPatch } from '../../patchbay/patchbay-model'
import type { CheckedPlan } from './patchbay-plan'
import { ConnectionChanges } from './patchbay-plan-diff'

export type PlanTurn = { readonly request: string } & (
  | Extract<PlanAnswer, { kind: 'reply' | 'restored' }>
  | { readonly kind: 'proposed'; readonly change: CheckedPlan }
)

export type PlanSuggestion = Extract<PlanTurn, { readonly kind: 'proposed' }>
export type PlanPage = 'review' | 'history' | 'difference' | 'selection'

/** Only turns through the selected proposal are sent. Retain the rest
 * locally until a new response has actually passed validation. */
export interface Conversation {
  readonly turns: readonly PlanTurn[]
  readonly later: readonly PlanTurn[]
}

export function revisit({ turns, later }: Conversation, turn: PlanSuggestion): Conversation {
  const position = turns.indexOf(turn)
  if (position < 0) return { turns, later }
  return { turns: turns.slice(0, position + 1), later: [...turns.slice(position + 1), ...later] }
}

function exchange(turn: PlanTurn): PlanExchange {
  const answer = turn.kind !== 'proposed' ? turn.message
    : [turn.change.explanation, turn.change.note].filter((part) => part !== null).join('\n\n')
  return { request: turn.request, answer }
}

function latestProposal(turns: readonly PlanTurn[]): PlanSuggestion | null {
  for (let index = turns.length - 1; index >= 0; index--) {
    const turn = turns[index]
    // A clarification can carry the latest edit forward. Returning to the
    // editor draft ends that edit, even across subsequent clarifications.
    if (turn?.kind === 'restored') return null
    if (turn?.kind === 'proposed') return turn
  }
  return null
}

export function continuation(turns: readonly PlanTurn[]) {
  const previous = latestProposal(turns)?.change ?? null
  const followUp: PlanRequest['followUp'] = turns.length
    ? { history: turns.map(exchange), proposalToml: previous?.patch.toml ?? null } : undefined
  return { previous, followUp }
}

/** Closing or switching accounts must not attach a model's words to the
 * next request. Keep the person's own text editable, including unsent input. */
export function writtenPlan(turns: readonly PlanTurn[], text: string): string {
  return [...turns.map((turn) => turn.request), ...(text.trim() ? [text] : [])].join('\n\n')
}

function explanation(change: CheckedPlan) {
  return html`
    <section aria-label="AI 답변" className="pb-plan-answer">
      <p>${change.explanation}</p>
      ${change.note && html`<p>${change.note}</p>`}
    </section>
  `
}

function selectionLabel(plan: CheckedPlan): string {
  const cited = new Set(Array.from(plan.sources.values()).flat().map(line => line.id))
  const missing = plan.lines.length - cited.size
  return missing ? `인용 안 된 원문 ${missing}줄` : `원문 ${plan.lines.length}줄`
}

export function PlanConversation(props: {
  readonly turns: readonly PlanTurn[]
  readonly draft: PatchbayPatch | null
  readonly groups: ReadonlyMap<string, string>
  readonly runtime: PlanRuntime
  readonly revision: string | null
  readonly disabled: boolean
  readonly writing: boolean
  readonly page: PlanPage
  readonly open: (page: PlanPage) => void
  readonly resume: (turn: PlanSuggestion) => void
  readonly returnToLatest: (() => void) | null
}) {
  const { turns, draft, runtime, groups } = props
  const last = turns.at(-1)
  if (!last) return null
  const earlier = latestProposal(turns.slice(0, -1))
  const lookBack = earlier && html`
    <button className="pb-btn pb-plan-look-back" type="button" disabled=${props.disabled || props.writing}
      onClick=${() => props.resume(earlier)}>직전 제안 보기</button>
  `
  const step = last.kind === 'proposed' ? last.change.sincePrevious : null
  const changes = (change: CheckedPlan) => html`
    <${ConnectionChanges} before=${draft ?? change.patch} ...${change} groups=${groups} />
  `
  if (props.page === 'history') return html`
    <section className="pb-plan-history" aria-label="대화 기록">
      <ol>
        ${turns.map((turn, index) => html`
          <li key=${index}>
            <strong>내 요청</strong>
            <p>${turn.request}</p>
            <strong>AI 답변</strong>
            <p>${exchange(turn).answer}</p>
            ${turn.kind === 'proposed' && changes(turn.change)}
            ${turn.kind === 'proposed' && turn !== last && html`
              <button className="pb-btn" type="button" disabled=${props.disabled || props.writing}
                onClick=${() => props.resume(turn)}>이 제안 보기</button>
              ${props.writing && html`<p className="pb-plan-note">돌아가서 작성 중인 글을 보내거나 비워 주세요.</p>`}
            `}
          </li>
        `)}
      </ol>
      <p>${runtime.model} · 런타임 ID <code>${runtime.id}</code></p>
      ${props.revision && html`<p>편집 기준 버전 <code>${props.revision}</code></p>`}
    </section>
  `
  if (props.page === 'difference' && last.kind === 'proposed' && step) return html`
    <section className="pb-plan-proposal" aria-label="직전 제안과 비교">
      <strong>이번 요청</strong>
      <p className="pb-plan-quote">${last.request}</p>
      <strong role="status">직전 제안에서 달라진 연결</strong>
      <${ConnectionChanges} patch=${last.change.patch} ...${step} groups=${groups} />
      ${explanation(last.change)}
      ${lookBack}
    </section>
  `
  return html`
    ${props.returnToLatest && html`
      <div className="pb-plan-earlier">
        <strong role="status">이전 제안 검토 중</strong>
        <button type="button" className="pb-btn" disabled=${props.disabled}
          onClick=${props.returnToLatest}>최신으로 돌아가기</button>
      </div>
    `}
    <div className="pb-plan-tools">
      <button type="button" className="pb-btn" onClick=${() => props.open('history')}
        disabled=${props.disabled}>대화 기록 · ${turns.length}건</button>
      ${step && html`
        <button type="button" className="pb-btn" onClick=${() => props.open('difference')}
          aria-label=${`이번 수정 보기, 추가 ${step.added.length}개, 제거 ${step.removed.length}개`}
          disabled=${props.disabled}>이번 수정
          ${step.added.length > 0 && html`<span className="pb-plan-operation">+${step.added.length}</span>`}
          ${step.removed.length > 0 && html`<span className="pb-plan-minus">−${step.removed.length}</span>`}
        </button>
      `}
    </div>
    ${last.kind !== 'proposed' ? html`
      <section aria-label="AI 답변">
        ${last.kind === 'restored' && html`
          <strong>제안을 모두 취소했습니다. 원래 초안에서 이어갑니다.</strong>
        `}
        <p role="status" className="pb-plan-answer">${last.message}</p>
        ${lookBack}
      </section>
    ` : html`
      <section className="pb-plan-proposal" aria-label="연결 제안">
        <strong className="pb-plan-counts" role="status">
          <span>${last.change.patch.name} · 전체 변경</span>
          <span>추가 ${last.change.added.length}개 · 제거 ${last.change.removed.length}개</span>
        </strong>
        <button type="button" className="pb-btn pb-plan-pick" disabled=${props.disabled}
          onClick=${() => props.open('selection')}>
          <span>계획 대조 · 연결 선택 · 시험</span><span>${selectionLabel(last.change)} ›</span>
        </button>
        ${changes(last.change)}
        <p className="pb-plan-note">${last.change.patch.enabled
          ? '켜짐 · 저장하면 다음 신호부터 적용됩니다.'
          : '꺼짐 · 랙에서 켜고 저장해야 전달됩니다.'}</p>
        ${last.change.activationBlocked && html`
          <p role="alert">지금 켤 수 없습니다. ${last.change.activationBlocked}</p>
        `}
      </section>
      ${explanation(last.change)}
    `}
  `
}
