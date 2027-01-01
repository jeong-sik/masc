import { isMemoryOsMemoryId } from '../../api/dashboard-turn-records'
import { isCount, isNonBlank, isRecord } from '../../lib/type-guards'

const VERDICTS = {
  supported: '답을 뒷받침하는 근거가 있습니다.',
  refuted: '질문의 전제와 어긋나는 근거가 있습니다.',
  conflicting: '근거가 서로 엇갈립니다.',
  insufficient: '검토한 근거만으로 판단하기 어렵습니다.',
  no_candidates: '검토할 후보를 찾지 못했습니다.',
} as const

type Verdict = keyof typeof VERDICTS
type Citation = { readonly side: 'a' | 'b' | null } & (
  | { readonly via: 'query' | 'question'; readonly rank: number }
  | { readonly via: 'expansion' }
)

export interface MemoryQuestion {
  readonly query: string
  readonly question: string
  readonly verdict: Verdict
  readonly searches: number
  readonly considered: number
  readonly selected: number
  readonly moreHits: boolean
  readonly citations: readonly Citation[]
}

function isVerdict(value: unknown): value is Verdict {
  return typeof value === 'string' && Object.hasOwn(VERDICTS, value)
}

// Only attribute a judgment to the ordinary claims in the same complete
// response. Neither a search page nor a shortened tool log carries that proof.
export function recordedMemoryQuestion(value: unknown): MemoryQuestion | null {
  if (!isRecord(value) || value.source !== 'current' || !isNonBlank(value.query)
    || !isNonBlank(value.question) || !isRecord(value.judgment)
    || '_truncated' in value || '_truncated' in value.judgment
    || !Array.isArray(value.matches) || value.matches.length !== value.match_count
    || !isCount(value.total_candidates) || 'selection_evidence' in value || 'next_cursor' in value
    || 'no_match' in value || 'error' in value || 'error_kind' in value || 'source_verification' in value
    || 'ranking_unavailable' in value) return null
  const { query, question, matches, total_candidates: total } = value
  const {
    store, verdict, search_count: searches, considered_count: considered, more_hits: moreHits,
    selected_count: selected, citations: recorded,
  } = value.judgment
  const count = matches.length
  if (store !== 'current_memory_snapshot' || !isVerdict(verdict) || !isCount(searches)
    || !isCount(considered) || !isCount(selected) || typeof moreHits !== 'boolean'
    || !Array.isArray(recorded) || recorded.length !== count || count > selected || selected > considered
    || considered > total || value.truncated !== (selected > count) || (value.truncated && count < 2)
    || (searches === 0) !== (total === 0) || (considered === 0) !== (verdict === 'no_candidates')
    || (considered === 0 && moreHits) || (count === 0) !== (selected === 0)
    || (count === 0) !== (verdict === 'insufficient' || verdict === 'no_candidates')) return null
  const ids = new Set<string>()
  const ranks = { query: new Set<number>(), question: new Set<number>() }
  const citations: Citation[] = []
  for (const [i, match] of matches.entries()) {
    if (!isRecord(match) || match.store !== store || !isMemoryOsMemoryId(match.memory_id)
      || ids.has(match.memory_id) || !isMemoryOsMemoryId(match.fact_version)
      || !isNonBlank(match.text) || 'source' in match || '_truncated' in match) return null
    ids.add(match.memory_id)
    const raw: unknown = recorded[i]
    if (!isRecord(raw) || '_truncated' in raw) return null
    const { via, rank } = raw
    if (verdict !== 'conflicting' && 'side' in raw) return null
    const side = verdict === 'conflicting' ? raw.side : null
    if (side !== null && side !== 'a' && side !== 'b') return null
    if (verdict === 'conflicting' && side === null) return null
    if (via !== 'query' && searches < 2) return null
    if (via === 'expansion') {
      if ('rank' in raw) return null
      citations.push({ via, side })
    } else {
      if ((via !== 'query' && via !== 'question') || !isCount(rank) || rank === 0
        || rank > considered || ranks[via].has(rank)) return null
      ranks[via].add(rank)
      citations.push({ via, rank, side })
    }
  }
  if (verdict === 'conflicting' && (citations[0]?.side !== 'a' || citations[1]?.side !== 'b')) return null
  return { query, question, verdict, searches, considered, selected, moreHits, citations }
}

export function memoryVerdict(review: MemoryQuestion): string {
  return VERDICTS[review.verdict]
}

export function memoryReviewCounts(review: MemoryQuestion): string {
  return `후보 ${review.considered}건 검토 · ${review.selected}건 선택 · ${review.citations.length}건 반환`
}

export interface MemoryQuestionRequest {
  readonly question: string
  readonly query: string
  readonly limit: number | undefined
}

export function memoryQuestionRequest(input: Record<string, unknown>): MemoryQuestionRequest | null {
  const { question, query, source, limit } = input
  if (!isNonBlank(question) || !isNonBlank(query)
    || (source !== undefined && (!isNonBlank(source) || source.trim().toLowerCase() !== 'current'))
    || Object.keys(input).some(k => k !== 'query' && k !== 'question' && k !== 'limit' && k !== 'source')
    || (limit !== undefined && (!isCount(limit) || limit < 2))) return null
  return { question, query, limit }
}

export function memoryQuestionSummary(input: MemoryQuestionRequest, output: unknown): string | null {
  const review = recordedMemoryQuestion(output)
  if (!review || review.question !== input.question
    || (input.query !== review.query && input.query.trim() !== review.query)
    || (input.limit !== undefined && review.citations.length !== Math.min(input.limit, review.selected))) return null
  const prefix = review.verdict === 'no_candidates' ? '' : '모델 판단 · '
  return `${prefix}${memoryVerdict(review)} ${memoryReviewCounts(review)}`
}
