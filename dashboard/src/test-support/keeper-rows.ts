/** The rows the screens hold for snake_case Keeper fixtures, read through the
 *  mappers of the live GraphQL reads. */
import type { KeeperRosterRelayQuery$data } from '../__generated__/KeeperRosterRelayQuery.graphql'
import type { PulseDataKeepersQuery$data } from '../__generated__/PulseDataKeepersQuery.graphql'
import { mapRelayKeeperRosterPage } from '../workspaces/keepers/keeper-roster-relay'
import type { KeeperRosterItem } from '../workspaces/keepers/types'
import { mapRelayPulseKeepers } from '../workspaces/pulse/pulse-data'
import type { PulseKeeperRow } from '../workspaces/pulse/types'
import { makeKeepersRosterGqlEnvelope } from './keepers-graphql'

type Fixtures = readonly Readonly<Record<string, unknown>>[]

export function keeperRosterRows(keepers: Fixtures): readonly KeeperRosterItem[] {
  const page = makeKeepersRosterGqlEnvelope({ keepers }).data.keepers as unknown
  const mapped = mapRelayKeeperRosterPage(page as KeeperRosterRelayQuery$data['keepers'], 1)
  if (!mapped.ok) throw new Error(mapped.error.message)
  return mapped.value.listing.rows
}

export function pulseKeeperRows(keepers: Fixtures): readonly PulseKeeperRow[] {
  const page = makeKeepersRosterGqlEnvelope({ keepers }).data.keepers as unknown
  const mapped = mapRelayPulseKeepers(page as PulseDataKeepersQuery$data['keepers'])
  if (!mapped.ok) throw new Error(mapped.error.message)
  return mapped.value
}
