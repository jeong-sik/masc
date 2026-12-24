import { describe, expect, it } from 'vitest'
import { slackGuestStatus } from './slack-guests-status'
import type { SlackGuests } from './slack-guests-wire'

const account = { teamId: 'T0', slackUserId: 'U0' }
const grant = { ...account, grantId: 'g', displayName: null, revocationPending: false }
const base: SlackGuests = {
  owner: { state: 'active', ...account }, guestPath: { state: 'open' },
  formerGuests: [], formerGuestCount: 0, grants: [], invitations: [],
}

describe('slackGuestStatus', () => {
  it('counts only the guests who are answered', () => {
    const status = slackGuestStatus({ ...base, grants: [grant, { ...grant, grantId: 'h', revocationPending: true }] })
    expect(status).toEqual({ tone: 'ok', now: '주인과 손님 1명에게 답합니다.', next: null })
  })

  it('says nobody is answered before an owner registers, and who has to be invited again', () => {
    const status = slackGuestStatus({ ...base, owner: { state: 'unregistered' }, guestPath: null, formerGuestCount: 3 })
    expect(status.now).toContain('아무에게도')
    expect(status.next).toContain('주인을 등록')
    expect(status.next).toContain('관리자가 등록한 전용 봇이 먼저')
    expect(status.next).toContain('3명')
  })

  it('asks for new invitations once the owner is registered', () => {
    expect(slackGuestStatus({ ...base, formerGuestCount: 2 }).next).toContain('2명에게 새 코드')
  })

  it('names the file that stops guests and why, before anything else', () => {
    const status = slackGuestStatus({
      ...base, grants: [grant], formerGuestCount: 2,
      guestPath: { state: 'unreadable', files: [{ patch: 'slack-guests', reason: 'invalid_schema' }] },
    })
    expect(status.now).toBe('주인에게만 답합니다.')
    expect(status.next).toContain('slack-guests(항목 형식 오류)')
  })

  it.each(['off', 'writer_filtered', 'not_vouched'] as const)('names the patch when the path is %s', state => {
    const status = slackGuestStatus({ ...base, grants: [grant], guestPath: { state, patchId: 'guests' } })
    expect(status.tone).toBe('warn')
    expect(status.next).toContain('guests')
  })

  it('offers to restore a missing path when current guests still have grants', () => {
    const status = slackGuestStatus({ ...base, grants: [grant], guestPath: { state: 'not_wired' } })
    expect(status.tone).toBe('warn')
    expect(status.now).toBe('주인에게만 답합니다.')
    expect(status.next).toContain('패치베이')
    expect(status.next).toContain('손님 코드')
  })

  it('leaves a missing path to the first guest code, which makes it', () => {
    expect(slackGuestStatus({ ...base, guestPath: { state: 'not_wired' } }).next).toContain('손님 코드')
  })
})
