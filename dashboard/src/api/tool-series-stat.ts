import { graphql, readInlineData } from 'relay-runtime'
import type { ToolSeriesStat_stat$data, ToolSeriesStat_stat$key } from '../__generated__/ToolSeriesStat_stat.graphql'
import { validToolStat, type ToolMetricStat } from '../lib/tool-series'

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
  if (!s || !s.failureClasses || s.p50Ms === undefined || s.p95Ms === undefined || s.maxMs === undefined) {
    return null
  }
  const stat = {
    call_count: s.callCount,
    failure_count: s.failureCount,
    failure_classes: {
      dependency_unavailable: s.failureClasses.dependencyUnavailable,
      policy_rejection: s.failureClasses.policyRejection,
      runtime_failure: s.failureClasses.runtimeFailure,
      workflow_rejection: s.failureClasses.workflowRejection,
      operator_cancelled: s.failureClasses.operatorCancelled,
    },
    failure_unclassified_count: s.failureUnclassifiedCount,
    deferred_count: s.deferredCount,
    total_ms: s.totalMs,
    p50_ms: s.p50Ms,
    p95_ms: s.p95Ms,
    max_ms: s.maxMs,
  }
  return validToolStat(stat) ? stat : null
}
