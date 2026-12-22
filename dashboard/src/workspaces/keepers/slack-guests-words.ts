import type { ApiError } from '../../core/transport'
import { SERVER_BOOTING_CODE } from '../../core/server-boot'

export const SLACK_GUEST_WORDS = Object.freeze({
  title: 'Slack 손님',
  lead: '이 Keeper의 Slack 앱은 주인과 초대 코드를 사용한 손님에게만 답합니다.',
  invitations: '아직 쓰지 않은 초대',
  invitationId: '초대 관리 ID',
  code: '초대 코드',
  issued: '발급',
  expires: '만료',
  newest: '방금 만든 코드',
  withdraw: '코드 폐기',
  withdrawWarning: '이 코드는 더 이상 사용할 수 없습니다. 이미 등록된 손님의 허락은 유지됩니다.',
  withdrawConfirm: '폐기 확인',
  withdrawing: '폐기하는 중…',
  withdrawn: '초대 코드를 폐기했습니다.',
  codeLead: '손님 코드를 받은 사람이 이 Keeper의 Slack 앱에 DM으로 코드만 보내면 손님이 됩니다. ID를 몰라도 됩니다.',
  ownerCodeLead: 'Slack 로그인을 설정하지 않았으면 코드로 등록하세요. 서버 설정이 필요 없습니다.',
  takeOwnerCode: '코드로 주인 등록',
  takingOwnerCode: '코드를 만드는 중…',
  ownerCode: '주인 등록 코드',
  ownerCodeUntil: (time: string) =>
    `주인이 될 Slack 계정으로 이 Keeper의 앱에 DM을 열고 코드만 보내세요. ${time}까지 한 번 쓸 수 있습니다. 앱이 등록됐다고 답하면 새로 읽기를 누르세요.`,
  ownerCodeWarning: '이 코드를 보낸 Slack 계정이 주인이 됩니다. 채널에 올리거나 다른 사람에게 전달하지 마세요. 로그아웃하면 쓸 수 없습니다.',
  takeCode: '손님 코드 만들기',
  takeAnotherCode: '새 코드 만들기',
  takingCode: '코드를 만드는 중…',
  codeUntil: (time: string) => `${time}까지 한 번 쓸 수 있습니다. 손님이 보낸 뒤 새로 읽기를 누르면 목록에 나옵니다.`,
  copy: '코드 복사',
  copied: '코드를 복사했습니다.',
  copyFailed: '코드를 선택해 직접 복사하세요.',
  hide: '코드 가리기',
  activeGuests: '등록된 손님',
  codeWarning: '이 코드는 지금만 표시됩니다. 초대할 사람에게만 전달하세요. 새 코드를 만들어도 기존 초대는 유지됩니다.',
  workspace: '워크스페이스 ID',
  slackUser: 'Slack 사용자 ID',
  reload: '새로 읽기',
  loading: '허락한 손님을 불러오는 중…',
  empty: '허락한 손님이 없습니다.',
  pending: '취소 보류',
  pendingHint: '취소 기록이 보류되어 응대가 중지되었습니다. 다시 취소하세요.',
  revoke: '허락 취소',
  revokeWarning: '허락을 취소하면 이 손님이 말을 걸어도 Keeper가 답하지 않습니다.',
  revokeConfirm: '취소 확인',
  revoking: '취소하는 중…',
  revoked: 'Slack 손님 허락을 취소했습니다.',
  close: '닫기',
})

/** What the card was doing when a request failed. */
export type SlackGuestAct = 'read' | 'register' | 'owner-code' | 'revoke' | 'withdraw' | 'code'

const ACT_WORDS: Readonly<Record<SlackGuestAct, string>> = Object.freeze({
  read: '허락한 손님을 읽지 못했습니다',
  register: '주인 인증을 시작하지 못했습니다',
  'owner-code': '주인 등록 코드를 만들지 못했습니다',
  revoke: '손님 허락을 취소하지 못했습니다',
  withdraw: '초대 코드를 폐기하지 못했습니다',
  code: '손님 코드를 만들지 못했습니다',
})

const SIGNED_OUT = '로그인이 끝났습니다. 다시 로그인한 뒤에 해 보세요.'
const OWNER_ONLY = '현재 이 Keeper에 등록된 Slack 주인만 손님을 관리할 수 있습니다.'
const MANAGER_ONLY = '이 Keeper를 관리하는 계정만 Slack 주인을 등록할 수 있습니다.'
const FORBIDDEN_WORDS: Readonly<Record<SlackGuestAct, string>> = Object.freeze({
  read: OWNER_ONLY,
  register: MANAGER_ONLY,
  'owner-code': MANAGER_ONLY,
  revoke: OWNER_ONLY,
  withdraw: OWNER_ONLY,
  code: OWNER_ONLY,
})
const NOT_FOUND_WORDS: Readonly<Record<SlackGuestAct, string>> = Object.freeze({
  read: '이 Keeper를 찾지 못했습니다.',
  register: '이 Keeper의 Slack 주인 인증 설정을 확인해 주세요.',
  'owner-code': '이 서버에서는 코드로 주인을 등록할 수 없습니다.',
  revoke: '이 허락은 이미 없습니다. 목록을 다시 읽습니다.',
  withdraw: '이미 사용했거나 만료·폐기된 코드입니다. 손님 목록을 다시 읽습니다.',
  code: '이 Keeper를 찾지 못했습니다.',
})
// A 503 without a recognized setup code gives no actionable cause.
const UNAVAILABLE = '지금은 서버가 요청을 받을 수 없습니다. 잠시 뒤에 다시 해 보세요.'
const UNREACHABLE = '서버에 닿지 못했습니다. 잠시 뒤에 다시 해 보세요.'

/** One sentence for a failed request of the card, by what the server answered. */
export function slackGuestFailureWords(act: SlackGuestAct, error: ApiError): string {
  const lead = ACT_WORDS[act]
  switch (error.kind) {
    case 'unauthorized':
      return SIGNED_OUT
    case 'forbidden':
      return FORBIDDEN_WORDS[act]
    case 'not_found':
      return NOT_FOUND_WORDS[act]
    case 'conflict_cas':
      return `${lead}: ${error.message}`
    case 'server':
      if (error.code === SERVER_BOOTING_CODE) return error.message
      if ((act === 'register' || act === 'owner-code') && error.code === 'slack_keeper_app_unavailable') return error.message
      if (act === 'register' && error.code === 'slack_keeper_login_unavailable') return error.message
      if (act === 'code' && error.code === 'slack_owner_installation_changed') return error.message
      if (error.status === 503) return UNAVAILABLE
      return `${lead}: ${error.message}`
    case 'network':
    case 'timeout':
      return `${lead}. ${UNREACHABLE}`
    case 'csrf_rejected':
    case 'validation':
    case 'decode':
    case 'aborted':
    case 'epoch_stale':
      return `${lead}: ${error.message}`
  }
}
