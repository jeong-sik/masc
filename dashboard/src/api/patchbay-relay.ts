/** The two group operations a Keeper roster can request. The full group editor
 * has a separate document that also reads its checks, members and run log. */
import { graphql } from 'relay-runtime'
import type { PatchbayRelayCreateKeeperGroupMutation } from '../__generated__/PatchbayRelayCreateKeeperGroupMutation.graphql'
import type { PatchbayRelaySetKeeperGroupMutation } from '../__generated__/PatchbayRelaySetKeeperGroupMutation.graphql'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import { commitPatchbayMutation, failClosedDecode } from './patchbay-environment'

export type SetKeeperGroupOutcome =
  | { readonly kind: 'updated'; readonly keeperName: string; readonly groupId: string | null }
  | { readonly kind: 'group_not_found'; readonly reason: string }
  | { readonly kind: 'keeper_not_found'; readonly reason: string }
  | { readonly kind: 'validation_failure'; readonly reason: string }

const patchbaySetKeeperGroupMutation = graphql`
  mutation PatchbayRelaySetKeeperGroupMutation($groupId: String, $keeperName: String!) {
    setKeeperGroup(groupId: $groupId, keeperName: $keeperName) {
      __typename
      ... on SetKeeperGroupSuccess {
        keeperName
        groupId
      }
      ... on KeeperGroupNotFound {
        id
      }
      ... on KeeperProfileNotFound {
        keeperName
      }
      ... on KeeperGroupValidationFailure {
        reason
      }
    }
  }
`

export async function setKeeperGroup(
  keeperName: string,
  groupId: string | null,
): Promise<Result<SetKeeperGroupOutcome, ApiError>> {
  const res = await commitPatchbayMutation<PatchbayRelaySetKeeperGroupMutation>(
    patchbaySetKeeperGroupMutation,
    { groupId, keeperName },
  )
  if (!res.ok) return res
  const payload = res.value.setKeeperGroup
  if (!payload) return err(failClosedDecode('Missing assignment result'))
  switch (payload.__typename) {
    case 'SetKeeperGroupSuccess':
      if (payload.keeperName !== keeperName || payload.groupId !== groupId) {
        return err(failClosedDecode('Keeper group confirmation differs from the requested assignment'))
      }
      return ok({ kind: 'updated', keeperName, groupId })
    case 'KeeperGroupNotFound':
      if (payload.id !== groupId) return err(failClosedDecode('Missing group differs from the requested group'))
      return ok({ kind: 'group_not_found', reason: `그룹을 찾을 수 없습니다: ${payload.id}` })
    case 'KeeperProfileNotFound':
      return ok({ kind: 'keeper_not_found', reason: `Keeper를 찾을 수 없습니다: ${payload.keeperName}` })
    case 'KeeperGroupValidationFailure':
      return ok({ kind: 'validation_failure', reason: payload.reason })
    default:
      return err(failClosedDecode(`Unknown SetKeeperGroupResult: ${payload.__typename}`))
  }
}

export type CreatedKeeperGroup = { readonly kind: 'created'; readonly groupId: string }

type CreateKeeperGroupOutcome =
  | CreatedKeeperGroup
  | { readonly kind: 'validation_failure'; readonly reason: string }

// A roster cannot edit a group. This operation cannot overwrite one, even if
// another operator creates it between a missing-group response and this call.
const createKeeperGroupMutation = graphql`
  mutation PatchbayRelayCreateKeeperGroupMutation($id: String!) {
    saveKeeperGroup(id: $id, name: $id, createOnly: true, description: "", instructions: "", goals: []) {
      __typename
      ... on SaveKeeperGroupSuccess {
        group {
          id
        }
      }
      ... on KeeperGroupValidationFailure {
        reason
      }
    }
  }
`

export async function createKeeperGroup(id: string): Promise<Result<CreateKeeperGroupOutcome, ApiError>> {
  const result = await commitPatchbayMutation<PatchbayRelayCreateKeeperGroupMutation>(createKeeperGroupMutation, { id })
  if (!result.ok) return result
  const payload = result.value.saveKeeperGroup
  if (!payload) return err(failClosedDecode('Missing creation result'))
  switch (payload.__typename) {
    case 'SaveKeeperGroupSuccess':
      if (payload.group?.id !== id) return err(failClosedDecode('Created group differs from the requested group'))
      return ok({ kind: 'created', groupId: payload.group.id })
    case 'KeeperGroupValidationFailure':
      return ok({ kind: 'validation_failure', reason: payload.reason })
    default:
      return err(failClosedDecode(`Unknown SaveKeeperGroupResult: ${payload.__typename}`))
  }
}
