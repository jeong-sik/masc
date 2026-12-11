import { describe, expect, it } from 'vitest'
import { analyzeWindowBurn } from './quota-scope-view'
import { drawerWindowText } from './quotas-account-drawer'
import { formatPastInstant } from './quotas-freshness'
import { RESET_WITHOUT_OBSERVATION, type ProviderUsageWindow } from './types'

const NOW = 1_794_500_000
const HOUR = 3600

const window = (extra: Partial<ProviderUsageWindow>): ProviderUsageWindow => ({
  limit_id: null,
  window: { kind: 'five_hour' },
  utilization: { unit: 'percent', value: 37 },
  resets_at: NOW + HOUR,
  observed_at: NOW - 60,
  source: 'fixture',
  role: 'gates_model_calls',
  ...extra,
})

const text = (w: ProviderUsageWindow) => drawerWindowText(w, analyzeWindowBurn(w, NOW), NOW)

describe('the account drawer window text (RFC quotas D5-3)', () => {
  it('gives the value and the time left of a window still open', () => {
    expect(text(window({}))).toEqual({ value: '37.0%', reset: ' · 리셋 1h 0m', resetElapsed: false })
  })

  it('says no value, and when it reset, for a window read before its reset passed', () => {
    const aged = { resets_at: NOW - HOUR, observed_at: NOW - 2 * HOUR }
    for (const w of [
      window({ ...aged }),
      window({ ...aged, window: { kind: 'provider_label', label: 'API key credit limit' }, utilization: { unit: 'usd', value: 40, limit: 100 } }),
      window({ ...aged, window: { kind: 'provider_label', label: 'included credit period' }, utilization: { unit: 'credit_balance', currency: 'USD', total: 20, remaining: 5 } }),
      window({ ...aged, window: { kind: 'provider_label', label: 'overage credits' }, utilization: { unit: 'credit_overage', in_use: true }, role: 'counts_other_use' }),
    ]) {
      expect(text(w)).toEqual({
        value: RESET_WITHOUT_OBSERVATION,
        reset: ` · 리셋 ${formatPastInstant(NOW - HOUR, NOW)}`,
        resetElapsed: true,
      })
    }
  })

  it('gives the value of a window read after its reset passed', () => {
    // Read after the reset, whether it still names the passed reset or
    // already the next one.
    expect(text(window({ resets_at: NOW - HOUR, observed_at: NOW - 60 })).value).toBe('37.0%')
    expect(text(window({ resets_at: NOW + 4 * HOUR, observed_at: NOW - 60 })).value).toBe('37.0%')
  })
})
