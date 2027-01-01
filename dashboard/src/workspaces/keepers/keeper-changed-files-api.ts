/**
 * Where a Keeper works, and what it changed there.
 *
 * - GET /api/v1/git/checkouts?keeper=<k> (`{ folders, complete }`): each clone
 *   and worktree under the Keeper's root, with the branch it has checked out,
 *   the latest worked in first.
 * - GET /api/v1/git/changes?keeper=<k>&path=<folder>
 *   (`{ root, uncommitted, committed }`): the files that differ from the last
 *   commit, and the ones committed since the branch parted from the
 *   repository's default branch. Paths are relative to the Keeper's root.
 */

import { apiRequest, resourceCache, type Observed } from '../../core'
import {
  describeWireType,
  expectNullableNumberField,
  expectNullableStringField,
  expectRequiredArrayField,
  expectRequiredNumberField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'

const FOLDERS_CONTEXT = 'GET /api/v1/git/checkouts'
const CHANGES_CONTEXT = 'GET /api/v1/git/changes'

const FOLDERS_TTL_MS = 15_000
const CHANGES_TTL_MS = 15_000

export type WorkFolderHead =
  | { readonly kind: 'branch'; readonly name: string }
  | { readonly kind: 'detached' }
  /** Git did not say. */
  | { readonly kind: 'unread' }

export interface WorkFolder {
  /** Empty for the Keeper's root. */
  readonly path: string
  readonly head: WorkFolderHead
  /** When Git last checked out, staged or committed there; `null` when that is not known. */
  readonly workedAtMs: number | null
}

export interface WorkFolders {
  readonly folders: readonly WorkFolder[]
  /** `false` where there can be more of them. */
  readonly complete: boolean
}

const CHANGE_KINDS = ['added', 'modified', 'deleted', 'type_changed'] as const
const UNCOMMITTED_KINDS = [...CHANGE_KINDS, 'new', 'unmerged', 'repository'] as const

export type ChangeKind = (typeof CHANGE_KINDS)[number]
/** `new` is a file with no committed side: git does not track it, or nothing
 *  is committed yet. `repository` is a folder with a git repository of its own. */
export type UncommittedKind = (typeof UNCOMMITTED_KINDS)[number]

export interface ChangedFile<K extends string> {
  readonly path: string
  readonly change: K
}

export interface ChangedFiles<K extends string> {
  readonly files: readonly ChangedFile<K>[]
  /** With the ones past the end of `files`. */
  readonly total: number
  /** Names the server does not show, in neither of the two. */
  readonly withheld: number
}

export type CommittedChanges =
  | {
    readonly kind: 'since_fork'
    readonly defaultBranch: string
    /** The last commit both branches hold. */
    readonly fork: string
    readonly changes: ChangedFiles<ChangeKind>
  }
  | { readonly kind: 'nothing_shared'; readonly defaultBranch: string }
  /** The checkout is shallow and does not hold where the two parted. */
  | { readonly kind: 'fork_not_fetched'; readonly defaultBranch: string }
  | { readonly kind: 'since_unknown' }

export interface FolderChanges {
  readonly root: string
  readonly uncommitted: ChangedFiles<UncommittedKind>
  readonly committed: CommittedChanges
}

function checkoutPath(path: string): boolean {
  return path === '' || (!path.includes('\0') && path.split('/').every(part => part !== '' && part !== '.' && part !== '..'))
}

function requiredName(rec: Record<string, unknown>, field: string, context: string): string {
  const value = expectRequiredStringField(rec, field, context)
  if (value.trim() === '') throw new Error(`${context}: "${field}" 값이 비어 있습니다.`)
  return value
}

function decodeHead(rec: Record<string, unknown>): WorkFolderHead {
  const state = expectRequiredStringField(rec, 'state', FOLDERS_CONTEXT)
  switch (state) {
    case 'branch':
      return { kind: 'branch', name: requiredName(rec, 'branch', FOLDERS_CONTEXT) }
    case 'detached':
    case 'unread':
      if (expectNullableStringField(rec, 'branch', FOLDERS_CONTEXT) !== null) {
        throw new Error(`${FOLDERS_CONTEXT}: ${state} 상태와 branch 값이 일치하지 않습니다.`)
      }
      return { kind: state }
    default:
      throw new Error(`${FOLDERS_CONTEXT}: 모르는 폴더 상태입니다 (state=${state}).`)
  }
}

export function decodeWorkFolders(raw: unknown): WorkFolders {
  const rec = expectWireRecord(raw, FOLDERS_CONTEXT)
  const complete = rec['complete']
  if (typeof complete !== 'boolean') {
    throw new Error(`${FOLDERS_CONTEXT}: "complete" 필드는 필수 참/거짓입니다 (${describeWireType(complete)} 수신).`)
  }
  const seen = new Set<string>()
  return {
    folders: expectRequiredArrayField(rec, 'folders', FOLDERS_CONTEXT).map((item) => {
      const folder = expectWireRecord(item, FOLDERS_CONTEXT)
      const path = expectRequiredStringField(folder, 'path', FOLDERS_CONTEXT)
      if (!checkoutPath(path) || seen.has(path)) {
        throw new Error(`${FOLDERS_CONTEXT}: 작업 폴더 경로가 잘못되었거나 중복되었습니다.`)
      }
      seen.add(path)
      return {
        path,
        head: decodeHead(folder),
        workedAtMs: expectNullableNumberField(folder, 'worked_at_ms', FOLDERS_CONTEXT),
      }
    }),
    complete,
  }
}

function decodeChangedFiles<K extends string>(
  root: string,
  rec: Record<string, unknown>,
  kinds: readonly K[],
): ChangedFiles<K> {
  const count = (field: string): number => {
    const value = expectRequiredNumberField(rec, field, CHANGES_CONTEXT)
    if (!Number.isSafeInteger(value) || value < 0) {
      throw new Error(`${CHANGES_CONTEXT}: "${field}" 파일 수가 잘못되었습니다.`)
    }
    return value
  }
  const seen = new Set<string>()
  const files = expectRequiredArrayField(rec, 'files', CHANGES_CONTEXT).map((item) => {
    const file = expectWireRecord(item, CHANGES_CONTEXT)
    const said = expectRequiredStringField(file, 'change', CHANGES_CONTEXT)
    const change = kinds.find(kind => kind === said)
    if (change === undefined) throw new Error(`${CHANGES_CONTEXT}: 모르는 변경 종류입니다 (change=${said}).`)
    const path = expectRequiredStringField(file, 'path', CHANGES_CONTEXT)
    if (!path || !checkoutPath(path) || (root !== '' && !path.startsWith(`${root}/`))) {
      throw new Error(`${CHANGES_CONTEXT}: 파일 경로가 작업 폴더와 일치하지 않습니다.`)
    }
    // A deletion and a new file can legitimately share a path.
    const key = `${change}:${path}`
    if (seen.has(key)) throw new Error(`${CHANGES_CONTEXT}: 같은 파일 변경이 중복되었습니다.`)
    seen.add(key)
    return { path, change }
  })
  const total = count('total')
  if (total < files.length) throw new Error(`${CHANGES_CONTEXT}: 전체 건수가 표시한 파일 수보다 적습니다.`)
  // The server counts withheld names separately from the displayable total.
  return { files, total, withheld: count('withheld') }
}

function decodeCommitted(root: string, rec: Record<string, unknown>): CommittedChanges {
  const kind = expectRequiredStringField(rec, 'kind', CHANGES_CONTEXT)
  const defaultBranch = () => requiredName(rec, 'default_branch', CHANGES_CONTEXT)
  switch (kind) {
    case 'since_fork':
      return {
        kind,
        defaultBranch: defaultBranch(),
        fork: requiredName(rec, 'fork', CHANGES_CONTEXT),
        changes: decodeChangedFiles(root, expectRequiredRecordField(rec, 'changes', CHANGES_CONTEXT), CHANGE_KINDS),
      }
    case 'nothing_shared':
    case 'fork_not_fetched':
      return { kind, defaultBranch: defaultBranch() }
    case 'since_unknown':
      return { kind }
    default:
      throw new Error(`${CHANGES_CONTEXT}: 모르는 커밋 비교입니다 (kind=${kind}).`)
  }
}

export function decodeFolderChanges(raw: unknown, requestedFolder: string): FolderChanges {
  const rec = expectWireRecord(raw, CHANGES_CONTEXT)
  const root = expectRequiredStringField(rec, 'root', CHANGES_CONTEXT)
  if (root !== requestedFolder || !checkoutPath(root)) {
    throw new Error(`${CHANGES_CONTEXT}: 응답이 요청한 작업 폴더와 일치하지 않습니다.`)
  }
  return {
    root,
    uncommitted: decodeChangedFiles(
      root, expectRequiredRecordField(rec, 'uncommitted', CHANGES_CONTEXT), UNCOMMITTED_KINDS),
    committed: decodeCommitted(root, expectRequiredRecordField(rec, 'committed', CHANGES_CONTEXT)),
  }
}

export const workFoldersKey = (keeper: string): string => `keepers:files:folders:${keeper}`
export const folderChangesKey = (keeper: string, folder: WorkFolder): string =>
  `keepers:files:changes:${JSON.stringify([keeper, folder.path, folder.head])}`

type Reason = 'mount' | 'manual' | 'sse'

export async function loadWorkFolders(keeper: string, reason: Reason): Promise<Observed<WorkFolders>> {
  const key = workFoldersKey(keeper)
  // A transient failure replaces the public observation. The retained
  // scan still owns the child keys until its successor is accepted.
  const before = resourceCache.observeKeepingLastValue<WorkFolders>(key).peek()
  const current = await resourceCache.fetch<WorkFolders>(
    key,
    (signal) => apiRequest<WorkFolders>({
      method: 'GET',
      path: `/api/v1/git/checkouts?keeper=${encodeURIComponent(keeper)}`,
      envelope: 'flat',
      decode: decodeWorkFolders,
      signal,
    }),
    { ttlMs: FOLDERS_TTL_MS, reason, retainOnRetryableError: reason === 'sse' },
  )
  // An old read must not reappear if a folder is removed, then listed
  // again with the same name and branch while its cache is still warm.
  const retired = current.kind === 'absent' || (current.kind === 'failed' && !current.retryable)
  if (before.kind === 'value' && current === resourceCache.peek<WorkFolders>(key)
    && (current.kind === 'value' || retired)) {
    const remaining = new Set(current.kind === 'value'
      ? current.data.folders.map(folder => folderChangesKey(keeper, folder))
      : [])
    for (const folder of before.data.folders) {
      const previous = folderChangesKey(keeper, folder)
      if (!remaining.has(previous)) resourceCache.clearKey(previous)
    }
  }
  return current
}

export function loadFolderChanges(
  keeper: string,
  folder: WorkFolder,
  reason: Reason,
): Promise<Observed<FolderChanges>> {
  return resourceCache.fetch<FolderChanges>(
    folderChangesKey(keeper, folder),
    (signal) => apiRequest<FolderChanges>({
      method: 'GET',
      path: `/api/v1/git/changes?keeper=${encodeURIComponent(keeper)}&path=${encodeURIComponent(folder.path)}`,
      envelope: 'flat',
      decode: raw => decodeFolderChanges(raw, folder.path),
      signal,
    }),
    { ttlMs: CHANGES_TTL_MS, reason, retainOnRetryableError: reason === 'sse' },
  )
}
