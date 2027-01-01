import { mutationOutbox } from '../../core/mutation-outbox'
import type { VerificationRequestItem } from './types'

export function verdictTarget(taskId: string, requestId: string): string {
  return JSON.stringify([taskId, requestId])
}

export function acceptsVerdict(row: VerificationRequestItem): boolean {
  switch (row.review.kind) {
    case 'absent':
    case 'unobserved':
    case 'running':
    case 'execution_pending':
    case 'stopped':
      return true
    case 'approved':
    case 'rejected':
    case 'superseded':
    case 'unrecognized':
      return false
  }
}

const verdicts = ['verification_verdict'] as const

export function pendingVerdictTargets(): ReadonlySet<string> {
  return new Set(mutationOutbox.entries.value
    .filter(entry => entry.domain === 'task' && entry.actionKind === 'verification_verdict'
      && entry.state.kind === 'reconciling')
    .map(entry => entry.targetId))
}

// Only a primary backlog observation can answer which submission is
// awaiting a verdict. Old history and local elapsed time cannot answer it.
export function beginVerdictRead() {
  const check = mutationOutbox.captureRead('task', verdicts)
  const targets = pendingVerdictTargets()
  return {
    pending: check.pending,
    includes: (taskId: string, requestId: string) => targets.has(verdictTarget(taskId, requestId)),
    release(rows: readonly VerificationRequestItem[]) {
      check.release(verdicts, rows.filter(acceptsVerdict).map(row => verdictTarget(row.taskId, row.requestId)))
    },
  }
}
