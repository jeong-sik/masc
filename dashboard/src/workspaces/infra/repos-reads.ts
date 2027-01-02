/**
 * Infra > Repos: the three reads of the tab.
 *
 * - ReposReadsQuery                             every repository with its open pull requests (no git subprocess).
 *                                               The answer lives in the Relay store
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
import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import { createStoreRead } from '../../core/relay-store-read'
import {
  describeWireType,
  expectNullableStringField,
  expectRecordElements,
  expectRequiredArrayField,
  expectRequiredNumberField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import reposReadsQueryNode, { type ReposReadsQuery } from '../../__generated__/ReposReadsQuery.graphql'
import { decodeGitStatus, type RepoGitState } from './repos-git-model'
import type { FileChange, RepoActivityChange, RepoActivityData } from './types'

void graphql`
  query ReposReadsQuery {
    ...ReposTab_query
  }
`

export const gitKey = (repoId: string): string => `infra:repo-git:${repoId}`
export const activityKey = (repoId: string): string => `infra:repo-activity:${repoId}`

const LIST_TTL_MS = 20_000

/** The server announces `repositories` on every status write, a clone's start
 *  and end included. */
const REPOSITORY_TOPICS = ['repositories']

export const reposRead = createStoreRead<ReposReadsQuery>({
  key: 'infra:repositories',
  node: reposReadsQueryNode,
  variables: {},
  ttlMs: LIST_TTL_MS,
  topics: REPOSITORY_TOPICS,
})

/** `manual` reads again even when the cached answer is still fresh. */
export type Reason = 'mount' | 'manual'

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

function decodeOptionalTurnRef(row: Record<string, unknown>, where: string): string | null {
  const value = row['turn_ref']
  if (value === undefined || value === null) return null
  if (typeof value !== 'string') {
    throw new Error(`${where}: "turn_ref" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  const trimmed = value.trim()
  return trimmed.length > 0 ? trimmed : null
}

function decodeRepoActivityChange(row: Record<string, unknown>, where: string): RepoActivityChange {
  if (typeof row.succeeded !== 'boolean') throw new Error(`${where}: succeeded is not a boolean`)
  const path = expectRequiredStringField(expectRequiredRecordField(row, 'location', where), 'path', where)
  return {
    at: expectRequiredNumberField(row, 'at', where),
    keeper: expectRequiredStringField(row, 'keeper', where),
    turn: row.turn === null ? null : expectRequiredNumberField(row, 'turn', where),
    turn_ref: decodeOptionalTurnRef(row, where),
    task_id: expectNullableStringField(row, 'task_id', where),
    // A Keeper that tried to write the repository's own folder: the path inside the repository is empty.
    path: path === '' ? './' : path,
    change: decodeFileChange(expectRequiredRecordField(row, 'change', where), where),
    succeeded: row.succeeded,
  }
}

export function decodeRepoActivityData(raw: unknown): RepoActivityData {
  const ctx = 'GET /api/v1/ide/repository-activity'
  const rec = expectWireRecord(raw, ctx)
  const changes = expectRecordElements(expectRequiredArrayField(rec, 'changes', ctx), 'changes', ctx)
    .map((row, index) => decodeRepoActivityChange(row, `${ctx} changes[${index}]`))
  return {
    incomplete: expectRequiredNumberField(rec, 'incomplete', ctx),
    unattributed: expectRequiredNumberField(rec, 'unattributed', ctx),
    changes,
  }
}

/** Honest user-facing failure text for `/api/v1/ide/repository-activity` and `/file-activity`,
 *  including HTTP 503 `tool_call_store_unavailable` from PR 1A. */
export function repoActivityFailureText(error: ApiError): string {
  if (error.code === SERVER_BOOTING_CODE) return error.message
  if (error.code === 'tool_call_store_unavailable') {
    return '도구 호출 색인 저장소를 일시적으로 읽을 수 없습니다. 색인 재구축 또는 복구 후 다시 시도하세요.'
  }
  return error.message
}

export function loadGit(repoId: string, reason: Reason): Promise<Observed<RepoGitState>> {
  if (!canAccessMemberWorkspace(authSession.peek())) return unread(gitKey(repoId))
  return resourceCache.fetch<RepoGitState>(
    gitKey(repoId),
    (signal) => apiGet<RepoGitState>(
      `/api/v1/git/status?repo_id=${encodeURIComponent(repoId)}`,
      { signal, decode: decodeGitStatus },
    ),
    { ttlMs: LIST_TTL_MS, topics: REPOSITORY_TOPICS, reason },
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
