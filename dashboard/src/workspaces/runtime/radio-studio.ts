/** Private operator surface. The only addresses here come from the installation. */
import { Schema } from '../../lib/wire-schema'

const text = Schema.NonEmptyString
const token = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const role = Schema.Struct({ role: text, label: text, output: text, installed: Schema.Boolean })
const waiting = Schema.Struct({
  role: text, delivery_id: token, state: Schema.Literal('pending', 'retained', 'failed', 'changed'),
})
const entry = Schema.Struct({
  id: Schema.NonNegativeInt, role: text, actor: text, decision: Schema.Literal('speak', 'note', 'pass'),
  text: Schema.NullOr(text), next_role: Schema.NullOr(text),
  backchannel: Schema.NullOr(Schema.Struct({ text, at_ms: Schema.NonNegativeInt })),
})
const snapshot = Schema.Struct({
  revision: token, studio_id: Schema.NullOr(token), topic: Schema.NullOr(text), handoff: Schema.Boolean,
  pending: Schema.NullOr(waiting), ports: Schema.Array(role), next_after_role: Schema.NullOr(text),
  turns: Schema.Array(entry), before: Schema.NullOr(Schema.NonNegativeInt),
})

export type StudioState = Schema.Schema.Type<typeof snapshot>
export type StudioTurn = Schema.Schema.Type<typeof entry>
export type StudioCommand =
  | { action: 'status'; before?: number; after_role?: string }
  | { action: 'start'; topic: string; revision: string; role: string; handoff: boolean }
  | { action: 'invite'; revision: string; role: string; handoff: boolean }
  | { action: 'stop'; studio_id: string }
  | { action: 'clear'; revision: string }

export function parseStudio(value: unknown): StudioState {
  const result = Schema.decodeUnknownResult(snapshot, { onExcessProperty: 'error' })(value)
  if (!result.ok) throw new Error('청음실 응답 형식을 확인해 주세요.')
  const state = result.value
  if ((state.studio_id === null) !== (state.topic === null)
    || (!state.studio_id && (state.pending || state.turns.length))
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
    if (command.before || command.after_role) throw new Error('대화가 바뀌었습니다. 최신 내용부터 다시 읽어 주세요.')
    return page
  }
  const next = { ...current, pending: page.pending }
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
