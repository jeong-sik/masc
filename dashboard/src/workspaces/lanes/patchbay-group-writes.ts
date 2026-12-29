/** What an operator changes in the workspace's groups from the rack. Each write goes to the server at once. */

import type { RefObject } from 'react'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { pushShellToast } from '../../shell/shell-state'
import { validatePatchSlug } from '../../lib/patchbay-slug'
import type { RackForms } from './patchbay-rack-forms'
import { moveKeeperBetweenGroups } from './patchbay-rack-helpers'
import type { RackSnapshot } from './patchbay-rack-snapshot'
import type { RackWrites } from './patchbay-rack-writes'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

export interface GroupWrites {
  /** Adds the group the open form describes. */
  readonly create: () => Promise<void>
  readonly remove: (groupId: string) => Promise<void>
  /** Puts a Keeper in a group, or takes it out of its group when `groupId` is null. */
  readonly moveKeeper: (keeperName: string, groupId: string | null) => Promise<void>
}

export function groupWrites(input: {
  readonly transport: PatchbayTransport
  readonly mountedRef: RefObject<boolean>
  readonly store: RackSnapshot
  readonly writes: RackWrites
  readonly forms: RackForms
  readonly isAdmin: boolean
  /** The groups of the shelves are only read in 보기. */
  readonly viewing: boolean
  readonly groupNameById: ReadonlyMap<string, string>
}): GroupWrites {
  const { transport, mountedRef, store, writes, forms, isAdmin, viewing, groupNameById } = input
  const { setNotice } = writes

  /** Sends one write and hands over the answer. Null when it failed, or the rack is gone. */
  const send = async <T>(write: () => Promise<Result<T, ApiError>>): Promise<T | null> => {
    if (writes.inFlightRef.current) return null
    writes.inFlightRef.current = true
    writes.setSaving(true)
    setNotice(null)
    try {
      const res = await write()
      if (!mountedRef.current) return null
      if (res.ok) return res.value
      setNotice(res.error.message)
      return null
    } finally {
      writes.inFlightRef.current = false
      if (mountedRef.current) writes.setSaving(false)
    }
  }

  return {
    create: async () => {
      const { newGroup } = forms
      if (!isAdmin || writes.saving || newGroup === null) return
      const id = newGroup.id.trim().toLowerCase()
      if (!validatePatchSlug(id)) {
        setNotice('그룹 ID는 영소문자·숫자·하이픈만 가능합니다')
        return
      }
      const goals = newGroup.goals.split(',').map((s) => s.trim()).filter((s) => s.length > 0)
      const outcome = await send(() => transport.saveGroup({
        id,
        createOnly: true,
        name: newGroup.name.trim() || id,
        description: '',
        instructions: '',
        goals,
      }))
      if (outcome === null) return
      if (outcome.kind !== 'saved') {
        setNotice(outcome.reason)
        return
      }
      const saved = outcome.group
      store.update((prev) => prev && {
        ...prev,
        groups: prev.groups.some((g) => g.id === saved.id)
          ? prev.groups.map((g) => (g.id === saved.id ? saved : g))
          : [...prev.groups, saved],
      })
      // Clear only the submitted form. The user may have typed again or
      // opened another group before this response arrived.
      forms.finishNewGroup(newGroup)
      pushShellToast(`그룹 추가됨: ${saved.name || saved.id}`, 'success')
    },

    remove: async (groupId) => {
      if (!isAdmin || viewing || writes.saving) return
      const outcome = await send(() => transport.deleteGroup(groupId))
      if (outcome === null) return
      switch (outcome.kind) {
        case 'deleted':
          store.update((prev) => prev && { ...prev, groups: prev.groups.filter((g) => g.id !== groupId) })
          pushShellToast(`그룹 삭제됨: ${groupId}`, 'success')
          return
        case 'group_has_members':
          setNotice(`소속 Keeper가 남아 있습니다: ${outcome.members.join(', ')}`)
          return
        case 'not_found':
          setNotice(`찾을 수 없음: ${outcome.id}`)
          return
        case 'validation_failure':
        case 'authority_denied':
          setNotice(outcome.reason)
          return
      }
    },

    moveKeeper: async (keeperName, groupId) => {
      const { setKeeperGroup } = transport
      if (!isAdmin || viewing || writes.saving || setKeeperGroup === undefined) return
      const outcome = await send(() => setKeeperGroup(keeperName, groupId))
      if (outcome === null) return
      switch (outcome.kind) {
        case 'updated':
          store.update((prev) => prev && { ...prev, groups: moveKeeperBetweenGroups(prev.groups, keeperName, groupId) })
          pushShellToast(
            groupId === null
              ? `${keeperName}을(를) 그룹에서 뺐습니다`
              : `${keeperName}을(를) ${groupNameById.get(groupId) ?? groupId} 그룹에 넣었습니다`,
            'success',
          )
          return
        case 'group_not_found':
        case 'keeper_not_found':
        case 'validation_failure':
          setNotice(outcome.reason)
          return
      }
    },
  }
}
