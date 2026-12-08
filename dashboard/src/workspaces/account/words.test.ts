import { describe, expect, it } from 'vitest'
import { allowlistStatusWords, consumedBy, inviteRoleWords, inviteStatusWords, patStatusWords, ROLE_WORDS } from './words'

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
