// What `Query.worldMemory` answers in a test of the Memory tab.

import type { MemoryTabWorldMemoryQuery$data } from '../__generated__/MemoryTabWorldMemoryQuery.graphql'

type WorldMemory = MemoryTabWorldMemoryQuery$data['worldMemory']
type Claim = WorldMemory['claims'][number]
type Edge = WorldMemory['edges'][number]
export const exampleObserverLimits = { questionChars: 512, excerptChars: 300 }

/** What a test says of the shared memory. The rest is filled in. */
export type WorldMemorySaid = Partial<Omit<WorldMemory, 'claims' | 'edges'>> & {
  readonly claims?: readonly (Pick<Claim, 'claimId' | 'claim'> & Partial<Claim>)[]
  readonly edges?: readonly (Pick<Edge, 'fromFactId' | 'toFactId' | 'kind'> & Partial<Edge>)[]
}

export function isWorldMemoryGraphql(input: RequestInfo | URL): boolean {
  const raw = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url
  const url = new URL(raw, 'http://localhost')
  return url.pathname === '/graphql' && url.searchParams.get('operationName') === 'MemoryTabWorldMemoryQuery'
}

export function worldMemoryGraphqlBody({ claims = [], edges = [], ...said }: WorldMemorySaid) {
  const worldMemory: WorldMemory = {
    state: 'AVAILABLE',
    observerLimits: exampleObserverLimits,
    digest: null,
    writers: null,
    myReviews: null,
    log: null,
    ...said,
    claims: claims.map((claim) => ({
      stage: 'CANONICAL', supportingKeepers: [], supportCount: claim.supportingKeepers?.length ?? 0,
      category: 'fact', scope: 'workspace', facets: [], revision: 1, updatedSeq: 1, ...claim,
    })),
    edges: edges.map((edge) => ({ reason: '', createdSeq: 0, ...edge })),
  }
  return { data: { worldMemory } }
}
