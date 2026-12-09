/**
 * The patches `Lanes -> 목록` names on its lane cards, read with only the fields a chip and the touch
 * test need (`lane-patch-reach.ts`), plus the flag that offers AI covers in the head picker.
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
import type { PatchReachFields } from './lane-patch-reach'
import type { PatchbayPatch, PatchbayRefusedFile } from './patchbay-model'
import { getPatchbayEnvironment } from './patchbay-relay'

/** A patch as a lane card names it. A whole `PatchbayPatch` from the rack is one too. */
export type LanePatchLink = Pick<PatchbayPatch, 'id' | 'name' | 'enabled' | 'archetype'> & PatchReachFields

export interface LanePatchLinks {
  readonly patches: readonly LanePatchLink[]
  /** Patch files the server could not read, and the folder itself when it could not list it. */
  readonly refused: readonly Pick<PatchbayRefusedFile, 'idOrFile' | 'reason'>[]
  readonly aiCoverAvailable: boolean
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
          fromJack
          toJack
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

export async function readLanePatchLinks(signal: AbortSignal): Promise<Result<LanePatchLinks, ApiError>> {
  const res = await fetchRelayQuery<LanesPatchLinksQuery>(lanesPatchLinksQuery, {}, {
    signal,
    environment: getPatchbayEnvironment(),
  })
  if (!res.ok) return res
  const patches: LanePatchLink[] = []
  for (const patch of res.value.patchbay.patches) {
    const archetype = decodeArchetype(patch.archetype)
    if (!archetype.ok) {
      return err({ kind: 'decode', status: 200, code: 'decode_failed', message: archetype.error, retryable: false })
    }
    patches.push({
      id: patch.id,
      name: patch.name,
      enabled: patch.enabled,
      archetype: archetype.value,
      mounted: [...patch.mounted],
      cables: patch.cables.map((cable) => ({ fromJack: cable.fromJack, toJack: cable.toJack })),
    })
  }
  const refused = res.value.patchbay.refusedPatches.map((file) => ({ idOrFile: file.idOrFile, reason: file.reason }))
  return ok({ patches, refused, aiCoverAvailable: res.value.patchbay.aiCoverAvailable })
}
