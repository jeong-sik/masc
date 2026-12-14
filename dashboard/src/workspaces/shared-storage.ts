import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import type { SharedStorageQuery, SharedStorageQuery$data } from '../__generated__/SharedStorageQuery.graphql'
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
    }
    sharedStorageAddons {
      installationId
      workerRevision
    }
    sharedStoragePresets {
      id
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

type Inventory = SharedStorageQuery$data
export type SharedFolder = Inventory['sharedStorage'][number]
export type SharedFolderS3 = NonNullable<SharedFolder['s3']>
export type SharedFolderS3Provider = SharedFolderS3['provider']
export type StorageGrant = SharedFolder['grants'][number]
export type AddonGrant = SharedFolder['laneGrants'][number]
export type StorageAddon = Inventory['sharedStorageAddons'][number]
export type StoragePreset = Inventory['sharedStoragePresets'][number]

const key = 'admin:shared-storage'

// The host CLI does not emit a configuration event. Recheck on entry, after
// observer invalidation and on demand. Keep only retryable failures' prior data.
export async function loadSharedStorage(reason: 'mount' | 'manual' | 'sse'): Promise<Observed<Inventory>> {
  if (!canAccessAdmin(authSession.peek())) return observedAbsent()
  return resourceCache.fetch<Inventory>(
    key,
    async signal => {
      const result = await fetchRelayQuery<SharedStorageQuery>(query, {}, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS })
      return result.ok ? ok(result.value) : result
    },
    { reason, ttlMs: 0, retainOnRetryableError: true },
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

export function storageNotice(observed: Observed<Inventory>): string | null {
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

export function accessLabel({ access }: StorageGrant | AddonGrant): string {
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

export function identityWarning({ identity }: StorageGrant): string | null {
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
