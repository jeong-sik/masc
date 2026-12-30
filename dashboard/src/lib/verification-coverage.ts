import { asCount, asNonEmptyString } from './json-coerce'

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
