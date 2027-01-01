/** Keep opening @ cheap. Read another group only when the person asks.
 * Folder identity includes the selected Keeper, session and checkout list.
 * A new list starts again at the first group, even if paths were reused. */
import { useEffect, useState } from 'react'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import {
  folderChangesKey, loadFolderChanges, loadWorkFolders, workFoldersKey,
  type FolderChanges, type WorkFolders,
} from './keeper-changed-files-api'

const FOLDERS_PER_READ = 8

export interface MoreFolders {
  readonly count: number
  readonly read: () => void
}

interface MentionFiles {
  readonly changes: readonly FolderChanges[]
  readonly notice: string | null
  readonly more: MoreFolders | null
}

interface Page {
  readonly keeper: string
  readonly epoch: number
  readonly listing: WorkFolders
  readonly start: number
}

function describe(listing: WorkFolders, changes: readonly FolderChanges[], loading: number, failed: number): string | null {
  const notes: string[] = []
  if (changes.length < listing.folders.length) notes.push(`작업 폴더 ${changes.length}/${listing.folders.length}개 확인`)
  if (!listing.complete) notes.push('일부 폴더만 찾았습니다')
  if (loading > 0) notes.push(`${loading}개 읽는 중`)
  if (failed > 0) notes.push(`${failed}개를 읽지 못했습니다. @를 다시 열어 재시도하세요`)
  const groups = changes.flatMap(({ uncommitted, committed }) =>
    committed.kind === 'since_fork' ? [uncommitted, committed.changes] : [uncommitted])
  if (changes.some(row => row.committed.kind !== 'since_fork')) notes.push('일부 커밋 범위 미확인')
  if (groups.some(group => group.total > group.files.length)) notes.push('일부 파일만 표시')
  if (groups.some(group => group.withheld > 0)) notes.push('이름이 숨겨진 파일이 있습니다')
  return notes.length ? notes.join(' · ') : null
}

export function useMentionFiles(keeper: string, enabled: boolean): MentionFiles {
  const epoch = sessionEpoch.value
  const [page, setPage] = useState<Page | null>(null)
  const folders = enabled ? resourceCache.observe<WorkFolders>(workFoldersKey(keeper)).value : null
  const listing = folders?.kind === 'value' && !folders.stale ? folders.data : null
  const start = page && page.epoch === epoch && page.keeper === keeper && page.listing === listing ? page.start : 0

  useEffect(() => {
    if (!enabled) { setPage(null); return }
    if (isEpochCurrent(epoch)) void loadWorkFolders(keeper, 'mount')
  }, [enabled, epoch, keeper])

  useEffect(() => {
    if (!listing || !isEpochCurrent(epoch)) return
    const latest = resourceCache.peek<WorkFolders>(workFoldersKey(keeper))
    if (latest?.kind !== 'value' || latest.stale || latest.data !== listing) return
    for (const folder of listing.folders.slice(start, start + FOLDERS_PER_READ)) {
      void loadFolderChanges(keeper, folder, 'mount')
    }
  }, [keeper, listing, start, epoch])

  if (!listing) {
    const notice = !enabled ? null : folders?.kind === 'loading'
      ? '작업 폴더를 확인하는 중입니다'
      : '작업 폴더를 읽지 못했습니다. @를 다시 열어 재시도하세요'
    return { changes: [], notice, more: null }
  }
  const end = start + FOLDERS_PER_READ
  const changes: FolderChanges[] = []
  let loading = 0
  let failed = 0
  for (const folder of listing.folders.slice(0, end)) {
    const current = resourceCache.observe<FolderChanges>(folderChangesKey(keeper, folder)).value
    if (current.kind === 'value' && !current.stale) changes.push(current.data)
    else if (current.kind === 'loading') loading++
    else failed++
  }
  const remaining = listing.folders.length - end
  const more = remaining > 0 && loading === 0 ? {
    count: Math.min(FOLDERS_PER_READ, remaining),
    read: () => setPage({ keeper, epoch, listing, start: end }),
  } : null
  return { changes, notice: describe(listing, changes, loading, failed), more }
}
