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

function decodeHead(rec: Record<string, unknown>): WorkFolderHead {
  const state = expectRequiredStringField(rec, 'state', FOLDERS_CONTEXT)
  switch (state) {
    case 'branch':
      return { kind: 'branch', name: expectRequiredStringField(rec, 'branch', FOLDERS_CONTEXT) }
    case 'detached':
    case 'unread':
      expectNullableStringField(rec, 'branch', FOLDERS_CONTEXT)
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
  return {
    folders: expectRequiredArrayField(rec, 'folders', FOLDERS_CONTEXT).map((item) => {
      const folder = expectWireRecord(item, FOLDERS_CONTEXT)
      return {
        path: expectRequiredStringField(folder, 'path', FOLDERS_CONTEXT),
        head: decodeHead(folder),
        workedAtMs: expectNullableNumberField(folder, 'worked_at_ms', FOLDERS_CONTEXT),
      }
    }),
    complete,
  }
}

function decodeChangedFiles<K extends string>(
  rec: Record<string, unknown>,
  kinds: readonly K[],
): ChangedFiles<K> {
  return {
    files: expectRequiredArrayField(rec, 'files', CHANGES_CONTEXT).map((item) => {
      const file = expectWireRecord(item, CHANGES_CONTEXT)
      const said = expectRequiredStringField(file, 'change', CHANGES_CONTEXT)
      const change = kinds.find((kind) => kind === said)
      if (change === undefined) throw new Error(`${CHANGES_CONTEXT}: 모르는 변경 종류입니다 (change=${said}).`)
      return { path: expectRequiredStringField(file, 'path', CHANGES_CONTEXT), change }
    }),
    total: expectRequiredNumberField(rec, 'total', CHANGES_CONTEXT),
    withheld: expectRequiredNumberField(rec, 'withheld', CHANGES_CONTEXT),
  }
}

function decodeCommitted(rec: Record<string, unknown>): CommittedChanges {
  const kind = expectRequiredStringField(rec, 'kind', CHANGES_CONTEXT)
  const defaultBranch = () => expectRequiredStringField(rec, 'default_branch', CHANGES_CONTEXT)
  switch (kind) {
    case 'since_fork':
      return {
        kind,
        defaultBranch: defaultBranch(),
        fork: expectRequiredStringField(rec, 'fork', CHANGES_CONTEXT),
        changes: decodeChangedFiles(expectRequiredRecordField(rec, 'changes', CHANGES_CONTEXT), CHANGE_KINDS),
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

export function decodeFolderChanges(raw: unknown): FolderChanges {
  const rec = expectWireRecord(raw, CHANGES_CONTEXT)
  return {
    root: expectRequiredStringField(rec, 'root', CHANGES_CONTEXT),
    uncommitted: decodeChangedFiles(
      expectRequiredRecordField(rec, 'uncommitted', CHANGES_CONTEXT), UNCOMMITTED_KINDS),
    committed: decodeCommitted(expectRequiredRecordField(rec, 'committed', CHANGES_CONTEXT)),
  }
}

export const workFoldersKey = (keeper: string): string => `keepers:files:folders:${keeper}`
export const folderChangesKey = (keeper: string, folder: string): string =>
  `keepers:files:changes:${keeper}:${folder}`

export function loadWorkFolders(keeper: string, reason: 'mount' | 'manual'): Promise<Observed<WorkFolders>> {
  return resourceCache.fetch<WorkFolders>(
    workFoldersKey(keeper),
    (signal) => apiRequest<WorkFolders>({
      method: 'GET',
      path: `/api/v1/git/checkouts?keeper=${encodeURIComponent(keeper)}`,
      envelope: 'flat',
      decode: decodeWorkFolders,
      signal,
    }),
    { ttlMs: FOLDERS_TTL_MS, reason },
  )
}

export function loadFolderChanges(
  keeper: string,
  folder: string,
  reason: 'mount' | 'manual',
): Promise<Observed<FolderChanges>> {
  return resourceCache.fetch<FolderChanges>(
    folderChangesKey(keeper, folder),
    (signal) => apiRequest<FolderChanges>({
      method: 'GET',
      path: `/api/v1/git/changes?keeper=${encodeURIComponent(keeper)}&path=${encodeURIComponent(folder)}`,
      envelope: 'flat',
      decode: decodeFolderChanges,
      signal,
    }),
    { ttlMs: CHANGES_TTL_MS, reason },
  )
}
