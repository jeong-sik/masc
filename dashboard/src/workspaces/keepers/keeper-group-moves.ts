/** Moving a Keeper to another group. */

import { useState } from 'react'
import { createKeeperGroup, setKeeperGroup, type CreatedKeeperGroup, type SetKeeperGroupOutcome } from '../../api/patchbay-relay'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { keeperGroupLabel, type KeeperGroupName } from '../../lib/keeper-group'
import { pushShellToast } from '../../shell/shell-state'
import { canAdminOperatorKeeper } from './keeper-access'
import type { KeeperRosterItem } from './types'

const groupTransport = { setKeeperGroup, createKeeperGroup }
export type GroupMoveTransport = typeof groupTransport

export type SavedKeeperGroup = Extract<SetKeeperGroupOutcome, { kind: 'updated' }>
export type KeeperGroupChange = SavedKeeperGroup | CreatedKeeperGroup
export type GroupMoveResult =
  | { readonly ok: true; readonly saved: SavedKeeperGroup }
  | { readonly ok: false; readonly reason: string; readonly created?: CreatedKeeperGroup }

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
  transport: GroupMoveTransport = groupTransport,
): Promise<GroupMoveResult> {
  const epoch = currentSessionEpoch()
  const { group } = destination
  let confirmed: CreatedKeeperGroup | undefined
  let answer = await transport.setKeeperGroup(keeper, group)
  if (destination.kind === 'findOrCreate' && answer.ok && answer.value.kind === 'group_not_found') {
    if (!isEpochCurrent(epoch)) return { ok: false, reason: '세션이 바뀌어 그룹 만들기를 중단했습니다.' }
    const created = await transport.createKeeperGroup(destination.group)
    if (!created.ok) return { ok: false, reason: created.error.message }
    if (created.value.kind !== 'created') return { ok: false, reason: `그룹 ${group} 생성 실패: ${created.value.reason}` }
    if (!isEpochCurrent(epoch)) return { ok: false, reason: '세션이 바뀌어 그룹 이동을 중단했습니다.' }
    confirmed = created.value
    answer = await transport.setKeeperGroup(keeper, confirmed.groupId)
  }
  if (!answer.ok) return { ok: false, reason: answer.error.message, created: confirmed }
  return answer.value.kind === 'updated'
    ? { ok: true, saved: answer.value }
    : { ok: false, reason: answer.value.reason, created: confirmed }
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

/** Keep a confirmed move visible during the next read. Roll an unconfirmed move back before reading. */
export function useGroupMoves(onChanged: (change: KeeperGroupChange) => Promise<unknown>, transport?: GroupMoveTransport): GroupMoves {
  const [bound, setBound] = useState(NOBODY)
  return {
    bound,
    move: async (keeper, destination) => {
      const { group } = destination
      if (keeper.group === group || bound.has(keeper.name) || !canAdminOperatorKeeper(keeper.ownership, authSession.peek())) return
      const epoch = currentSessionEpoch()
      setBound((now) => new Map(now).set(keeper.name, group))
      let result: GroupMoveResult
      try {
        result = await moveKeeperToGroup(keeper.name, destination, transport)
        if (!isEpochCurrent(epoch)) return
        if (result.ok) {
          pushShellToast(`${result.saved.keeperName}: ${keeperGroupLabel(keeper.group)} → ${keeperGroupLabel(result.saved.groupId)}`, 'success')
          await onChanged(result.saved)
          return
        }
      } finally {
        setBound((now) => {
          const left = new Map(now)
          left.delete(keeper.name)
          return left
        })
      }
      if (result.created) {
        pushShellToast(`‘${result.created.groupId}’ 그룹은 만들었지만 ${keeper.name}의 이동을 확인하지 못했습니다. ‘새 그룹’에서 같은 이름으로 다시 시도할 수 있습니다. ${result.reason}`, 'error')
        await onChanged(result.created)
      } else {
        pushShellToast(`${keeper.name} 그룹을 바꾸지 못했습니다: ${result.reason}`, 'error')
      }
    },
  }
}
