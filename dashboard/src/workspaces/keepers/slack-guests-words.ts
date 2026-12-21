import type { ApiError } from '../../core/transport'
import { SERVER_BOOTING_CODE } from '../../core/server-boot'

export const SLACK_GUEST_WORDS = Object.freeze({
  title: 'Slack 손님',
  lead: 'masc 계정이 없는 Slack 사람이나 채널이 이 Keeper에게 말을 걸 수 있게 허락합니다.',
  codeLead: '손님 코드를 받은 사람이 이 Keeper의 Slack 앱에 DM으로 코드를 보내면 손님이 됩니다. ID를 몰라도 됩니다.',
  takeCode: '손님 코드 만들기',
  takeAnotherCode: '새 코드 만들기',
  takingCode: '코드를 만드는 중…',
  codeUntil: (time: string) => `${time}까지 한 번 쓸 수 있습니다. 손님이 보낸 뒤 새로 읽기를 누르면 목록에 나옵니다.`,
  codeWarning: '코드를 받은 사람은 누구든 이 Keeper의 손님이 됩니다. 손님으로 들일 사람에게만 주세요.',
  pickLead: '봇이 들어간 채널을 이름으로 골라 허락합니다. 그 채널에 글을 쓰는 사람은 누구나 손님이 됩니다.',
  pickChannel: '허락할 채널',
  pickPlaceholder: '채널 고르기…',
  grantChannel: '채널 허락',
  pickNone: '고를 채널이 없습니다. 목록에 없는 채널은 아래에 ID로 허락하세요.',
  missingPick: '허락할 채널을 고르세요.',
  notReached: '지금 이 Keeper에 닿는 Slack 앱이 없어 채널을 고를 수 없습니다.',
  reachUnreadable: '채널 목록을 읽지 못했습니다. 까닭은 서버 기록에 남았습니다. 아래에 ID로 허락할 수 있습니다.',
  channelName: (name: string) => `#${name}`,
  formLead: 'ID를 알면 바로 허락할 수도 있습니다.',
  kind: '손님 종류',
  person: '사람',
  channel: '채널',
  workspace: '워크스페이스 ID',
  slackUser: 'Slack 사용자 ID',
  channelId: '채널 ID',
  workspacePlaceholder: 'T0123ABCD',
  slackUserPlaceholder: 'U0123ABCD',
  channelPlaceholder: 'C0123ABCD',
  personHint: '그 사람이 속한 워크스페이스의 ID를 넣으세요. Slack Connect로 들어온 사람은 자기 워크스페이스 ID입니다.',
  channelHint: '이 채널에 글을 쓰는 사람은 누구나 손님이 됩니다. Slack Connect로 들어온 바깥 사람도 포함됩니다.',
  missingPerson: '워크스페이스 ID와 Slack 사용자 ID를 넣으세요.',
  missingChannel: '워크스페이스 ID와 채널 ID를 넣으세요.',
  grant: '허락',
  granting: '허락하는 중…',
  granted: 'Slack 손님을 허락했습니다.',
  reload: '새로 읽기',
  loading: '허락한 손님을 불러오는 중…',
  empty: '허락한 손님이 없습니다.',
  pending: '취소 보류',
  pendingHint: '취소가 기록되지 못해 허락이 아직 살아 있습니다. 다시 취소하세요.',
  revoke: '허락 취소',
  revokeWarning: '허락을 취소하면 이 손님이 말을 걸어도 Keeper가 답하지 않습니다.',
  revokeConfirm: '취소 확인',
  revoking: '취소하는 중…',
  revoked: 'Slack 손님 허락을 취소했습니다.',
  close: '닫기',
})

/** What the card was doing when a request failed. */
export type SlackGuestAct = 'read' | 'grant' | 'revoke' | 'code'

const ACT_WORDS: Readonly<Record<SlackGuestAct, string>> = Object.freeze({
  read: '허락한 손님을 읽지 못했습니다',
  grant: '손님을 허락하지 못했습니다',
  revoke: '손님 허락을 취소하지 못했습니다',
  code: '손님 코드를 만들지 못했습니다',
})

const SIGNED_OUT = '로그인이 끝났습니다. 다시 로그인한 뒤에 해 보세요.'
const FORBIDDEN = '이 Keeper의 손님을 바꿀 권한이 없습니다. 개인 Keeper는 소유자, 운영 Keeper는 Admin만 바꿉니다.'
const ALREADY_GRANTED = '이미 허락한 손님입니다.'
/** A 404 of the list, the grant and the code means the Keeper is not there; of the revocation, a grant that is gone. */
const NOT_FOUND_WORDS: Readonly<Record<SlackGuestAct, string>> = Object.freeze({
  read: '이 Keeper를 찾지 못했습니다.',
  grant: '이 Keeper를 찾지 못했습니다.',
  revoke: '이 허락은 이미 없습니다. 목록을 다시 읽습니다.',
  code: '이 Keeper를 찾지 못했습니다.',
})
// A 503 names no cause the card can read: accounts off, a zone that cannot be trusted and a stopped store
// answer alike.
const UNAVAILABLE = '지금은 서버가 요청을 받을 수 없습니다. 잠시 뒤에 다시 해 보세요.'
const UNREACHABLE = '서버에 닿지 못했습니다. 잠시 뒤에 다시 해 보세요.'

/** The server's code for a guest path it did not open. Nobody was let in. */
const PATCHES_REFUSED_CODE = 'guest_path_patches_refused'
const PATCHES_REFUSED =
  '읽지 못한 패치에 이 Keeper의 손님 길이 있을 수 있습니다. 패치베이의 「설정 오류」에 나온 패치를 고친 뒤 다시 해 보세요.'

/** One sentence for a failed request of the card, by what the server answered. */
export function slackGuestFailureWords(act: SlackGuestAct, error: ApiError): string {
  const lead = ACT_WORDS[act]
  if (error.code === PATCHES_REFUSED_CODE) return `${lead}. ${PATCHES_REFUSED}`
  switch (error.kind) {
    case 'unauthorized':
      return SIGNED_OUT
    case 'forbidden':
      return FORBIDDEN
    case 'not_found':
      return NOT_FOUND_WORDS[act]
    case 'conflict_cas':
      return act === 'grant' ? ALREADY_GRANTED : `${lead}: ${error.message}`
    case 'server':
      if (error.code === SERVER_BOOTING_CODE) return error.message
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
