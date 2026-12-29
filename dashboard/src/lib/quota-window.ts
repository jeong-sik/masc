/**
 * When a quota window counts as spent. The server decides whether a call is refused
 * (`window_is_spent` and `gating_reading` in `lib/runtime/runtime_provider_usage_limits.ml`);
 * these follow the same rule to draw it.
 *
 * Used by Runtime (`runtime/types.ts`, `quota-scope-view.ts`).
 */

export type QuotaUtilizationLike =
  | { readonly unit: 'fraction'; readonly value: number }
  | { readonly unit: 'percent'; readonly value: number }
  | { readonly unit: 'usd'; readonly value: number; readonly limit: number | null }
  | { readonly unit: 'credit_balance'; readonly currency: string; readonly remaining: number }
  | { readonly unit: 'credit_unlimited' }
  | { readonly unit: 'credit_overage'; readonly in_use: boolean }
  | { readonly unit: 'credit_retracted' }

export function canonicalizeCurrency(currency: string): string | null {
  const raw = currency.trim()
  const norm = raw.toUpperCase()
  if (norm === '') return null
  if (norm === 'USD' || norm === '$') return 'USD'
  if (norm === 'CNY' || norm === 'RMB') return 'CNY'
  if (norm === 'CREDITS' || norm === 'CREDIT') return 'CREDITS'
  return raw
}

/**
 * Whether a window's utilization reached its hard limit (`window_is_spent`).
 * Returns `null` for a USD window without a limit (never spent), a missing currency, or retracted credit.
 */
export function isUtilizationSpent(u: QuotaUtilizationLike): boolean | null {
  switch (u.unit) {
    case 'fraction': return u.value >= 1
    case 'percent': return u.value >= 100
    case 'usd': return u.limit === null ? null : u.value >= u.limit
    case 'credit_balance': return canonicalizeCurrency(u.currency) === null ? null : u.remaining <= 0
    case 'credit_unlimited': return false
    case 'credit_overage': return false
    case 'credit_retracted': return null
  }
}

/**
 * Whether a quota window reading is still refusing calls at `nowSec`
 * (the server's `gating_reading`). A spent reading whose
 * `resets_at` timestamp has already passed has reset — unless the reading
 * itself was taken at or after that reset (`observed_at >= resets_at`):
 * we saw it spent after its own reset, so it still refuses and its return
 * time is unknown. A stale reading (`observed_at < resets_at <= nowSec`)
 * predates the reset and must not speak for now.
 */
export function isWindowCurrentlySpent(
  window: { readonly utilization: QuotaUtilizationLike; readonly resets_at: number | null; readonly observed_at: number },
  nowSec: number = Date.now() / 1000,
): boolean {
  if (isUtilizationSpent(window.utilization) !== true) return false
  if (window.resets_at === null) return true
  if (window.resets_at > nowSec) return true
  return window.observed_at >= window.resets_at
}
