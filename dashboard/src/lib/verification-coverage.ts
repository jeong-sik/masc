import { asCount, asNonEmptyString } from './json-coerce'
import { isRecord } from './type-guards'
import { err, ok, type Result } from './result'

/** Read metadata shared by the awaiting queue and task-specific verification history. */
export interface VerificationCoverage {
  readonly backlogError: string | null
  readonly backlogRecovery: string | null
  readonly unreadableTotal: number | null
  readonly unresolvedTotal: number | null
  readonly total: number | null
  readonly truncated: boolean
}

export interface RelayVerificationCoverageInput {
  readonly backlogError?: unknown
  readonly backlogRecovery?: unknown
  readonly unreadableTotal?: unknown
  readonly awaitingUnresolvedTotal?: unknown
  readonly total?: unknown
  readonly truncated?: unknown
}

/** Decode coverage counters and error/recovery markers from `Query.verificationRequests`. */
export function readVerificationCoverage(vr: RelayVerificationCoverageInput): VerificationCoverage {
  return {
    backlogError: asNonEmptyString(vr.backlogError),
    backlogRecovery: asNonEmptyString(vr.backlogRecovery),
    unreadableTotal: asCount(vr.unreadableTotal),
    unresolvedTotal: asCount(vr.awaitingUnresolvedTotal),
    total: asCount(vr.total),
    truncated: vr.truncated === true,
  }
}

interface AwaitingPage {
  readonly incomplete: boolean
  readonly details: readonly string[]
  readonly recovery: string | null
}

/** Both awaiting queries start at offset zero. Only this view joins the
 * backlog and always reports the unresolved count. The task history (ALL)
 * deliberately leaves that count null. A failed read keeps the previous
 * answer visible and prevents it being used as a fresh queue. */
export function readAwaitingPage(
  page: (RelayVerificationCoverageInput & { readonly requests?: unknown }) | null | undefined,
): Result<AwaitingPage, { readonly code: string, readonly message: string }> {
  const invalid = (message: string) => err({ code: 'invalid_awaiting_page', message })
  if (!page || !Array.isArray(page.requests)) return invalid('응답에 검증 목록이 없습니다')
  const coverage = readVerificationCoverage(page)
  const details = formatVerificationCoverageDetails(coverage)
  if (page.backlogError != null) {
    return err({
      code: 'verification_backlog_error',
      message: [coverage.backlogError ?? 'Task 대기열을 읽지 못했습니다.', ...details].join(' · '),
    })
  }
  if (page.backlogError !== null || (page.backlogRecovery !== null && coverage.backlogRecovery === null)
    || coverage.unresolvedTotal === null || coverage.unreadableTotal === null
    || typeof page.truncated !== 'boolean' || coverage.total === null
    || coverage.total < page.requests.length || coverage.truncated !== (coverage.total > page.requests.length)) {
    return invalid('검증 대기열의 전체 건수와 조회 범위를 확인할 수 없습니다.')
  }
  const seen = new Set<string>()
  for (const row of page.requests) {
    const id = isRecord(row) ? asNonEmptyString(row.requestId) : null
    if (id === null || seen.has(id) || !asNonEmptyString(row.taskId)) {
      return invalid('검증 요청이나 Task 식별자가 없거나 요청이 중복되었습니다.')
    }
    seen.add(id)
  }
  return ok({
    incomplete: coverage.truncated || coverage.unreadableTotal > 0 || coverage.unresolvedTotal > 0,
    details,
    recovery: coverage.backlogRecovery,
  })
}

/** Short operator-facing clauses describing missing, unreadable, or truncated verification rows. */
export function formatVerificationCoverageDetails(coverage: VerificationCoverage): readonly string[] {
  const details: string[] = []
  if (coverage.unresolvedTotal !== null && coverage.unresolvedTotal > 0) {
    details.push(`대기 기록 누락 ${coverage.unresolvedTotal}건`)
  }
  if (coverage.unreadableTotal !== null && coverage.unreadableTotal > 0) {
    details.push(`읽기 불가 ${coverage.unreadableTotal}건`)
  }
  if (coverage.truncated) details.push('일부 항목만 표시')
  return details
}
