/**
 * Server-backed cross-domain global search (`Query.globalSearch`) for `⌘K`.
 *
 * Invariants:
 * - Zero work and zero network fetches when closed, signed out / non-member,
 *   empty query term, or narrowed to local-only scopes (`@`, `Sandbox`, `>`).
 * - Debounced per-query execution with `AbortController`, monotonic `requestSeq`,
 *   and `sessionEpoch` guards so stale responses never overwrite newer queries or
 *   leak across session transitions.
 * - Honest partial-read (`degradedBuckets`) and unsearched-sandbox
 *   (`unsearchedSandboxes` -> "찾아보지 않음") presentation: unsearched sandboxes
 *   are never silently collapsed into 0 matches.
 */

import { useEffect, useMemo, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import type {
  GlobalSearchRelayQuery,
  GlobalSearchScope,
} from '../__generated__/GlobalSearchRelayQuery.graphql'
import type { CommandSearchMatch } from '../components/primitives/command-search'
import {
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from '../core/auth'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { resolveCopy, type BilingualCopy } from '../lib/copy'
import { entityPath, ROUTE } from '../routes/paths'
import { isRouteLockedForSession, navigate } from '../routes/router'
import type { PaletteCommand } from './command-palette'
import type { PaletteScope } from './command-palette-entities'

export const globalSearchRelayQuery = graphql`
  query GlobalSearchRelayQuery(
    $query: String!
    $scopes: [GlobalSearchScope!]
    $limitPerBucket: Int
  ) {
    globalSearch(query: $query, scopes: $scopes, limitPerBucket: $limitPerBucket) {
      query
      limitPerBucket
      scopes
      totalHitCount
      buckets {
        scope
        status
        hitCount
        truncated
        searchedRootCount
        unsearchedSandboxCount
        hits {
          __typename
          ... on GlobalSearchBoardPostHit {
            nodeId
            postId
            title
            snippet
            author
            hearth
            visibility
            replyCount
            updatedAt
          }
          ... on GlobalSearchBoardCommentHit {
            nodeId
            commentId
            postId
            postTitle
            offset
            author
            snippet
            createdAt
          }
          ... on GlobalSearchWikiHit {
            nodeId
            slug
            title
            summary
            snippet
            snippetLine
            score
            updated
            tags
          }
          ... on GlobalSearchTaskHit {
            nodeId
            taskId
            title
            snippet
            status
            priority
            assignee
            updatedAt
          }
          ... on GlobalSearchGoalHit {
            nodeId
            goalId
            title
            snippet
            phase
            priority
            updatedAt
          }
          ... on GlobalSearchFileHit {
            repositoryId
            repositoryName
            path
            matchedLine
            snippet
            matchKind
          }
          ... on GlobalSearchMemoHit {
            repositoryId
            repositoryName
            path
            memoLine
            author
            kind
            text
          }
        }
      }
      degradedBuckets {
        scope
        reason
        message
      }
      unsearchedSandboxes {
        keeper
        backend
        reason
        message
      }
    }
  }
`

export type GlobalSearchPayload = GlobalSearchRelayQuery['response']['globalSearch']
export type GlobalSearchBucketPayload = GlobalSearchPayload['buckets'][number]
export type GlobalSearchHitPayload = GlobalSearchBucketPayload['hits'][number]
export type GlobalSearchDegradedPayload = GlobalSearchPayload['degradedBuckets'][number]
export type GlobalSearchUnsearchedSandboxPayload = GlobalSearchPayload['unsearchedSandboxes'][number]

export const GLOBAL_SEARCH_DEBOUNCE_MS = 140
export const GLOBAL_SEARCH_UNIFIED_LIMIT = 8
export const GLOBAL_SEARCH_SCOPED_LIMIT = 20

const ALL_GLOBAL_SEARCH_SCOPES: readonly GlobalSearchScope[] = [
  'BOARD_POSTS',
  'BOARD_COMMENTS',
  'WIKI',
  'TASKS',
  'GOALS',
  'FILES',
  'MEMOS',
]

const KNOWLEDGE_GLOBAL_SEARCH_SCOPES: readonly GlobalSearchScope[] = [
  'BOARD_POSTS',
  'BOARD_COMMENTS',
  'WIKI',
]

const TASKS_GLOBAL_SEARCH_SCOPES: readonly GlobalSearchScope[] = ['TASKS']
const GOALS_GLOBAL_SEARCH_SCOPES: readonly GlobalSearchScope[] = ['GOALS']
const FILES_GLOBAL_SEARCH_SCOPES: readonly GlobalSearchScope[] = ['FILES']
const MEMOS_GLOBAL_SEARCH_SCOPES: readonly GlobalSearchScope[] = ['MEMOS']

export function globalSearchScopesForPaletteScope(
  scope: PaletteScope,
): readonly GlobalSearchScope[] | null {
  switch (scope) {
    case 'all':
      return ALL_GLOBAL_SEARCH_SCOPES
    case 'tasks':
      return TASKS_GLOBAL_SEARCH_SCOPES
    case 'goals':
      return GOALS_GLOBAL_SEARCH_SCOPES
    case 'knowledge':
      return KNOWLEDGE_GLOBAL_SEARCH_SCOPES
    case 'files':
      return FILES_GLOBAL_SEARCH_SCOPES
    case 'memos':
      return MEMOS_GLOBAL_SEARCH_SCOPES
    case 'keepers':
    case 'sandboxes':
    case 'commands':
      return null
  }
}

function compactText(raw: string, maxChars = 96): string {
  const collapsed = raw.replace(/\s+/g, ' ').trim()
  if (collapsed.length <= maxChars) return collapsed
  return `${collapsed.slice(0, maxChars - 1)}…`
}

export function globalSearchBoardCommentPath(postId: string, commentId: string): string {
  const params = new URLSearchParams({ comment: commentId })
  return `${entityPath(ROUTE.knowledgeBoard, postId)}?${params}`
}

export function globalSearchFilePath(
  repositoryId: string,
  path: string,
  line?: number | null,
  memoKind?: string | null,
): string {
  const params = new URLSearchParams({ repo: repositoryId, path })
  if (line !== undefined && line !== null && line > 0) {
    params.set('line', String(line))
  }
  if (memoKind) {
    params.set('memo', memoKind)
  }
  return `${ROUTE.settingsRepositories}?${params}`
}

type KnownGlobalSearchScope = Exclude<GlobalSearchScope, '%future added value'>

const SCOPE_COPY: Readonly<Record<KnownGlobalSearchScope, BilingualCopy>> = {
  BOARD_POSTS: { ko: 'Board 글', en: 'Board posts' },
  BOARD_COMMENTS: { ko: 'Board 댓글', en: 'Board comments' },
  WIKI: { ko: 'Wiki', en: 'Wiki' },
  TASKS: { ko: 'Task', en: 'Tasks' },
  GOALS: { ko: 'Goal', en: 'Goals' },
  FILES: { ko: '파일', en: 'Files' },
  MEMOS: { ko: '메모', en: 'Memos' },
}

export function globalSearchScopeLabel(scope: GlobalSearchBucketPayload['scope']): string {
  switch (scope) {
    case 'BOARD_POSTS':
    case 'BOARD_COMMENTS':
    case 'WIKI':
    case 'TASKS':
    case 'GOALS':
    case 'FILES':
    case 'MEMOS':
      return resolveCopy(SCOPE_COPY[scope])
    default:
      return String(scope)
  }
}

export function globalSearchDegradedReasonLabel(
  reason: GlobalSearchDegradedPayload['reason'],
): string {
  switch (reason) {
    case 'UNAUTHORIZED':
      return resolveCopy({ ko: '권한 없음', en: 'Unauthorized' })
    case 'TRUNCATED':
      return resolveCopy({ ko: '결과 일부 생략', en: 'Results truncated' })
    case 'FILE_CAP_REACHED':
      return resolveCopy({ ko: '파일 수 상한 도달', en: 'File scan cap reached' })
    case 'BYTE_CAP_REACHED':
      return resolveCopy({ ko: '읽기 용량 상한 도달', en: 'Byte scan cap reached' })
    case 'FILE_TRUNCATED':
      return resolveCopy({ ko: '큰 파일 일부만 읽음', en: 'Large file truncated' })
    case 'TIMEOUT':
      return resolveCopy({ ko: '시간 제한으로 중단', en: 'Timed out' })
    case 'STORE_UNAVAILABLE':
      return resolveCopy({ ko: '저장소 읽기 불가', en: 'Store unavailable' })
    case 'PARTIAL_CHECKOUT_READ':
      return resolveCopy({ ko: '체크아웃 일부 읽기 실패', en: 'Partial checkout read' })
    case 'SANDBOX_UNSEARCHED':
      return resolveCopy({ ko: '샌드박스 찾아보지 않음', en: 'Sandboxes not searched' })
    default:
      return String(reason)
  }
}

export function globalSearchSandboxBackendLabel(
  backend: GlobalSearchUnsearchedSandboxPayload['backend'],
): string {
  switch (backend) {
    case 'DOCKER':
      return 'Docker'
    case 'MICRO_VM':
      return 'microVM'
    case 'REMOTE_SSH':
      return resolveCopy({ ko: '원격 SSH', en: 'Remote SSH' })
    case 'UNKNOWN':
      return resolveCopy({ ko: '알 수 없음', en: 'Unknown' })
    default:
      return String(backend)
  }
}

export function globalSearchSandboxSkipReasonLabel(
  reason: GlobalSearchUnsearchedSandboxPayload['reason'],
): string {
  switch (reason) {
    case 'HOST_ONLY_MODE':
      return resolveCopy({ ko: '호스트 체크아웃만 검색', en: 'Host checkouts only' })
    case 'STOPPED_VM_NOT_BOOTED':
      return resolveCopy({ ko: '꺼진 VM은 켜지 않음', en: 'Stopped VM not booted' })
    case 'ENDPOINT_OWNED_TREE':
      return resolveCopy({ ko: '원격 엔드포인트 전용 트리', en: 'Remote endpoint tree' })
    case 'PROFILE_UNREADABLE':
      return resolveCopy({ ko: '샌드박스 프로필 읽기 실패', en: 'Sandbox profile unreadable' })
    default:
      return String(reason)
  }
}

function formatTaskStatus(status: Extract<GlobalSearchHitPayload, { readonly __typename: 'GlobalSearchTaskHit' }>['status']): string {
  switch (status) {
    case 'TODO': return 'Todo'
    case 'CLAIMED': return 'Claimed'
    case 'IN_PROGRESS': return 'InProgress'
    case 'AWAITING_VERIFICATION': return 'AwaitingVerification'
    case 'DONE': return 'Done'
    case 'CANCELLED': return 'Cancelled'
    default: return String(status)
  }
}

function formatGoalPhase(phase: Extract<GlobalSearchHitPayload, { readonly __typename: 'GlobalSearchGoalHit' }>['phase']): string {
  switch (phase) {
    case 'EXECUTING': return 'Executing'
    case 'VERIFYING': return 'Verifying'
    case 'AWAITING_CONFIRMATION': return 'AwaitingConfirmation'
    case 'COMPLETED': return 'Completed'
    case 'DROPPED': return 'Dropped'
    case 'PAUSED': return 'Paused'
    case 'BLOCKED': return 'Blocked'
    default: return String(phase)
  }
}

function formatMemoKind(kind: Extract<GlobalSearchHitPayload, { readonly __typename: 'GlobalSearchMemoHit' }>['kind']): string {
  switch (kind) {
    case 'COMMENT': return resolveCopy({ ko: '코멘트', en: 'Comment' })
    case 'DECISION': return resolveCopy({ ko: '결정', en: 'Decision' })
    case 'QUESTION': return resolveCopy({ ko: '질문', en: 'Question' })
    case 'BOOKMARK': return resolveCopy({ ko: '북마크', en: 'Bookmark' })
    default: return resolveCopy({ ko: '메모', en: 'Memo' })
  }
}

/** Pure: map `GlobalSearchResult` hits into RBAC-gated `PaletteCommand` entries. */
export function buildGlobalSearchCommands(
  session: AuthSession,
  payload: GlobalSearchPayload | null,
): readonly PaletteCommand[] {
  if (!payload || !canAccessMemberWorkspace(session)) return []
  const memberLocked = isRouteLockedForSession('member', session)
  const out: PaletteCommand[] = []
  const seenIds = new Set<string>()

  const pushUnique = (cmd: PaletteCommand) => {
    if (seenIds.has(cmd.id)) return
    seenIds.add(cmd.id)
    out.push(cmd)
  }

  for (const bucket of payload.buckets) {
    for (const hit of bucket.hits) {
      switch (hit.__typename) {
        case 'GlobalSearchBoardPostHit': {
          const dest = entityPath(ROUTE.knowledgeBoard, hit.postId)
          const snippet = compactText(hit.snippet, 64)
          const sub = [
            hit.hearth ? `#${hit.hearth}` : null,
            hit.author || null,
            hit.replyCount > 0 ? `댓글 ${hit.replyCount}` : null,
            snippet || null,
          ].filter(Boolean).join(' · ')
          pushUnique({
            id: `board:${hit.postId}`,
            label: hit.title || hit.postId,
            category: 'Board',
            group: 'Board',
            subtitle: sub || undefined,
            keywords: ['board', '보드', '게시글', hit.postId, hit.title, hit.author, ...(hit.hearth ? [hit.hearth] : [])],
            destination: dest,
            locked: memberLocked,
            run: () => navigate(dest),
          })
          break
        }
        case 'GlobalSearchBoardCommentHit': {
          const dest = globalSearchBoardCommentPath(hit.postId, hit.commentId)
          const snippet = compactText(hit.snippet, 88)
          const sub = [hit.postTitle || hit.postId, hit.author || null].filter(Boolean).join(' · ')
          pushUnique({
            id: `board-comment:${hit.postId}:${hit.commentId}`,
            label: snippet || hit.postTitle || hit.commentId,
            category: 'Board 댓글',
            group: 'Board',
            subtitle: sub || undefined,
            keywords: ['board', 'comment', '댓글', hit.postId, hit.commentId, hit.postTitle, hit.author],
            destination: dest,
            locked: memberLocked,
            run: () => navigate(dest),
          })
          break
        }
        case 'GlobalSearchWikiHit': {
          const dest = entityPath(ROUTE.knowledgeWiki, hit.slug)
          const snippet = compactText(hit.snippet || hit.summary, 64)
          const sub = [
            hit.snippetLine !== null && hit.snippetLine !== undefined ? `L${hit.snippetLine}` : null,
            snippet || hit.slug,
            hit.tags.length > 0 ? hit.tags.slice(0, 2).join(', ') : null,
          ].filter(Boolean).join(' · ')
          pushUnique({
            id: `wiki:${hit.slug}`,
            label: hit.title || hit.slug,
            category: 'Wiki',
            group: 'Wiki',
            subtitle: sub || undefined,
            keywords: ['wiki', '위키', hit.slug, hit.title, ...hit.tags],
            destination: dest,
            locked: memberLocked,
            run: () => navigate(dest),
          })
          break
        }
        case 'GlobalSearchTaskHit': {
          const dest = entityPath(ROUTE.workTasks, hit.taskId)
          const snippet = compactText(hit.snippet, 56)
          const sub = [
            hit.taskId,
            formatTaskStatus(hit.status),
            hit.assignee ? `@${hit.assignee}` : null,
            snippet || null,
          ].filter(Boolean).join(' · ')
          pushUnique({
            id: `task:${hit.taskId}`,
            label: hit.title || hit.taskId,
            category: 'Task',
            group: 'Task',
            subtitle: sub || undefined,
            keywords: ['#', 'task', '태스크', '작업', hit.taskId, hit.title, ...(hit.assignee ? [hit.assignee] : [])],
            destination: dest,
            locked: memberLocked,
            run: () => navigate(dest),
          })
          break
        }
        case 'GlobalSearchGoalHit': {
          const dest = entityPath(ROUTE.workGoals, hit.goalId)
          const snippet = compactText(hit.snippet, 56)
          const sub = [
            hit.goalId,
            formatGoalPhase(hit.phase),
            snippet || null,
          ].filter(Boolean).join(' · ')
          pushUnique({
            id: `goal:${hit.goalId}`,
            label: hit.title || hit.goalId,
            category: 'Goal',
            group: 'Goal',
            subtitle: sub || undefined,
            keywords: ['!', 'goal', '목표', hit.goalId, hit.title],
            destination: dest,
            locked: memberLocked,
            run: () => navigate(dest),
          })
          break
        }
        case 'GlobalSearchFileHit': {
          const dest = globalSearchFilePath(hit.repositoryId, hit.path, hit.matchedLine)
          const repoLabel = hit.repositoryName || hit.repositoryId
          const snippet = compactText(hit.snippet, 64)
          const detail = hit.matchKind === 'PATH'
            ? resolveCopy({ ko: '경로 일치', en: 'Path match' })
            : snippet
          const sub = [repoLabel, detail || null].filter(Boolean).join(' · ')
          pushUnique({
            id: `file:${hit.repositoryId}:${hit.path}:${hit.matchedLine ?? 0}`,
            label: hit.matchedLine !== null && hit.matchedLine !== undefined
              ? `${hit.path}:${hit.matchedLine}`
              : hit.path,
            category: resolveCopy({ ko: '파일', en: 'File' }),
            group: 'File',
            subtitle: sub || undefined,
            keywords: [':file', 'file', '파일', hit.repositoryId, hit.repositoryName, hit.path],
            destination: dest,
            locked: memberLocked,
            run: () => navigate(dest),
          })
          break
        }
        case 'GlobalSearchMemoHit': {
          const dest = globalSearchFilePath(
            hit.repositoryId,
            hit.path,
            hit.memoLine,
            hit.kind.toLowerCase(),
          )
          const repoLabel = hit.repositoryName || hit.repositoryId
          const text = compactText(hit.text, 88)
          const sub = [
            hit.author ? `@${hit.author}` : null,
            `${repoLabel}/${hit.path}:${hit.memoLine}`,
          ].filter(Boolean).join(' · ')
          pushUnique({
            id: `memo:${hit.repositoryId}:${hit.path}:${hit.memoLine}:${hit.kind}:${hit.author}`,
            label: text || `${hit.path}:${hit.memoLine}`,
            category: formatMemoKind(hit.kind),
            group: 'Memo',
            subtitle: sub || undefined,
            keywords: ['~memo', 'memo', '메모', hit.repositoryId, hit.repositoryName, hit.path, hit.author],
            destination: dest,
            locked: memberLocked,
            run: () => navigate(dest),
          })
          break
        }
        default:
          // Relay `%other` union fallback for forward-compatible schema evolution.
          break
      }
    }
  }

  return out
}

export interface GlobalSearchDegradedItem {
  readonly key: string
  readonly scope: GlobalSearchBucketPayload['scope']
  readonly scopeLabel: string
  readonly reason: GlobalSearchDegradedPayload['reason']
  readonly reasonLabel: string
  readonly message: string
}

export interface GlobalSearchUnsearchedSandboxItem {
  readonly key: string
  readonly keeper: string
  readonly backend: GlobalSearchUnsearchedSandboxPayload['backend']
  readonly backendLabel: string
  readonly reason: GlobalSearchUnsearchedSandboxPayload['reason']
  readonly reasonLabel: string
  readonly message: string
}

/** Pure: normalize degraded buckets and unsearched sandboxes for honest inline display. */
export function summarizeGlobalSearchDiagnostics(
  payload: GlobalSearchPayload | null,
): {
  readonly degradedBuckets: readonly GlobalSearchDegradedItem[]
  readonly unsearchedSandboxes: readonly GlobalSearchUnsearchedSandboxItem[]
} {
  if (!payload) {
    return { degradedBuckets: [], unsearchedSandboxes: [] }
  }

  const degradedBuckets: GlobalSearchDegradedItem[] = []
  const seenDegraded = new Set<string>()
  const reportedScopes = new Set<string>()

  const hasUnsearchedDetail = payload.unsearchedSandboxes.length > 0

  for (const entry of payload.degradedBuckets) {
    // When detailed `unsearchedSandboxes` entries are present, they are rendered
    // in their own dedicated "찾아보지 않음" banner with per-keeper reasons; avoid
    // duplicating the generic `SANDBOX_UNSEARCHED` bucket summary above it.
    if (entry.reason === 'SANDBOX_UNSEARCHED' && hasUnsearchedDetail) {
      reportedScopes.add(entry.scope)
      continue
    }
    const key = `${entry.scope}:${entry.reason}:${entry.message}`
    if (seenDegraded.has(key)) continue
    seenDegraded.add(key)
    reportedScopes.add(entry.scope)
    degradedBuckets.push({
      key,
      scope: entry.scope,
      scopeLabel: globalSearchScopeLabel(entry.scope),
      reason: entry.reason,
      reasonLabel: globalSearchDegradedReasonLabel(entry.reason),
      message: entry.message,
    })
  }

  for (const bucket of payload.buckets) {
    if (bucket.truncated && !reportedScopes.has(bucket.scope)) {
      const key = `${bucket.scope}:TRUNCATED:bucket`
      if (!seenDegraded.has(key)) {
        seenDegraded.add(key)
        degradedBuckets.push({
          key,
          scope: bucket.scope,
          scopeLabel: globalSearchScopeLabel(bucket.scope),
          reason: 'TRUNCATED',
          reasonLabel: globalSearchDegradedReasonLabel('TRUNCATED'),
          message: resolveCopy({
            ko: `${globalSearchScopeLabel(bucket.scope)} 결과 중 상위 ${bucket.hitCount}건만 표시했습니다.`,
            en: `Showing top ${bucket.hitCount} ${globalSearchScopeLabel(bucket.scope)} matches.`,
          }),
        })
      }
    }
  }

  const unsearchedSandboxes: GlobalSearchUnsearchedSandboxItem[] = []
  const seenSandboxes = new Set<string>()
  for (const sb of payload.unsearchedSandboxes) {
    const key = `${sb.keeper}:${sb.backend}:${sb.reason}`
    if (seenSandboxes.has(key)) continue
    seenSandboxes.add(key)
    unsearchedSandboxes.push({
      key,
      keeper: sb.keeper,
      backend: sb.backend,
      backendLabel: globalSearchSandboxBackendLabel(sb.backend),
      reason: sb.reason,
      reasonLabel: globalSearchSandboxSkipReasonLabel(sb.reason),
      message: sb.message,
    })
  }

  return { degradedBuckets, unsearchedSandboxes }
}

function findTermRanges(label: string, term: string): [number, number][] {
  const tokens = term.trim().toLowerCase().split(/\s+/).filter(Boolean)
  if (tokens.length === 0) return []
  const lower = label.toLowerCase()
  const ranges: [number, number][] = []
  for (let i = 0; i < tokens.length; i += 1) {
    const tok = tokens[i]!
    const idx = lower.indexOf(tok)
    if (idx !== -1) {
      ranges.push([idx, idx + tok.length])
    }
  }
  if (ranges.length > 1) {
    ranges.sort((a, b) => a[0] - b[0])
  }
  return ranges
}

const MERGED_SEARCH_MAX_ROWS = 60

/**
 * Pure: merge fast local pre-normalized matches with live server `Query.globalSearch`
 * hits. Preserves local ordering & ID-pinned stability while upgrading shared IDs
 * with richer server snippets and appending server-only hits (Files, Memos,
 * Board comments, body-matched items) without starving them behind local caps.
 */
export function mergeGlobalSearchMatches(
  localMatches: readonly CommandSearchMatch<PaletteCommand>[],
  serverCommands: readonly PaletteCommand[],
  term: string,
  maxRows = MERGED_SEARCH_MAX_ROWS,
): {
  readonly matches: readonly CommandSearchMatch<PaletteCommand>[]
  readonly extraTotal: number
} {
  if (serverCommands.length === 0) {
    return { matches: localMatches, extraTotal: 0 }
  }

  const serverById = new Map<string, PaletteCommand>()
  for (const cmd of serverCommands) {
    serverById.set(cmd.id, cmd)
  }

  const merged: CommandSearchMatch<PaletteCommand>[] = []
  const seen = new Set<string>()

  for (const match of localMatches) {
    seen.add(match.item.id)
    const serverCmd = serverById.get(match.item.id)
    if (serverCmd) {
      merged.push({
        item: serverCmd,
        labelRanges: serverCmd.label === match.item.label
          ? match.labelRanges
          : findTermRanges(serverCmd.label, term),
        score: match.score,
      })
    } else {
      merged.push(match)
    }
  }

  const unseenByBucket = new Map<string, PaletteCommand[]>()
  let extraTotal = 0
  for (const cmd of serverCommands) {
    if (seen.has(cmd.id)) continue
    seen.add(cmd.id)
    extraTotal += 1
    const bucketKey = cmd.id.startsWith('board-comment:') ? 'board_comment' : cmd.group
    const list = unseenByBucket.get(bucketKey)
    if (list) list.push(cmd)
    else unseenByBucket.set(bucketKey, [cmd])
  }

  // Allocate remaining slots round-robin across all non-empty server hit kinds
  // (`Board`, `board_comment`, `Wiki`, `Task`, `Goal`, `File`, `Memo`) so high-volume
  // local matches or early server buckets can never starve later categories to 0 rows.
  const remaining = Math.max(0, maxRows - merged.length)
  if (remaining > 0 && unseenByBucket.size > 0) {
    const buckets = [...unseenByBucket.values()]
    const cursors = buckets.map(() => 0)
    let added = 0
    while (added < remaining) {
      let progressed = false
      for (let b = 0; b < buckets.length && added < remaining; b += 1) {
        const list = buckets[b]!
        const idx = cursors[b]!
        if (idx < list.length) {
          const cmd = list[idx]!
          cursors[b] = idx + 1
          merged.push({
            item: cmd,
            labelRanges: findTermRanges(cmd.label, term),
            score: merged.length,
          })
          added += 1
          progressed = true
        }
      }
      if (!progressed) break
    }
  }

  return { matches: merged, extraTotal }
}

export interface GlobalPaletteSearchState {
  readonly commands: readonly PaletteCommand[]
  readonly loading: boolean
  readonly error: string | null
  readonly degradedBuckets: readonly GlobalSearchDegradedItem[]
  readonly unsearchedSandboxes: readonly GlobalSearchUnsearchedSandboxItem[]
  readonly totalHitCount: number
  readonly retry: () => void
}

interface StoredSearchState {
  readonly requestKey: string
  readonly payload: GlobalSearchPayload | null
  readonly error: string | null
}

/**
 * React hook driving `Query.globalSearch` inside `CommandPalette`.
 *
 * - Strictly 0 fetches when closed, non-member, empty term, or local-only scope.
 * - Cancels superseded in-flight requests via `AbortController` and verifies both
 *   monotonic `requestSeq` and `sessionEpoch` before committing any result.
 */
export function useGlobalPaletteSearch(opts: {
  readonly open: boolean
  readonly session: AuthSession
  readonly effectiveScope: PaletteScope
  readonly term: string
}): GlobalPaletteSearchState {
  const { open, session, effectiveScope, term } = opts
  const epoch = sessionEpoch.value
  const isMember = canAccessMemberWorkspace(session)
  const scopes = useMemo(
    () => globalSearchScopesForPaletteScope(effectiveScope),
    [effectiveScope],
  )
  const trimmedTerm = term.trim()
  const active = open && isMember && trimmedTerm.length > 0 && scopes !== null
  const requestKey = active ? `${epoch}:${effectiveScope}:${trimmedTerm}` : null

  const [stored, setStored] = useState<StoredSearchState | null>(null)
  const [loading, setLoading] = useState(false)
  const [retryNonce, setRetryNonce] = useState(0)
  const requestSeqRef = useRef(0)
  const immediateRetryRef = useRef(false)

  useEffect(() => {
    if (!active || requestKey === null || scopes === null) {
      requestSeqRef.current += 1
      setLoading(false)
      setStored(null)
      return
    }

    const seq = ++requestSeqRef.current
    const startEpoch = currentSessionEpoch()
    const controller = new AbortController()
    const isImmediate = immediateRetryRef.current
    immediateRetryRef.current = false
    const limitPerBucket = effectiveScope === 'all'
      ? GLOBAL_SEARCH_UNIFIED_LIMIT
      : GLOBAL_SEARCH_SCOPED_LIMIT

    const run = async () => {
      if (controller.signal.aborted || !isEpochCurrent(startEpoch) || seq !== requestSeqRef.current) {
        return
      }
      setLoading(true)
      try {
        const res = await fetchRelaySnapshot<GlobalSearchRelayQuery>(
          globalSearchRelayQuery,
          {
            query: trimmedTerm,
            scopes: [...scopes],
            limitPerBucket,
          },
          {
            signal: controller.signal,
            noStore: true,
          },
        )
        if (controller.signal.aborted || !isEpochCurrent(startEpoch) || seq !== requestSeqRef.current) {
          return
        }
        if (!res.ok) {
          if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') {
            setStored({
              requestKey,
              payload: null,
              error: res.error.message,
            })
          }
          return
        }
        const payload = res.value?.globalSearch ?? null
        if (!payload) {
          setStored({
            requestKey,
            payload: null,
            error: resolveCopy({
              ko: '통합 검색 응답이 비어 있습니다.',
              en: 'Global search returned an empty response.',
            }),
          })
          return
        }
        setStored({
          requestKey,
          payload,
          error: null,
        })
      } catch (cause) {
        if (controller.signal.aborted || !isEpochCurrent(startEpoch) || seq !== requestSeqRef.current) {
          return
        }
        setStored({
          requestKey,
          payload: null,
          error: cause instanceof Error ? cause.message : String(cause),
        })
      } finally {
        if (!controller.signal.aborted && isEpochCurrent(startEpoch) && seq === requestSeqRef.current) {
          setLoading(false)
        }
      }
    }

    if (isImmediate) {
      void run()
      return () => {
        controller.abort('global_search_superseded')
      }
    }

    const timer = setTimeout(() => {
      void run()
    }, GLOBAL_SEARCH_DEBOUNCE_MS)

    return () => {
      clearTimeout(timer)
      controller.abort('global_search_superseded')
    }
  }, [active, requestKey, scopes, trimmedTerm, effectiveScope, epoch, retryNonce])

  const currentStored = active && stored !== null && stored.requestKey === requestKey
    ? stored
    : null
  const payload = currentStored?.payload ?? null
  const error = currentStored?.error ?? null
  const isPending = active && (loading || currentStored === null)

  const commands = useMemo(
    () => buildGlobalSearchCommands(session, payload),
    [session, payload],
  )
  const diagnostics = useMemo(
    () => summarizeGlobalSearchDiagnostics(payload),
    [payload],
  )

  const retry = () => {
    if (!active) return
    immediateRetryRef.current = true
    setLoading(true)
    setRetryNonce((n) => n + 1)
  }

  return {
    commands,
    loading: isPending,
    error,
    degradedBuckets: diagnostics.degradedBuckets,
    unsearchedSandboxes: diagnostics.unsearchedSandboxes,
    totalHitCount: payload?.totalHitCount ?? 0,
    retry,
  }
}
