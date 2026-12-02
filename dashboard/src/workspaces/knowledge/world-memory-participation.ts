import { asNonEmptyString, type WorldClaimRow } from './types'

/** Index Keeper participation recorded on the visible World Memory claims. */
export function indexWorldMemoryParticipation(claims: readonly WorldClaimRow[]): {
  keepers: readonly { id: string; claimCount: number }[]
  byClaim: ReadonlyMap<string, ReadonlySet<string>>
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
    if (claim.provenance?.kind === 'proposed_by') {
      const id = asNonEmptyString(claim.provenance.keeperId)
      if (id !== null) keepers.add(id)
    }
  }

  const claimCounts = new Map<string, number>()
  for (const keepers of byClaim.values()) {
    for (const id of keepers) {
      claimCounts.set(id, (claimCounts.get(id) ?? 0) + 1)
    }
  }

  const keepers = Array.from(claimCounts, ([id, claimCount]) => ({ id, claimCount }))
  keepers.sort((left, right) => left.id.localeCompare(right.id))
  return { keepers, byClaim }
}
