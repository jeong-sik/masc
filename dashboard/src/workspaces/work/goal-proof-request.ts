import { parseUniqueJson } from '../../lib/json-unique'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import type { GoalItem } from './types'

interface ExpectedVerification {
  readonly phase: 'executing'
  readonly criterion_revision: string
  readonly request_id?: string
}

export interface ProofRequest {
  readonly action: 'request_complete'
  readonly expected_verification: ExpectedVerification
  readonly evidence_refs?: readonly string[]
}

// The ledger retains the previous request id even when it belongs to
// an earlier criterion. Only an observed idle record has no request id.
export function expectedVerification(goal: Pick<GoalItem, 'phase' | 'criterionRevision' | 'verification'>): ExpectedVerification | null {
  const { criterionRevision, verification } = goal
  if (goal.phase !== 'Executing' || !isNonBlank(criterionRevision) || !verification || verification.state === 'unreadable') return null
  const completion = verification.state === 'current' ? verification.completion : verification.historical
  const expected = { phase: 'executing', criterion_revision: criterionRevision } as const
  if (completion.state === 'idle') return expected
  return isNonBlank(completion.requestId) ? { ...expected, request_id: completion.requestId } : null
}

function ids(raw: string): string[] {
  return raw.split(/\r\n?|\n/).map(id => id.trim()).filter(isNonBlank)
}

export function taskReference(id: string): string {
  return `task:${id}`
}

// The two editors choose the kind. A source id itself can contain a colon.
export function evidenceReferences(posts: string, tasks: string): readonly string[] {
  return [...new Set([
    ...ids(posts).map(id => `board:${id}`),
    ...ids(tasks).map(taskReference),
  ])]
}

// A source refusal identifies the reason for rejecting the entire selection.
// The server does not identify an individual reference in that response.
export function proofFailure(message: string): string {
  let refusal: unknown
  try {
    refusal = parseUniqueJson(message)
    // The HTTP route forwards Tool_result.message, which contains the typed error envelope.
    if (isRecord(refusal) && refusal.status === 'error' && typeof refusal.error_code === 'string'
      && typeof refusal.message === 'string') {
      refusal = parseUniqueJson(refusal.message)
    }
  } catch { return message }
  if (!isRecord(refusal) || typeof refusal.detail !== 'string') return message
  switch (refusal.code) {
    case 'verification_source_invalid_request': return '검증 근거의 형식이 올바르지 않습니다. 글과 할 일 ID를 확인해 주세요.'
    case 'verification_source_access_denied': return '검증에 사용할 권한이 없는 근거가 있습니다. 선택한 글과 할 일을 확인해 주세요.'
    case 'verification_source_unavailable': return '찾을 수 없는 검증 근거가 있습니다. 글과 할 일 ID를 확인해 주세요.'
    case 'verification_source_storage_failed': return '저장소에서 검증 근거를 읽지 못했습니다. 잠시 후 다시 시도해 주세요.'
    default: return message
  }
}

export function proofReceipt(value: unknown, goalId: string, request: ProofRequest): string | null {
  // The HTTP tool route wraps Tool_result.message in an activity response.
  if (!isRecord(value) || value.ok !== true || typeof value.message !== 'string') return null
  let result: unknown
  try { result = parseUniqueJson(value.message) } catch { return null }
  if (!isRecord(result) || result.status !== 'ok' || result.goal_id !== goalId || result.action !== request.action
    || !isRecord(result.goal) || result.goal.id !== goalId || result.goal.phase !== 'verifying'
    || !isRecord(result.verification) || result.verification.goal_id !== goalId) return null
  const { completion, submitted_evidence: submitted } = result.verification
  if (!isRecord(completion) || completion.state !== 'proof_pending' || !isNonBlank(completion.request_id)
    || !isRecord(completion.criterion) || completion.criterion.revision !== request.expected_verification.criterion_revision) return null
  if (request.evidence_refs !== undefined) {
    if (!Array.isArray(submitted) || submitted.length !== request.evidence_refs.length) return null
    const references = new Set<string>()
    for (const entry of submitted) {
      if (!isRecord(entry) || entry.kind !== 'collaboration' || !isNonBlank(entry.reference)) return null
      references.add(entry.reference)
    }
    if (request.evidence_refs.some(ref => !references.has(ref))) return null
  }
  return completion.request_id
}
