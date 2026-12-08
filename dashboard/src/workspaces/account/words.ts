import type { AllowlistStatus, InviteRole, InviteStatus, MemberRole, PatStatus } from './wire'

/** The role words of every Account screen. A closed table: a new role fails to compile until it has words. */
export const ROLE_WORDS: Readonly<Record<MemberRole, string>> = Object.freeze({
  admin: '관리자',
  member: '구성원',
  player: '플레이어',
  unrecognised: '알 수 없는 역할',
})

export function inviteRoleWords(role: InviteRole): string {
  return ROLE_WORDS[role]
}

export function patStatusWords(status: PatStatus): string {
  switch (status) {
    case 'open': return '사용 가능'
    case 'expired': return '만료됨'
    case 'revoked': return '해지됨'
    case 'unknown': return '알 수 없음'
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
