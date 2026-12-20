/**
 * GraphQL Relay reader for `Query.keeperForksFleet`.
 */

import { graphql } from 'relay-runtime'
import type {
  KeeperForkView as RelayKeeperForkView,
  KeeperForksFleetRelayQuery,
} from '../../__generated__/KeeperForksFleetRelayQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'

export type KeeperForkFleetView = Exclude<RelayKeeperForkView, '%future added value'>

export interface KeeperForkFleetRow {
  readonly forkId: string
  readonly ticket: string
  readonly sequence: string | null
  readonly kind: string
  readonly phase: string
  readonly result: string | null
  readonly taskId: string | null
  readonly installation: string | null
  readonly held: boolean
  readonly createdAt: number
  readonly settledAt: number | null
  readonly joinedAt: number | null
  readonly claimCount: number
}

export interface KeeperForkFleetKeeperSummary {
  readonly keeper: string
  readonly journal: string
  readonly occupied: number
  readonly waiting: number
  readonly awaitingSnapshot: number
  readonly awaitingHandoff: number
  readonly heldDestinations: number
  readonly totalOutstanding: number
  readonly firstWaitingAt: number | null
  readonly rows: readonly KeeperForkFleetRow[]
}

export interface KeeperForksFleetSnapshot {
  readonly sampledAt: number
  readonly totalOccupied: number
  readonly totalWaiting: number
  readonly totalAwaitingHandoff: number
  readonly totalHeldDestinations: number
  readonly keepers: readonly KeeperForkFleetKeeperSummary[]
  readonly degradedKeepers: readonly string[]
}

const keeperForksFleetRelayQuery = graphql`
  query KeeperForksFleetRelayQuery(
    $keeper: String
    $view: KeeperForkView
    $limitPerKeeper: Int
  ) {
    keeperForksFleet(
      keeper: $keeper
      view: $view
      limitPerKeeper: $limitPerKeeper
    ) {
      sampledAt
      totalOccupied
      totalWaiting
      totalAwaitingHandoff
      totalHeldDestinations
      keepers {
        keeper
        journal
        occupied
        waiting
        awaitingSnapshot
        awaitingHandoff
        heldDestinations
        totalOutstanding
        firstWaitingAt
        rows {
          forkId
          ticket
          sequence
          kind
          phase
          result
          taskId
          installation
          held
          createdAt
          settledAt
          joinedAt
          claimCount
        }
      }
      degradedKeepers
    }
  }
`

function expectNonNegInt(value: unknown, field: string): number {
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) {
    throw new Error(`${field} 는 0 이상의 정수여야 합니다.`)
  }
  return value
}

export interface FetchKeeperForksFleetArgs {
  readonly keeper?: string | null
  readonly view?: KeeperForkFleetView
  readonly limitPerKeeper?: number
}

export async function fetchKeeperForksFleetRelay(
  args: FetchKeeperForksFleetArgs,
  opts: FetchRelayQueryOptions,
): Promise<Result<KeeperForksFleetSnapshot, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperForksFleetRelayQuery>(
    keeperForksFleetRelayQuery,
    {
      keeper: args.keeper && args.keeper.trim() !== '' ? args.keeper.trim() : null,
      view: args.view ?? 'RECENT',
      limitPerKeeper: args.limitPerKeeper ?? 8,
    },
    opts,
  )
  if (!res.ok) return res
  try {
    const fleet = res.value.keeperForksFleet
    if (fleet == null) {
      throw new Error('keeperForksFleet 응답 필드가 없습니다. 서버 버전을 확인해 주세요.')
    }
    const keepers: KeeperForkFleetKeeperSummary[] = fleet.keepers.map((k, idx) => ({
      keeper: k.keeper,
      journal: k.journal,
      occupied: expectNonNegInt(k.occupied, `keeperForksFleet.keepers[${idx}].occupied`),
      waiting: expectNonNegInt(k.waiting, `keeperForksFleet.keepers[${idx}].waiting`),
      awaitingSnapshot: expectNonNegInt(k.awaitingSnapshot, `keeperForksFleet.keepers[${idx}].awaitingSnapshot`),
      awaitingHandoff: expectNonNegInt(k.awaitingHandoff, `keeperForksFleet.keepers[${idx}].awaitingHandoff`),
      heldDestinations: expectNonNegInt(k.heldDestinations, `keeperForksFleet.keepers[${idx}].heldDestinations`),
      totalOutstanding: expectNonNegInt(k.totalOutstanding, `keeperForksFleet.keepers[${idx}].totalOutstanding`),
      firstWaitingAt: k.firstWaitingAt ?? null,
      rows: k.rows.map((r, rIdx) => ({
        forkId: r.forkId,
        ticket: r.ticket,
        sequence: r.sequence ?? null,
        kind: r.kind,
        phase: r.phase,
        result: r.result ?? null,
        taskId: r.taskId ?? null,
        installation: r.installation ?? null,
        held: r.held,
        createdAt: r.createdAt,
        settledAt: r.settledAt ?? null,
        joinedAt: r.joinedAt ?? null,
        claimCount: expectNonNegInt(r.claimCount, `keeperForksFleet.keepers[${idx}].rows[${rIdx}].claimCount`),
      })),
    }))
    return ok({
      sampledAt: fleet.sampledAt,
      totalOccupied: expectNonNegInt(fleet.totalOccupied, 'keeperForksFleet.totalOccupied'),
      totalWaiting: expectNonNegInt(fleet.totalWaiting, 'keeperForksFleet.totalWaiting'),
      totalAwaitingHandoff: expectNonNegInt(fleet.totalAwaitingHandoff, 'keeperForksFleet.totalAwaitingHandoff'),
      totalHeldDestinations: expectNonNegInt(fleet.totalHeldDestinations, 'keeperForksFleet.totalHeldDestinations'),
      keepers,
      degradedKeepers: [...fleet.degradedKeepers],
    })
  } catch (error) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: error instanceof Error ? error.message : 'Fork·Walk 플릿 스냅샷을 해석할 수 없습니다.',
      retryable: false,
    })
  }
}
