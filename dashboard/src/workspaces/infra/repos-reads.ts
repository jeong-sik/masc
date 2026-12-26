/**
 * Infra > Repos: the four reads of the tab, each a resource-cache entry.
 *
 * - Query.repositories                          list (no git subprocess)
 * - Query.repositoryPulls                       GitHub PR snapshot for every repository
 * - GET /api/v1/git/status?repo_id=<id>         working tree of one repository
 * - GET /api/v1/ide/repository-activity         Keeper file writes (OkData envelope)
 */

import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import {
  apiGet,
  apiRequest,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  resourceCache,
  type ApiError,
  type AuthSession,
  type Observed,
} from '../../core'
import { fetchRelayQuery } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import {
  expectNullableStringField,
  expectOptionalRecordArrayField,
  expectRequiredNumberField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import type { ReposReadsRepositoriesQuery } from '../../__generated__/ReposReadsRepositoriesQuery.graphql'
import type { ReposReadsRepositoryPullsQuery } from '../../__generated__/ReposReadsRepositoryPullsQuery.graphql'
import { decodeGitStatus, type RepoGitState } from './repos-git-model'
import { type RepoStatus } from './repos-model'
import type {
  PullChecks,
  PullFailure,
  PullHeadReview,
  PullKeepers,
  PullMergeable,
  PullReader,
  PullReview,
  PullsSnapshot,
  RepoPull,
  RepoPullsEntry,
  RepoPullsState,
  TokenFileError,
} from './repos-pulls-model'
import type { FileChange, InfraRepository, RepoActivityChange, RepoActivityData } from './types'
import { asCount } from '../../lib/json-coerce'

const reposReadsRepositoriesQuery = graphql`
  query ReposReadsRepositoriesQuery {
    repositories {
      repositoryId
      name
      resolvedLocalPath
      status
      errorMessage
      autoSync
      syncInterval
      updatedAt
    }
  }
`

const reposReadsRepositoryPullsQuery = graphql`
  query ReposReadsRepositoryPullsQuery {
    repositoryPulls {
      reader {
        __typename
        ... on PullsReaderNotDeclared {
          notDeclared
        }
        ... on PullsReaderDeclarationInvalid {
          reason
        }
        ... on PullsReaderTokenUnreadable {
          error
        }
        ... on PullsReaderReady {
          ready
        }
      }
      keepers {
        __typename
        ... on PullsKeepersNotListed {
          notListed
        }
        ... on PullsKeepersListed {
          listed
        }
        ... on PullsKeepersListFailed {
          reason
        }
      }
      repositoriesError
      repositories {
        repositoryId
        slug
        pulls {
          __typename
          ... on PullsNotRead {
            notRead
          }
          ... on PullsNotGithub {
            notGithub
          }
          ... on PullsRead {
            observedAt
            undecodable
            pulls {
              number
              draft
              checks
              review
              mergeable
              headReview
              author
              keeper
              title
            }
          }
          ... on PullsFailed {
            observedAt
            failure {
              __typename
              ... on PullsRepositoryNotVisible {
                notVisible
              }
              ... on PullsTokenRejected {
                rejected
              }
              ... on PullsRateLimited {
                resetAt
              }
              ... on PullsForbidden {
                status
              }
              ... on PullsHttpStatus {
                status
              }
              ... on PullsGraphqlErrors {
                messages
              }
              ... on PullsTransportFailed {
                message
              }
              ... on PullsResponseUnreadable {
                message
              }
            }
          }
        }
      }
    }
  }
`

const REPO_LIST_READ = 'Query.repositories'

type RelayRepositoryRow = ReposReadsRepositoriesQuery['response']['repositories'][number]
type RelayPullsData = ReposReadsRepositoryPullsQuery['response']['repositoryPulls']
type RelayPullsReader = RelayPullsData['reader']
type RelayPullsKeepers = RelayPullsData['keepers']
type RelayPullsState = RelayPullsData['repositories'][number]['pulls']
type RelayPullsRead = Extract<RelayPullsState, { readonly __typename: 'PullsRead' }>
type RelayPullRequest = RelayPullsRead['pulls'][number]
type RelayPullsFailed = Extract<RelayPullsState, { readonly __typename: 'PullsFailed' }>
type RelayPullsFailure = RelayPullsFailed['failure']
type RelayTokenFileError = Extract<RelayPullsReader, { readonly __typename: 'PullsReaderTokenUnreadable' }>['error']

function stringOrNull(raw: unknown): string | null {
  return typeof raw === 'string' && raw !== '' ? raw : null
}

function mapRelayRepositoryStatus(
  status: RelayRepositoryRow['status'],
  errorMessage: string | null | undefined,
): RepoStatus {
  switch (status) {
    case 'ACTIVE': return { kind: 'active' }
    case 'PAUSED': return { kind: 'paused' }
    case 'CLONING': return { kind: 'cloning' }
    case 'ERROR':
      return { kind: 'error', message: stringOrNull(errorMessage) }
    default: {
      const _exhaustive: '%future added value' = status
      return { kind: 'unknown', raw: typeof _exhaustive === 'string' ? _exhaustive : '' }
    }
  }
}

function mapRelayRepositories(
  rows: ReposReadsRepositoriesQuery['response']['repositories'],
): readonly InfraRepository[] {
  if (!Array.isArray(rows)) {
    throw new Error(`${REPO_LIST_READ}: the answer has no \`repositories\` list`)
  }
  return rows.map((row, index) => {
    const where = `${REPO_LIST_READ} repositories[${index}]`
    if (row === null || typeof row !== 'object') {
      throw new Error(`${where}: 예상된 객체가 아닙니다.`)
    }
    const id = typeof row.repositoryId === 'string' ? row.repositoryId.trim() : ''
    const name = typeof row.name === 'string' ? row.name.trim() : ''
    if (id === '' || name === '') {
      throw new Error(`${where}: "repositoryId"와 "name" 필드는 비어 있을 수 없습니다.`)
    }
    return {
      id,
      name,
      local_path: stringOrNull(row.resolvedLocalPath),
      status: mapRelayRepositoryStatus(row.status, row.errorMessage),
      auto_sync: typeof row.autoSync === 'boolean' ? row.autoSync : null,
      sync_interval: typeof row.syncInterval === 'number' && row.syncInterval > 0 ? row.syncInterval : null,
      updated_at: typeof row.updatedAt === 'number' && row.updatedAt > 0 ? row.updatedAt : null,
    }
  })
}

function mapRelayTokenFileError(error: RelayTokenFileError): TokenFileError {
  switch (error) {
    case 'RELATIVE_PATH': return 'relative_path'
    case 'NOT_AN_OWNED_REGULAR_FILE': return 'not_an_owned_regular_file'
    case 'MISSING': return 'missing'
    case 'NOT_PRIVATE': return 'not_private'
    case 'EMPTY': return 'empty'
    case 'CONTROL_CHARACTER': return 'control_character'
    case 'JSON_DOCUMENT': return 'json_document'
    default: {
      const _exhaustive: '%future added value' = error
      throw new Error(`pulls: unknown reader.error (${String(_exhaustive)})`)
    }
  }
}

function mapRelayReader(reader: RelayPullsReader): PullReader {
  if (!reader || typeof reader !== 'object') throw new Error('pulls: reader is not an object')
  switch (reader.__typename) {
    case 'PullsReaderNotDeclared': return { kind: 'not_declared' }
    case 'PullsReaderDeclarationInvalid':
      if (typeof reader.reason !== 'string') throw new Error('pulls: reader.reason is not a string')
      return { kind: 'declaration_invalid', reason: reader.reason }
    case 'PullsReaderTokenUnreadable':
      return { kind: 'token_unreadable', error: mapRelayTokenFileError(reader.error) }
    case 'PullsReaderReady': return { kind: 'ready' }
    default: {
      const _exhaustive: '%other' = reader.__typename
      throw new Error(`pulls: unknown reader state (${String(_exhaustive)})`)
    }
  }
}

function mapRelayKeepers(keepers: RelayPullsKeepers): PullKeepers {
  if (!keepers || typeof keepers !== 'object') throw new Error('pulls: keepers is not an object')
  switch (keepers.__typename) {
    case 'PullsKeepersNotListed': return { kind: 'not_listed' }
    case 'PullsKeepersListed': return { kind: 'listed' }
    case 'PullsKeepersListFailed':
      if (typeof keepers.reason !== 'string') throw new Error('pulls: keepers.reason is not a string')
      return { kind: 'list_failed', reason: keepers.reason }
    default: {
      const _exhaustive: '%other' = keepers.__typename
      throw new Error(`pulls: unknown keepers state (${String(_exhaustive)})`)
    }
  }
}

function mapRelayPullChecks(value: RelayPullRequest['checks']): PullChecks | null {
  switch (value) {
    case 'PASSING': return 'passing'
    case 'FAILING': return 'failing'
    case 'RUNNING': return 'running'
    case 'NONE': return 'none'
    default: {
      const _exhaustive: '%future added value' = value
      void _exhaustive
      return null
    }
  }
}

function mapRelayPullReview(value: RelayPullRequest['review']): PullReview | null {
  switch (value) {
    case 'APPROVED': return 'approved'
    case 'CHANGES_REQUESTED': return 'changes_requested'
    case 'WAITING': return 'waiting'
    case 'NONE': return 'none'
    default: {
      const _exhaustive: '%future added value' = value
      void _exhaustive
      return null
    }
  }
}

function mapRelayPullMergeable(value: RelayPullRequest['mergeable']): PullMergeable | null {
  switch (value) {
    case 'MERGEABLE': return 'mergeable'
    case 'CONFLICTING': return 'conflicting'
    case 'UNKNOWN': return 'unknown'
    default: {
      const _exhaustive: '%future added value' = value
      void _exhaustive
      return null
    }
  }
}

function mapRelayPullHeadReview(value: RelayPullRequest['headReview']): PullHeadReview | null {
  switch (value) {
    case 'REVIEWED_ON_HEAD': return 'reviewed_on_head'
    case 'NOT_REVIEWED_ON_HEAD': return 'not_reviewed_on_head'
    case 'REVIEW_HISTORY_INCOMPLETE': return 'review_history_incomplete'
    case 'UNKNOWN': return 'unknown'
    default: {
      const _exhaustive: '%future added value' = value
      void _exhaustive
      return null
    }
  }
}

function mapRelayPull(raw: RelayPullRequest): RepoPull | null {
  if (!raw || typeof raw !== 'object') return null
  const number = asCount(raw.number)
  const checks = mapRelayPullChecks(raw.checks)
  const review = mapRelayPullReview(raw.review)
  const mergeable = mapRelayPullMergeable(raw.mergeable)
  const headReview = mapRelayPullHeadReview(raw.headReview)
  if (number === null || typeof raw.draft !== 'boolean' || !checks || !review || !mergeable || !headReview) {
    return null
  }
  return {
    number,
    draft: raw.draft,
    checks,
    review,
    mergeable,
    headReview,
    author: stringOrNull(raw.author),
    keeper: stringOrNull(raw.keeper),
    title: stringOrNull(raw.title),
  }
}

function mapRelayPullsFailure(failure: RelayPullsFailure): PullFailure {
  if (!failure || typeof failure !== 'object') throw new Error('pulls: failure is not an object')
  switch (failure.__typename) {
    case 'PullsRepositoryNotVisible': return { kind: 'repository_not_visible' }
    case 'PullsTokenRejected': return { kind: 'token_rejected' }
    case 'PullsRateLimited':
      if (failure.resetAt !== null && typeof failure.resetAt !== 'number') {
        throw new Error('pulls: failure.resetAt is neither a number nor null')
      }
      return { kind: 'rate_limited', resetAt: failure.resetAt }
    case 'PullsForbidden': {
      const status = asCount(failure.status)
      if (status === null) throw new Error('pulls: failure.status is not a number')
      return { kind: 'forbidden', status }
    }
    case 'PullsHttpStatus': {
      const status = asCount(failure.status)
      if (status === null) throw new Error('pulls: failure.status is not a number')
      return { kind: 'http_status', status }
    }
    case 'PullsGraphqlErrors':
      if (!Array.isArray(failure.messages) || !failure.messages.every((m): m is string => typeof m === 'string')) {
        throw new Error('pulls: failure.messages is not a list of strings')
      }
      return { kind: 'graphql_errors', messages: failure.messages }
    case 'PullsTransportFailed':
      if (typeof failure.message !== 'string') throw new Error('pulls: failure.message is not a string')
      return { kind: 'transport_failed', message: failure.message }
    case 'PullsResponseUnreadable':
      if (typeof failure.message !== 'string') throw new Error('pulls: failure.message is not a string')
      return { kind: 'response_unreadable', message: failure.message }
    default: {
      const _exhaustive: '%other' = failure.__typename
      throw new Error(`pulls: unknown failure kind (${String(_exhaustive)})`)
    }
  }
}

function mapRelayRepoPullsState(state: RelayPullsState): RepoPullsState {
  if (!state || typeof state !== 'object') throw new Error('pulls: repository entry has no pulls state')
  switch (state.__typename) {
    case 'PullsNotRead': return { kind: 'not_read' }
    case 'PullsNotGithub': return { kind: 'not_github' }
    case 'PullsRead': {
      if (typeof state.observedAt !== 'number') throw new Error('pulls: observedAt is not a number')
      if (!Array.isArray(state.pulls)) throw new Error('pulls: read state has no pulls list')
      const serverUnreadable = asCount(state.undecodable)
      if (serverUnreadable === null) throw new Error('pulls: undecodable is not a count')
      const parsed = state.pulls.map(mapRelayPull)
      const pulls = parsed.filter((pull): pull is RepoPull => pull !== null)
      return {
        kind: 'read',
        observedAt: state.observedAt,
        pulls,
        unreadable: serverUnreadable + (parsed.length - pulls.length),
      }
    }
    case 'PullsFailed':
      if (typeof state.observedAt !== 'number') throw new Error('pulls: observedAt is not a number')
      return { kind: 'failed', observedAt: state.observedAt, failure: mapRelayPullsFailure(state.failure) }
    default: {
      const _exhaustive: '%other' = state.__typename
      throw new Error(`pulls: unknown pulls state (${String(_exhaustive)})`)
    }
  }
}

function mapRelayPullsSnapshot(raw: RelayPullsData): PullsSnapshot {
  if (!raw || typeof raw !== 'object' || !Array.isArray(raw.repositories)) {
    throw new Error('pulls: missing repositories')
  }
  const byRepo = new Map<string, RepoPullsEntry>()
  for (const entry of raw.repositories) {
    if (!entry || typeof entry !== 'object' || typeof entry.repositoryId !== 'string') {
      throw new Error('pulls: entry has no repositoryId')
    }
    byRepo.set(entry.repositoryId, {
      slug: stringOrNull(entry.slug),
      pulls: mapRelayRepoPullsState(entry.pulls),
    })
  }
  return {
    reader: mapRelayReader(raw.reader),
    keepers: mapRelayKeepers(raw.keepers),
    repositoriesError: stringOrNull(raw.repositoriesError),
    byRepo,
  }
}

async function fetchRepos(signal: AbortSignal): Promise<Result<readonly InfraRepository[], ApiError>> {
  const res = await fetchRelayQuery<ReposReadsRepositoriesQuery>(reposReadsRepositoriesQuery, {}, { signal })
  if (!res.ok) return res
  try {
    return ok(mapRelayRepositories(res.value.repositories))
  } catch (cause) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: cause instanceof Error ? cause.message : '저장소 목록 응답을 읽지 못했습니다.',
      retryable: false,
      cause,
    })
  }
}

async function fetchPulls(signal: AbortSignal): Promise<Result<PullsSnapshot, ApiError>> {
  const res = await fetchRelayQuery<ReposReadsRepositoryPullsQuery>(reposReadsRepositoryPullsQuery, {}, { signal })
  if (!res.ok) return res
  try {
    return ok(mapRelayPullsSnapshot(res.value.repositoryPulls))
  } catch (cause) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: cause instanceof Error ? cause.message : 'PR 스냅샷 응답을 읽지 못했습니다.',
      retryable: false,
      cause,
    })
  }
}

export const REPOS_KEY = 'infra:repositories'
export const PULLS_KEY = 'infra:repository-pulls'
export const gitKey = (repoId: string): string => `infra:repo-git:${repoId}`
export const activityKey = (repoId: string): string => `infra:repo-activity:${repoId}`

const LIST_TTL_MS = 20_000
const PULLS_TTL_MS = 30_000

/** `manual` reads again even when the cached answer is still fresh. */
export type Reason = 'mount' | 'manual'

/** The repository list, pull requests, and git status are `Workspace_read`
 *  routes (admitted Admin and Worker sessions; Player denied). */
export function canReadRepos(session: AuthSession): boolean {
  return canAccessMemberWorkspace(session)
}

/** Registering, syncing, and the Keeper write record are `CanAdmin` routes. */
export function canAdminRepos(session: AuthSession): boolean {
  return canAccessAdmin(session)
}

/** What the cache holds for a key this session may not read: no request goes
 *  out, and the entry stays as it was. */
function unread<T>(key: string): Promise<Observed<T>> {
  return Promise.resolve(resourceCache.observe<T>(key).peek())
}

function decodeFileChange(change: Record<string, unknown>, where: string): FileChange {
  const kind = expectRequiredStringField(change, 'kind', where)
  switch (kind) {
    case 'edit':
      return {
        kind,
        before: expectRequiredStringField(change, 'before', where),
        after: expectRequiredStringField(change, 'after', where),
      }
    case 'write':
      return { kind, content: expectRequiredStringField(change, 'content', where) }
    case 'insert':
      return {
        kind,
        line: expectRequiredNumberField(change, 'line', where),
        text: expectRequiredStringField(change, 'text', where),
      }
    case 'from_host':
      return { kind }
    case 'materialize':
      return { kind, sha256: expectRequiredStringField(change, 'sha256', where) }
    default:
      throw new Error(`${where}: unknown file change "${kind}"`)
  }
}

function decodeRepoActivityChange(row: Record<string, unknown>, where: string): RepoActivityChange {
  if (typeof row.succeeded !== 'boolean') throw new Error(`${where}: succeeded is not a boolean`)
  const path = expectRequiredStringField(expectRequiredRecordField(row, 'location', where), 'path', where)
  return {
    at: expectRequiredNumberField(row, 'at', where),
    keeper: expectRequiredStringField(row, 'keeper', where),
    turn: row.turn === null ? null : expectRequiredNumberField(row, 'turn', where),
    task_id: expectNullableStringField(row, 'task_id', where),
    // A Keeper that tried to write the repository's own folder: the path inside the repository is empty.
    path: path === '' ? './' : path,
    change: decodeFileChange(expectRequiredRecordField(row, 'change', where), where),
    succeeded: row.succeeded,
  }
}

/** `changes` left out reads as none; `changes` that is not a list, or that
 *  holds a write this screen cannot read, fails the read. */
function decodeRepoActivityData(raw: unknown): RepoActivityData {
  const ctx = 'GET /api/v1/ide/repository-activity'
  const rec = expectWireRecord(raw, ctx)
  const changes = expectOptionalRecordArrayField<Record<string, unknown>>(rec, 'changes', ctx)
    .map((row, index) => decodeRepoActivityChange(row, `${ctx} changes[${index}]`))
  return {
    repo_id: typeof rec.repo_id === 'string' ? rec.repo_id : '',
    window_hours: typeof rec.window_hours === 'number' ? rec.window_hours : 24,
    incomplete: typeof rec.incomplete === 'number' ? rec.incomplete : 0,
    unattributed: typeof rec.unattributed === 'number' ? rec.unattributed : 0,
    changes,
  }
}

export function loadRepos(reason: Reason): Promise<Observed<readonly InfraRepository[]>> {
  if (!canReadRepos(authSession.peek())) return unread(REPOS_KEY)
  return resourceCache.fetch<readonly InfraRepository[]>(
    REPOS_KEY,
    fetchRepos,
    { ttlMs: LIST_TTL_MS, topics: ['repositories'], reason },
  )
}

export function loadPulls(reason: Reason): Promise<Observed<PullsSnapshot>> {
  if (!canReadRepos(authSession.peek())) return unread(PULLS_KEY)
  return resourceCache.fetch<PullsSnapshot>(
    PULLS_KEY,
    fetchPulls,
    { ttlMs: PULLS_TTL_MS, topics: ['repositories'], reason },
  )
}

export function loadGit(repoId: string, reason: Reason): Promise<Observed<RepoGitState>> {
  if (!canReadRepos(authSession.peek())) return unread(gitKey(repoId))
  return resourceCache.fetch<RepoGitState>(
    gitKey(repoId),
    (signal) => apiGet<RepoGitState>(
      `/api/v1/git/status?repo_id=${encodeURIComponent(repoId)}`,
      { signal, decode: decodeGitStatus },
    ),
    { ttlMs: LIST_TTL_MS, topics: ['repositories'], reason },
  )
}

export function loadActivity(repoId: string, reason: Reason): Promise<Observed<RepoActivityData>> {
  if (!canAdminRepos(authSession.peek())) return unread(activityKey(repoId))
  return resourceCache.fetch<RepoActivityData>(
    activityKey(repoId),
    (signal) => apiRequest<RepoActivityData>({
      method: 'GET',
      path: `/api/v1/ide/repository-activity?repo_id=${encodeURIComponent(repoId)}&window_hours=24`,
      envelope: 'ok_data',
      decode: decodeRepoActivityData,
      signal,
    }),
    { ttlMs: LIST_TTL_MS, topics: ['repository_activity'], reason },
  )
}

/** A topic event marks an entry stale without fetching; the mounted view is
 *  what reads it again. An answer outdated while it was in flight arrives
 *  already stale, so this follows every cache state, not only the flag
 *  turning on. A fetch in flight for the current state absorbs the call. */
export function useRefetchWhenStale(observed: Observed<unknown>, refetch: () => void): void {
  useEffect(() => {
    if (observed.kind === 'value' && observed.stale) refetch()
  }, [observed])
}
