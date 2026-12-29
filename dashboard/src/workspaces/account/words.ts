import type { ApiError } from '../../core/transport'
import { SERVER_BOOTING_CODE } from '../../core/server-boot'
import { SLACK_GUEST_REVOKE_NOTICE } from '../../lib/slack-guest-access'
import type { EndedCredentials, StandingStatus } from './credentials-wire'
import {
  formatIdentity,
  type AccessChange,
  type AllowlistStatus,
  type ChangeAuthor,
  type ChangeCause,
  type ChangeMode,
  type ChangeSubject,
  type ChangeThrough,
  type CredentialUse,
  type HeldChange,
  type InviteStatus,
  type MemberRole,
  type PatStatus,
  type PlainSubjectKind,
  type RevokeAdminCause,
} from './wire'

/** The role words of every Account screen. A closed table: a new role fails to compile until it has words. */
export const ROLE_WORDS: Readonly<Record<MemberRole, string>> = Object.freeze({
  admin: '관리자',
  member: '구성원',
  player: '플레이어',
  unrecognised: '알 수 없는 역할',
})

export function inviteRoleWords(role: MemberRole): string {
  return ROLE_WORDS[role]
}

export function patStatusWords(status: PatStatus): string {
  switch (status) {
    case 'open': return '사용 가능'
    case 'expired': return '만료됨'
    case 'revoked': return '해지됨'
    case 'unknown': return '알 수 없음'
    case 'revocation_pending': return '해지 대기'
    case 'unrecognised': return '알 수 없는 상태'
  }
}

/** The state of a session, a Service credential or a guest's, or null for an open one: a list of what still stands
 *  need not say that of each. */
export function standingStatusWords(status: StandingStatus): string | null {
  switch (status) {
    case 'open': return null
    case 'revocation_pending': return '끝내기 대기'
    case 'unrecognised': return '알 수 없는 상태'
  }
}

/** The account that used an invite or an allowlist entry; null while it is not used. The caller draws it as an ID. */
export function consumedBy(status: InviteStatus | AllowlistStatus): string | null {
  return status.kind === 'consumed' ? status.joined : null
}

export function inviteStatusWords(status: InviteStatus): string {
  switch (status.kind) {
    case 'open': return '사용 가능'
    case 'expired': return '만료됨'
    case 'revocation_pending': return '해지 대기'
    case 'issuer_ended': return '발급자 권한 끝남'
    case 'revoked': return '해지됨'
    case 'consumed': return '사용됨'
    case 'unrecognised': return '알 수 없는 상태'
  }
}

export function allowlistStatusWords(status: AllowlistStatus): string {
  switch (status.kind) {
    case 'open': return '사용 가능'
    case 'removal_pending': return '제거 대기'
    case 'removed': return '제거됨'
    case 'consumed': return '사용됨'
    case 'unrecognised': return '알 수 없는 상태'
  }
}

/** Why an Admin was taken down, in the words of the Members tab and of the activity log. */
export const CAUSE_WORDS: Readonly<Record<RevokeAdminCause, string>> = Object.freeze({
  security_incident: '보안 사고 대응',
  operational: '운영 권한 조정',
})

const UNKNOWN_CHANGE_WORDS = '알 수 없는 변경'

/** A change that did not reach the record, in the words of the button that makes it again. */
export const HELD_WORDS: Readonly<Record<HeldChange, string>> = Object.freeze({
  revoke: '관리자 내리기',
  disable: '비활성화',
  delete: '삭제',
  policy_revoke: '권한 묶음 붙이기',
  unrecognised: UNKNOWN_CHANGE_WORDS,
})

const MODE_WORDS: Readonly<Record<ChangeMode, string>> = Object.freeze({
  fresh_bootstrap: '계정 기능을 처음 설정했습니다',
  off: '계정 기능을 껐습니다',
  reactivate: '계정 기능을 다시 켰습니다',
  unrecognised: '계정 기능의 모드를 알 수 없는 값으로 바꿨습니다',
})

function causeWords(cause: ChangeCause): string {
  return cause === 'unrecognised' ? '알 수 없는 사유' : CAUSE_WORDS[cause]
}

function joinedWords(through: ChangeThrough): string {
  switch (through.kind) {
    case 'invite': return '초대로 가입했습니다'
    case 'registration': return '허용 목록으로 가입했습니다'
    case 'unrecognised': return '알 수 없는 경로로 가입했습니다'
  }
}

/** Who let a person in, named by the way the person came. */
export function letInByLabel(through: ChangeThrough): string {
  switch (through.kind) {
    case 'invite': return '초대한 사람'
    case 'registration': return '허용 목록에 올린 사람'
    case 'unrecognised': return '들여보낸 사람'
  }
}

/** The subject of a revocation, named by its kind. */
export const SUBJECT_WORDS: Readonly<Record<PlainSubjectKind, string>> = Object.freeze({
  grant: 'Grant',
  credential: '제공자 계정',
  human: '사용자',
  service: '서비스',
  runtime: 'Runtime',
  session: '세션',
  pat: 'Personal Access Token',
  service_credential: '서비스 자격 증명',
  player_credential: '플레이어 자격 증명',
  invite: '초대',
  registration: '허용 목록',
  policy: 'Policy',
})

/** A time to the minute, in UTC. The word says so: a reader in another zone would take it for an hour that is not
 *  theirs. The cut is from the end, because a year after 9999 is longer than four digits. */
export function formatUtcTime(ms: number): string {
  return `${new Date(ms).toISOString().slice(0, -':00.000Z'.length).replace('T', ' ')} UTC`
}

/** When a credential was last used. The server knows only the uses since it began to record them, so one without a
 *  use reads as "not used since then", never as "never used". */
export function lastUseWords(lastUse: CredentialUse | null, recordedSinceMs: number | null): string {
  if (lastUse !== null) return `마지막 사용 ${formatUtcTime(lastUse.atMs)}`
  return recordedSinceMs === null ? '마지막 사용 기록 없음' : `${formatUtcTime(recordedSinceMs)} 이후 쓴 적 없음`
}

/** When a person was last here. The server forgets the use of a session that ended, so one without a use reads as "no
 *  record", never as "did nothing since". */
export function memberLastUseWords(lastUsedAtMs: number | null, recordedSinceMs: number | null): string {
  if (lastUsedAtMs !== null) return `마지막 사용 ${formatUtcTime(lastUsedAtMs)}`
  return recordedSinceMs === null
    ? '마지막 사용 기록 없음'
    : `마지막 사용 기록 없음 (${formatUtcTime(recordedSinceMs)}부터 기록)`
}

/** What a list says of the end of one session or token, or of what lets one guest in. */
export const END_WORDS = Object.freeze({
  session: { done: '로그인을 끝냈습니다.', already: '이미 끝난 로그인입니다.', failed: '로그인을 끝내지 못했습니다' },
  pat: { done: '토큰을 해지했습니다.', already: '이미 끝난 토큰입니다.', failed: '토큰을 해지하지 못했습니다' },
  guest: { done: '손님 허락을 끝냈습니다.', already: '이미 끝난 손님 허락입니다.', failed: '손님 허락을 끝내지 못했습니다' },
})

/** What an Admin who ends their own sign-ins takes along. */
export const THIS_BROWSER_ENDS_WORDS = '이 브라우저에서도 로그아웃됩니다.'

/** What an Admin is asked before a session of `who` ends. */
export function endSessionQuestion(who: string): string {
  return `${who}의 로그인입니다. 끝내면 이 로그인을 쓰는 프로그램이 로그아웃되고, 되살릴 수 없습니다.`
}

/** What an Admin is asked before a token of `who` ends. */
export function endPatQuestion(who: string, name: string | null): string {
  const which = name === null ? '이름 없는 토큰' : `토큰 「${name}」`
  return `${who}의 ${which}입니다. 끝내면 이 토큰을 쓰는 프로그램이 바로 멈추고, 되살릴 수 없습니다.`
}

/** What an Admin is asked before a Slack guest of an Operator Keeper ends. The server gives no Slack name. */
export function endGuestQuestion(keeper: string): string {
  return `${keeper}의 Slack 손님입니다. ${SLACK_GUEST_REVOKE_NOTICE}`
}

/** Why a list could not be read. `kept` is whether the one that was read before still shows. */
export function unreadWords(list: '로그인과 토큰' | '로그인한 곳', error: ApiError, kept: boolean): string {
  return kept
    ? `${list}을 다시 읽지 못해 앞서 읽은 목록을 보여 줍니다: ${error.message}`
    : `${list}을 읽지 못했습니다: ${error.message}`
}

/** What a request that ends the sessions and tokens of a person ended. */
export function endedWords({ sessions, pats }: EndedCredentials): string {
  return `로그인 ${sessions}개, 토큰 ${pats}개`
}

/**
 * What a change says, without who made it and without any ID. The row draws the author and the IDs of
 * {@link changeRefs} beside it, because an ID is read short and copied whole (ShortId).
 */
export function changeWords(change: AccessChange): string {
  switch (change.kind) {
    case 'mode_changed': return MODE_WORDS[change.mode]
    case 'invite_issued': return `${ROLE_WORDS[change.role]} 초대를 만들었습니다 (만료 ${formatUtcTime(change.expiresAtMs)})`
    case 'invite_revoked': return '초대를 해지했습니다'
    case 'person_joined': return `${joinedWords(change.through)} (${formatIdentity(change.identity)})`
    case 'admin_granted': return '관리자로 올렸습니다'
    case 'admin_revoked': return `관리자에서 내렸습니다 (${causeWords(change.cause)})`
    case 'person_disabled': return '비활성화했습니다'
    case 'person_enabled': return '다시 켰습니다'
    case 'person_deleted': return `삭제했습니다 (${formatIdentity(change.identity)})`
    case 'allowlist_registered': return `허용 목록에 등록했습니다 (${formatIdentity(change.identity)})`
    case 'allowlist_removed': return '허용 목록에서 제거했습니다'
    case 'permission_set_created': return '권한 묶음을 만들었습니다'
    case 'permission_set_revised': return '권한 묶음을 고쳤습니다'
    case 'permission_set_deleted': return '권한 묶음을 지웠습니다'
    case 'permission_set_attached': return '구성원에게 권한 묶음을 붙였습니다'
    case 'permission_set_detached': return '구성원에게서 권한 묶음을 뗐습니다'
    case 'permission_revoked': return change.subject.kind === 'unrecognised' ? '권한을 회수했습니다 (알 수 없는 대상)' : '권한을 회수했습니다'
    case 'block_cancelled': return change.subject.kind === 'unrecognised' ? '중단된 회수로 막힌 대상을 풀었습니다 (알 수 없는 대상)' : '중단된 회수로 막힌 대상을 풀었습니다'
    case 'session_ended': return '로그인을 끝냈습니다'
    case 'pat_revoked': return '토큰을 해지했습니다'
    case 'recovery_recorded': return '로컬 복구를 기록했습니다'
    case 'unrecognised': return UNKNOWN_CHANGE_WORDS
  }
}

/** An ID a change is about, with the noun that tells the reader what it names. */
export interface ChangeRef {
  readonly label: string
  readonly id: string
}

const MEMBER_LABEL = '구성원'
const INVITE_LABEL = '초대'
const REGISTRATION_LABEL = '허용 목록'
const PERMISSION_SET_LABEL = '권한 묶음'

function subjectRefs(subject: ChangeSubject): readonly ChangeRef[] {
  switch (subject.kind) {
    case 'keeper_conversation':
      return [{ label: '소유자', id: subject.owner }, { label: 'Keeper 대화', id: subject.id }]
    case 'unrecognised':
      return []
    case 'grant':
    case 'credential':
    case 'human':
    case 'service':
    case 'runtime':
    case 'session':
    case 'pat':
    case 'service_credential':
    case 'player_credential':
    case 'invite':
    case 'registration':
    case 'policy':
      return [{ label: SUBJECT_WORDS[subject.kind], id: subject.id }]
  }
}

/** The set that an invitation or an allowlist entry puts on the person it lets in, when it names one. */
function entrySetRefs(permissionSetId: string | null): readonly ChangeRef[] {
  return permissionSetId === null ? [] : [{ label: PERMISSION_SET_LABEL, id: permissionSetId }]
}

/** The IDs a change is about, in the order its sentence names them. */
export function changeRefs(change: AccessChange): readonly ChangeRef[] {
  switch (change.kind) {
    case 'mode_changed': return []
    case 'invite_issued': return [{ label: INVITE_LABEL, id: change.inviteId }, ...entrySetRefs(change.permissionSetId)]
    case 'invite_revoked': return [{ label: INVITE_LABEL, id: change.inviteId }]
    case 'person_joined': return [{ label: MEMBER_LABEL, id: change.userId }]
    case 'admin_granted': return [{ label: MEMBER_LABEL, id: change.userId }]
    case 'admin_revoked': return [{ label: MEMBER_LABEL, id: change.userId }]
    case 'person_disabled': return [{ label: MEMBER_LABEL, id: change.userId }]
    case 'person_enabled': return [{ label: MEMBER_LABEL, id: change.userId }]
    case 'person_deleted': return [{ label: MEMBER_LABEL, id: change.userId }]
    case 'allowlist_registered':
      return [{ label: REGISTRATION_LABEL, id: change.registrationId }, ...entrySetRefs(change.permissionSetId)]
    case 'allowlist_removed': return [{ label: REGISTRATION_LABEL, id: change.registrationId }]
    case 'permission_set_created': return [{ label: PERMISSION_SET_LABEL, id: change.permissionSetId }]
    case 'permission_set_revised': return [{ label: PERMISSION_SET_LABEL, id: change.permissionSetId }]
    case 'permission_set_deleted': return [{ label: PERMISSION_SET_LABEL, id: change.permissionSetId }]
    case 'permission_set_attached':
      return [{ label: MEMBER_LABEL, id: change.userId }, { label: PERMISSION_SET_LABEL, id: change.permissionSetId }]
    case 'permission_set_detached': return [{ label: MEMBER_LABEL, id: change.userId }]
    case 'permission_revoked': return subjectRefs(change.subject)
    case 'block_cancelled': return subjectRefs(change.subject)
    case 'session_ended':
      return [{ label: MEMBER_LABEL, id: change.userId }, { label: SUBJECT_WORDS.session, id: change.sessionId }]
    case 'pat_revoked':
      return [{ label: MEMBER_LABEL, id: change.userId }, { label: SUBJECT_WORDS.pat, id: change.patId }]
    case 'recovery_recorded': return []
    case 'unrecognised': return []
  }
}

export const LOCAL_OPERATOR_WORDS = '로컬 운영자'

/** Who made a change: the words and, for a person or a service, the ID the row draws as a ShortId after them. */
export interface AuthorWords {
  readonly label: string
  readonly id: string | null
}

export function authorWords(author: ChangeAuthor): AuthorWords {
  switch (author.kind) {
    case 'human': return { label: '사용자', id: author.userId }
    case 'service': return { label: '서비스', id: author.serviceId }
    case 'local_operator': return { label: LOCAL_OPERATOR_WORDS, id: null }
    case 'system_cron': return { label: '시스템(주기 작업)', id: null }
    case 'system_maintenance': return { label: '시스템(정리)', id: null }
    case 'unrecognised': return { label: '알 수 없는 작성자', id: null }
  }
}

/** The words of Account → Slack. Statements end in 「~니다」 and requests in 「~세요」. */
export const SLACK_LINK_WORDS = Object.freeze({
  title: 'Slack 계정',
  lead: '내 Slack 계정을 연결합니다. 주인 인증은 해당 Keeper의 설정에서 진행하세요.',
  connect: 'Slack 연결',
  connecting: 'Slack으로 가는 중…',
  loading: '연결된 Slack 계정을 불러오는 중…',
  empty: '연결된 Slack 계정이 없습니다.',
  notConfigured: '이 서버에는 Slack 연결이 설정되어 있지 않습니다. 이미 연결된 계정은 끊을 수 있습니다.',
  workspace: '워크스페이스',
  slackUser: 'Slack 사용자',
  unlink: '끊기',
  unlinkWarning: '주인 계정의 연결을 끊으면 이 계정으로 등록한 Keeper의 Slack 응대가 중단됩니다.',
  unlinkConfirm: '끊기 확인',
  unlinking: '끊는 중…',
  cancel: '취소',
  unlinked: 'Slack 계정 연결을 끊었습니다.',
  codeTitle: '다른 워크스페이스의 Slack 계정',
  codeLead:
    'Slack 연결로 닿지 않는 워크스페이스라면, 코드를 받아 그 워크스페이스의 Keeper 앱에 DM으로 보내세요. 보낸 Slack 계정이 내 계정에 연결됩니다.',
  takeCode: '연결 코드 받기',
  takeAnotherCode: '새 코드 받기',
  takingCode: '코드를 받는 중…',
  codeUntil: (time: string) => `${time}까지 한 번 쓸 수 있습니다. 보낸 뒤 새로고침을 누르면 목록에 나옵니다.`,
  codeWarning: '이 코드를 남에게 주지 마세요. 보낸 사람의 Slack 계정이 내 계정에 연결됩니다. Keeper 사용 권한은 별도입니다.',
})

/** What the Slack tab was doing when a request failed. */
export type SlackLinkAct = 'read' | 'start' | 'unlink' | 'code'

const SLACK_LINK_ACT_WORDS: Readonly<Record<SlackLinkAct, string>> = Object.freeze({
  read: '연결된 Slack 계정을 읽지 못했습니다',
  start: 'Slack 연결을 시작하지 못했습니다',
  unlink: 'Slack 계정 연결을 끊지 못했습니다',
  code: '연결 코드를 받지 못했습니다',
})

const SLACK_SIGNED_OUT = '로그인이 끝났습니다. 다시 로그인한 뒤에 해 보세요.'

/** A 404 of the start means the server has no Slack client; of the unlink, a link that is gone. */
const SLACK_NOT_FOUND_WORDS: Readonly<Record<SlackLinkAct, string | null>> = Object.freeze({
  read: null,
  start: '이 서버에는 Slack 연결이 설정되어 있지 않습니다.',
  unlink: '이 연결은 이미 없습니다. 목록을 다시 읽습니다.',
  code: null,
})
// A 503 of these routes names no cause the tab can read: accounts off, a zone that cannot be trusted and a
// stopped store answer alike, so the sentence names none.
const SLACK_UNAVAILABLE = '지금은 서버가 요청을 받을 수 없습니다. 잠시 뒤에 다시 해 보세요.'
const SLACK_UNREACHABLE = '서버에 닿지 못했습니다. 잠시 뒤에 다시 해 보세요.'

/** One sentence for a failed request of the Slack tab, by what the server answered. */
export function slackLinkFailureWords(act: SlackLinkAct, error: ApiError): string {
  const lead = SLACK_LINK_ACT_WORDS[act]
  switch (error.kind) {
    case 'unauthorized':
      return SLACK_SIGNED_OUT
    case 'not_found':
      return SLACK_NOT_FOUND_WORDS[act] ?? `${lead}: ${error.message}`
    case 'server':
      if (error.code === SERVER_BOOTING_CODE) return error.message
      if (error.status === 503) return SLACK_UNAVAILABLE
      return `${lead}: ${error.message}`
    case 'network':
    case 'timeout':
      return `${lead}. ${SLACK_UNREACHABLE}`
    case 'forbidden':
    case 'csrf_rejected':
    case 'conflict_cas':
    case 'validation':
    case 'decode':
    case 'aborted':
    case 'epoch_stale':
      return `${lead}: ${error.message}`
  }
}
