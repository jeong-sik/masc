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

function refusalReason(code: unknown): string | null {
  switch (code) {
    case 'verification_source_invalid_request': return '검증 근거의 형식이 올바르지 않습니다. 글과 할 일 ID를 확인해 주세요.'
    case 'verification_source_access_denied': return '검증에 사용할 권한이 없는 근거가 있습니다. 선택한 글과 할 일을 확인해 주세요.'
    case 'verification_source_unavailable': return '찾을 수 없는 검증 근거가 있습니다. 글과 할 일 ID를 확인해 주세요.'
    case 'verification_source_storage_failed': return '저장소에서 검증 근거를 읽지 못했습니다. 잠시 후 다시 시도해 주세요.'
    default: return null
  }
}

// tool_result_answer carries the tool error in message. Its inner message
// comes from the source reader, which may have failed before reading any ID.
export function proofFailure(message: string, submitted?: readonly string[]): string {
  let refusal: unknown
  try {
    refusal = parseUniqueJson(message)
    if (isRecord(refusal) && refusal.status === 'error' && typeof refusal.error_code === 'string'
      && typeof refusal.message === 'string') {
      refusal = parseUniqueJson(refusal.message)
    }
  } catch { return message }
  if (!isRecord(refusal) || typeof refusal.detail !== 'string') return message
  const reason = refusalReason(refusal.code)
  if (!reason) return message
  return isNonBlank(refusal.reference) && submitted?.includes(refusal.reference)
    ? `${reason} (${refusal.reference})` : reason
}

function submittedReferences(entries: unknown): ReadonlySet<string> | null {
  if (!Array.isArray(entries)) return null
  const references = new Set<string>()
  for (const entry of entries) {
    if (!isRecord(entry) || entry.kind !== 'collaboration' || !isNonBlank(entry.reference)
      || references.has(entry.reference)) return null
    references.add(entry.reference)
  }
  return references
}

export function previousReferences(value: unknown, goalId: string, expected: ExpectedVerification): readonly string[] | null {
  if (!expected.request_id || !isRecord(value) || value.status !== 'ok' || !Array.isArray(value.goals)
    || value.goals.length !== 1) return null
  const goal: unknown = value.goals[0]
  if (!isRecord(goal) || goal.id !== goalId || goal.phase !== expected.phase
    || goal.criterion_revision !== expected.criterion_revision
    || !isRecord(goal.verification) || goal.verification.goal_id !== goalId) return null
  const { completion, submitted_evidence: submitted } = goal.verification
  if (!isRecord(completion)) return null
  const request = completion.state === 'proof_pending' ? completion
    : completion.state === 'proof_refuted' || completion.state === 'proof_proven' || completion.state === 'human_confirmed'
      ? completion.verdict : null
  if (!isRecord(request) || request.request_id !== expected.request_id
    || !isRecord(request.criterion) || request.criterion.revision !== expected.criterion_revision) return null
  const references = submittedReferences(submitted)
  return references && [...references]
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
    const references = submittedReferences(submitted)
    if (!references || references.size !== request.evidence_refs.length) return null
    if (request.evidence_refs.some(ref => !references.has(ref))) return null
  }
  return completion.request_id
}
