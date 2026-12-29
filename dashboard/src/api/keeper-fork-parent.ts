import { graphql } from 'relay-runtime'
import type { KeeperForkParentAccessQuery } from '../__generated__/KeeperForkParentAccessQuery.graphql'
import { authSession, canAccessAdmin, sessionEpoch } from '../core/auth'
import { getObserverSseInstanceId } from '../core/observer'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { apiGet } from '../core/transport'
import { isObserverInstance, OBSERVER_INSTANCE_HEADER } from '../lib/observer-protocol'
import { Schema } from '../lib/wire-schema'
import { canAdminOperatorKeeper } from '../workspaces/keepers/keeper-access'

// Reading a turn is not sufficient to read an operator's private fork
// records. Ask for this Keeper only. The HTTP handler authorizes it again.
const query = graphql`
  query KeeperForkParentAccessQuery($keeper: String!) {
    keepers(name: $keeper) {
      observerInstanceId
      members {
        name
        observation {
          __typename
          ... on KeeperRosterReady { ownership { kind } }
        }
      }
    }
  }
`

const ticket = Schema.String.pipe(
  Schema.pattern(/^[1-9][0-9]{0,18}$/),
  Schema.filter<string>(raw => BigInt(raw) <= 9223372036854775807n),
)
const time = Schema.Finite.pipe(Schema.filter<number>(n => Number.isFinite(new Date(n * 1000).getTime())))
const maybe = Schema.NullOr(time)
const entry = Schema.Struct({
  ticket, phase: Schema.Literal('waiting', 'running', 'stopping', 'dispatching', 'ready', 'joined'),
  result: Schema.NullOr(Schema.Literal('proposed', 'applied', 'failed', 'cancelled', 'uncertain')),
  created_at: time, claim_count: Schema.NonNegativeInt, last_claim_at: maybe, settled_at: maybe, joined_at: maybe,
  observed_turns: Schema.NonNegativeInt,
  first_opening: Schema.NullOr(Schema.Struct({
    turn: Schema.String.pipe(Schema.pattern(/^(0|[1-9][0-9]*)$/)), at: time,
  })),
})
const report = Schema.Struct({
  schema: Schema.Literal('masc.keeper-turn-forks.v1'), keeper: Schema.String, turn_ref: Schema.String,
  journal: Schema.Literal('present', 'absent'),
  turn_log: Schema.Literal('not_needed', 'complete', 'tail', 'partial', 'unavailable'),
  rows: Schema.Array(entry), next_before: Schema.NullOr(ticket),
})
const parse = Schema.decodeUnknownSync(report, { onExcessProperty: 'error' })
export type ForkIntake = Schema.Schema.Type<typeof entry>
export type ParentForks = Schema.Schema.Type<typeof report>

export function decodeParentForks(raw: unknown, keeper: string, turn: string, before: string | null) {
  const page = parse(raw)
  if (page.keeper !== keeper || page.turn_ref !== turn || page.rows.length > 32
    || (page.journal === 'absent' && page.rows.length)
    || (page.next_before !== null && page.next_before !== page.rows.at(-1)?.ticket)) {
    throw new Error('분기 기록의 범위를 확인할 수 없습니다.')
  }
  let cursor = before
  for (const row of page.rows) {
    const settled = row.phase === 'ready' || row.phase === 'joined'
    if ((cursor !== null && BigInt(row.ticket) >= BigInt(cursor))
      || (row.claim_count === 0) !== (row.last_claim_at === null)
      || settled !== (row.settled_at !== null) || settled !== (row.result !== null)
      || (row.phase === 'joined') !== (row.joined_at !== null)
      || (row.first_opening === null) !== (row.observed_turns === 0)
      || (row.first_opening && (!settled || page.turn_log === 'not_needed' || page.turn_log === 'unavailable'
        || !Number.isSafeInteger(Number(row.first_opening.turn))))) {
      throw new Error('분기 진행 기록이 일치하지 않습니다.')
    }
    cursor = row.ticket
  }
  return page
}

type Page = { readonly value: ParentForks; readonly instance: string }
export async function readParentForks(keeper: string, turn: string, before: string | null,
  pinned: string | null, signal: AbortSignal): Promise<Page | null> {
  if (signal.aborted || !canAccessAdmin(authSession.value)) return null
  const epoch = sessionEpoch.value
  const initial = getObserverSseInstanceId()
  const scope = await fetchRelaySnapshot<KeeperForkParentAccessQuery>(query, { keeper }, { signal, privateVariables: true })
  if (!scope.ok || signal.aborted || epoch !== sessionEpoch.value) return null
  const roster = scope.value.keepers
  const first = roster.members[0]
  const instance = roster.observerInstanceId
  const current = () => getObserverSseInstanceId()
  const sameInstance = (value: string | null) => value === null || value === instance
  if (!isObserverInstance(instance) || !sameInstance(pinned) || !sameInstance(initial) || !sameInstance(current())
    || roster.members.length !== 1 || first?.name !== keeper
    || first.observation.__typename !== 'KeeperRosterReady' || first.observation.ownership.kind !== 'OPERATOR'
    || !canAdminOperatorKeeper({ kind: 'operator' }, authSession.value)) return null
  const params = new URLSearchParams({ view: 'parent', turn_ref: turn })
  if (before !== null) params.set('before', before)
  const response = await apiGet<ParentForks>(`/api/v1/keepers/${encodeURIComponent(keeper)}/forks?${params}`, {
    signal, cache: 'no-store', headers: { [OBSERVER_INSTANCE_HEADER]: instance },
    decode: (raw, _status, received) => {
      if (received !== instance || !sameInstance(current())) throw new Error('작업 공간이 바뀌었습니다.')
      return decodeParentForks(raw, keeper, turn, before)
    },
  })
  if (!response.ok || signal.aborted || epoch !== sessionEpoch.value || !sameInstance(current())
    || !canAccessAdmin(authSession.value)) return null
  return { value: response.value, instance }
}
