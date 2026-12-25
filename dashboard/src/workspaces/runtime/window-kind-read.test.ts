import { describe, expect, it } from 'vitest'
import { windowKindOf, type RelayWindowKind } from './window-kind-read'

/** What a server sends, before the generated types name it. */
const sent = (raw: Record<string, unknown>) => windowKindOf(raw as RelayWindowKind)

describe('windowKindOf', () => {
  it('answers null for a length and a kind that only a newer server knows', () => {
    expect(sent({ __typename: 'UsageWindowKindNamed', name: 'THIRTY_DAY' })).toBeNull()
    expect(sent({ __typename: 'UsageWindowKindCalendar', month: 12 })).toBeNull()
  })

  it("keeps the provider's word for a limit that only a newer server knows", () => {
    expect(sent({ __typename: 'UsageWindowKindLabel', label: 'seasonal', limit: 'SEASON' }))
      .toEqual({ kind: 'provider_label', label: 'seasonal' })
  })
})
