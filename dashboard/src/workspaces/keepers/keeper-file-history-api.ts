/**
 * The commits of one file in a Keeper's tree, and what each changed.
 *
 * - GET /api/v1/git/log?keeper=<k>&path=<p>&limit=<n> (`{ ok, commits }`),
 *   newest first. A file no commit holds has an empty list. A history that
 *   could not be read is a refusal.
 * - GET /api/v1/git/diff?keeper=<k>&path=<p>[&commit=<hash>|&base_ref=<hash>]
 *   (`{ unified, has_changes, no_hunk_change? }`): what one commit changed
 *   against its first parent, or the file as it is now against `base_ref`,
 *   HEAD without one.
 */

import { apiRequest, resourceCache, type ApiError, type Observed } from '../../core'
import type { DiffAnchor } from '../../lib/ide-memo'
import {
  describeWireType,
  expectRequiredNumberField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { sandboxFailureText } from './keeper-files-api'

const LOG_CONTEXT = 'GET /api/v1/git/log'
const DIFF_CONTEXT = 'GET /api/v1/git/diff'

/** The commits one read asks for. */
export const FILE_HISTORY_LIMIT = 50

const HISTORY_TTL_MS = 15_000
const CHANGE_TTL_MS = 15_000

export interface FileCommit {
  readonly hash: string
  /** When it was first written; a rebase keeps it. */
  readonly authoredAt: string
  readonly author: string
  readonly subject: string
}

/** The two sides of a comparison git makes: a commit and its first parent, or
 *  the file as it is now and HEAD, or the commit its branch parted at. */
export type GitComparison =
  | { readonly kind: 'commit'; readonly hash: string }
  | { readonly kind: 'uncommitted' }
  | { readonly kind: 'since_fork'; readonly fork: string }

/** A new file has no other side: all of it is added. */
export type FileComparison = GitComparison | { readonly kind: 'new_file' }

export type FileChange =
  | { readonly kind: 'none'; readonly anchor?: DiffAnchor }
  | { readonly kind: 'lines'; readonly diffText: string; readonly anchor?: DiffAnchor }
  /** A change without a line to show. */
  | { readonly kind: 'whole'; readonly what: WholeFileChange; readonly anchor?: DiffAnchor }

export type WholeFileChange =
  | { readonly kind: 'file_added' | 'file_deleted' | 'binary' | 'unnamed' }
  | { readonly kind: 'mode_changed'; readonly oldMode: string; readonly newMode: string }

function expectList(value: unknown, field: string, context: string): readonly unknown[] {
  if (!Array.isArray(value)) {
    throw new Error(`${context}: "${field}" 필드는 목록이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

export function decodeFileHistory(raw: unknown): readonly FileCommit[] {
  const rec = expectWireRecord(raw, LOG_CONTEXT)
  if (rec['ok'] !== true) throw new Error(`${LOG_CONTEXT}: 파일의 커밋 이력을 확인하지 못했습니다.`)
  return expectList(rec['commits'], 'commits', LOG_CONTEXT).map((item) => {
    const commit = expectWireRecord(item, LOG_CONTEXT)
    const hash = expectRequiredStringField(commit, 'hash', LOG_CONTEXT)
    if (!hash.trim()) throw new Error(`${LOG_CONTEXT}: 커밋 식별자가 비었습니다.`)
    const ms = expectRequiredNumberField(commit, 'timestamp_ms', LOG_CONTEXT)
    const authored = new Date(ms)
    if (!Number.isSafeInteger(ms) || !Number.isFinite(authored.getTime())) {
      throw new Error(`${LOG_CONTEXT}: 커밋 시각(timestamp_ms)을 읽을 수 없습니다.`)
    }
    return {
      hash,
      // Numeric TimeAgo values can also mean seconds. Preserve the unit even for early commits.
      authoredAt: authored.toISOString(),
      author: expectRequiredStringField(commit, 'author', LOG_CONTEXT),
      subject: expectRequiredStringField(commit, 'subject', LOG_CONTEXT),
    }
  })
}

/** One row of the server's diff as the line of a unified diff. */
function diffLine(raw: unknown): string {
  const row = expectWireRecord(raw, DIFF_CONTEXT)
  const number = (field: string) => expectRequiredNumberField(row, field, DIFF_CONTEXT)
  const text = () => expectRequiredStringField(row, 'text', DIFF_CONTEXT)
  const kind = expectRequiredStringField(row, 'kind', DIFF_CONTEXT)
  switch (kind) {
    case 'hunk': {
      const section = typeof row['section'] === 'string' ? ` ${row['section']}` : ''
      return `@@ -${number('oldStart')},${number('oldCount')} +${number('newStart')},${number('newCount')} @@${section}`
    }
    case 'context':
      return ` ${text()}`
    case 'add':
      return `+${text()}`
    case 'delete':
      return `-${text()}`
    default:
      throw new Error(`${DIFF_CONTEXT}: 모르는 줄 종류입니다 (kind=${kind}).`)
  }
}

function decodeWholeFileChange(raw: unknown): WholeFileChange {
  if (raw === undefined) return { kind: 'unnamed' }
  const rec = expectWireRecord(raw, DIFF_CONTEXT)
  const kind = expectRequiredStringField(rec, 'kind', DIFF_CONTEXT)
  switch (kind) {
    case 'file_added':
    case 'file_deleted':
    case 'binary':
      return { kind }
    case 'mode_changed':
      return {
        kind,
        oldMode: expectRequiredStringField(rec, 'old_mode', DIFF_CONTEXT),
        newMode: expectRequiredStringField(rec, 'new_mode', DIFF_CONTEXT),
      }
    default:
      throw new Error(`${DIFF_CONTEXT}: 모르는 변경 종류입니다 (no_hunk_change=${kind}).`)
  }
}

function decodeOptionalFileRevision(rec: Record<string, unknown>): string | undefined {
  const raw = rec['file_revision']
  if (raw === undefined || raw === null) return undefined
  if (typeof raw !== 'string' || !raw.trim()) {
    throw new Error(`${DIFF_CONTEXT}: "anchor.file_revision" 필드는 비어 있지 않은 문자열이어야 합니다 (${describeWireType(raw)} 수신).`)
  }
  return raw.trim()
}

function decodeOptionalDiffAnchor(raw: unknown): DiffAnchor | undefined {
  if (raw === undefined || raw === null) return undefined
  const rec = expectWireRecord(raw, DIFF_CONTEXT)
  const kind = expectRequiredStringField(rec, 'kind', DIFF_CONTEXT)
  const fileRevision = decodeOptionalFileRevision(rec)
  const rev = fileRevision !== undefined ? { file_revision: fileRevision } : {}
  switch (kind) {
    case 'uncommitted':
      return { kind: 'uncommitted', ...rev }
    case 'since_fork': {
      const baseRef = expectRequiredStringField(rec, 'base_ref', DIFF_CONTEXT).trim()
      if (!baseRef) throw new Error(`${DIFF_CONTEXT}: "anchor.base_ref" 필드가 비었습니다.`)
      return { kind: 'since_fork', base_ref: baseRef, ...rev }
    }
    case 'commit': {
      const commit = expectRequiredStringField(rec, 'commit', DIFF_CONTEXT).trim()
      if (!commit) throw new Error(`${DIFF_CONTEXT}: "anchor.commit" 필드가 비었습니다.`)
      return { kind: 'commit', commit, ...rev }
    }
    default:
      throw new Error(`${DIFF_CONTEXT}: 모르는 diff anchor 종류입니다 (anchor.kind=${kind}).`)
  }
}

export function decodeFileChange(raw: unknown): FileChange {
  const rec = expectWireRecord(raw, DIFF_CONTEXT)
  const changed = rec['has_changes']
  if (typeof changed !== 'boolean') {
    throw new Error(`${DIFF_CONTEXT}: "has_changes" 필드는 필수 참/거짓입니다 (${describeWireType(changed)} 수신).`)
  }
  const rows = expectList(rec['unified'], 'unified', DIFF_CONTEXT)
  const anchor = decodeOptionalDiffAnchor(rec['anchor'])
  const withAnchor = anchor !== undefined ? { anchor } : {}
  if (!changed) return { kind: 'none', ...withAnchor }
  if (rows.length === 0) return { kind: 'whole', what: decodeWholeFileChange(rec['no_hunk_change']), ...withAnchor }
  return { kind: 'lines', diffText: rows.map(diffLine).join('\n'), ...withAnchor }
}

/** Derive a baseline diff anchor from the requested comparison when the server
 *  omits `anchor` (e.g. a brand-new untracked file rendered client-side). */
export function fallbackDiffAnchor(comparison: FileComparison): DiffAnchor {
  switch (comparison.kind) {
    case 'commit':
      return { kind: 'commit', commit: comparison.hash }
    case 'since_fork':
      return { kind: 'since_fork', base_ref: comparison.fork }
    case 'uncommitted':
    case 'new_file':
      return { kind: 'uncommitted' }
  }
}

/** A new file, as the change that adds it. */
export function newFileChange(content: string, fileRevision?: string): FileChange {
  const trimmedRev = fileRevision?.trim()
  const withAnchor = trimmedRev
    ? { anchor: { kind: 'uncommitted' as const, file_revision: trimmedRev } }
    : {}
  if (content === '') return { kind: 'whole', what: { kind: 'file_added' }, ...withAnchor }
  const ended = content.endsWith('\n')
  const lines = (ended ? content.slice(0, -1) : content).split('\n')
  const added = [`@@ -0,0 +1,${lines.length} @@`, ...lines.map((line) => `+${line}`)]
  return { kind: 'lines', diffText: (ended ? added : [...added, '\\ No newline at end of file']).join('\n'), ...withAnchor }
}

export const historyKey = (keeper: string, path: string): string => `keepers:files:history:${keeper}:${path}`

function comparisonKey(comparison: FileComparison): string {
  switch (comparison.kind) {
    case 'commit':
      return comparison.hash
    case 'since_fork':
      return `since:${comparison.fork}`
    case 'uncommitted':
    case 'new_file':
      return comparison.kind
  }
}

export const changeKey = (keeper: string, path: string, comparison: GitComparison): string =>
  `keepers:files:change:${keeper}:${comparisonKey(comparison)}:${path}`

export function sameComparison(a: FileComparison | null, b: FileComparison): boolean {
  return a !== null && comparisonKey(a) === comparisonKey(b)
}

export function loadFileHistory(
  keeper: string,
  path: string,
  reason: 'mount' | 'manual',
): Promise<Observed<readonly FileCommit[]>> {
  const query =
    `keeper=${encodeURIComponent(keeper)}&path=${encodeURIComponent(path)}&limit=${FILE_HISTORY_LIMIT}`
  return resourceCache.fetch<readonly FileCommit[]>(
    historyKey(keeper, path),
    (signal) => apiRequest<readonly FileCommit[]>({
      method: 'GET',
      path: `/api/v1/git/log?${query}`,
      envelope: 'flat',
      decode: decodeFileHistory,
      signal,
    }),
    { ttlMs: HISTORY_TTL_MS, reason },
  )
}

function comparisonQuery(comparison: GitComparison): string {
  switch (comparison.kind) {
    case 'commit':
      return `&commit=${encodeURIComponent(comparison.hash)}`
    case 'since_fork':
      return `&base_ref=${encodeURIComponent(comparison.fork)}`
    case 'uncommitted':
      return ''
  }
}

export function loadFileChange(
  keeper: string,
  path: string,
  comparison: GitComparison,
  reason: 'mount' | 'manual',
): Promise<Observed<FileChange>> {
  const query =
    `keeper=${encodeURIComponent(keeper)}&path=${encodeURIComponent(path)}${comparisonQuery(comparison)}`
  return resourceCache.fetch<FileChange>(
    changeKey(keeper, path, comparison),
    (signal) => apiRequest<FileChange>({
      method: 'GET',
      path: `/api/v1/git/diff?${query}`,
      envelope: 'flat',
      decode: decodeFileChange,
      signal,
    }),
    { ttlMs: CHANGE_TTL_MS, reason },
  )
}

/** What a failed history, comparison or list of changes says. */
export function gitReadFailureText(error: ApiError): string {
  const sandbox = sandboxFailureText(error)
  if (sandbox !== null) return sandbox
  switch (error.code) {
    case 'workspace_keeper_git_not_run':
      return 'Docker 샌드박스의 저장소는 git으로 읽지 않습니다.'
    case 'workspace_sandbox_without_git':
      return '이 Keeper의 샌드박스에는 git이 없습니다.'
    case 'workspace_git_failed':
      return 'git이 이 저장소를 읽지 못했습니다.'
    case 'workspace_history_not_in_checkout':
      return '이 저장소는 파일의 옛 내용을 빼고 복제돼서 전후를 보여 줄 수 없습니다.'
    default:
      return error.message
  }
}
