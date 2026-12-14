import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import type {
  KeeperSharedStorageSummaryQuery,
  KeeperSharedStorageSummaryQuery$data,
} from '../__generated__/KeeperSharedStorageSummaryQuery.graphql'
import type {
  SharedStorageEntriesQuery,
  SharedStorageEntriesQuery$data,
} from '../__generated__/SharedStorageEntriesQuery.graphql'
import type {
  SharedStorageFileQuery,
  SharedStorageFileQuery$data,
} from '../__generated__/SharedStorageFileQuery.graphql'
import type { SharedStorageQuery, SharedStorageQuery$data, SharedStorageVolumeLevel } from '../__generated__/SharedStorageQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { authSession, canAccessAdmin, isEpochCurrent, sessionEpoch } from '../core/auth'
import { subscribeObserverReconnect } from '../core/observer'
import { fetchRelayQuery } from '../core/relay-environment'
import { observedAbsent, resourceCache, RETAINED_VALUE_NOTE, type Observed } from '../core/resource-cache'
import { ok } from '../lib/result'

const query = graphql`
  query SharedStorageQuery {
    sharedStorage {
      name
      path
      backend
      s3 {
        provider
        endpoint
        region
        bucket
        prefix
        pathStyle
        accessKeyHint
      }
      revision
      directoryVerified
      grants {
        keeperName
        access
        identity
      }
      laneGrants {
        installationId
        workerRevision
        access
      }
      volume {
        totalBytes
        availableBytes
        usedPercent
        level
        sharesWorkspaceDisk
      }
    }
    sharedStorageAddons {
      installationId
      workerRevision
    }
    sharedStoragePresets {
      presetId: id
      provider
      accountLabel
      defaultName
      targetPath
      directoryExists
      registeredName
      defaultNameTaken
    }
  }
`

const summaryQuery = graphql`
  query KeeperSharedStorageSummaryQuery {
    sharedStorage {
      name
      backend
      directoryVerified
      grants {
        keeperName
        access
        identity
      }
    }
  }
`

const entriesQuery = graphql`
  query SharedStorageEntriesQuery($directory: [String!], $keeperName: String!, $storage: String!) {
    sharedStorageEntries(directory: $directory, keeperName: $keeperName, storage: $storage) {
      storage
      directory
      directories
      files {
        name
        bytes
      }
      unavailable
    }
  }
`

const fileQuery = graphql`
  query SharedStorageFileQuery(
    $directory: [String!]
    $keeperName: String!
    $name: String!
    $storage: String!
  ) {
    sharedStorageFile(directory: $directory, keeperName: $keeperName, name: $name, storage: $storage) {
      storage
      directory
      name
      bytes
      sha256
      binary
      content
    }
  }
`

type Inventory = SharedStorageQuery$data
export type SharedStorageSummary = KeeperSharedStorageSummaryQuery$data
export type SharedStorageSummaryFolder = SharedStorageSummary['sharedStorage'][number]
export type SharedStorageDirectoryListing = SharedStorageEntriesQuery$data['sharedStorageEntries']
export type SharedStorageFileRead = SharedStorageFileQuery$data['sharedStorageFile']
export type SharedFolder = Inventory['sharedStorage'][number]
export type SharedFolderS3 = NonNullable<SharedFolder['s3']>
export type SharedFolderS3Provider = SharedFolderS3['provider']
export type StorageGrant = SharedFolder['grants'][number]
export type AddonGrant = SharedFolder['laneGrants'][number]
export type StorageAddon = Inventory['sharedStorageAddons'][number]
export type StoragePreset = Inventory['sharedStoragePresets'][number]

const key = 'admin:shared-storage'
const summaryKey = 'admin:shared-storage:summary'
const SHARED_STORAGE_TOPIC = 'shared-storage'
const SUMMARY_TTL_MS = 15_000
const BROWSE_TTL_MS = 15_000

// The host CLI does not emit a configuration event. Recheck on entry, after
// observer invalidation and on demand. Keep only retryable failures' prior data.
export async function loadSharedStorage(reason: 'mount' | 'manual' | 'sse'): Promise<Observed<Inventory>> {
  if (!canAccessAdmin(authSession.peek())) return observedAbsent()
  if (reason === 'manual' || reason === 'sse') {
    resourceCache.invalidateTopic(SHARED_STORAGE_TOPIC)
  }
  return resourceCache.fetch<Inventory>(
    key,
    async signal => {
      const result = await fetchRelayQuery<SharedStorageQuery>(query, {}, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS })
      return result.ok ? ok(result.value) : result
    },
    { reason, ttlMs: 0, retainOnRetryableError: true },
  )
}

export async function loadKeeperSharedStorageSummary(
  reason: 'mount' | 'manual' | 'sse',
): Promise<Observed<SharedStorageSummary>> {
  if (!canAccessAdmin(authSession.peek())) return observedAbsent()
  return resourceCache.fetch<SharedStorageSummary>(
    summaryKey,
    async signal => {
      const result = await fetchRelayQuery<KeeperSharedStorageSummaryQuery>(
        summaryQuery,
        {},
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      return result.ok ? ok(result.value) : result
    },
    { reason, ttlMs: SUMMARY_TTL_MS, topics: [SHARED_STORAGE_TOPIC], retainOnRetryableError: true },
  )
}

export function useKeeperSharedStorageSummary(): Observed<SharedStorageSummary> {
  const allowed = canAccessAdmin(authSession.value)
  const epoch = sessionEpoch.value
  useEffect(() => {
    if (!allowed) return
    void loadKeeperSharedStorageSummary('mount')
    return subscribeObserverReconnect(() => {
      if (isEpochCurrent(epoch)) {
        resourceCache.invalidateTopic(SHARED_STORAGE_TOPIC)
        void loadKeeperSharedStorageSummary('sse')
      }
    })
  }, [allowed, epoch])
  return allowed ? resourceCache.observe<SharedStorageSummary>(summaryKey).value : observedAbsent()
}

export function sharedStorageEntriesKey(
  keeperName: string,
  storage: string,
  directory: readonly string[],
): string {
  return `keepers:shared-storage:entries:${JSON.stringify([keeperName, storage, directory])}`
}

export function loadSharedStorageEntries(
  keeperName: string,
  storage: string,
  directory: readonly string[],
  reason: 'mount' | 'manual',
): Promise<Observed<SharedStorageDirectoryListing>> {
  if (!canAccessAdmin(authSession.peek())) return Promise.resolve(observedAbsent())
  return resourceCache.fetch<SharedStorageDirectoryListing>(
    sharedStorageEntriesKey(keeperName, storage, directory),
    async signal => {
      const result = await fetchRelayQuery<SharedStorageEntriesQuery>(
        entriesQuery,
        { keeperName, storage, directory: [...directory] },
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      return result.ok ? ok(result.value.sharedStorageEntries) : result
    },
    { ttlMs: BROWSE_TTL_MS, topics: [SHARED_STORAGE_TOPIC], reason },
  )
}

export function sharedStorageFileKey(
  keeperName: string,
  storage: string,
  directory: readonly string[],
  name: string,
): string {
  return `keepers:shared-storage:file:${JSON.stringify([keeperName, storage, directory, name])}`
}

export function loadSharedStorageFile(
  keeperName: string,
  storage: string,
  directory: readonly string[],
  name: string,
  reason: 'mount' | 'manual',
): Promise<Observed<SharedStorageFileRead>> {
  if (!canAccessAdmin(authSession.peek())) return Promise.resolve(observedAbsent())
  return resourceCache.fetch<SharedStorageFileRead>(
    sharedStorageFileKey(keeperName, storage, directory, name),
    async signal => {
      const result = await fetchRelayQuery<SharedStorageFileQuery>(
        fileQuery,
        { keeperName, storage, directory: [...directory], name },
        { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
      )
      return result.ok ? ok(result.value.sharedStorageFile) : result
    },
    { ttlMs: BROWSE_TTL_MS, topics: [SHARED_STORAGE_TOPIC], reason },
  )
}

export function useSharedStorage(workerState?: string): Observed<Inventory> {
  const allowed = canAccessAdmin(authSession.value)
  const epoch = sessionEpoch.value
  useEffect(() => {
    if (!allowed) return
    // Start and stop preserve desired_revision. A request made before the
    // transition cannot tell us which workers can receive a grant now.
    if (workerState !== undefined) resourceCache.invalidateKey(key)
    void loadSharedStorage('mount')
    return subscribeObserverReconnect(() => {
      if (isEpochCurrent(epoch)) void loadSharedStorage('sse')
    })
  }, [allowed, epoch, workerState])
  return allowed ? resourceCache.observe<Inventory>(key).value : observedAbsent()
}

export function storageNotice<T>(observed: Observed<T>): string | null {
  switch (observed.kind) {
    case 'loading':
    case 'unreported': return '공유 폴더를 확인하는 중…'
    case 'failed': return observed.error.kind === 'forbidden'
      ? '공유 폴더를 보려면 관리자 권한이 필요합니다.'
      : '공유 폴더를 읽지 못했습니다.'
    case 'absent': return '서버에서 공유 폴더 조회를 사용할 수 없습니다.'
    case 'value':
      if (observed.refreshError) return RETAINED_VALUE_NOTE
      return observed.stale ? '마지막 조회 결과입니다.' : null
  }
}

export function accessLabel({ access }: { readonly access: StorageGrant['access'] }): string {
  switch (access) {
    case 'READ': return '읽기'
    case 'READ_WRITE': return '읽기 · 추가'
    default: return '권한 확인 필요'
  }
}

export function addonWarning(grant: AddonGrant, running: readonly StorageAddon[]): string | null {
  const active = running.find(item => item.installationId === grant.installationId)
  if (!active) return '연결 가능한 워커 없음 · 저장된 권한'
  if (active.workerRevision !== grant.workerRevision) return '설정 변경됨 · 회수 후 다시 할당하세요.'
  return null
}

export function identityWarning({ identity }: { readonly identity: StorageGrant['identity'] }): string | null {
  switch (identity) {
    case 'CURRENT': return null
    case 'REPLACED': return '동명 Keeper로 교체됨 · 권한 없음'
    default: return 'Keeper ID 확인 불가'
  }
}

export function providerLabel(provider: StoragePreset['provider']): string {
  switch (provider) {
    case 'ICLOUD': return 'iCloud Drive'
    case 'DROPBOX': return 'Dropbox'
    case 'GOOGLE_DRIVE': return 'Google Drive'
    case 'ONEDRIVE': return 'OneDrive'
    case 'EXTERNAL_DRIVE': return '외장 드라이브'
    case 'LOCAL': return '로컬 공용 폴더'
    default: return '공유 폴더'
  }
}

export function isCloudProvider(provider: StoragePreset['provider']): boolean {
  return provider === 'ICLOUD'
    || provider === 'DROPBOX'
    || provider === 'GOOGLE_DRIVE'
    || provider === 'ONEDRIVE'
}

export function s3ProviderLabel(provider: SharedFolderS3Provider): string {
  switch (provider) {
    case 'CLOUDFLARE_R2': return 'Cloudflare R2'
    case 'AWS_S3': return 'AWS S3'
    case 'S3_COMPATIBLE': return 'S3 호환'
    default: return 'S3 오브젝트 스토리지'
  }
}

export type VolumeTone = 'ok' | 'warn' | 'bad'

export type FolderVolume =
  | {
      readonly kind: 'measured'
      readonly totalBytes: number
      readonly availableBytes: number
      readonly usedPercent: number
      readonly tone: VolumeTone
      readonly sharesWorkspaceDisk: boolean | null
    }
  /** A bucket has no disk, and an unverified folder's card already says why. */
  | { readonly kind: 'not-measured' }
  | { readonly kind: 'unread'; readonly reason: string }

function byteCount(value: string): number | null {
  if (!/^\d+$/.test(value)) return null
  const bytes = Number(value)
  return Number.isSafeInteger(bytes) ? bytes : null
}

/** A level this build does not know has no tone: the meter is not drawn. */
function volumeTone(level: SharedStorageVolumeLevel): VolumeTone | null {
  switch (level) {
    case 'ROOMY': return 'ok'
    case 'LOW': return 'warn'
    case 'CRITICAL': return 'bad'
    case '%future added value': return null
  }
}

export function folderVolume(folder: SharedFolder): FolderVolume {
  const { volume } = folder
  if (folder.backend === 'S3' || !folder.directoryVerified) return { kind: 'not-measured' }
  if (!volume) return { kind: 'unread', reason: '디스크 용량을 읽지 못했습니다.' }
  const totalBytes = byteCount(volume.totalBytes)
  const availableBytes = byteCount(volume.availableBytes)
  const tone = volumeTone(volume.level)
  if (totalBytes === null || availableBytes === null || !Number.isFinite(volume.usedPercent) || tone === null) {
    return { kind: 'unread', reason: '서버가 보낸 디스크 용량 값을 해석하지 못했습니다.' }
  }
  return {
    kind: 'measured',
    totalBytes,
    availableBytes,
    usedPercent: Math.max(0, Math.min(100, volume.usedPercent)),
    tone,
    sharesWorkspaceDisk: volume.sharesWorkspaceDisk ?? null,
  }
}

const BINARY_UNITS = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'] as const

/** Binary units like the host storage card, scaled up to TiB for large disks. */
export function formatVolumeBytes(bytes: number): string {
  let value = bytes
  let unit = 0
  while (value >= 1024 && unit < BINARY_UNITS.length - 1) {
    value /= 1024
    unit++
  }
  return unit === 0 ? `${Math.round(value)} B` : `${value.toFixed(1)} ${BINARY_UNITS[unit]}`
}
