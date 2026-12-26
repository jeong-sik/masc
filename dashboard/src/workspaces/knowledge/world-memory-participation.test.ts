import { describe, expect, it } from 'vitest'
import type { WorldClaimRow } from './types'
import { indexWorldMemoryParticipation } from './world-memory-participation'

function claim(claimId: string, fields: Partial<WorldClaimRow> = {}): WorldClaimRow {
  return {
    claimId,
    claim: 'Shared observation',
    stage: 'working',
    supportingKeepers: [],
    supportCount: 0,
    category: null,
    scope: null,
    facets: [],
    revision: null,
    ...fields,
  }
}

describe('indexWorldMemoryParticipation', () => {
  it('counts a Keeper once per claim across repeated records', () => {
    const result = indexWorldMemoryParticipation([
      claim('wf-one', { supportingKeepers: [' atlas ', 'atlas', '', ' \t', 'sentry' ] }),
      claim('wf-one', { supportingKeepers: ['sentry', 'forge'] }),
      claim('wf-two', { supportingKeepers: ['forge'] }),
    ])

    expect(result.byClaim.get('wf-one')).toEqual(new Set(['atlas', 'sentry', 'forge']))
    expect(result.byClaim.get('wf-two')).toEqual(new Set(['forge']))
    expect(result.keepers).toEqual([
      { id: 'atlas', claimCount: 1 },
      { id: 'forge', claimCount: 2 },
      { id: 'sentry', claimCount: 1 },
    ])
  })

  it('takes no Keeper from what a claim says or from its scope', () => {
    const result = indexWorldMemoryParticipation([
      claim('wf-known', { supportingKeepers: ['atlas', 'sentry'] }),
      claim('wf-unknown', {
        claim: 'A contribution from @forge',
        scope: 'keeper:forge',
        supportCount: 4,
      }),
    ])

    expect(result.byClaim.get('wf-known')).toEqual(new Set(['atlas', 'sentry']))
    expect(result.byClaim.get('wf-unknown')).toEqual(new Set())
    expect(result.keepers).toEqual([
      { id: 'atlas', claimCount: 1 },
      { id: 'sentry', claimCount: 1 },
    ])
  })
})
