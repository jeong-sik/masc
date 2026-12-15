/** Private operator surface. The only addresses here come from the installation. */
import { Schema } from '../../lib/wire-schema'

const text = Schema.NonEmptyString
const token = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const role = Schema.Struct({ role: text, label: text, output: text, installed: Schema.Boolean })
const plan = Schema.Union(
  Schema.Struct({ mode: Schema.Literal('independent'), role: text, auto_followup: Schema.Boolean }),
  Schema.Struct({ mode: Schema.Literal('direct') }),
)
const waiting = Schema.Struct({
  task: Schema.Literal('contribute', 'review', 'revise', 'redirect'),
  role: text, delivery_id: Schema.NullOr(token), state: Schema.Literal('pending', 'retained', 'failed', 'changed', 'operator'),
})
const contribution = {
  id: Schema.NonNegativeInt, role: text, actor: text, decision: Schema.Literal('speak', 'note', 'pass'),
  text: Schema.NullOr(text), next_role: Schema.NullOr(text),
  backchannel: Schema.NullOr(Schema.Struct({ text, at_ms: Schema.NonNegativeInt })),
}
const entry = Schema.Struct(contribution)
const review = Schema.Struct({
  ...contribution,
  previous_id: Schema.NullOr(Schema.NonNegativeInt),
  reviewer: Schema.NullOr(text),
  verdict: Schema.NullOr(Schema.Literal('approve', 'revise', 'hold', 'redirect', 'withdrawn')),
  redirect_role: Schema.NullOr(text),
  redirect_turn_id: Schema.NullOr(Schema.NonNegativeInt),
  feedback: Schema.NullOr(text),
  turn_id: Schema.NullOr(Schema.NonNegativeInt),
})
const snapshot = Schema.Struct({
  review: Schema.NullOr(plan), reviews: Schema.Array(review), before_review: Schema.NullOr(Schema.NonNegativeInt),
  revision: token, studio_id: Schema.NullOr(token), topic: Schema.NullOr(text), handoff: Schema.Boolean,
  pending: Schema.NullOr(waiting), ports: Schema.Array(role), next_after_role: Schema.NullOr(text),
  turns: Schema.Array(entry), before: Schema.NullOr(Schema.NonNegativeInt),
})

export type StudioPlan = Schema.Schema.Type<typeof plan>
export type StudioState = Schema.Schema.Type<typeof snapshot>
export type StudioTurn = Schema.Schema.Type<typeof entry>
export type StudioCommand =
  | { action: 'status'; before?: number; after_role?: string; before_review?: number }
  | { action: 'start'; topic: string; revision: string; role: string; handoff: boolean; review: StudioPlan }
  | { action: 'invite'; revision: string; role: string; handoff: boolean }
  | { action: 'stop'; studio_id: string }
  | { action: 'follow_up' | 'clear'; revision: string }

export function parseStudio(value: unknown): StudioState {
  const result = Schema.decodeUnknownResult(snapshot, { onExcessProperty: 'error' })(value)
  if (!result.ok) throw new Error('청음실 응답 형식을 확인해 주세요.')
  const state = result.value
  if ((state.studio_id === null) !== (state.topic === null)
    || (!state.studio_id && (state.pending || state.turns.length || state.review || state.reviews.length))
    || (state.review?.mode === 'direct' && state.reviews.length > 0)
    || (state.pending?.state === 'operator' && (state.review?.mode !== 'independent'
      || state.review.auto_followup || state.pending.delivery_id !== null
      || (state.pending.task !== 'revise' && state.pending.task !== 'redirect')))
    || (state.pending && state.pending.state !== 'operator' && state.pending.state !== 'changed'
      && state.pending.delivery_id === null)
    || (state.pending?.task === 'review' && (state.review?.mode !== 'independent'
      || state.review.role !== state.pending.role))
    || state.reviews.some((r, i, rows) => !Number.isSafeInteger(r.id) || r.id < 1
      || (r.verdict === 'approve') !== (r.turn_id !== null)
      || (r.verdict === 'redirect') !== (r.redirect_role !== null)
      || (r.redirect_turn_id !== null && (r.verdict !== 'redirect' || !Number.isSafeInteger(r.redirect_turn_id)
        || r.redirect_turn_id < 1))
      || (r.verdict !== null && r.verdict !== 'withdrawn' && (!r.reviewer || r.reviewer === r.actor))
      || (i > 0 && rows[i - 1]!.id <= r.id))
    || (state.before_review !== null && state.reviews.at(-1)?.id !== state.before_review)
    || state.ports.some((port, i, ports) => i > 0 && port.role <= ports[i - 1]!.role)
    || state.turns.some((turn, i, turns) => !Number.isSafeInteger(turn.id) || turn.id < 1
      || (turn.decision === 'pass') !== (turn.text === null)
      || (turn.decision !== 'speak' && turn.backchannel !== null)
      || (i > 0 && turns[i - 1]!.id >= turn.id))
    || (state.before !== null && state.turns[0]?.id !== state.before)
    || (state.next_after_role !== null && state.ports.at(-1)?.role !== state.next_after_role)) {
    throw new Error('청음실의 역할 또는 발언 순서가 바뀌었습니다. 다시 읽어 주세요.')
  }
  return state
}

// Reading a large role catalog is independent of retaining a confirmed stop handle.
// A status poll can advance delivery without changing the take or its loaded pages.
export function updateStudio(current: StudioState | null, command: StudioCommand, value: unknown): StudioState {
  const page = parseStudio(value)
  if (command.action !== 'status') return page
  if (!current || current.revision !== page.revision || current.studio_id !== page.studio_id) {
    if (command.before || command.after_role || command.before_review) throw new Error('대화가 바뀌었습니다. 최신 내용부터 다시 읽어 주세요.')
    return page
  }
  const next = { ...current, pending: page.pending }
  if (command.before_review) {
    if (command.before_review !== current.before_review || !page.reviews.length || page.reviews[0]!.id >= command.before_review) {
      throw new Error('검수 기록이 바뀌었습니다. 최신 기록부터 다시 읽어 주세요.')
    }
    return { ...next, before_review: page.before_review, reviews: [...current.reviews, ...page.reviews] }
  }
  if (command.after_role) {
    if (command.after_role !== current.next_after_role || !page.ports.length || page.ports[0]!.role <= command.after_role) {
      throw new Error('다음 역할 목록이 일치하지 않습니다.')
    }
    return { ...next, ports: [...current.ports, ...page.ports], next_after_role: page.next_after_role }
  }
  if (command.before) {
    if (current.before !== command.before || !page.turns.length || page.turns.at(-1)!.id >= command.before) {
      throw new Error('이전 기록의 순서가 일치하지 않습니다.')
    }
    return { ...next, before: page.before, turns: [...page.turns, ...current.turns] }
  }
  return next
}
