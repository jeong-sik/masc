import { describe, expect, it } from 'vitest'
import { quotaRestSummary, restingProviderIds, type RuntimeResolution } from './types'
import { UNVERIFIED } from './runtime-standing.test-fixture'

function runtime(id: string, provider: string, providerId: string, resting: boolean): RuntimeResolution {
  return {
    id, provider, provider_id: providerId, model: 'm', effective_max_context: 1, max_context_source: 'capability',
    max_output_tokens: null, is_local: false, is_default: false,
    quota_rest: resting ? { cause: 'provider_quota_refused', reset_stated: false, until: 100 } : null,
    standing: UNVERIFIED,
    last_success: null,
  }
}

describe('restingProviderIds', () => {
  it('keys a resting runtime by provider_id, not by the display name', () => {
    const ids = restingProviderIds([
      runtime('rt-a', 'Claude · one', 'claude_one', true),
      runtime('rt-b', 'Codex · two', 'codex_two', false),
    ])
    expect([...ids]).toEqual(['claude_one'])
  })

  it('counts credential_refused and active rate_limited, but ignores expired rate limits', () => {
    const now = 1_794_500_000
    const refused: RuntimeResolution = {
      ...runtime('rt-refused', 'Claude · one', 'claude_one', false),
      credential_refused_at: now - 30,
    }
    const activeLimited: RuntimeResolution = {
      ...runtime('rt-limited', 'Claude · one', 'claude_one', false),
      rate_limited: true,
      rate_limit_resets_at: now + 60,
    }
    const expiredLimited: RuntimeResolution = {
      ...runtime('rt-expired', 'Claude · one', 'claude_one', false),
      rate_limited: true,
      rate_limit_resets_at: now - 5,
    }

    expect([...restingProviderIds([refused], now)]).toEqual(['claude_one'])
    expect([...restingProviderIds([activeLimited], now)]).toEqual(['claude_one'])
    expect(restingProviderIds([expiredLimited], now).size).toBe(0)
  })
})

describe('quotaRestSummary', () => {
  it('counts the resting runtimes among the ones an account lists', () => {
    const summary = quotaRestSummary(
      [runtime('rt-a', 'Claude · one', 'claude_one', true), runtime('rt-b', 'Claude · one', 'claude_one', false)],
      50,
    )
    expect(summary?.restingCount).toBe(1)
    expect(summary?.totalCount).toBe(2)
    expect(summary?.rest.cause).toBe('provider_quota_refused')
  })

  it('has nothing to say once every rest has ended', () => {
    expect(quotaRestSummary([runtime('rt-a', 'Claude · one', 'claude_one', true)], 100)).toBeNull()
  })
})
