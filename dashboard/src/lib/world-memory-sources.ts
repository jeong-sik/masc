// A reader-visible grouping of a World fact's original sources. The
// World ledger records direct links separately between the facts.
export const SOURCE_GROUPS = {
  one_claim: '하나의 주장으로 분류',
  multiple_claims: '서로 다른 주장으로 분류',
  in_conflict: '출처 간 이견 기록됨',
  unresolved: '분류 미확인',
} as const

export type SourceGroup = keyof typeof SOURCE_GROUPS

export function isSourceGroup(value: unknown): value is SourceGroup {
  return typeof value === 'string' && Object.hasOwn(SOURCE_GROUPS, value)
}
