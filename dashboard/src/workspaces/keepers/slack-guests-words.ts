import type { ApiError } from '../../core/transport'
import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import { SLACK_GUEST_INVITATION_END, SLACK_GUEST_MEMORY_NOTICE, SLACK_GUEST_REVOKE_NOTICE } from '../../lib/slack-guest-access'
import { SLACK_SIGN_IN_SETUP } from '../runtime/slack-app-meta'

export const SLACK_GUEST_WORDS = Object.freeze({
  title: 'Slack에서 말 걸 수 있는 사람',
  invitations: '아직 쓰지 않은 초대',
  invitationsUnread: '아직 쓰지 않은 초대를 서버가 읽지 못했습니다. 읽을 때까지 초대 코드를 만들거나 쓸 수 없습니다. 서버 관리자에게 서버 로그 확인을 요청하세요.',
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
  codeLead: '초대받은 사람이 이 앱에 DM으로 코드만 보내면 손님이 됩니다.',
  reviewTools: 'Patchbay 열기 (새 탭)',
  reviewAccount: '내 로그인 방식과 계정 ID 확인 (새 탭)',
  openApprovals: '승인하러 가기',
  approvalsUnavailable: '승인 대기 목록을 확인하지 못했습니다.',
  heldFor: (duration: string) => `가장 오래된 일은 ${duration}째 기다리고 있습니다.`,
  checks: '손님이 말을 걸면',
  asks: '초대 손님의 도구 승인',
  asksUnread: '읽지 못함',
  asksUnreadHint: '승인 규칙을 읽지 못했습니다. 고칠 때까지 이 대화 밖에 영향을 주는 일은 모두 승인을 기다립니다. Patchbay의 「설정 오류」를 보고 고치세요.',
  asksNone: '없음',
  asksNoneHint: '손님 때문에 승인을 기다리게 하는 규칙이 없습니다.',
  asksSome: '사람이 승인',
  asksSomeHint: (kinds: string) => `승인해야 실행합니다: ${kinds}`,
  review: '답장 검토',
  reviewOn: '켜짐',
  reviewOnHint: '검토를 통과한 답만 손님에게 나갑니다.',
  reviewOff: '꺼짐',
  reviewOffHint: '검토 단계가 없습니다.',
  personalRules: '개인 Keeper는 초대만으로 승인 규칙이 생기지 않습니다. 승인이 필요하면 운영자에게 Patchbay에서 대상 작업을 고르고 패치를 켜서 저장해 달라고 요청하세요.',
  sharedMemory: SLACK_GUEST_MEMORY_NOTICE,
  reviewMemory: '이 Keeper의 기억 확인 (새 탭)',
  guestMore: '초대하는 방법과 승인 규칙',
  owner: '주인',
  guests: '초대 손님',
  letIn: (day: string) => `${day} 초대`,
  bot: '봇',
  namesUnread: 'Slack에서 이름을 읽지 못한 계정은 ID만 보입니다.',
  mentionList: '채널 허용 목록',
  mentionListOff: '꺼짐',
  mentionListIn: (channels: string) => `${channels}에서 직접 멘션하면 도구 없이 답합니다.`,
  mentionListEdit: '채널 허용 목록은 초대 코드와 따로 관리합니다. 패치에서 「편집 시작」을 누르고 「채널 메시지 → 채널 턴」 케이블의 「채널과 멤버 지정」을 선택하세요.',
  ownerForGood: '처음 등록한 MASC 계정과 Slack 계정이 이 Keeper의 주인으로 고정됩니다.',
  ownerMore: '두 가지 등록 방법의 차이',
  ownerCodeLead: '코드로 등록하면 서버 설정이 필요 없습니다. Slack으로 인증하려면 서버 관리자가 이 앱의 로그인 설정을 먼저 넣어야 합니다.',
  ownerSignInSetup: `설정 → 메신저 · 웹훅 → Slack의 「${SLACK_SIGN_IN_SETUP}」`,
  takeOwnerCode: '코드로 주인 등록',
  takingOwnerCode: '코드를 만드는 중…',
  ownerCode: '주인 등록 코드',
  ownerCodeSteps: Object.freeze([
    '코드를 복사합니다.',
    '앱을 설치한 워크스페이스의 내 Slack 계정으로 이 Keeper의 앱에 DM을 엽니다.',
    '코드만 붙여 넣어 보냅니다. 앱이 등록됐다고 답하면 끝입니다.',
  ]),
  ownerCodeUntil: (time: string) => `${time}까지 한 번 쓸 수 있습니다. 등록되면 이 카드가 바뀝니다. 바뀌지 않으면 새로고침을 누르세요. 앱이 등록하지 못했다고 답했다면 이 코드는 끝났으니 새 코드를 만드세요.`,
  ownerCodeWarning: '이 코드를 보낸 Slack 계정이 주인이 됩니다. 채널에 올리거나 다른 사람에게 전달하지 마세요. 다른 곳에 올렸다면 새 코드를 만들어 이 코드를 버리세요. 로그아웃하면 쓸 수 없습니다.',
  takeCode: '손님 코드 만들기',
  takeAnotherCode: '새 코드 만들기',
  takingCode: '코드를 만드는 중…',
  codeUntil: (time: string) => `${time}까지 한 번 쓸 수 있습니다. 손님이 보낸 뒤 새로고침을 누르면 목록에 나옵니다.`,
  copy: '코드 복사',
  copied: '코드를 복사했습니다.',
  copyFailed: '코드를 선택해 직접 복사하세요.',
  hide: '코드 가리기',
  codeWarning: '코드는 지금만 보입니다. 초대할 사람에게만 전달하세요. 새 코드를 만들어도 기존 초대는 유지됩니다.',
  workspace: '워크스페이스 ID',
  slackUser: 'Slack 사용자 ID',
  reload: '새로고침',
  loading: '허락한 손님을 불러오는 중…',
  empty: '코드로 등록한 손님이 없습니다.',
  pending: '취소 보류',
  pendingHint: '취소 기록이 보류되어 응대가 중지되었습니다. 다시 취소하세요.',
  revoke: '허락 취소',
  revokeWarning: (personal: boolean) => personal ? SLACK_GUEST_INVITATION_END : SLACK_GUEST_REVOKE_NOTICE,
  revokeConfirm: '취소 확인',
  revoking: '취소하는 중…',
  revoked: 'Slack 손님 허락을 취소했습니다.',
  close: '닫기',
  formerGuests: '다시 초대할 사람',
  formerRemove: '목록에서 지우기',
  copyInvitation: '초대 문구 복사',
  invitationCopied: '초대 문구를 복사했습니다. 초대할 사람에게 붙여 넣어 보내세요.',
  invitationLead: '초대 문구에는 코드와 쓰는 방법이 들어 있습니다.',
  invitationAppUnread: 'Slack에 보이는 앱 이름을 읽지 못해 초대 문구에 Keeper 이름을 넣습니다. 앱 이름이 다르면 붙여 넣은 뒤 고쳐 주세요.',
  invitationText: (app: string, code: string, time: string) => [
    `Slack에서 ${app} 앱과 대화할 수 있게 초대합니다.`,
    '',
    `1. Slack 검색창에서 ${app} 앱을 찾아 DM을 열어 주세요.`,
    '2. 아래 코드만 복사해서 그대로 보내 주세요.',
    '',
    code,
    '',
    '초대가 완료되었다는 답이 오면 끝입니다. 그다음부터는 DM이나 채널 멘션으로 말을 걸면 됩니다.',
    `코드는 ${time}까지 한 번만 쓸 수 있습니다. 다른 사람에게 전달하지 말아 주세요.`,
  ].join('\n'),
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
const FORBIDDEN = '현재 이 Keeper에 등록된 Slack 주인만 여기서 손님을 관리할 수 있습니다.'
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

/** The server's code for a guest path it did not open. Nobody was let in. */
const PATCHES_REFUSED_CODE = 'guest_path_patches_refused'
const PATCHES_REFUSED =
  '읽지 못한 패치에 이 Keeper의 초대 사용자 경로가 있을 수 있습니다. Patchbay의 「설정 오류」에 나온 패치를 고친 뒤 다시 해 보세요.'

/** The server's code for a removal that ended the named grant and not the
 *  account's older ones. Naming the same grant again finds nothing. */
export const OLDER_GRANTS_LEFT_CODE = 'slack_guest_older_grants_left'

/** The owner's next read depends on the receipt, never on the wording.
 * A fresh list can show the resulting state but cannot identify which
 * reference belongs to an issuance whose answer was lost. */
export function guestChangeFailure(act: Exclude<SlackGuestAct, 'read'>, error: ApiError) {
  // Only the issuer can confirm that it stopped before creating the invitation.
  // A proxy error or an interrupted revocation can follow a committed change.
  if (act === 'code' && error.kind === 'server' && error.status === 500) {
    switch (error.code) {
      case 'guest_path_patch_not_saved':
        return { reload: false, message: '초대 사용자 요청 경로를 준비하지 못해 코드를 발급하지 않았습니다. 서버 관리자에게 Patchbay 설정과 서버 로그 확인을 요청하세요.' }
      case 'guest_invitation_reference_failed':
        return { reload: false, message: '초대 관리 ID를 만들지 못해 코드를 발급하지 않았습니다. 다시 시도해도 같으면 서버 관리자에게 문의하세요.' }
      // No code was given out, but the list can hold the reference of one that nobody knows.
      case 'guest_invitation_not_saved':
        return { reload: true, message: '초대를 저장하지 못해 코드를 발급하지 않았습니다. 서버 관리자에게 서버 로그 확인을 요청하세요.' }
    }
  }
  if (act === 'revoke' && error.status === 503 && error.code === OLDER_GRANTS_LEFT_CODE) {
    return { reload: true, message: '고른 허락은 취소했지만 같은 사람의 예전 허락이 남았습니다. 손님 목록과 「다시 초대할 사람」을 확인하고, 남은 항목을 취소하거나 지우세요.' }
  }
  const message = slackGuestFailureWords(act, error)
  if (error.kind === 'forbidden' || error.kind === 'not_found'
    || error.code === 'slack_owner_installation_changed') {
    return { message, reload: true }
  }
  if (error.code !== SERVER_BOOTING_CODE && error.code !== PATCHES_REFUSED_CODE
    && (error.kind === 'network' || error.kind === 'timeout' || error.kind === 'decode' || error.kind === 'server')) {
    switch (act) {
      case 'code':
        return { reload: true, message: '코드 발급 결과를 확인하지 못했습니다. 새 코드를 만들기 전에 미사용 초대 목록을 확인하세요. 발급된 코드 원문은 다시 볼 수 없습니다.' }
      case 'withdraw':
        return { reload: true, message: '코드 폐기 결과를 확인하지 못했습니다. 미사용 초대와 등록된 손님 목록을 확인하세요.' }
      case 'revoke':
        return { reload: true, message: '허락 취소 결과를 확인하지 못했습니다. 손님 목록에서 취소 보류 여부를 확인하세요.' }
      case 'register':
      // Taking the owner code again ends the lost one, so there is nothing to look up first.
      case 'owner-code':
        break
    }
  }
  return { message, reload: false }
}

/** One sentence for a failed request of the card, by what the server answered. */
export function slackGuestFailureWords(act: SlackGuestAct, error: ApiError): string {
  const lead = ACT_WORDS[act]
  if (error.code === PATCHES_REFUSED_CODE) return `${lead}. ${PATCHES_REFUSED}`
  switch (error.kind) {
    case 'unauthorized':
      return SIGNED_OUT
    case 'forbidden':
      return act === 'read' || act === 'register' || act === 'owner-code'
        ? '이 Keeper를 관리할 권한을 확인해 주세요.'
        : FORBIDDEN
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
