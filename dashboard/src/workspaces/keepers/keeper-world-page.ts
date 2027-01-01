import { decodeCapturedWorldFactVersion, isCapturedWorldFactId, type CapturedWorldFactVersion } from '../../api/dashboard-provider-input'
import { isCount, isRecord } from '../../lib/type-guards'

export interface CapturedWorldFact extends CapturedWorldFactVersion {
  readonly claim: string
}

export const ORIGINAL_STATES = {
  exact_current: '그대로 남음',
  merged_or_revised: '병합·수정됨',
  molted: '정리 후 보관됨',
  not_current: '당시 목록에 없음',
  unresolved: '상태 미확인',
} as const

export const SOURCE_GROUPS = {
  one_claim: '같은 주장으로 분류',
  multiple_claims: '서로 다른 주장으로 분류',
  in_conflict: '출처 간 이견 기록됨',
  unresolved: '분류 미확인',
} as const

type OriginalState = keyof typeof ORIGINAL_STATES
type SourceGroup = keyof typeof SOURCE_GROUPS

export interface PageFact extends CapturedWorldFact {
  readonly sourceStates: readonly OriginalState[] | undefined
  readonly curatorSources: SourceGroup | undefined
  readonly conflictingFactIds: readonly string[] | undefined
}

export interface QuestionPage {
  readonly kind: 'question'
  readonly question: string
  readonly readCount: number
  readonly leftSinceCount: number
  readonly facts: readonly PageFact[]
}

export function decodeWorldFact(value: unknown): CapturedWorldFact | null {
  if (!isRecord(value) || typeof value.claim !== 'string' || !value.claim.trim()) return null
  const version = decodeCapturedWorldFactVersion(value)
  return version === null ? null : { ...version, claim: value.claim }
}

function isOriginal(value: unknown): value is OriginalState {
  return typeof value === 'string' && Object.hasOwn(ORIGINAL_STATES, value)
}

function isGroup(value: unknown): value is SourceGroup {
  return typeof value === 'string' && Object.hasOwn(SOURCE_GROUPS, value)
}

function uniqueItems<T extends string>(value: unknown, valid: (item: unknown) => item is T): value is T[] {
  return Array.isArray(value) && value.every(valid) && new Set(value).size === value.length
}

export function distinctFact(hit: Record<string, unknown>, seen: Set<string>): PageFact | null {
  if (hit.lifecycle !== 'working' && hit.lifecycle !== 'consolidated' && hit.lifecycle !== 'canonical') return null
  const fact = decodeWorldFact({
    fact_id: hit.target_id, claim: hit.body, revision: hit.revision, updated_seq: hit.updated_seq,
  })
  if (fact === null || seen.has(fact.factId)) return null
  const { source_states: sourceStates, curator_sources: curatorSources, conflicting_fact_ids: conflictingFactIds } = hit
  if (sourceStates !== undefined && !uniqueItems(sourceStates, isOriginal)) return null
  if (curatorSources !== undefined && !isGroup(curatorSources)) return null
  if (conflictingFactIds !== undefined && (!uniqueItems(conflictingFactIds, isCapturedWorldFactId)
    || conflictingFactIds.includes(fact.factId))) return null
  seen.add(fact.factId)
  return { ...fact, sourceStates, curatorSources, conflictingFactIds }
}

export function consistentLinks(facts: readonly PageFact[]): boolean {
  if (facts.every(fact => fact.conflictingFactIds === undefined)) return true
  const page = new Map(facts.map(fact => [fact.factId, new Set(fact.conflictingFactIds)]))
  return facts.every(fact => fact.conflictingFactIds !== undefined
    && fact.conflictingFactIds.every(id => page.get(id)?.has(fact.factId) ?? true))
}

// Common to the execution log and captured input. A recorded answer can name
// its returned facts, but only a reply-bound capture can authorize history.
export function recordedQuestion(raw: unknown): QuestionPage | null {
  if (!isRecord(raw) || raw.ok !== true || raw.backend !== 'sqlite_wal_mvcc' || !isRecord(raw.workspace_memory)) return null
  const page = raw.workspace_memory
  const rows = page.matches
  if (page.status !== 'available' || !Array.isArray(rows)) return null
  const { question, read_count: readCount, left_since_count: leftSinceCount } = page
  if (typeof question !== 'string' || !question.trim() || page.semantic_verification !== 'not_performed'
    || 'query' in page || 'total_matches' in page || 'all_terms_count' in page || 'all_terms_positions' in page
    || 'found' in page || 'fact' in page
    || !isCount(readCount) || !isCount(leftSinceCount) || rows.length > readCount - leftSinceCount) return null
  const facts: PageFact[] = []
  const seen = new Set<string>()
  for (const hit of rows) {
    if (!isRecord(hit) || hit.entry_type !== 'world_fact'
      || 'matched_terms' in hit || 'selection_use' in hit || 'scope' in hit) return null
    const fact = distinctFact(hit, seen)
    if (fact === null) return null
    facts.push(fact)
  }
  return consistentLinks(facts) ? { kind: 'question', question, readCount, leftSinceCount, facts } : null
}
