/** Moving a Keeper to another group. */

import { useState } from 'react'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { keeperGroupLabel, type KeeperGroupName } from '../../lib/keeper-group'
import { pushShellToast } from '../../shell/shell-state'
import { defaultPatchbayTransport, type PatchbayTransport, type SetKeeperGroupOutcome } from '../lanes/patchbay-relay'
import { canAdminOperatorKeeper } from './keeper-access'
import type { KeeperRosterItem } from './types'

/** The two server calls a move needs: the one that puts a Keeper in a group, and the one that creates a group. */
export type GroupMoveTransport = Pick<PatchbayTransport, 'setKeeperGroup' | 'saveGroup'>

export type SavedKeeperGroup = Extract<SetKeeperGroupOutcome, { kind: 'updated' }>
export type GroupMoveResult = { readonly ok: true; readonly saved: SavedKeeperGroup } | { readonly ok: false; readonly reason: string }

export type GroupDestination =
  | { readonly kind: 'existing'; readonly group: KeeperGroupName }
  | { readonly kind: 'findOrCreate'; readonly group: string }

/**
 * Only the new group form asks to create a group. Dropping onto a group
 * that has since disappeared must not recreate it without its settings.
 */
export async function moveKeeperToGroup(
  keeper: string,
  destination: GroupDestination,
  transport: GroupMoveTransport = defaultPatchbayTransport,
): Promise<GroupMoveResult> {
  const { setKeeperGroup } = transport
  if (!setKeeperGroup) return { ok: false, reason: '이 화면은 그룹 지정을 지원하지 않습니다.' }

  const epoch = currentSessionEpoch()
  const { group } = destination
  let answer = await setKeeperGroup(keeper, group)
  if (destination.kind === 'findOrCreate' && answer.ok && answer.value.kind === 'group_not_found') {
    if (!isEpochCurrent(epoch)) return { ok: false, reason: '세션이 바뀌어 그룹 만들기를 중단했습니다.' }
    const created = await transport.saveGroup({ id: destination.group, createOnly: true, name: destination.group, description: '', instructions: '', goals: [] })
    if (!created.ok) return { ok: false, reason: created.error.message }
    if (created.value.kind !== 'saved') return { ok: false, reason: `그룹 ${group} 생성 실패: ${created.value.reason}` }
    if (!isEpochCurrent(epoch)) return { ok: false, reason: '세션이 바뀌어 그룹 이동을 중단했습니다.' }
    answer = await setKeeperGroup(keeper, group)
  }
  if (!answer.ok) return { ok: false, reason: answer.error.message }
  return answer.value.kind === 'updated' ? { ok: true, saved: answer.value } : { ok: false, reason: answer.value.reason }
}

/** The id that typed words stand for: ids are written small, with a hyphen for a space. */
export function groupIdFrom(typed: string): string {
  return typed.trim().toLowerCase().replace(/\s+/g, '-')
}

export interface GroupMoves {
  /** Where each Keeper on the move is going. The list shows it there from the start. */
  readonly bound: ReadonlyMap<string, KeeperGroupName>
  readonly move: (keeper: KeeperRosterItem, destination: GroupDestination) => Promise<void>
}

const NOBODY: ReadonlyMap<string, KeeperGroupName> = new Map()

/** `onMoved` reads the list again. A Keeper is on the move until that read is in. */
export function useGroupMoves(onMoved: (saved: SavedKeeperGroup) => Promise<unknown>, transport?: GroupMoveTransport): GroupMoves {
  const [bound, setBound] = useState(NOBODY)
  return {
    bound,
    move: async (keeper, destination) => {
      const { group } = destination
      if (keeper.group === group || bound.has(keeper.name) || !canAdminOperatorKeeper(keeper.ownership, authSession.peek())) return
      const epoch = currentSessionEpoch()
      setBound((now) => new Map(now).set(keeper.name, group))
      try {
        const result = await moveKeeperToGroup(keeper.name, destination, transport)
        if (!isEpochCurrent(epoch)) return
        if (result.ok) {
          pushShellToast(`${result.saved.keeperName}: ${keeperGroupLabel(keeper.group)} → ${keeperGroupLabel(result.saved.groupId)}`, 'success')
          await onMoved(result.saved)
        } else {
          pushShellToast(`${keeper.name} 그룹을 바꾸지 못했습니다: ${result.reason}`, 'error')
        }
      } finally {
        setBound((now) => {
          const left = new Map(now)
          left.delete(keeper.name)
          return left
        })
      }
    },
  }
}
