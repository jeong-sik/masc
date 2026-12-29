import type { ResolvedRoute } from '../../routes/router'

export type ReaderSection = 'current' | 'history' | 'conflicts'

/** Existing claim (including exact historical versions) and Keeper links
 * belong to the analysis screen. Never reinterpret a partial version link. */
export function memorySurface(route: ResolvedRoute): ReaderSection | 'live' | 'analysis' | 'writers' {
  if (route.workspace !== 'knowledge' || route.subroute !== 'memory') return 'analysis'
  const { claim, claim_revision, claim_seq, keeper, section } = route.query
  if (claim !== undefined || keeper !== undefined || claim_revision !== undefined || claim_seq !== undefined) return 'analysis'
  switch (section) {
    case undefined:
    case 'current': return 'current'
    case 'history':
    case 'conflicts':
    case 'writers':
    case 'live': return section
    default: return 'analysis'
  }
}

export interface WorldMemoryLocation {
  readonly kind: 'claim' | 'keeper'
  readonly id: string
}

export function worldMemoryHash(location: WorldMemoryLocation): string {
  return `#/knowledge/memory?${new URLSearchParams({ [location.kind]: location.id })}`
}

export function readWorldMemoryLocation(route: ResolvedRoute): WorldMemoryLocation | null {
  if (route.workspace !== 'knowledge' || route.subroute !== 'memory') return null
  const { claim, claim_revision, claim_seq, keeper } = route.query
  if (claim_revision !== undefined || claim_seq !== undefined) return null
  const claimId = claim?.trim()
  const keeperId = keeper?.trim()
  if (claimId && !keeperId) return { kind: 'claim', id: claimId }
  if (keeperId && !claimId) return { kind: 'keeper', id: keeperId }
  return null
}
