import { graphql } from 'relay-runtime'
import { fetchRelayQuery } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type { DashboardShellPathsQuery } from '../__generated__/DashboardShellPathsQuery.graphql'

const dashboardShellPathsQuery = graphql`
  query DashboardShellPathsQuery {
    dashboardShell(light: true) {
      paths {
        effectiveBasePath
        effectiveMascRoot
      }
    }
  }
`

export interface DashboardShellPathsSnapshot {
  readonly effective_base_path: string
  readonly effective_masc_root: string
}

function asNonEmptyString(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

/**
 * Reads `effective_base_path` and `effective_masc_root` from `Query.dashboardShell(light: true)`.
 * Used by member-scoped workspace precondition reads and Discord operator authority checks.
 */
export async function fetchDashboardShellPaths(
  signal?: AbortSignal,
): Promise<Result<DashboardShellPathsSnapshot, ApiError>> {
  const res = await fetchRelayQuery<DashboardShellPathsQuery>(
    dashboardShellPathsQuery,
    {},
    signal ? { signal } : {},
  )
  if (!res.ok) return res
  const paths = res.value.dashboardShell?.paths
  const effective_base_path = asNonEmptyString(paths?.effectiveBasePath)
  const effective_masc_root = asNonEmptyString(paths?.effectiveMascRoot)
  if (!effective_base_path || !effective_masc_root) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'missing_workspace_paths',
      message: '서버 Query.dashboardShell 응답에서 작업 공간 경로(effectiveBasePath, effectiveMascRoot)를 확인하지 못했습니다.',
      retryable: false,
    })
  }
  return ok({ effective_base_path, effective_masc_root })
}
