/** Keep opening @ cheap. Read another group only when the person asks.
 * Folder identity includes the selected Keeper, session and checkout list.
 * A change of path, head or order starts again at the first group. */
import { useEffect, useMemo, useState } from 'react'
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
  readonly identity: string
  readonly start: number
}

function describe(listing: WorkFolders, changes: readonly FolderChanges[], loading: number, stale: number, failed: number): string | null {
  const notes: string[] = []
  if (changes.length < listing.folders.length) notes.push(`작업 폴더 ${changes.length}/${listing.folders.length}개 확인`)
  if (!listing.complete) notes.push('일부 폴더만 찾았습니다')
  if (loading > 0) notes.push(`${loading}개 읽는 중`)
  if (stale > 0) notes.push(`${stale}개는 이전 조회만 있어 제외했습니다`)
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
  const key = workFoldersKey(keeper)
  const folders = enabled ? resourceCache.observe<WorkFolders>(key).value : null
  const listing = folders?.kind === 'value' && !folders.stale ? folders.data : null
  const identity = useMemo(() => listing
    ? JSON.stringify(listing.folders.map(folder => folderChangesKey(keeper, folder)))
    : null, [keeper, listing])
  const start = page && page.epoch === epoch && page.keeper === keeper && page.identity === identity ? page.start : 0

  // A temporarily stale list during a refresh is not a new checkout.
  useEffect(() => {
    if (page && (!enabled || page.epoch !== epoch || page.keeper !== keeper
      || (identity !== null && page.identity !== identity))) setPage(null)
  }, [page, epoch, keeper, identity, enabled])

  useEffect(() => {
    if (enabled && isEpochCurrent(epoch)) void loadWorkFolders(keeper, 'mount')
  }, [enabled, epoch, keeper])

  useEffect(() => {
    if (!listing || !isEpochCurrent(epoch)) return
    const latest = resourceCache.peek<WorkFolders>(workFoldersKey(keeper))
    if (latest?.kind !== 'value' || latest.stale || latest.data !== listing) return
    for (const folder of listing.folders.slice(start, start + FOLDERS_PER_READ)) {
      void loadFolderChanges(keeper, folder, 'mount')
    }
  }, [keeper, listing, start, epoch])

  if (!listing || identity === null) {
    let notice: string | null = null
    if (folders?.kind === 'loading') notice = '작업 폴더를 확인하는 중입니다'
    else if (folders?.kind === 'value' && !folders.refreshError) {
      notice = resourceCache.isFetching(key) ? '작업 폴더를 갱신하는 중입니다' : '이전 조회의 작업 폴더는 추천에서 제외했습니다'
    } else if (folders) notice = '작업 폴더를 읽지 못했습니다. @를 다시 열어 재시도하세요'
    return { changes: [], notice, more: null }
  }
  const end = start + FOLDERS_PER_READ
  const changes: FolderChanges[] = []
  let loading = 0
  let stale = 0
  let failed = 0
  for (const folder of listing.folders.slice(0, end)) {
    const changesKey = folderChangesKey(keeper, folder)
    const current = resourceCache.observe<FolderChanges>(changesKey).value
    if (current.kind === 'value' && !current.stale) changes.push(current.data)
    else if (current.kind === 'loading') loading++
    else if (current.kind === 'value' && !current.refreshError) {
      if (resourceCache.isFetching(changesKey)) loading++
      else stale++
    }
    else failed++
  }
  const remaining = listing.folders.length - end
  const more = remaining > 0 && loading === 0 ? {
    count: Math.min(FOLDERS_PER_READ, remaining),
    read: () => setPage({ keeper, epoch, identity, start: end }),
  } : null
  return { changes, notice: describe(listing, changes, loading, stale, failed), more }
}
