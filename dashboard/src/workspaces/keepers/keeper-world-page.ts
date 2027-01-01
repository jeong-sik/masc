import { decodeCapturedWorldFactVersion, type CapturedWorldFactVersion } from '../../api/dashboard-provider-input'
import { isCount, isRecord } from '../../lib/type-guards'

export interface CapturedWorldFact extends CapturedWorldFactVersion {
  readonly claim: string
}

export interface QuestionPage {
  readonly kind: 'question'
  readonly question: string
  readonly readCount: number
  readonly leftSinceCount: number
  readonly facts: readonly CapturedWorldFact[]
}

export function decodeWorldFact(value: unknown): CapturedWorldFact | null {
  if (!isRecord(value) || typeof value.claim !== 'string' || !value.claim.trim()) return null
  const version = decodeCapturedWorldFactVersion(value)
  return version === null ? null : { ...version, claim: value.claim }
}

export function distinctFact(hit: Record<string, unknown>, seen: Set<string>): CapturedWorldFact | null {
  if (hit.lifecycle !== 'working' && hit.lifecycle !== 'consolidated' && hit.lifecycle !== 'canonical') return null
  const fact = decodeWorldFact({
    fact_id: hit.target_id, claim: hit.body, revision: hit.revision, updated_seq: hit.updated_seq,
  })
  if (fact === null || seen.has(fact.factId)) return null
  seen.add(fact.factId)
  return fact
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
  const facts: CapturedWorldFact[] = []
  const seen = new Set<string>()
  for (const hit of rows) {
    if (!isRecord(hit) || hit.entry_type !== 'world_fact'
      || 'matched_terms' in hit || 'selection_use' in hit || 'scope' in hit) return null
    const fact = distinctFact(hit, seen)
    if (fact === null) return null
    facts.push(fact)
  }
  return { kind: 'question', question, readCount, leftSinceCount, facts }
}
