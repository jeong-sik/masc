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
  readonly restart: () => void
  readonly resume: (turn: PlanTurn) => void
}) {
  const { turns, draft, runtime, groups } = props
  const last = turns.at(-1)
  if (!last) return null
  const earlier = turns.slice(0, -1)
  const changes = (change: CheckedPlan) => html`
    <${ConnectionChanges} before=${draft ?? change.patch} ...${change} groups=${groups} />
  `
  return html`
    <details className="pb-plan-history">
      <summary>요청 ${turns.length}건 · ${runtime.model}</summary>
      <ol>
        ${turns.map((turn, index) => html`
          <li key=${index}>
            <strong>내 요청</strong>
            <p>${turn.request}</p>
            ${turn !== last && html`
              <strong>AI 답변</strong>
              <p>${exchange(turn).answer}</p>
              ${turn.kind === 'proposed' && html`
                ${changes(turn.change)}
                <button className="pb-btn" type="button" disabled=${props.disabled || props.writing}
                  onClick=${() => props.resume(turn)}>이 제안부터 이어가기</button>
                <p className="pb-plan-note">이후 문답은 지우고 선택한 제안으로 돌아갑니다.</p>
              `}
            `}
          </li>
        `)}
      </ol>
      <p>런타임 ID <code>${runtime.id}</code></p>
      ${props.revision && html`<p>편집 기준 버전 <code>${props.revision}</code></p>`}
    </details>
    ${last.kind === 'reply' ? html`
      <section aria-label="AI 답변">
        <p role="status" className="pb-plan-answer">${last.message}</p>
        ${latestProposal(earlier) && html`
          <p className="pb-plan-note">새 제안이 없어 직전 제안에서 이어갑니다. 위 요청 목록에서 이전 제안을 다시 볼 수 있습니다.</p>
        `}
      </section>
    ` : html`
      <section className="pb-plan-proposal" aria-label="연결 제안">
        <strong role="status">${last.change.patch.name} · 추가 ${last.change.added.length}개 · 제거 ${last.change.removed.length}개</strong>
        ${earlier.length > 0 && html`<p className="pb-plan-note">창을 열었을 때부터 달라지는 연결을 모두 표시합니다.</p>`}
        ${changes(last.change)}
        <p className="pb-plan-note">${last.change.patch.enabled
          ? '켜진 초안입니다. 저장하면 이후 신호부터 변경한 연결을 사용합니다.'
          : '꺼진 초안입니다. 신호를 받으려면 랙에서 켜고 저장하세요.'}</p>
        ${last.change.activationBlocked && html`
          <p role="alert">지금 켤 수 없습니다. ${last.change.activationBlocked}</p>
        `}
      </section>
      <section aria-label="AI 답변" className="pb-plan-answer">
        <p>${last.change.explanation}</p>
        ${last.change.note && html`<p>${last.change.note}</p>`}
      </section>
    `}
    <button type="button" className="pb-btn pb-btn--quiet pb-plan-restart" disabled=${props.disabled}
      onClick=${props.restart}>내 글만 다시 편집</button>
  `
}
