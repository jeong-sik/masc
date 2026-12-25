/** Which limit a window is, as the accounts and the usage history both answer it. */

import type { UsageOwnLimit, UsageWindowName } from '../../__generated__/OperatorAccountsReadRuntimeAccountsQuery.graphql'
import { knownOwnLimit } from './own-limit-words'
import type { ProviderUsageWindowKind } from './types'

export type RelayWindowKind =
  | { readonly __typename: 'UsageWindowKindNamed'; readonly name: UsageWindowName }
  | { readonly __typename: 'UsageWindowKindMinutes'; readonly minutes: number }
  | { readonly __typename: 'UsageWindowKindLabel'; readonly label: string; readonly limit: UsageOwnLimit | null | undefined }
  | { readonly __typename: '%other' }

/** `null` for a kind or a length that only a newer server knows. Relay's words for these stand in the types
 *  alone: the answer carries the server's own. A limit it names anew keeps the provider's word. */
export function windowKindOf(raw: RelayWindowKind): ProviderUsageWindowKind | null {
  switch (raw.__typename) {
    case 'UsageWindowKindNamed':
      switch (raw.name) {
        case 'FIVE_HOUR': return { kind: 'five_hour' }
        case 'SEVEN_DAY': return { kind: 'seven_day' }
        default: {
          const unknown: '%future added value' = raw.name
          void unknown
          return null
        }
      }
    case 'UsageWindowKindMinutes':
      return { kind: 'duration_minutes', minutes: raw.minutes }
    case 'UsageWindowKindLabel': {
      const limit = knownOwnLimit(raw.limit)
      return limit === null ? { kind: 'provider_label', label: raw.label } : { kind: 'own_limit', limit, label: raw.label }
    }
    default: {
      const unknown: '%other' = raw.__typename
      void unknown
      return null
    }
  }
}
