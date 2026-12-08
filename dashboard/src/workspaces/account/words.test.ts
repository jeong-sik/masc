import { describe, expect, it } from 'vitest'
import { allowlistStatusWords, inviteRoleWords, inviteStatusWords, patStatusWords, ROLE_WORDS } from './words'

const short = (id: string) => `<${id}>`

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

  it('names every invite status, and shows who used a consumed invite in the caller\'s short form', () => {
    expect(inviteStatusWords({ kind: 'open' }, short)).toBe('사용 가능')
    expect(inviteStatusWords({ kind: 'expired' }, short)).toBe('만료됨')
    expect(inviteStatusWords({ kind: 'revocation_pending' }, short)).toBe('해지 대기')
    expect(inviteStatusWords({ kind: 'revoked' }, short)).toBe('해지됨')
    expect(inviteStatusWords({ kind: 'consumed', joined: 'u-1' }, short)).toBe('사용됨 (<u-1>)')
    expect(inviteStatusWords({ kind: 'unrecognised' }, short)).toBe('알 수 없는 상태')
  })

  it('names every allowlist status', () => {
    expect(allowlistStatusWords({ kind: 'open' }, short)).toBe('사용 가능')
    expect(allowlistStatusWords({ kind: 'removal_pending' }, short)).toBe('제거 대기')
    expect(allowlistStatusWords({ kind: 'removed' }, short)).toBe('제거됨')
    expect(allowlistStatusWords({ kind: 'consumed', joined: 'u-2' }, short)).toBe('사용됨 (<u-2>)')
    expect(allowlistStatusWords({ kind: 'unrecognised' }, short)).toBe('알 수 없는 상태')
  })
})
