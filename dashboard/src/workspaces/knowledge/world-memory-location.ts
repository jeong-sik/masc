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
  const { claim, keeper } = route.query
  if (claim && !keeper) return { kind: 'claim', id: claim }
  if (keeper && !claim) return { kind: 'keeper', id: keeper }
  return null
}
