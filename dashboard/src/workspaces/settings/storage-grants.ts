import { commitMutation, graphql } from 'relay-runtime'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import type { StorageGrantsCandidatesQuery } from '../../__generated__/StorageGrantsCandidatesQuery.graphql'
import type {
  StorageGrantsAddonMutation,
  StorageGrantsAddonMutation$variables,
} from '../../__generated__/StorageGrantsAddonMutation.graphql'
import type {
  StorageGrantsChangeMutation,
  StorageGrantsChangeMutation$variables,
  SharedStorageGrantOutcome,
} from '../../__generated__/StorageGrantsChangeMutation.graphql'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import { ok } from '../../lib/result'
import { addonWarning, loadSharedStorage, type SharedFolder, type StorageAddon } from '../shared-storage'

const candidatesQuery = graphql`
  query StorageGrantsCandidatesQuery {
    sharedStorageCandidates {
      keeperName
      keeperRevision
    }
  }
`

const changeMutation = graphql`
  mutation StorageGrantsChangeMutation(
    $storage: String!
    $expectedRevision: String!
    $keeperName: String!
    $action: SharedStorageGrantAction!
    $keeperRevision: String
  ) {
    changeSharedStorageGrant(
      storage: $storage
      expectedRevision: $expectedRevision
      keeperName: $keeperName
      action: $action
      keeperRevision: $keeperRevision
    )
  }
`

const addonMutation = graphql`
  mutation StorageGrantsAddonMutation(
    $storage: String!
    $expectedRevision: String!
    $installationId: String!
    $action: SharedStorageGrantAction!
    $workerRevision: String
  ) {
    changeSharedStorageAddonGrant(
      storage: $storage
      expectedRevision: $expectedRevision
      installationId: $installationId
      action: $action
      workerRevision: $workerRevision
    )
  }
`

export type GrantEdit = StorageGrantsChangeMutation$variables | StorageGrantsAddonMutation$variables
export type Receipt = { readonly saved: boolean; readonly text: string }

export async function fetchCandidates(signal: AbortSignal) {
  const result = await fetchRelayQuery<StorageGrantsCandidatesQuery>(candidatesQuery, {}, {
    signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS,
  })
  return result.ok ? ok(result.value.sharedStorageCandidates) : result
}

// A missing response may mean the change reached the host. Never retry
// a write on a transport error. Read the registry again before another edit.
function changeGrant(variables: GrantEdit): Promise<SharedStorageGrantOutcome> {
  return new Promise(resolve => {
    const environment = getRelayEnvironment()
    const options = {
      cacheConfig: { metadata: { timeoutMs: DEFAULT_POST_TIMEOUT_MS } },
      onError() { resolve('UNCONFIRMED') },
    }
    if ('installationId' in variables) {
      commitMutation<StorageGrantsAddonMutation>(environment, {
        ...options, mutation: addonMutation, variables,
        onCompleted(data, errors) {
          resolve(errors?.length ? 'UNCONFIRMED' : data.changeSharedStorageAddonGrant)
        },
      })
      return
    }
    commitMutation<StorageGrantsChangeMutation>(environment, {
      ...options,
      mutation: changeMutation,
      variables,
      onCompleted(data, errors) {
        resolve(errors?.length ? 'UNCONFIRMED' : data.changeSharedStorageGrant)
      },
    })
  })
}

function matchesGrant(edit: GrantEdit, folder: SharedFolder, running: readonly StorageAddon[]) {
  const access = edit.action === 'ALLOW_READ_WRITE' ? 'READ_WRITE' : 'READ'
  if ('installationId' in edit) {
    const grant = folder.laneGrants.find(g => g.installationId === edit.installationId)
    if (edit.action === 'REVOKE') return !grant
    return grant?.access === access && grant.workerRevision === edit.workerRevision
      && !addonWarning(grant, running)
  }
  const grant = folder.grants.find(g => g.keeperName === edit.keeperName)
  return edit.action === 'REVOKE' ? !grant : grant?.identity === 'CURRENT' && grant.access === access
}

export async function saveGrant(edit: GrantEdit): Promise<Receipt | null> {
  if (!canManageWorkspaceContent(authSession.peek())) return null
  const epoch = currentSessionEpoch()
  const outcome = await changeGrant(edit).catch(() => 'UNCONFIRMED' as const)
  if (!isEpochCurrent(epoch)) return null
  const inventory = await loadSharedStorage('manual')
  if (!isEpochCurrent(epoch)) return null
  const failed = (text: string) => ({ saved: false, text })
  switch (outcome) {
    case 'REGISTRATION_CHANGED':
      return failed('다른 변경이 있어 저장하지 않았습니다. 최신 권한을 확인한 뒤 다시 선택하세요.')
    case 'KEEPER_CHANGED':
      return failed('Keeper의 ID 또는 도구 설정이 바뀌었습니다. 현재 Keeper를 다시 확인하세요.')
    case 'ADDON_CHANGED':
      return failed('Add-on이 중지됐거나 설정이 바뀌었습니다. 실행 중인 설치를 다시 선택하세요.')
    case 'DIRECTORY_UNAVAILABLE':
      return failed('등록된 폴더를 확인할 수 없습니다. 서버에서 경로와 소유권을 확인하세요.')
    case 'SAVED': {
      if (inventory.kind !== 'value' || inventory.stale) {
        return failed('서버에 저장했지만 최신 목록을 확인하지 못했습니다. 새로고침하세요.')
      }
      const folder = inventory.data.sharedStorage.find(f => f.name === edit.storage)
      const revoke = edit.action === 'REVOKE'
      if (!folder || !matchesGrant(edit, folder, inventory.data.sharedStorageAddons)) {
        return failed('저장 후 권한이 달라졌습니다. 최신 목록을 확인하세요.')
      }
      const name = 'installationId' in edit ? `Add-on ${edit.installationId}` : edit.keeperName
      return { saved: true, text: `${edit.storage} · ${name} 권한을 ${revoke ? '회수' : '저장'}했습니다.` }
    }
    default:
      return failed('저장 결과를 확인할 수 없습니다. 다시 시도하기 전에 최신 목록을 확인하세요.')
  }
}
