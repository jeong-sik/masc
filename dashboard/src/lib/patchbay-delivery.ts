/**
 * Delivery outcomes shared by the Keeper activity feed and the cable log.
 *
 * The record keeps a line for each delivery a cable made and for each one it did not make. A line of the second
 * kind names one of these reasons (`PatchbayUndeliveredReason`). A cable's passage log lists the lines
 * (`patchbay-cable-passages.ts`), and the rack reads the server's count of them for each saved cable
 * (`PatchbayCable.passage`).
 */

import type { PatchbayUndeliveredReason } from '../__generated__/PatchbayCablePassagesQuery.graphql'
import { err, ok, type Result } from './result'

export type CableUndeliveredReason =
  | 'receiver_refused'
  | 'keeper_absent'
  | 'operator_patch_required'
  | 'owner_mismatch'
  | 'patch_owner_inactive'
  | 'addon_not_live'
  | 'addon_ambiguous'
  | 'goal_links_unread'
  | 'no_group_member'
  | 'self_running_loop'
  | 'no_pointer'
  | 'group_members_unread'
  | 'keeper_owner_unread'
  | 'quorum_short'
  | 'gate_unread'
  | 'gate_shut'
  | 'writer_filtered'

/** The server's reason as this screen names it. A value the screen has no words for is an error. */
export function decodeUndeliveredReason(raw: PatchbayUndeliveredReason): Result<CableUndeliveredReason, string> {
  switch (raw) {
    case 'RECEIVER_REFUSED':
      return ok('receiver_refused')
    case 'KEEPER_ABSENT':
      return ok('keeper_absent')
    case 'OPERATOR_PATCH_REQUIRED':
      return ok('operator_patch_required')
    case 'OWNER_MISMATCH':
      return ok('owner_mismatch')
    case 'PATCH_OWNER_INACTIVE':
      return ok('patch_owner_inactive')
    case 'ADDON_NOT_LIVE':
      return ok('addon_not_live')
    case 'ADDON_AMBIGUOUS':
      return ok('addon_ambiguous')
    case 'GOAL_LINKS_UNREAD':
      return ok('goal_links_unread')
    case 'NO_GROUP_MEMBER':
      return ok('no_group_member')
    case 'SELF_RUNNING_LOOP':
      return ok('self_running_loop')
    case 'NO_POINTER':
      return ok('no_pointer')
    case 'GROUP_MEMBERS_UNREAD':
      return ok('group_members_unread')
    case 'KEEPER_OWNER_UNREAD':
      return ok('keeper_owner_unread')
    case 'QUORUM_SHORT':
      return ok('quorum_short')
    case 'GATE_UNREAD':
      return ok('gate_unread')
    case 'WRITER_FILTERED':
      return ok('writer_filtered')
    case 'GATE_SHUT':
      return ok('gate_shut')
    default: {
      const unnamed: '%future added value' = raw
      return err(`Unknown PatchbayUndeliveredReason: ${unnamed}`)
    }
  }
}

export function undeliveredText(reason: CableUndeliveredReason): string {
  switch (reason) {
    case 'receiver_refused':
      return '받는 쪽이 거절함'
    case 'keeper_absent':
      return '그 이름의 Keeper가 없음'
    case 'operator_patch_required':
      return '운영자 권한 패치만 받는 Keeper'
    case 'owner_mismatch':
      return '다른 사람의 패치라 받지 않는 Keeper'
    case 'patch_owner_inactive':
      return '패치 주인의 계정이 꺼짐'
    case 'addon_not_live':
      return 'Add-on이 떠 있지 않음'
    case 'addon_ambiguous':
      return '떠 있는 Add-on이 둘 이상'
    case 'goal_links_unread':
      return 'Goal 연결을 읽지 못함'
    case 'no_group_member':
      return '받을 구성원이 없음'
    case 'self_running_loop':
      return '저절로 도는 고리라 전하지 않음'
    case 'no_pointer':
      return '사건이 아무 기록도 가리키지 않음'
    case 'group_members_unread':
      return '그룹 구성원을 읽지 못함'
    case 'keeper_owner_unread':
      return '누구의 Keeper·패치인지 읽지 못함'
    case 'quorum_short':
      return '받을 구성원이 합동 인원보다 적음'
    case 'gate_unread':
      return '조건을 읽지 못함'
    case 'writer_filtered':
      return '이 작성자를 받는 경로가 아님'
    case 'gate_shut':
      return '조건이 닫혀 있음'
  }
}

/**
 * Whether the reason is a fault the reader may have to fix. A closed condition is not one: the patch asked for
 * the event to be held there. A fault is drawn and counted as 전하지 않음; a closed condition shows only in the
 * cable's own line and its passage log.
 */
export function isUndeliveredFault(reason: CableUndeliveredReason): boolean {
  return reason !== 'gate_shut' && reason !== 'writer_filtered'
}

export const PATCH_ACTIVITY = {
  signal: '마지막 신호',
  pending: 'Keeper 대기열에 남음',
  attention: '전하지 않음',
} as const

export function queuedCountText(count: number): string {
  return `대기열에 남은 사건 ${count}건`
}

/** Says whose queue could not be read, so a missing mark is not read as "taken". */
export function unreadQueuesText(keeperNames: readonly string[]): string {
  return `대기열을 읽지 못한 Keeper가 있어 대기열에 남은 사건이 빠졌을 수 있습니다: ${keeperNames.join(', ')}`
}
