/** Moving a Keeper to another group. */

import { useState } from 'react'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { keeperGroupLabel, type KeeperGroupName } from '../../lib/keeper-group'
import { pushShellToast } from '../../shell/shell-state'
import { defaultPatchbayTransport, type PatchbayTransport } from '../lanes/patchbay-relay'
import { canAdminOperatorKeeper } from './keeper-access'
import type { KeeperRosterItem } from './types'

/** The two server calls a move needs: the one that puts a Keeper in a group, and the one that creates a group. */
export type GroupMoveTransport = Pick<PatchbayTransport, 'setKeeperGroup' | 'saveGroup'>

export type GroupMoveResult = { readonly ok: true } | { readonly ok: false; readonly reason: string }

/**
 * Puts a Keeper in a group, or in none with `null`, through the server call the Patchbay uses too. That call refuses a
 * group that has no file, so the list and the Patchbay cannot disagree about who belongs where. A group without a file
 * is created first: its name is its id, and its description, instructions and goals start empty.
 */
export async function moveKeeperToGroup(
  keeper: string,
  group: KeeperGroupName,
  transport: GroupMoveTransport = defaultPatchbayTransport,
): Promise<GroupMoveResult> {
  const { setKeeperGroup } = transport
  if (!setKeeperGroup) return { ok: false, reason: '이 화면은 그룹 지정을 지원하지 않습니다.' }

  let answer = await setKeeperGroup(keeper, group)
  if (group !== null && answer.ok && answer.value.kind === 'group_not_found') {
    const created = await transport.saveGroup({ id: group, createOnly: true, name: group, description: '', instructions: '', goals: [] })
    if (!created.ok) return { ok: false, reason: created.error.message }
    if (created.value.kind !== 'saved') return { ok: false, reason: `그룹 ${group} 생성 실패: ${created.value.reason}` }
    answer = await setKeeperGroup(keeper, group)
  }
  if (!answer.ok) return { ok: false, reason: answer.error.message }
  return answer.value.kind === 'updated' ? { ok: true } : { ok: false, reason: answer.value.reason }
}

/** The id that typed words stand for: ids are written small, with a hyphen for a space. */
export function groupIdFrom(typed: string): string {
  return typed.trim().toLowerCase().replace(/\s+/g, '-')
}

export interface GroupMoves {
  /** Where each Keeper on the move is going. The list shows it there from the start. */
  readonly bound: ReadonlyMap<string, KeeperGroupName>
  readonly move: (keeper: KeeperRosterItem, group: KeeperGroupName) => Promise<void>
}

const NOBODY: ReadonlyMap<string, KeeperGroupName> = new Map()

/** `onMoved` reads the list again. A Keeper is on the move until that read is in. */
export function useGroupMoves(onMoved: () => Promise<unknown>, transport?: GroupMoveTransport): GroupMoves {
  const [bound, setBound] = useState(NOBODY)
  return {
    bound,
    move: async (keeper, group) => {
      if (keeper.group === group || bound.has(keeper.name) || !canAdminOperatorKeeper(keeper.ownership, authSession.peek())) return
      const epoch = currentSessionEpoch()
      setBound((now) => new Map(now).set(keeper.name, group))
      const result = await moveKeeperToGroup(keeper.name, group, transport)
      if (!isEpochCurrent(epoch)) return
      if (result.ok) {
        pushShellToast(`${keeper.name}: ${keeperGroupLabel(keeper.group)} → ${keeperGroupLabel(group)}`, 'success')
        await onMoved()
      } else {
        pushShellToast(`${keeper.name} 그룹을 바꾸지 못했습니다: ${result.reason}`, 'error')
      }
      setBound((now) => {
        const left = new Map(now)
        left.delete(keeper.name)
        return left
      })
    },
  }
}
