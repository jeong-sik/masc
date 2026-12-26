// Whether a promise is kept, for the command line. Inside masc the add-on
// decides this, with code that is extracted from a proof.
import type { Bound, Reading } from './protocol.ts'
import { atMost } from './share.ts'

export type Verdict =
  | { readonly kind: 'kept' }
  /** The readings that lie outside. */
  | { readonly kind: 'broken'; readonly by: readonly Reading[] }
  | { readonly kind: 'unmeasured' }

export function verdictOf({ low, high }: Pick<Bound, 'low' | 'high'>, readings: readonly Reading[]): Verdict {
  const by = readings.filter(({ value }) => (low && !atMost(low, value)) || (high && !atMost(value, high)))
  return !readings.length ? { kind: 'unmeasured' } : by.length ? { kind: 'broken', by } : { kind: 'kept' }
}
