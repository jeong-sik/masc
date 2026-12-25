import type { DashboardGateQuery$data } from '../../__generated__/DashboardGateQuery.graphql'
import type { KeeperApprovalCableHandover } from '../../types/gate'

type ReadyQueue = Extract<
  DashboardGateQuery$data['dashboardGate']['approvalQueue'],
  { readonly __typename: 'DashboardGateApprovalQueueReady' }
>
type RawHandover = ReadyQueue['items'][number]['cableHandover']

/** Why a patch's tool cable left the call to a person. Null when no cable did. */
export function readCableHandover(raw: RawHandover): KeeperApprovalCableHandover | null {
  switch (raw?.__typename) {
    case 'DashboardGateCableHandoverPatchesUnread':
      return { kind: 'patches_unread' }
    case 'DashboardGateCableHandoverJudgeAsks':
      return { kind: 'judge_asks', patch_id: raw.patchId, judge_id: raw.judgeId, note: raw.note }
    case '%other':
    case undefined:
      return null
  }
}

/** Who left the call to a person. A judge's own words are in its `note`. */
export function cableHandoverText(handover: KeeperApprovalCableHandover): string {
  switch (handover.kind) {
    case 'patches_unread':
      return '이 Keeper의 도구 호출을 검토할 패치를 읽지 못해 사람에게 묻습니다.'
    case 'judge_asks':
      return `패치 ${handover.patch_id}의 심판 ${handover.judge_id}가 사람에게 넘겼습니다.`
  }
}
