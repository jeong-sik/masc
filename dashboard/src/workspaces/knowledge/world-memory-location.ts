import type { ResolvedRoute } from '../../routes/router'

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
