/** Which limit a window is, as the accounts and the usage history both answer it. */

import type { UsageOwnLimit, UsageWindowName } from '../../__generated__/OperatorAccountsReadRuntimeAccountsQuery.graphql'
import { knownOwnLimit } from './own-limit-words'
import type { ProviderUsageWindowKind } from './types'

export type RelayWindowKind =
  | { readonly __typename: 'UsageWindowKindNamed'; readonly name: UsageWindowName }
  | { readonly __typename: 'UsageWindowKindMinutes'; readonly minutes: number }
  | { readonly __typename: 'UsageWindowKindLabel'; readonly label: string; readonly limit: UsageOwnLimit | null | undefined }
  | { readonly __typename: '%other' }

/** `null` for a length that a newer server names. A limit it names anew keeps the provider's word. */
export function windowKindOf(raw: RelayWindowKind): ProviderUsageWindowKind | null {
  switch (raw.__typename) {
    case 'UsageWindowKindNamed':
      switch (raw.name) {
        case 'FIVE_HOUR': return { kind: 'five_hour' }
        case 'SEVEN_DAY': return { kind: 'seven_day' }
        case '%future added value': return null
      }
    case 'UsageWindowKindMinutes':
      return { kind: 'duration_minutes', minutes: raw.minutes }
    case 'UsageWindowKindLabel': {
      const limit = knownOwnLimit(raw.limit)
      return limit === null ? { kind: 'provider_label', label: raw.label } : { kind: 'own_limit', limit, label: raw.label }
    }
    case '%other':
      return null
  }
}
