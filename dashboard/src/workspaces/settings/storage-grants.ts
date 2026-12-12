import { commitMutation, graphql } from 'relay-runtime'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import type { StorageGrantsCandidatesQuery } from '../../__generated__/StorageGrantsCandidatesQuery.graphql'
import type {
  StorageGrantsChangeMutation,
  StorageGrantsChangeMutation$variables,
  SharedStorageGrantOutcome,
} from '../../__generated__/StorageGrantsChangeMutation.graphql'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import { ok } from '../../lib/result'
import { loadSharedStorage } from '../shared-storage'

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

export type GrantEdit = StorageGrantsChangeMutation$variables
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
    commitMutation<StorageGrantsChangeMutation>(getRelayEnvironment(), {
      mutation: changeMutation,
      variables,
      cacheConfig: { metadata: { timeoutMs: DEFAULT_POST_TIMEOUT_MS } },
      onCompleted(data, errors) {
        resolve(errors?.length ? 'UNCONFIRMED' : data.changeSharedStorageGrant)
      },
      onError() { resolve('UNCONFIRMED') },
    })
  })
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
    case 'DIRECTORY_UNAVAILABLE':
      return failed('등록된 폴더를 확인할 수 없습니다. 서버에서 경로와 소유권을 확인하세요.')
    case 'SAVED': {
      if (inventory.kind !== 'value' || inventory.stale) {
        return failed('서버에 저장했지만 최신 목록을 확인하지 못했습니다. 새로고침하세요.')
      }
      const folder = inventory.data.find(f => f.name === edit.storage)
      const grant = folder?.grants.find(g => g.keeperName === edit.keeperName)
      const revoke = edit.action === 'REVOKE'
      const matches = revoke ? !grant : grant?.identity === 'CURRENT'
        && grant.access === (edit.action === 'ALLOW_READ_WRITE' ? 'READ_WRITE' : 'READ')
      if (!folder || !matches) return failed('저장 후 권한이 달라졌습니다. 최신 목록을 확인하세요.')
      return { saved: true, text: `${edit.storage} · ${edit.keeperName} 권한을 ${revoke ? '회수' : '저장'}했습니다.` }
    }
    default:
      return failed('저장 결과를 확인할 수 없습니다. 다시 시도하기 전에 최신 목록을 확인하세요.')
  }
}
