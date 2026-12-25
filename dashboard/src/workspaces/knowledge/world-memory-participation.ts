import { type WorldClaimRow } from './types'
import { asNonEmptyString } from '../../lib/json-coerce'

/** Index Keeper participation recorded on the visible World Memory claims. */
export function indexWorldMemoryParticipation(claims: readonly WorldClaimRow[]): {
  keepers: readonly { id: string; claimCount: number }[]
  byClaim: ReadonlyMap<string, ReadonlySet<string>>
  byKeeper: ReadonlyMap<string, ReadonlySet<string>>
} {
  const byClaim = new Map<string, Set<string>>()
  for (const claim of claims) {
    let keepers = byClaim.get(claim.claimId)
    if (keepers === undefined) {
      keepers = new Set()
      byClaim.set(claim.claimId, keepers)
    }
    for (const rawId of claim.supportingKeepers) {
      const id = asNonEmptyString(rawId)
      if (id !== null) keepers.add(id)
    }
    const provenance = claim.provenance
    const proposals = !provenance ? [] : provenance.kind === 'proposed_by' ? [provenance] : provenance.proposals
    for (const proposal of proposals) {
      const id = asNonEmptyString(proposal.keeperId)
      if (id !== null) keepers.add(id)
    }
  }

  const byKeeper = new Map<string, Set<string>>()
  for (const [claimId, keepers] of byClaim) {
    for (const id of keepers) {
      const claimIds = byKeeper.get(id)
      if (claimIds) claimIds.add(claimId)
      else byKeeper.set(id, new Set([claimId]))
    }
  }

  const keepers = Array.from(byKeeper, ([id, claimIds]) => ({ id, claimCount: claimIds.size }))
  keepers.sort((left, right) => left.id.localeCompare(right.id))
  return { keepers, byClaim, byKeeper }
}
