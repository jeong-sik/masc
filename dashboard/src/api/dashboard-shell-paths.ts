import { graphql } from 'relay-runtime'
import { fetchRelayQuery, fetchRelaySnapshot } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type { DashboardShellPathsQuery } from '../__generated__/DashboardShellPathsQuery.graphql'
import { asNonEmptyString } from '../lib/json-coerce'
import { decodeFailed } from '../core/transport'

const dashboardShellPathsQuery = graphql`
  query DashboardShellPathsQuery {
    dashboardShell {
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

/**
 * Reads `effective_base_path` and `effective_masc_root` from `Query.dashboardShell`.
 * Used by member-scoped workspace precondition reads and Discord operator authority checks.
 */
export async function fetchDashboardShellPaths(
  signal?: AbortSignal,
  options?: { readonly noStore: boolean },
): Promise<Result<DashboardShellPathsSnapshot, ApiError>> {
  const opts = signal ? { signal } : {}
  const res = options?.noStore
    ? await fetchRelaySnapshot<DashboardShellPathsQuery>(dashboardShellPathsQuery, {}, { ...opts, noStore: true })
    : await fetchRelayQuery<DashboardShellPathsQuery>(dashboardShellPathsQuery, {}, opts)
  if (!res.ok) return res
  const paths = res.value.dashboardShell?.paths
  const effective_base_path = asNonEmptyString(paths?.effectiveBasePath)
  const effective_masc_root = asNonEmptyString(paths?.effectiveMascRoot)
  if (!effective_base_path || !effective_masc_root) {
    return err(decodeFailed('서버 Query.dashboardShell 응답에서 작업 공간 경로(effectiveBasePath, effectiveMascRoot)를 확인하지 못했습니다.', 'missing_workspace_paths'))
  }
  return ok({ effective_base_path, effective_masc_root })
}
