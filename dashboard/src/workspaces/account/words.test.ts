import { describe, expect, it } from 'vitest'
import {
  allowlistStatusWords,
  authorWords,
  CAUSE_WORDS,
  changeRefs,
  changeWords,
  consumedBy,
  formatChangeTime,
  inviteRoleWords,
  inviteStatusWords,
  patStatusWords,
  ROLE_WORDS,
} from './words'
import { PLAIN_SUBJECT_KINDS, type AccessChange, type ChangeAuthor, type PlainSubjectKind } from './wire'

describe('Account words', () => {
  it('has Korean words for every role and invite role', () => {
    expect(ROLE_WORDS).toEqual({ admin: '관리자', member: '구성원', player: '플레이어', unrecognised: '알 수 없는 역할' })
    expect(inviteRoleWords('admin')).toBe('관리자')
    expect(inviteRoleWords('member')).toBe('구성원')
  })

  it('names every Personal Access Token status in words, not by its wire value', () => {
    expect(patStatusWords('open')).toBe('사용 가능')
    expect(patStatusWords('expired')).toBe('만료됨')
    expect(patStatusWords('revoked')).toBe('해지됨')
    expect(patStatusWords('unknown')).toBe('알 수 없음')
    expect(patStatusWords('unrecognised')).toBe('알 수 없는 상태')
  })

  it('names every invite status without the ID of who used it, which the screen draws beside the word', () => {
    expect(inviteStatusWords({ kind: 'open' })).toBe('사용 가능')
    expect(inviteStatusWords({ kind: 'expired' })).toBe('만료됨')
    expect(inviteStatusWords({ kind: 'revocation_pending' })).toBe('해지 대기')
    expect(inviteStatusWords({ kind: 'revoked' })).toBe('해지됨')
    expect(inviteStatusWords({ kind: 'consumed', joined: 'u-1' })).toBe('사용됨')
    expect(inviteStatusWords({ kind: 'unrecognised' })).toBe('알 수 없는 상태')
  })

  it('names every allowlist status', () => {
    expect(allowlistStatusWords({ kind: 'open' })).toBe('사용 가능')
    expect(allowlistStatusWords({ kind: 'removal_pending' })).toBe('제거 대기')
    expect(allowlistStatusWords({ kind: 'removed' })).toBe('제거됨')
    expect(allowlistStatusWords({ kind: 'consumed', joined: 'u-2' })).toBe('사용됨')
    expect(allowlistStatusWords({ kind: 'unrecognised' })).toBe('알 수 없는 상태')
  })

  it('hands the account that used an invite or an allowlist entry back whole, and nothing before it is used', () => {
    const whole = '8bde65590d1f3ac2ea13b73cc9346265ae90d2711f3fe5206ffcd1ff13231de9'
    expect(consumedBy({ kind: 'consumed', joined: whole })).toBe(whole)
    expect(consumedBy({ kind: 'open' })).toBeNull()
    expect(consumedBy({ kind: 'removed' })).toBeNull()
    expect(consumedBy({ kind: 'unrecognised' })).toBeNull()
  })
})

const AT = 1_790_000_000_000
const GITHUB = { provider: 'github', userId: 42 } as const
const GOOGLE = { provider: 'google', sub: 'sub-0001' } as const

/** Every change kind with its sentence and the IDs the row draws beside it. A kind that is missing fails to compile in `changeWords`. */
const CHANGE_CASES: readonly (readonly [AccessChange, string, readonly (readonly [string, string])[]])[] = [
  [{ kind: 'mode_changed', mode: 'fresh_bootstrap' }, '계정 기능을 처음 설정했어요', []],
  [{ kind: 'mode_changed', mode: 'off' }, '계정 기능을 껐어요', []],
  [{ kind: 'mode_changed', mode: 'reactivate' }, '계정 기능을 다시 켰어요', []],
  [{ kind: 'mode_changed', mode: 'unrecognised' }, '계정 기능의 모드를 알 수 없는 값으로 바꿨어요', []],
  [{ kind: 'invite_issued', inviteId: 'inv-1', role: 'member', expiresAtMs: AT }, '구성원 초대를 만들었어요 (만료 2026-09-21 14:13 UTC)', [['초대', 'inv-1']]],
  [{ kind: 'invite_issued', inviteId: 'inv-1', role: 'admin', expiresAtMs: AT }, '관리자 초대를 만들었어요 (만료 2026-09-21 14:13 UTC)', [['초대', 'inv-1']]],
  [{ kind: 'invite_issued', inviteId: 'inv-1', role: 'player', expiresAtMs: AT }, '플레이어 초대를 만들었어요 (만료 2026-09-21 14:13 UTC)', [['초대', 'inv-1']]],
  [{ kind: 'invite_issued', inviteId: 'inv-1', role: 'unrecognised', expiresAtMs: AT }, '알 수 없는 역할 초대를 만들었어요 (만료 2026-09-21 14:13 UTC)', [['초대', 'inv-1']]],
  [{ kind: 'invite_revoked', inviteId: 'inv-1' }, '초대를 해지했어요', [['초대', 'inv-1']]],
  [{ kind: 'person_joined', userId: 'u-1', identity: GITHUB, through: { kind: 'invite', id: 'inv-1' } }, '초대로 가입했어요 (GitHub #42)', [['구성원', 'u-1']]],
  [{ kind: 'person_joined', userId: 'u-1', identity: GOOGLE, through: { kind: 'registration', id: 'reg-1' } }, '허용 목록으로 가입했어요 (Google (sub-0001))', [['구성원', 'u-1']]],
  [{ kind: 'person_joined', userId: 'u-1', identity: { provider: 'local_operator' }, through: { kind: 'unrecognised' } }, '알 수 없는 경로로 가입했어요 (Local Operator)', [['구성원', 'u-1']]],
  [{ kind: 'admin_granted', userId: 'u-1' }, '관리자로 올렸어요', [['구성원', 'u-1']]],
  [{ kind: 'admin_revoked', userId: 'u-1', cause: 'security_incident' }, '관리자에서 내렸어요 (보안 사고 대응)', [['구성원', 'u-1']]],
  [{ kind: 'admin_revoked', userId: 'u-1', cause: 'operational' }, '관리자에서 내렸어요 (운영 권한 조정)', [['구성원', 'u-1']]],
  [{ kind: 'admin_revoked', userId: 'u-1', cause: 'unrecognised' }, '관리자에서 내렸어요 (알 수 없는 사유)', [['구성원', 'u-1']]],
  [{ kind: 'person_disabled', userId: 'u-1' }, '비활성화했어요', [['구성원', 'u-1']]],
  [{ kind: 'person_enabled', userId: 'u-1' }, '다시 켰어요', [['구성원', 'u-1']]],
  [{ kind: 'person_deleted', userId: 'u-1', identity: GITHUB }, '삭제했어요 (GitHub #42)', [['구성원', 'u-1']]],
  [{ kind: 'allowlist_registered', registrationId: 'reg-1', identity: GOOGLE }, '허용 목록에 등록했어요 (Google (sub-0001))', [['허용 목록', 'reg-1']]],
  [{ kind: 'allowlist_removed', registrationId: 'reg-1' }, '허용 목록에서 제거했어요', [['허용 목록', 'reg-1']]],
  [{ kind: 'permission_set_created', permissionSetId: 'ps-1' }, '권한 묶음을 만들었어요', [['권한 묶음', 'ps-1']]],
  [{ kind: 'permission_set_revised', permissionSetId: 'ps-1' }, '권한 묶음을 고쳤어요', [['권한 묶음', 'ps-1']]],
  [{ kind: 'permission_set_deleted', permissionSetId: 'ps-1' }, '권한 묶음을 지웠어요', [['권한 묶음', 'ps-1']]],
  [{ kind: 'permission_set_attached', userId: 'u-1', permissionSetId: 'ps-1' }, '구성원에게 권한 묶음을 붙였어요', [['구성원', 'u-1'], ['권한 묶음', 'ps-1']]],
  [{ kind: 'permission_set_detached', userId: 'u-1' }, '구성원에게서 권한 묶음을 뗐어요', [['구성원', 'u-1']]],
  [{ kind: 'permission_revoked', subject: { kind: 'session', id: 'sess-1' } }, '권한을 회수했어요', [['세션', 'sess-1']]],
  [{ kind: 'permission_revoked', subject: { kind: 'unrecognised' } }, '권한을 회수했어요 (알 수 없는 대상)', []],
  [{ kind: 'block_cancelled', subject: { kind: 'pat', id: 'pat-1' } }, '중단된 회수로 막힌 대상을 풀었어요', [['Personal Access Token', 'pat-1']]],
  [{ kind: 'block_cancelled', subject: { kind: 'keeper_conversation', owner: 'u-1', id: 'conv-1' } }, '중단된 회수로 막힌 대상을 풀었어요', [['소유자', 'u-1'], ['Keeper 대화', 'conv-1']]],
  [{ kind: 'block_cancelled', subject: { kind: 'unrecognised' } }, '중단된 회수로 막힌 대상을 풀었어요 (알 수 없는 대상)', []],
  [{ kind: 'recovery_recorded' }, '로컬 복구를 기록했어요', []],
  [{ kind: 'unrecognised' }, '알 수 없는 변경', []],
]

describe('Account activity log words', () => {
  it.each(CHANGE_CASES)('says %j as a sentence without the author and without an ID', (change, sentence, refs) => {
    expect(changeWords(change)).toBe(sentence)
    expect(changeRefs(change).map((ref) => [ref.label, ref.id])).toEqual(refs)
  })

  it('has a sentence for each of the 19 kinds and for a change it does not know', () => {
    const kinds = new Set(CHANGE_CASES.map(([change]) => change.kind))
    expect(kinds.size).toBe(20)
  })

  it('names every plain kind of subject', () => {
    const kinds: Readonly<Record<PlainSubjectKind, string>> = {
      grant: 'Grant',
      credential: 'Provider 계정',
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
    }
    expect(PLAIN_SUBJECT_KINDS).toHaveLength(12)
    for (const kind of PLAIN_SUBJECT_KINDS) {
      expect(changeRefs({ kind: 'permission_revoked', subject: { kind, id: 'x-1' } })).toEqual([{ label: kinds[kind], id: 'x-1' }])
    }
  })

  it('shares the cause words with the Members tab', () => {
    expect(CAUSE_WORDS).toEqual({ security_incident: '보안 사고 대응', operational: '운영 권한 조정' })
  })

  it('names every kind of author, and never calls a person an Admin', () => {
    const cases: readonly (readonly [ChangeAuthor, string, string | null])[] = [
      [{ kind: 'human', userId: 'u-1' }, '사용자', 'u-1'],
      [{ kind: 'service', serviceId: 'svc-1' }, '서비스', 'svc-1'],
      [{ kind: 'local_operator' }, '운영자(로컬)', null],
      [{ kind: 'system_cron' }, '시스템(주기 작업)', null],
      [{ kind: 'system_maintenance' }, '시스템(정리)', null],
      [{ kind: 'unrecognised' }, '알 수 없는 작성자', null],
    ]
    for (const [author, label, id] of cases) {
      expect(authorWords(author)).toEqual({ label, id })
      expect(authorWords(author).label).not.toContain('관리자')
    }
  })

  it('writes a time to the minute and says it is UTC', () => {
    expect(formatChangeTime(AT)).toBe('2026-09-21 14:13 UTC')
    expect(formatChangeTime(0)).toBe('1970-01-01 00:00 UTC')
  })
})
