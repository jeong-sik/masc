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
import type {
  StorageGrantsRegisterPresetMutation,
  StorageGrantsRegisterPresetMutation$variables,
  SharedStorageRegistrationOutcome,
} from '../../__generated__/StorageGrantsRegisterPresetMutation.graphql'
import type {
  StorageGrantsRemoveMutation,
  StorageGrantsRemoveMutation$variables,
  SharedStorageRemoveOutcome,
} from '../../__generated__/StorageGrantsRemoveMutation.graphql'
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

const registerPresetMutation = graphql`
  mutation StorageGrantsRegisterPresetMutation(
    $presetId: String!
    $name: String
    $subfolder: String
  ) {
    registerSharedStoragePreset(
      presetId: $presetId
      name: $name
      subfolder: $subfolder
    )
  }
`

const removeFolderMutation = graphql`
  mutation StorageGrantsRemoveMutation(
    $storage: String!
    $expectedRevision: String!
  ) {
    removeSharedStorage(
      storage: $storage
      expectedRevision: $expectedRevision
    )
  }
`

export type GrantEdit = StorageGrantsChangeMutation$variables | StorageGrantsAddonMutation$variables
export type PresetRegistrationInput = StorageGrantsRegisterPresetMutation$variables & {
  readonly name: string
  /** The preview is only for comparing the refreshed inventory. */
  readonly expectedPath: string
}
export type FolderRemovalInput = StorageGrantsRemoveMutation$variables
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

function commitRegisterPreset(
  variables: StorageGrantsRegisterPresetMutation$variables,
): Promise<SharedStorageRegistrationOutcome> {
  return new Promise(resolve => {
    commitMutation<StorageGrantsRegisterPresetMutation>(getRelayEnvironment(), {
      mutation: registerPresetMutation,
      variables,
      cacheConfig: { metadata: { timeoutMs: DEFAULT_POST_TIMEOUT_MS } },
      onError() { resolve('UNCONFIRMED') },
      onCompleted(data, errors) {
        resolve(errors?.length ? 'UNCONFIRMED' : data.registerSharedStoragePreset)
      },
    })
  })
}

export async function registerPresetFolder(input: PresetRegistrationInput): Promise<Receipt | null> {
  if (!canManageWorkspaceContent(authSession.peek())) return null
  const epoch = currentSessionEpoch()
  const outcome = await commitRegisterPreset({
    presetId: input.presetId,
    name: input.name,
    subfolder: input.subfolder ?? null,
  }).catch(() => 'UNCONFIRMED' as const)
  if (!isEpochCurrent(epoch)) return null
  const inventory = await loadSharedStorage('manual')
  if (!isEpochCurrent(epoch)) return null
  const failed = (text: string) => ({ saved: false, text })
  switch (outcome) {
    case 'ALREADY_REGISTERED':
      return failed(`${input.name} 이름은 이미 등록되어 있습니다. 다른 이름을 지정하거나 기존 폴더를 확인하세요.`)
    case 'PRESET_UNAVAILABLE':
      return failed('선택한 연결 위치를 서버에서 확인할 수 없습니다. 목록을 새로고침하세요.')
    case 'INVALID_NAME':
      return failed('폴더 이름은 영문 소문자, 숫자, 점(.), 밑줄(_), 하이픈(-)만 사용할 수 있습니다.')
    case 'INVALID_SUBFOLDER':
      return failed('하위 폴더 이름은 최대 64바이트이며 점(.)으로 시작하거나 경로 구분자(/, \\, :)를 포함할 수 없습니다.')
    case 'DIRECTORY_UNAVAILABLE':
      return failed('폴더를 생성하거나 확인할 수 없습니다. 서버 사용자 소유권과 접근 권한을 확인하세요.')
    case 'REGISTERED': {
      if (inventory.kind !== 'value' || inventory.stale) {
        return failed('서버에 연결했지만 최신 목록을 확인하지 못했습니다. 새로고침하세요.')
      }
      const created = inventory.data.sharedStorage.find(f => f.name === input.name)
      if (!created || created.path.normalize('NFC') !== input.expectedPath.normalize('NFC')) {
        return failed('연결 후 목록이 달라졌습니다. 최신 목록을 확인하세요.')
      }
      if (!created.directoryVerified) {
        return failed(`${input.name} 폴더는 등록됐지만 경로를 확인하지 못했습니다. 저장소를 다시 연결한 뒤 새로고침하세요.`)
      }
      return {
        saved: true,
        text: `${input.name} 공유 폴더를 연결했습니다. 아래에서 Keeper나 Add-on 권한을 할당하세요.`,
      }
    }
    default:
      return failed('연결 결과를 확인할 수 없습니다. 다시 시도하기 전에 최신 목록을 확인하세요.')
  }
}

function commitRemoveFolder(variables: FolderRemovalInput): Promise<SharedStorageRemoveOutcome> {
  return new Promise(resolve => {
    commitMutation<StorageGrantsRemoveMutation>(getRelayEnvironment(), {
      mutation: removeFolderMutation,
      variables,
      cacheConfig: { metadata: { timeoutMs: DEFAULT_POST_TIMEOUT_MS } },
      onError() { resolve('UNCONFIRMED') },
      onCompleted(data, errors) {
        resolve(errors?.length ? 'UNCONFIRMED' : data.removeSharedStorage)
      },
    })
  })
}

export async function removeSharedFolder(input: FolderRemovalInput): Promise<Receipt | null> {
  if (!canManageWorkspaceContent(authSession.peek())) return null
  const epoch = currentSessionEpoch()
  const outcome = await commitRemoveFolder(input).catch(() => 'UNCONFIRMED' as const)
  if (!isEpochCurrent(epoch)) return null
  const inventory = await loadSharedStorage('manual')
  if (!isEpochCurrent(epoch)) return null
  const failed = (text: string) => ({ saved: false, text })
  switch (outcome) {
    case 'REGISTRATION_CHANGED':
      return failed('다른 변경이 있어 연결을 해제하지 않았습니다. 최신 목록을 확인한 뒤 다시 시도하세요.')
    case 'REMOVED': {
      if (inventory.kind !== 'value' || inventory.stale) {
        return failed('서버에서 해제했지만 최신 목록을 확인하지 못했습니다. 새로고침하세요.')
      }
      if (inventory.data.sharedStorage.some(f => f.name === input.storage)) {
        return failed('해제 후 목록이 달라졌습니다. 최신 목록을 확인하세요.')
      }
      return {
        saved: true,
        text: `${input.storage} 공유 폴더 연결을 해제했습니다. 호스트 폴더와 원본 파일은 그대로 남아 있습니다.`,
      }
    }
    default:
      return failed('해제 결과를 확인할 수 없습니다. 다시 시도하기 전에 최신 목록을 확인하세요.')
  }
}
