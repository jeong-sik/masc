import { graphql } from 'relay-runtime'
import { fetchRelayQuery, RelayTransportError } from '../core/relay-environment'
import type { RepositoriesListQuery } from '../__generated__/RepositoriesListQuery.graphql'
import { del, post, type GetOptions } from './core'

const repositoriesListQuery = graphql`
  query RepositoriesListQuery {
    repositories {
      repositoryId
      name
      url
      codebase
      resolvedLocalPath
      defaultBranch
      status
      autoSync
      syncInterval
      updatedAt
    }
  }
`

export type RepoStatus = 'active' | 'paused' | 'cloning' | 'error' | 'unknown'

export type RepositoryAdvanceOutcome =
  | { state: 'advanced'; behind: number }
  | { state: 'already_current' }
  | { state: 'skipped_dirty'; staged: number; unstaged: number; conflicted: number }
  | { state: 'skipped_not_on_default_branch'; current_branch: string }
  | { state: 'fast_forward_refused'; behind: number; reason: string }
  | { state: 'advance_inspect_failed'; reason: string }

/** Reads a sync response. Fetch success and worktree advancement are
 *  independent server outcomes; a response this build cannot read throws. */
export function decodeRepositoryAdvance(raw: unknown, id: string): RepositoryAdvanceOutcome {
  if (!isRecord(raw) || raw.id !== id || raw.status !== 'active' || !isRecord(raw.advance)) {
    throw new Error('Malformed repository sync response')
  }
  const advance = raw.advance
  const count = (value: unknown): value is number => typeof value === 'number'
    && Number.isSafeInteger(value) && value >= 0
  switch (advance.state) {
    case 'advanced':
      if (count(advance.behind)) return { state: advance.state, behind: advance.behind }
      break
    case 'already_current': return { state: advance.state }
    case 'skipped_dirty':
      if (count(advance.staged) && count(advance.unstaged) && count(advance.conflicted)) {
        return { state: advance.state, staged: advance.staged, unstaged: advance.unstaged, conflicted: advance.conflicted }
      }
      break
    case 'skipped_not_on_default_branch':
      if (typeof advance.current_branch === 'string') return { state: advance.state, current_branch: advance.current_branch }
      break
    case 'fast_forward_refused':
      if (count(advance.behind) && typeof advance.reason === 'string') {
        return { state: advance.state, behind: advance.behind, reason: advance.reason }
      }
      break
    case 'advance_inspect_failed':
      if (typeof advance.reason === 'string') return { state: advance.state, reason: advance.reason }
      break
  }
  throw new Error('Malformed repository advance outcome')
}

export function repositoryAdvanceSummary(outcome: RepositoryAdvanceOutcome): { message: string; tone: 'success' | 'warning' } {
  switch (outcome.state) {
    case 'advanced': return { message: `원격의 새 커밋 ${outcome.behind}개를 작업 트리에 반영했습니다.`, tone: 'success' }
    case 'already_current': return { message: '작업 트리가 이미 원격과 같습니다.', tone: 'success' }
    case 'skipped_dirty': {
      const parts: string[] = []
      if (outcome.conflicted > 0) parts.push(`충돌 ${outcome.conflicted}`)
      if (outcome.unstaged > 0) parts.push(`수정 ${outcome.unstaged}`)
      if (outcome.staged > 0) parts.push(`staged ${outcome.staged}`)
      const what = parts.length > 0 ? `커밋 안 된 변경(${parts.join(' · ')})` : '커밋 안 된 변경'
      return { message: `원격은 가져왔습니다. ${what}이 있어 작업 트리는 그대로 두었습니다.`, tone: 'warning' }
    }
    case 'skipped_not_on_default_branch':
      return { message: `원격은 가져왔습니다. 작업 트리가 기본 브랜치가 아닌 ${outcome.current_branch}에 있어 그대로 두었습니다.`, tone: 'warning' }
    case 'fast_forward_refused':
      return { message: `원격은 가져왔습니다. 새 커밋 ${outcome.behind}개를 작업 트리에 반영하지 못했습니다: ${outcome.reason}`, tone: 'warning' }
    case 'advance_inspect_failed':
      return { message: `원격은 가져왔습니다. 작업 트리 상태를 확인하지 못했습니다: ${outcome.reason}`, tone: 'warning' }
  }
}

export async function requestRepositorySync(id: string): Promise<RepositoryAdvanceOutcome> {
  return decodeRepositoryAdvance(await post<unknown>(`/api/v1/repositories/${encodeURIComponent(id)}/sync`, {}), id)
}

export type RepositoryGitStatus =
  | {
      state: 'available'
      source: string
      dirty: boolean
      changed_files: number
      staged_files: number
      unstaged_files: number
      untracked_files: number
      conflicted_files: number
    }
  | {
      state: 'unavailable'
      source: string
      error: string
    }

export interface Repository {
  id: string
  name: string
  url: string
  /** Canonical codebase slug, minted by the server from
   *  the git remote. Clients carry it into co-view context and scope
   *  queries; they never derive it from `url`. Null when the remote
   *  cannot canonicalize. */
  codebase: string | null
  local_path: string
  default_branch: string
  status: RepoStatus
  auto_sync: boolean
  sync_interval: number
  created_at: string | number | null
  updated_at: string | number | null
  git_status?: RepositoryGitStatus | null
}

export function normalizeRepoStatus(raw: string | undefined): RepoStatus {
  // Anti-pattern §2 escape: previously the `default` arm coerced unknown
  // statuses to `'active'`, silently hiding malformed wire data. Map only
  // recognized strings to first-class statuses; anything else surfaces as
  // `'unknown'` so the UI can render an explicit warning state instead of
  // pretending the repo is healthy.
  switch (raw?.toLowerCase()) {
    case 'active': return 'active'
    case 'paused': return 'paused'
    case 'cloning': return 'cloning'
    case 'error': return 'error'
    default: return 'unknown'
  }
}

export function repositoryRows(raw: unknown): unknown[] {
  if (Array.isArray(raw)) return raw
  if (raw && typeof raw === 'object') {
    const record = raw as Record<string, unknown>
    if (Array.isArray(record.repositories)) return record.repositories
    if (record.ok === true && Array.isArray(record.data)) return record.data
  }
  return []
}

function isRecord(raw: unknown): raw is Record<string, unknown> {
  return raw !== null && typeof raw === 'object' && !Array.isArray(raw)
}

function finiteNumber(raw: unknown): number | null {
  return typeof raw === 'number' && Number.isFinite(raw) ? raw : null
}

export function normalizeRepositoryGitStatus(raw: unknown): RepositoryGitStatus | null {
  if (!isRecord(raw)) return null
  const source = typeof raw.source === 'string' ? raw.source : ''
  const state = typeof raw.state === 'string' ? raw.state : ''
  if (state === 'available') {
    const changed_files = finiteNumber(raw.changed_files)
    const staged_files = finiteNumber(raw.staged_files)
    const unstaged_files = finiteNumber(raw.unstaged_files)
    const untracked_files = finiteNumber(raw.untracked_files)
    const conflicted_files = finiteNumber(raw.conflicted_files)
    if (
      typeof raw.dirty === 'boolean'
      && changed_files !== null
      && staged_files !== null
      && unstaged_files !== null
      && untracked_files !== null
      && conflicted_files !== null
    ) {
      return {
        state: 'available',
        source,
        dirty: raw.dirty,
        changed_files,
        staged_files,
        unstaged_files,
        untracked_files,
        conflicted_files,
      }
    }
    return {
      state: 'unavailable',
      source,
      error: 'malformed repository git_status payload',
    }
  }
  if (state === 'unavailable') {
    return {
      state: 'unavailable',
      source,
      error: typeof raw.error === 'string' ? raw.error : 'repository git status unavailable',
    }
  }
  return {
    state: 'unavailable',
    source,
    error: 'unknown repository git_status state',
  }
}

export function normalizeRepository(raw: unknown): Repository | null {
  if (!raw || typeof raw !== 'object') return null
  const r = raw as Record<string, unknown>
  const id = typeof r.id === 'string' ? r.id : ''
  const name = typeof r.name === 'string' ? r.name : ''
  if (!id || !name) return null
  return {
    id,
    name,
    url: typeof r.url === 'string' ? r.url : '',
    codebase: typeof r.codebase === 'string' && r.codebase !== '' ? r.codebase : null,
    local_path: typeof r.local_path === 'string' ? r.local_path : '',
    default_branch: typeof r.default_branch === 'string' ? r.default_branch : 'main',
    status: normalizeRepoStatus(typeof r.status === 'string' ? r.status : undefined),
    auto_sync: r.auto_sync === true,
    sync_interval: typeof r.sync_interval === 'number' ? r.sync_interval : 300,
    created_at: typeof r.created_at === 'string' || typeof r.created_at === 'number' ? r.created_at : null,
    updated_at: typeof r.updated_at === 'string' || typeof r.updated_at === 'number' ? r.updated_at : null,
    git_status: normalizeRepositoryGitStatus(r.git_status),
  }
}

type RelayRepository = RepositoriesListQuery['response']['repositories'][number]

function mapRelayRepoStatus(status: RelayRepository['status']): RepoStatus {
  switch (status) {
    case 'ACTIVE': return 'active'
    case 'PAUSED': return 'paused'
    case 'CLONING': return 'cloning'
    case 'ERROR': return 'error'
    default: {
      const _exhaustive: '%future added value' = status
      return normalizeRepoStatus(typeof _exhaustive === 'string' ? _exhaustive : undefined)
    }
  }
}

function mapRelayRepository(row: RelayRepository): Repository | null {
  if (!row || typeof row !== 'object') return null
  const id = typeof row.repositoryId === 'string' ? row.repositoryId : ''
  const name = typeof row.name === 'string' ? row.name : ''
  if (!id || !name) return null
  return {
    id,
    name,
    url: typeof row.url === 'string' ? row.url : '',
    codebase: typeof row.codebase === 'string' && row.codebase !== '' ? row.codebase : null,
    local_path: typeof row.resolvedLocalPath === 'string' ? row.resolvedLocalPath : '',
    default_branch: typeof row.defaultBranch === 'string' && row.defaultBranch !== '' ? row.defaultBranch : 'main',
    status: mapRelayRepoStatus(row.status),
    auto_sync: row.autoSync === true,
    sync_interval: typeof row.syncInterval === 'number' ? row.syncInterval : 300,
    created_at: null,
    updated_at: typeof row.updatedAt === 'number' && Number.isFinite(row.updatedAt) ? row.updatedAt : null,
    git_status: null,
  }
}

export async function fetchRepositoriesList(opts: GetOptions = {}): Promise<Repository[]> {
  const res = await fetchRelayQuery<RepositoriesListQuery>(
    repositoriesListQuery,
    {},
    {
      ...(opts.signal ? { signal: opts.signal } : {}),
      ...(opts.timeoutMs !== undefined ? { timeoutMs: opts.timeoutMs } : {}),
    },
  )
  if (!res.ok) {
    throw new RelayTransportError(res.error)
  }
  if (!Array.isArray(res.value.repositories)) return []
  return res.value.repositories.map(mapRelayRepository).filter((r): r is Repository => r !== null)
}

export async function discoverRepositories(): Promise<Repository[]> {
  const raw = await post<unknown>('/api/v1/repositories/discover', {})
  return repositoryRows(raw).map(normalizeRepository).filter((r): r is Repository => r !== null)
}

export async function removeRepository(id: string): Promise<void> {
  await del<unknown>(`/api/v1/repositories/${encodeURIComponent(id)}`)
}
