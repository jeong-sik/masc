import { graphql, readInlineData } from 'relay-runtime'
import type { ToolSeriesStat_stat$data, ToolSeriesStat_stat$key } from '../__generated__/ToolSeriesStat_stat.graphql'
import type { ToolMetricStat } from '../workspaces/runtime/types'

const toolSeriesStat = graphql`
  fragment ToolSeriesStat_stat on ToolSeriesStat @inline {
    callCount
    failureCount
    deferredCount
    failureUnclassifiedCount
    failureClasses {
      dependencyUnavailable
      policyRejection
      runtimeFailure
      workflowRejection
      operatorCancelled
    }
    totalMs
    p50Ms
    p95Ms
    maxMs
  }
`

// Each sample contributes one nonnegative duration and one disposition.
// Never repair a malformed measurement by replacing unknowns with zero.
export function readToolSeriesStat(ref: ToolSeriesStat_stat$key): ToolMetricStat | null {
  const s: ToolSeriesStat_stat$data = readInlineData(toolSeriesStat, ref)
  if (!s || !s.failureClasses) return null
  const { callCount, failureCount, deferredCount, failureClasses: fc, p50Ms, p95Ms, maxMs, totalMs } = s
  const breakdown = [
    fc.dependencyUnavailable, fc.policyRejection, fc.runtimeFailure,
    fc.workflowRejection, fc.operatorCancelled, s.failureUnclassifiedCount,
  ]
  const counts = [callCount, failureCount, deferredCount, ...breakdown]
  if (counts.some(n => !Number.isSafeInteger(n) || n < 0)
    || failureCount > callCount - deferredCount
    || breakdown.reduce((sum, n) => sum + n, 0) !== failureCount) return null

  if (!Number.isFinite(totalMs) || totalMs < 0) return null
  if (callCount === 0) {
    if (totalMs !== 0 || p50Ms !== null || p95Ms !== null || maxMs !== null) return null
  } else if (p50Ms == null || p95Ms == null || maxMs == null
    || !Number.isFinite(p50Ms) || !Number.isFinite(p95Ms) || !Number.isFinite(maxMs)
    || p50Ms < 0 || p50Ms > p95Ms || p95Ms > maxMs || maxMs > totalMs) return null

  return {
    call_count: callCount,
    failure_count: failureCount,
    failure_classes: {
      dependency_unavailable: fc.dependencyUnavailable,
      policy_rejection: fc.policyRejection,
      runtime_failure: fc.runtimeFailure,
      workflow_rejection: fc.workflowRejection,
      operator_cancelled: fc.operatorCancelled,
    },
    failure_unclassified_count: s.failureUnclassifiedCount,
    deferred_count: deferredCount,
    total_ms: totalMs,
    p50_ms: p50Ms,
    p95_ms: p95Ms,
    max_ms: maxMs,
  }
}
