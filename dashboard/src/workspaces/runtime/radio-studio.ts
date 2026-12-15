/** Private operator surface. The only addresses here come from the installation. */
import { Schema } from '../../lib/wire-schema'
import type { RadioVoiceSession } from './radio-voices'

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
    || state.turns.some((turn, i, turns) => (turn.decision === 'pass') !== (turn.text === null)
      || (turn.decision !== 'speak' && turn.backchannel !== null)
      || (i > 0 && turns[i - 1]!.id >= turn.id))
    || (state.before !== null && state.turns[0]?.id !== state.before)
    || (state.next_after_role !== null && state.ports.at(-1)?.role !== state.next_after_role)) {
    throw new Error('청음실의 역할 또는 발언 순서가 바뀌었습니다. 다시 읽어 주세요.')
  }
  return state
}

export async function runStudio(session: RadioVoiceSession, command: StudioCommand): Promise<StudioState> {
  const first = parseStudio(await session.studio(command))
  const ports = [...first.ports]
  let cursor = first.next_after_role
  while (cursor) {
    // Follow-on pages always use a read, including after starting a paid Keeper turn.
    const page = parseStudio(await session.studio({ action: 'status', after_role: cursor }))
    if (page.revision !== first.revision || !page.ports.length || page.ports[0]!.role <= cursor
      || (page.next_after_role !== null && page.next_after_role <= cursor)) {
      throw new Error('역할을 읽는 동안 대화가 바뀌었습니다. 다시 읽어 주세요.')
    }
    ports.push(...page.ports)
    cursor = page.next_after_role
  }
  if (new Set(ports.map(p => p.role)).size !== ports.length) throw new Error('역할 목록이 일치하지 않습니다.')
  return { ...first, ports, next_after_role: null }
}

export function prependTurns(current: StudioState, older: StudioState): StudioState {
  if (current.revision !== older.revision || !current.before || !older.turns.length
    || older.turns.at(-1)!.id >= current.before) {
    throw new Error('다른 시점의 대화입니다. 최신 내용부터 다시 읽어 주세요.')
  }
  return { ...current, before: older.before, turns: [...older.turns, ...current.turns] }
}
