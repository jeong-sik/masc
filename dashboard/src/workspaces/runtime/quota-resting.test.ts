import { describe, expect, it } from 'vitest'
import { restingProviderIds, type RuntimeResolution, type RuntimeStanding } from './types'
import { standingOf, UNVERIFIED } from './runtime-standing.test-fixture'

function runtime(id: string, provider: string, providerId: string, standing: RuntimeStanding): RuntimeResolution {
  return {
    id, provider, provider_id: providerId, model: 'm', model_table_id: 'm', effective_max_context: 1, max_context_source: 'capability',
    max_output_tokens: null, is_local: false, is_default: false, quota_rest: null, account_fact_noted_at: null,
    standing,
    last_success: null,
  }
}

describe('restingProviderIds', () => {
  it('keys a held-back runtime by provider_id, not by the display name', () => {
    const ids = restingProviderIds([
      runtime('rt-a', 'Claude · one', 'claude_one', standingOf('deferred', 'window', 100)),
      runtime('rt-b', 'Codex · two', 'codex_two', UNVERIFIED),
    ])
    expect([...ids]).toEqual(['claude_one'])
  })

  it('takes every block and deferral the server gives, and nothing it calls verified or unverified', () => {
    const of = (standing: RuntimeStanding) => restingProviderIds([runtime('rt', 'Claude · one', 'claude_one', standing)]).size
    expect(of(standingOf('blocked_account', 'credential'))).toBe(1)
    expect(of(standingOf('blocked', 'connection'))).toBe(1)
    expect(of(standingOf('deferred', 'rate', 60, 'masc'))).toBe(1)
    expect(of(standingOf('verified'))).toBe(0)
    expect(of(UNVERIFIED)).toBe(0)
  })
})
