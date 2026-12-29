import { isNonBlank, isRecord } from '../../lib/type-guards'

type Source =
  | { readonly sourceState: 'PRESENT'; readonly currentClaim: string }
  | { readonly sourceState: 'ABSENT' | 'UNAVAILABLE'; readonly currentClaim: null }

/** A failed store read cannot supply a statement or prove that it was removed. */
export function isMemorySource(row: unknown): row is Source {
  if (!isRecord(row)) return false
  switch (row.sourceState) {
    case 'PRESENT': return isNonBlank(row.currentClaim)
    case 'ABSENT': case 'UNAVAILABLE': return row.currentClaim === null
    default: return false
  }
}
