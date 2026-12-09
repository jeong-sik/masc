/**
 * The patches `Lanes -> 목록` names on its lane cards, read with only the fields a chip, the touch
 * test and a card's cable rows need (`lane-patch-reach.ts`), plus the flag that offers AI covers in the
 * head picker.
 *
 * `Query.patchbay` builds its whole snapshot on the server whatever a query selects; asking for less
 * shortens the answer, not the server's work.
 */

import { graphql } from 'relay-runtime'
import type { LanesPatchLinksQuery } from '../../__generated__/LanesPatchLinksQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type { LaneArchetype } from './lane-identity'
import type { PatchbayCable, PatchbayPatch, PatchbayRefusedFile, PatchbayWakeMode } from './patchbay-model'
import { getPatchbayEnvironment } from './patchbay-relay'

/** A cable as a lane card draws it. A whole `PatchbayCable` from the rack is one too. */
export type LaneCableFields = Pick<
  PatchbayCable,
  'id' | 'fromJack' | 'toJack' | 'wake' | 'lastFiredAt' | 'lastSubjectKey'
> & {
  /**
   * The server's hint that the cable may ring: false when it finds nothing that can ring it now, while a
   * cable it answers true for may still stay silent. Absent on a cable the rack handed over, whose read
   * does not ask.
   */
  readonly fromJackProduced?: boolean
}

/**
 * A patch as a lane card names it: what a chip shows, and what the touch test reads (`PatchReachFields`).
 * A whole `PatchbayPatch` from the rack is one too.
 */
export type LanePatchLink = Pick<PatchbayPatch, 'id' | 'name' | 'enabled' | 'archetype' | 'mounted'> & {
  readonly cables: readonly LaneCableFields[]
}

export interface LanePatchLinks {
  readonly patches: readonly LanePatchLink[]
  /** Patch files the server could not read, and the folder itself when it could not list it. */
  readonly refused: readonly Pick<PatchbayRefusedFile, 'idOrFile' | 'reason'>[]
  readonly aiCoverAvailable: boolean
  /**
   * Why the server could not read the record of what each cable last fired for; null when it read the
   * record or there is none yet. With an error every cable answers as never fired, which then says nothing.
   */
  readonly firingsError: string | null
}

const lanesPatchLinksQuery = graphql`
  query LanesPatchLinksQuery {
    patchbay {
      aiCoverAvailable
      refusedPatches {
        idOrFile
        reason
      }
      patches {
        id
        name
        enabled
        archetype
        mounted
        cables {
          id
          fromJack
          fromJackProduced
          toJack
          wake
          lastSubjectKey
          lastFiredAt
        }
      }
      state {
        __typename
        ... on PatchbayStateAbsent {
          absent
        }
        ... on PatchbayStateLoaded {
          loaded
        }
        ... on PatchbayStateMalformed {
          detail
        }
        ... on PatchbayStateUnreadable {
          detail
        }
      }
    }
  }
`

type WireArchetype = LanesPatchLinksQuery['response']['patchbay']['patches'][number]['archetype']

function decodeArchetype(raw: WireArchetype): Result<LaneArchetype | null, string> {
  switch (raw) {
    case null:
    case undefined:
      return ok(null)
    case 'GOAL':
      return ok('goal')
    case 'PIPELINE':
      return ok('pipeline')
    case 'WATCH':
      return ok('watch')
    case 'SOLO':
      return ok('solo')
    default:
      return err(`Unknown PatchbayLaneArchetype: ${raw}`)
  }
}

type WireWake = LanesPatchLinksQuery['response']['patchbay']['patches'][number]['cables'][number]['wake']

function decodeWake(raw: WireWake): Result<PatchbayWakeMode, string> {
  switch (raw) {
    case 'NOW':
    case 'AT_TICK':
    case 'CARRY':
      return ok(raw)
    default:
      return err(`Unknown PatchbayWakeMode: ${raw}`)
  }
}

type WireState = LanesPatchLinksQuery['response']['patchbay']['state']

function decodeFiringsError(state: WireState): Result<string | null, string> {
  switch (state.__typename) {
    case 'PatchbayStateMalformed':
    case 'PatchbayStateUnreadable':
      return ok(state.detail)
    case 'PatchbayStateAbsent':
    case 'PatchbayStateLoaded':
      return ok(null)
    default:
      return err(`Unknown PatchbayStateRead: ${state.__typename}`)
  }
}

export async function readLanePatchLinks(signal: AbortSignal): Promise<Result<LanePatchLinks, ApiError>> {
  const res = await fetchRelayQuery<LanesPatchLinksQuery>(lanesPatchLinksQuery, {}, {
    signal,
    environment: getPatchbayEnvironment(),
  })
  if (!res.ok) return res
  const decodeFailed = (message: string): Result<LanePatchLinks, ApiError> =>
    err({ kind: 'decode', status: 200, code: 'decode_failed', message, retryable: false })
  const patches: LanePatchLink[] = []
  for (const patch of res.value.patchbay.patches) {
    const archetype = decodeArchetype(patch.archetype)
    if (!archetype.ok) return decodeFailed(archetype.error)
    const cables: LaneCableFields[] = []
    for (const cable of patch.cables) {
      const wake = decodeWake(cable.wake)
      if (!wake.ok) return decodeFailed(wake.error)
      cables.push({
        id: cable.id,
        fromJack: cable.fromJack,
        fromJackProduced: cable.fromJackProduced,
        toJack: cable.toJack,
        wake: wake.value,
        lastSubjectKey: cable.lastSubjectKey ?? null,
        lastFiredAt: cable.lastFiredAt ?? null,
      })
    }
    patches.push({
      id: patch.id,
      name: patch.name,
      enabled: patch.enabled,
      archetype: archetype.value,
      mounted: [...patch.mounted],
      cables,
    })
  }
  const refused = res.value.patchbay.refusedPatches.map((file) => ({ idOrFile: file.idOrFile, reason: file.reason }))
  const firingsError = decodeFiringsError(res.value.patchbay.state)
  if (!firingsError.ok) return decodeFailed(firingsError.error)
  return ok({
    patches,
    refused,
    aiCoverAvailable: res.value.patchbay.aiCoverAvailable,
    firingsError: firingsError.value,
  })
}
