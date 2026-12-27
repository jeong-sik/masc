/** Only the open sheet owns the dialogue. A plain answer can clarify the
 * last proposal, but cannot stand in for a new checked proposal. */
import { html } from '../../lib/html'
import type { PlanExchange, PlanRequest, PlanRuntime } from '../../api/patchbay-plan-wire'
import type { PatchbayPatch } from '../../patchbay/patchbay-model'
import type { CheckedPlan } from './patchbay-plan'
import { ConnectionChanges } from './patchbay-plan-diff'

export type PlanTurn = { readonly request: string } & (
  | { readonly kind: 'reply'; readonly message: string }
  | { readonly kind: 'proposed'; readonly change: CheckedPlan }
)

function exchange(turn: PlanTurn): PlanExchange {
  const answer = turn.kind === 'reply' ? turn.message
    : [turn.change.explanation, turn.change.note].filter((part) => part !== null).join('\n\n')
  return { request: turn.request, answer }
}

function latestProposal(turns: readonly PlanTurn[]): CheckedPlan | null {
  for (let index = turns.length - 1; index >= 0; index--) {
    const turn = turns[index]
    if (turn?.kind === 'proposed') return turn.change
  }
  return null
}

export function followUp(turns: readonly PlanTurn[]): NonNullable<PlanRequest['followUp']> {
  return { history: turns.map(exchange), proposalToml: latestProposal(turns)?.patch.toml ?? null }
}

/** Closing or switching accounts must not attach a model's words to the
 * next request. Keep the person's own text editable, including unsent input. */
export function writtenPlan(turns: readonly PlanTurn[], text: string): string {
  return [...turns.map((turn) => turn.request), ...(text.trim() ? [text] : [])].join('\n\n')
}

export function PlanConversation(props: {
  readonly turns: readonly PlanTurn[]
  readonly draft: PatchbayPatch | null
  readonly groups: ReadonlyMap<string, string>
  readonly runtime: PlanRuntime
  readonly revision: string | null
  readonly disabled: boolean
  readonly writing: boolean
  readonly historyOpen: boolean
  readonly openHistory: () => void
  readonly resume: (turn: PlanTurn) => void
}) {
  const { turns, draft, runtime, groups } = props
  const last = turns.at(-1)
  if (!last) return null
  const earlier = turns.slice(0, -1)
  const changes = (change: CheckedPlan) => html`
    <${ConnectionChanges} before=${draft ?? change.patch} ...${change} groups=${groups} />
  `
  if (props.historyOpen) return html`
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
                onClick=${() => props.resume(turn)}>이 제안부터 이어가기</button>
              <p className="pb-plan-note">${props.writing
                ? '돌아가서 작성 중인 글을 보내거나 비워 주세요.'
                : '이후 문답은 지우고 선택한 제안으로 돌아갑니다.'}</p>
            `}
          </li>
        `)}
      </ol>
      <p>런타임 ID <code>${runtime.id}</code></p>
      ${props.revision && html`<p>편집 기준 버전 <code>${props.revision}</code></p>`}
    </section>
  `
  return html`
    <button type="button" className="pb-btn pb-plan-log" onClick=${props.openHistory}
      disabled=${props.disabled}>대화 기록 · 요청 ${turns.length}건 · ${runtime.model}</button>
    ${last.kind === 'reply' ? html`
      <section aria-label="AI 답변">
        <p role="status" className="pb-plan-answer">${last.message}</p>
        ${latestProposal(earlier) && html`
          <p className="pb-plan-note">직전 제안에서 이어갑니다. 대화 기록에서 이전 제안으로 돌아갈 수 있습니다.</p>
        `}
      </section>
    ` : html`
      <section className="pb-plan-proposal" aria-label="연결 제안">
        <strong role="status">${last.change.patch.name} · 전체 변경 · 추가 ${last.change.added.length}개 · 제거 ${last.change.removed.length}개</strong>
        ${changes(last.change)}
        <p className="pb-plan-note">${last.change.patch.enabled
          ? '켜짐 · 저장하면 다음 신호부터 적용됩니다.'
          : '꺼짐 · 랙에서 켜고 저장해야 전달됩니다.'}</p>
        ${last.change.activationBlocked && html`
          <p role="alert">지금 켤 수 없습니다. ${last.change.activationBlocked}</p>
        `}
      </section>
      <section aria-label="AI 답변" className="pb-plan-answer">
        <p>${last.change.explanation}</p>
        ${last.change.note && html`<p>${last.change.note}</p>`}
      </section>
    `}
  `
}
