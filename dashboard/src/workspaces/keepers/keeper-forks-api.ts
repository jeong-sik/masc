import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { getObserverSseInstanceId } from '../../core/observer'
import { isObserverInstance, OBSERVER_INSTANCE_HEADER } from '../../lib/observer-protocol'
import { apiGet } from '../../core/transport'
import { Schema } from '../../lib/wire-schema'

// Tickets and completion sequences are SQLite int64s. Never round a cursor
// through a JS Number, including on the jump to a previous page.
const Serial = Schema.String.pipe(
  Schema.pattern(/^[1-9][0-9]{0,18}$/),
  Schema.filter<string>(s => BigInt(s) <= 9223372036854775807n),
)
const Timestamp = Schema.Finite.pipe(Schema.filter<number>(n => Number.isFinite(new Date(n * 1000).getTime())))
const Time = Schema.NullOr(Timestamp)
const Delay = Schema.NullOr(Schema.Finite.pipe(Schema.nonNegative()))
const Tokens = Schema.NullOr(Schema.NonNegativeInt)
const Key = Schema.NullOr(Schema.String)
const Fork = Schema.Struct({
  fork_id: Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/)),
  ticket: Serial,
  sequence: Schema.NullOr(Serial),
  kind: Schema.Literal('thought', 'panel', 'slack', 'discord'),
  task_id: Key,
  installation: Key,
  ask_id: Key,
  phase: Schema.Literal('awaiting_snapshot', 'waiting', 'running', 'stopping', 'dispatching', 'ready', 'joined'),
  result: Schema.NullOr(Schema.Literal('proposed', 'applied', 'failed', 'handed_back', 'cancelled', 'uncertain')),
  station_state: Schema.NullOr(Schema.Literal('in_review', 'recorded', 'declined')),
  held: Schema.Boolean,
  created_at: Timestamp,
  claim_count: Schema.NonNegativeInt,
  first_claim_at: Time,
  last_claim_at: Time,
  last_returned_at: Time,
  settled_at: Time,
  joined_at: Time,
  last_handoff_error_at: Time,
  created_to_first_claim_s: Delay,
  last_claim_to_settlement_s: Delay,
  handoff_s: Delay,
  retained_draft_usage: Schema.NullOr(Schema.Struct({ input_tokens: Tokens, output_tokens: Tokens })),
  current_trace: Schema.NullOr(Schema.Boolean),
  latest_opening: Schema.NullOr(Schema.Struct({ turn: Schema.String.pipe(Schema.pattern(/^(0|[1-9][0-9]*)$/)), at: Timestamp })),
  observed_turns: Schema.NonNegativeInt,
})

const Snapshot = Schema.Struct({
  schema: Schema.Literal('masc.keeper-forks.dashboard.v1'),
  keeper: Schema.String,
  enrollment: Schema.Literal('enabled', 'paused', 'absent', 'unreadable', 'unbound'),
  configured_slots: Schema.NullOr(Schema.NonNegativeInt),
  journal: Schema.Literal('present', 'absent'),
  outstanding: Schema.Struct({
    total: Schema.NonNegativeInt,
    awaiting_snapshot: Schema.NonNegativeInt,
    waiting: Schema.NonNegativeInt,
    occupied: Schema.NonNegativeInt,
    awaiting_handoff: Schema.NonNegativeInt,
    held_destinations: Schema.NonNegativeInt,
  }),
  view: Schema.Literal('recent', 'outstanding'),
  sampled_at: Timestamp,
  turn_log: Schema.Literal('not_needed', 'complete', 'tail', 'partial', 'unavailable'),
  first_waiting_at: Time,
  rows: Schema.Array(Fork),
  next_before: Schema.NullOr(Serial),
})

export type KeeperFork = Schema.Schema.Type<typeof Fork>
export type ForkSnapshot = Schema.Schema.Type<typeof Snapshot>
export type ForkView = ForkSnapshot['view']

export function isChannelReply(row: KeeperFork): boolean {
  return row.kind === 'slack' || row.kind === 'discord'
}

const parse = Schema.decodeUnknownSync(Snapshot, { onExcessProperty: 'error' })

export function decodeKeeperForks(raw: unknown, keeper: string, view: ForkView, before: string | null): ForkSnapshot {
  const report = parse(raw)
  if (report.keeper !== keeper || report.view !== view) throw new Error('요청한 Keeper와 분기 범위가 다릅니다.')
  const ids = new Set<string>()
  let previous = before
  for (const row of report.rows) {
    const settled = row.phase === 'ready' || row.phase === 'joined'
    if (ids.has(row.fork_id) || (previous !== null && BigInt(row.ticket) >= BigInt(previous))
      || settled !== (row.sequence !== null) || settled !== (row.settled_at !== null)
      || settled !== (row.result !== null) || (row.phase === 'joined') !== (row.joined_at !== null)
      || (row.latest_opening === null) !== (row.observed_turns === 0)
      || (row.latest_opening !== null && (!settled || report.turn_log === 'unavailable' || report.turn_log === 'not_needed'))
      || (isChannelReply(row) && (row.latest_opening !== null || row.observed_turns !== 0
        || row.task_id !== null || row.installation !== null || row.ask_id !== null
        || row.phase === 'awaiting_snapshot' || row.result === 'proposed' || row.result === 'failed'
        // A channel reply never holds its room, not even when its send is unknown.
        || row.held))
      || (!isChannelReply(row) && row.result === 'handed_back')
      || (row.station_state !== null && (row.kind !== 'panel' || row.result !== 'applied'))
      || (view === 'outstanding' && row.joined_at !== null && !row.held)) {
      throw new Error('분기별 기록을 대조할 수 없습니다.')
    }
    ids.add(row.fork_id)
    previous = row.ticket
  }
  if (report.next_before !== null && report.next_before !== report.rows.at(-1)?.ticket) {
    throw new Error('다음 분기의 시작점을 확인할 수 없습니다.')
  }
  return report
}

export function readKeeperForks(keeper: string, view: ForkView, before: string | null, instance: string | null, signal: AbortSignal) {
  const query = new URLSearchParams({ view })
  if (before !== null) query.set('before', before)
  return apiGet(`/api/v1/keepers/${encodeURIComponent(keeper)}/forks?${query}`, {
    signal, cache: 'no-store', timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    headers: instance ? { [OBSERVER_INSTANCE_HEADER]: instance } : undefined,
    decode: (raw, _status, received = null) => {
      const current = getObserverSseInstanceId()
      if (!isObserverInstance(received)) throw new Error('분기 기록의 작업공간을 확인할 수 없습니다.')
      if ((instance !== null && received !== instance) || (current !== null && current !== received)) {
        throw new Error('작업공간이 변경됐습니다.')
      }
      return { report: decodeKeeperForks(raw, keeper, view, before), instance: received }
    },
  })
}
